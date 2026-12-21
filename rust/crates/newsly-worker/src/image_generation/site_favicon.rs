//! Hybrid per-host site favicon resolution handler:
//! 1. Direct site fetch (`<head>` icon links + `/favicon.ico`)
//! 2. Server-side Google `s2/favicons` fallback (for Cloudflare/403 sites, rejecting `< 32px`)
//! 3. Runware FLUX.1 [schnell] 512×512 editorial geometric emblem fallback (no letters)
//! 4. Graceful degradation to `< 32px` direct icon if Runware is unavailable, else 24h failure backoff

use std::error::Error;
use std::future::Future;
use std::io::Cursor;
use std::pin::Pin;
use std::sync::{Arc, Mutex};

use chrono::{Duration, Utc};
use image::imageops::FilterType;
use image::{GenericImageView, ImageFormat, Rgba, RgbaImage};
use newsly_db::news_publisher::normalize_favicon_host;
use newsly_db::site_favicons::{
    FAILED_FAVICON_RETRY_HOURS, READY_FAVICON_TTL_DAYS, ReadySiteFaviconUpsert, load_site_favicon,
    touch_ready_favicon, upsert_failed_favicon, upsert_ready_favicon,
};
use newsly_providers::{
    ImageGenerationUsage, ImageGenerationUsageObserver, fetch_direct_favicon_candidates,
    fetch_google_favicon_fallback,
};
use newsly_queue::{OwnedWorkPlan, TaskResult, TaskType};
use serde_json::Value;
use sha2::{Digest, Sha256};
use sqlx::{PgPool, Postgres, Transaction};

use crate::{
    HandlerAfterCommitFuture, HandlerExecution, HandlerFinalizerFuture, HandlerFuture, LeaseHealth,
    TaskFinalizer, TaskFinalizerResult, TaskHandler,
};

use super::handler::ImageWorkerServices;
use super::repository::record_site_favicon_usage;
use super::storage::{ImageFileStore, StagedFavicon};

const NORMALIZED_DIMENSION: u32 = 64;
const CRISP_MIN_DIMENSION: u32 = 32;
const ACCEPTABLE_MIN_DIMENSION: u32 = 16;
const MAX_SOURCE_DIMENSION: u32 = 4_096;
const MAX_SOURCE_PIXELS: u64 = 16_000_000;

const HERITAGE_PALETTES: &[(&str, &str)] = &[
    (
        "warm terracotta clay (#b65b44)",
        "cream parchment (#f7f1e3)",
    ),
    ("deep slate blue (#3f4c60)", "warm ivory (#f5f0e6)"),
    ("muted sage green (#4f6b58)", "soft parchment (#f6f2e8)"),
    ("ochre amber (#a87836)", "warm cream (#f8f3e7)"),
    ("editorial burgundy (#7c3d46)", "warm ivory (#f7f1e6)"),
    ("deep petrol teal (#355c63)", "soft cream (#f4f0e5)"),
    ("warm olive moss (#666b41)", "warm parchment (#f6f2e6)"),
    ("muted indigo ink (#474b6e)", "warm paper (#f5f1e7)"),
];

const GEOMETRIC_MOTIFS: &[&str] = &[
    "minimalist folded broadsheet ribbon emblem",
    "simple architectural arch and dot seal",
    "clean geometric compass star mark",
    "minimalist stacked ledger bars badge",
    "simple botanical leaf silhouette seal",
    "clean interlocking ring and diamond emblem",
    "minimalist lighthouse beacon geometric mark",
    "simple open folio book geometric seal",
];

#[derive(Debug, Clone)]
pub struct ResolveSiteFaviconHandler {
    services: Arc<ImageWorkerServices>,
}

impl ResolveSiteFaviconHandler {
    pub fn new(services: Arc<ImageWorkerServices>) -> Self {
        Self { services }
    }
}

impl TaskHandler for ResolveSiteFaviconHandler {
    fn task_type(&self) -> TaskType {
        TaskType::ResolveSiteFavicon
    }

    fn execute(&self, plan: Arc<OwnedWorkPlan>, lease: LeaseHealth) -> HandlerFuture<'_> {
        let services = Arc::clone(&self.services);
        Box::pin(async move { execute_resolve_site_favicon(&services, &plan, lease).await })
    }
}

#[derive(Debug)]
struct NormalizedFavicon {
    png_bytes: Vec<u8>,
    content_hash: String,
    has_dark_glyph: bool,
    source_width: u32,
    source_height: u32,
}

#[derive(Debug)]
struct ResolvedFavicon {
    source: &'static str,
    normalized: NormalizedFavicon,
}

#[derive(Debug)]
enum ResolutionOutcome {
    Ready(ResolvedFavicon),
    KeepExistingReady,
    Failed(String),
}

async fn execute_resolve_site_favicon(
    services: &ImageWorkerServices,
    plan: &OwnedWorkPlan,
    lease: LeaseHealth,
) -> HandlerExecution {
    let Some(raw_host) = plan.payload.get("host").and_then(Value::as_str) else {
        return HandlerExecution::from_result(TaskResult::fail(
            Some("resolve_site_favicon requires a non-empty host".to_owned()),
            false,
        ));
    };
    let Some(host) = normalize_favicon_host(raw_host) else {
        return HandlerExecution::from_result(TaskResult::fail(
            Some(format!("invalid or aggregator favicon host: {raw_host}")),
            false,
        ));
    };
    let publisher_name = plan
        .payload
        .get("publisher_name")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned);
    let force = plan
        .payload
        .get("force")
        .and_then(Value::as_bool)
        .unwrap_or(false);

    let now = Utc::now();
    let existing = match load_site_favicon(&services.pool, &host).await {
        Ok(existing) => existing,
        Err(error) => {
            return HandlerExecution::from_result(TaskResult::fail(Some(error.to_string()), true));
        }
    };
    if !force {
        match existing.as_ref() {
            Some(row)
                if row.status == "ready"
                    && row
                        .fetched_at
                        .is_some_and(|at| at > now - Duration::days(READY_FAVICON_TTL_DAYS)) =>
            {
                return HandlerExecution::from_result(TaskResult::ok());
            }
            Some(row) if row.status == "failed" && row.retry_after.is_some_and(|at| at > now) => {
                return HandlerExecution::from_result(TaskResult::ok());
            }
            _ => {}
        }
    }
    let preserve_existing_ready =
        !force && existing.as_ref().is_some_and(|row| row.status == "ready");

    let resolved = resolve_hybrid_favicon(
        services,
        &host,
        publisher_name.as_deref(),
        plan.task_id,
        preserve_existing_ready,
        &lease,
    )
    .await;

    if lease.ownership_lost() {
        return HandlerExecution::from_result(TaskResult::fail(
            Some("lease ownership lost while resolving site favicon".to_owned()),
            true,
        ));
    }

    match resolved {
        ResolutionOutcome::Ready(resolved) => {
            let file_name = format!(
                "{}-{}.png",
                short_sha256_hex(host.as_bytes(), 16),
                resolved.normalized.content_hash
            );
            let staged = match services
                .file_store
                .stage_site_favicon(&file_name, &resolved.normalized.png_bytes)
                .await
            {
                Ok(staged) => staged,
                Err(error) => {
                    return HandlerExecution::from_result(TaskResult::fail(
                        Some(error.to_string()),
                        true,
                    ));
                }
            };
            if lease.ownership_lost() {
                staged.cleanup().await;
                return HandlerExecution::from_result(TaskResult::fail(
                    Some("lease ownership lost while staging site favicon".to_owned()),
                    true,
                ));
            }
            HandlerExecution::with_finalizer(
                TaskResult::ok(),
                SiteFaviconFinalizer::ready(
                    host,
                    resolved.source,
                    resolved.normalized,
                    staged,
                    services.file_store.clone(),
                ),
            )
        }
        ResolutionOutcome::KeepExistingReady => HandlerExecution::with_finalizer(
            TaskResult::ok(),
            SiteFaviconFinalizer::keep_existing_ready(host),
        ),
        ResolutionOutcome::Failed(reason) => {
            tracing::warn!(host, task_id = plan.task_id, error = %reason, "site favicon resolution recorded failure with 24h backoff");
            HandlerExecution::with_finalizer(
                TaskResult::ok(),
                SiteFaviconFinalizer::failed(host, reason),
            )
        }
    }
}

async fn resolve_hybrid_favicon(
    services: &ImageWorkerServices,
    host: &str,
    publisher_name: Option<&str>,
    task_id: i64,
    preserve_existing_ready: bool,
    lease: &LeaseHealth,
) -> ResolutionOutcome {
    let mut low_res_backup: Option<NormalizedFavicon> = None;

    // 1. Direct site fetch (<head> icon tags + /favicon.ico)
    for bytes in fetch_direct_favicon_candidates(host).await {
        if lease.ownership_lost() {
            return ResolutionOutcome::Failed("lease lost during direct favicon fetch".to_owned());
        }
        if let Ok(normalized) = decode_favicon_blocking(bytes, false).await {
            if normalized.source_width.min(normalized.source_height) >= CRISP_MIN_DIMENSION {
                return ResolutionOutcome::Ready(ResolvedFavicon {
                    source: "direct",
                    normalized,
                });
            }
            if low_res_backup.is_none() {
                low_res_backup = Some(normalized);
            }
        }
    }

    // 2. Server-side Google s2/favicons fallback (rejecting < 32px generic/low-res icons)
    if let Some(bytes) = fetch_google_favicon_fallback(host).await {
        if lease.ownership_lost() {
            return ResolutionOutcome::Failed(
                "lease lost during Google favicon fallback".to_owned(),
            );
        }
        if let Ok(normalized) = decode_favicon_blocking(bytes, false).await
            && normalized.source_width.min(normalized.source_height) >= CRISP_MIN_DIMENSION
        {
            return ResolutionOutcome::Ready(ResolvedFavicon {
                source: "google_fallback",
                normalized,
            });
        }
    }

    // On a 30-day refresh of an already-ready host, never downgrade a real favicon to a generated
    // emblem or churn an existing generated emblem with another paid Runware call.
    if preserve_existing_ready {
        return ResolutionOutcome::KeepExistingReady;
    }

    // 3. Cheap image model fallback (Runware FLUX.1 [schnell] 512x512, no letters)
    let prompt = build_site_emblem_prompt(host, publisher_name);
    let usage_observer: Arc<dyn ImageGenerationUsageObserver> =
        Arc::new(SiteFaviconUsageObserver {
            pool: services.pool.clone(),
            task_id,
            host: host.to_owned(),
        });
    match services
        .gateway
        .generate_site_emblem(&prompt, host, task_id, usage_observer)
        .await
    {
        Ok(generated) => match decode_favicon_blocking(generated.bytes, true).await {
            Ok(normalized) => {
                return ResolutionOutcome::Ready(ResolvedFavicon {
                    source: "generated",
                    normalized,
                });
            }
            Err(error) => {
                tracing::warn!(host, task_id, error = %error, "failed to decode generated site emblem");
            }
        },
        Err(error) => {
            tracing::warn!(host, task_id, error = %error, "Runware site emblem fallback failed");
        }
    }

    // 4. Graceful degradation: keep low-res direct favicon if we found one, otherwise record backoff.
    if let Some(backup) = low_res_backup {
        return ResolutionOutcome::Ready(ResolvedFavicon {
            source: "direct",
            normalized: backup,
        });
    }
    ResolutionOutcome::Failed(
        "no usable favicon from direct fetch, fallback, or image model".to_owned(),
    )
}

async fn decode_favicon_blocking(
    bytes: Vec<u8>,
    is_generated: bool,
) -> Result<NormalizedFavicon, String> {
    tokio::task::spawn_blocking(move || decode_and_normalize_favicon(&bytes, is_generated))
        .await
        .map_err(|error| format!("favicon decode join error: {error}"))?
}

fn decode_and_normalize_favicon(
    bytes: &[u8],
    is_generated: bool,
) -> Result<NormalizedFavicon, String> {
    if bytes.is_empty() {
        return Err("empty favicon payload".to_owned());
    }
    let reader = image::ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|error| format!("favicon format probe failed: {error}"))?;
    let (probe_w, probe_h) = reader
        .into_dimensions()
        .map_err(|error| format!("favicon dimension probe failed: {error}"))?;
    validate_favicon_dimensions(probe_w, probe_h)?;

    let decoded = image::load_from_memory(bytes)
        .map_err(|error| format!("favicon decode failed: {error}"))?;
    let (orig_w, orig_h) = decoded.dimensions();
    validate_favicon_dimensions(orig_w, orig_h)?;

    let canvas = normalize_to_64_rgba(&decoded, is_generated);
    let has_dark_glyph = if is_generated {
        false
    } else {
        detect_dark_glyph(&canvas)
    };

    let mut png_bytes = Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(canvas)
        .write_to(&mut png_bytes, ImageFormat::Png)
        .map_err(|error| format!("favicon PNG encode failed: {error}"))?;
    let png_bytes = png_bytes.into_inner();
    let content_hash = short_sha256_hex(&png_bytes, 12);

    Ok(NormalizedFavicon {
        png_bytes,
        content_hash,
        has_dark_glyph,
        source_width: orig_w,
        source_height: orig_h,
    })
}

fn validate_favicon_dimensions(width: u32, height: u32) -> Result<(), String> {
    if width < ACCEPTABLE_MIN_DIMENSION || height < ACCEPTABLE_MIN_DIMENSION {
        return Err(format!("favicon too small ({width}x{height})"));
    }
    if width > MAX_SOURCE_DIMENSION || height > MAX_SOURCE_DIMENSION {
        return Err(format!("favicon exceeds max dimension ({width}x{height})"));
    }
    if u64::from(width) * u64::from(height) > MAX_SOURCE_PIXELS {
        return Err(format!("favicon exceeds pixel budget ({width}x{height})"));
    }
    Ok(())
}

fn normalize_to_64_rgba(image: &image::DynamicImage, fill_square: bool) -> RgbaImage {
    let (width, height) = image.dimensions();
    if fill_square || width == height {
        return image
            .resize_exact(
                NORMALIZED_DIMENSION,
                NORMALIZED_DIMENSION,
                FilterType::Lanczos3,
            )
            .to_rgba8();
    }
    let resized = image
        .resize(
            NORMALIZED_DIMENSION,
            NORMALIZED_DIMENSION,
            FilterType::Lanczos3,
        )
        .to_rgba8();
    let mut canvas = RgbaImage::from_pixel(
        NORMALIZED_DIMENSION,
        NORMALIZED_DIMENSION,
        Rgba([0, 0, 0, 0]),
    );
    let offset_x = (NORMALIZED_DIMENSION.saturating_sub(resized.width())) / 2;
    let offset_y = (NORMALIZED_DIMENSION.saturating_sub(resized.height())) / 2;
    image::imageops::overlay(
        &mut canvas,
        &resized,
        i64::from(offset_x),
        i64::from(offset_y),
    );
    canvas
}

/// Detects transparent-background dark-ink favicons (e.g. NYT, GitHub, Variety) that would vanish
/// on Newsly's `#191510` Dark Paper without a warm backing chip. Returns `false` for icons with
/// opaque backgrounds (light or colored tiles).
fn detect_dark_glyph(canvas: &RgbaImage) -> bool {
    let total = u64::from(canvas.width()) * u64::from(canvas.height());
    if total == 0 {
        return false;
    }
    let mut transparent: u64 = 0;
    let mut opaque: u64 = 0;
    let mut dark_opaque: u64 = 0;
    for pixel in canvas.pixels() {
        let [r, g, b, a] = pixel.0;
        if a < 32 {
            transparent += 1;
        } else {
            opaque += 1;
            // Integer approximation of Rec. 709 luminance * 1000 (< 76_000 ~= luma < 0.30)
            let luma_milli = 213 * u32::from(r) + 715 * u32::from(g) + 72 * u32::from(b);
            if luma_milli < 76_000 {
                dark_opaque += 1;
            }
        }
    }
    transparent * 100 >= total * 5 && opaque > 0 && dark_opaque * 100 >= opaque * 70
}

fn build_site_emblem_prompt(host: &str, publisher_name: Option<&str>) -> String {
    let digest = Sha256::digest(host.as_bytes());
    let (bg_color, fg_color) = HERITAGE_PALETTES[usize::from(digest[0]) % HERITAGE_PALETTES.len()];
    let motif = GEOMETRIC_MOTIFS[usize::from(digest[1]) % GEOMETRIC_MOTIFS.len()];
    let label = publisher_name.unwrap_or(host);
    format!(
        "Flat minimalist square publication app icon emblem inspired by {label}. \
         Centered {motif} in {fg_color} on a solid flat {bg_color} background, \
         clean crisp vector-like editorial print mark with generous padding, \
         readable at 17px icon size, no text, no letters, no words, no numbers, \
         no shadows, no glossy effects, no gradients."
    )
}

fn short_sha256_hex(bytes: &[u8], hex_chars: usize) -> String {
    let digest = Sha256::digest(bytes);
    let mut hex = String::with_capacity(hex_chars);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{byte:02x}");
        if hex.len() >= hex_chars {
            hex.truncate(hex_chars);
            break;
        }
    }
    hex
}

#[derive(Debug, Clone)]
struct SiteFaviconUsageObserver {
    pool: PgPool,
    task_id: i64,
    host: String,
}

impl ImageGenerationUsageObserver for SiteFaviconUsageObserver {
    fn observe(
        &self,
        usage: ImageGenerationUsage,
    ) -> Pin<Box<dyn Future<Output = Result<(), String>> + Send + '_>> {
        let pool = self.pool.clone();
        let task_id = self.task_id;
        let host = self.host.clone();
        Box::pin(async move {
            tokio::spawn(async move {
                let result = record_site_favicon_usage(&pool, task_id, &host, &usage).await;
                if let Err(error) = &result {
                    tracing::error!(
                        task_id,
                        host,
                        provider = usage.provider,
                        model = usage.model,
                        error = %error,
                        "site favicon usage persistence failed"
                    );
                }
                result.map(|_| ()).map_err(|error| error.to_string())
            })
            .await
            .map_err(|error| format!("site favicon usage task failed: {error}"))?
        })
    }
}

#[derive(Debug)]
enum SiteFaviconOutcome {
    Ready {
        source: &'static str,
        normalized: NormalizedFavicon,
        staged: StagedFavicon,
        file_store: ImageFileStore,
        superseded_asset: Mutex<Option<String>>,
    },
    KeepExistingReady,
    Failed {
        reason: String,
    },
}

#[derive(Debug)]
struct SiteFaviconFinalizer {
    host: String,
    outcome: SiteFaviconOutcome,
}

impl SiteFaviconFinalizer {
    fn ready(
        host: String,
        source: &'static str,
        normalized: NormalizedFavicon,
        staged: StagedFavicon,
        file_store: ImageFileStore,
    ) -> Self {
        Self {
            host,
            outcome: SiteFaviconOutcome::Ready {
                source,
                normalized,
                staged,
                file_store,
                superseded_asset: Mutex::new(None),
            },
        }
    }

    fn keep_existing_ready(host: String) -> Self {
        Self {
            host,
            outcome: SiteFaviconOutcome::KeepExistingReady,
        }
    }

    fn failed(host: String, reason: String) -> Self {
        Self {
            host,
            outcome: SiteFaviconOutcome::Failed { reason },
        }
    }
}

impl TaskFinalizer for SiteFaviconFinalizer {
    fn apply<'a>(
        &'a self,
        transaction: &'a mut Transaction<'static, Postgres>,
    ) -> HandlerFinalizerFuture<'a> {
        Box::pin(async move {
            let now = Utc::now();
            match &self.outcome {
                SiteFaviconOutcome::Ready {
                    source,
                    normalized,
                    staged,
                    superseded_asset,
                    ..
                } => {
                    let previous = upsert_ready_favicon(
                        transaction,
                        &ReadySiteFaviconUpsert {
                            host: self.host.clone(),
                            source: (*source).to_owned(),
                            asset_path: staged.asset_path().to_owned(),
                            content_hash: normalized.content_hash.clone(),
                            has_dark_glyph: normalized.has_dark_glyph,
                            source_width: i32::try_from(normalized.source_width).ok(),
                            source_height: i32::try_from(normalized.source_height).ok(),
                            fetched_at: now,
                        },
                    )
                    .await
                    .map_err(|error| Box::new(error) as Box<dyn Error + Send + Sync>)?;
                    staged
                        .publish()
                        .await
                        .map_err(|error| Box::new(error) as Box<dyn Error + Send + Sync>)?;
                    if let Ok(mut slot) = superseded_asset.lock() {
                        *slot = previous;
                    }
                    Ok(TaskFinalizerResult::Keep)
                }
                SiteFaviconOutcome::KeepExistingReady => {
                    touch_ready_favicon(transaction, &self.host, now)
                        .await
                        .map_err(|error| Box::new(error) as Box<dyn Error + Send + Sync>)?;
                    Ok(TaskFinalizerResult::Keep)
                }
                SiteFaviconOutcome::Failed { reason } => {
                    upsert_failed_favicon(
                        transaction,
                        &self.host,
                        reason,
                        now,
                        now + Duration::hours(FAILED_FAVICON_RETRY_HOURS),
                    )
                    .await
                    .map_err(|error| Box::new(error) as Box<dyn Error + Send + Sync>)?;
                    Ok(TaskFinalizerResult::Keep)
                }
            }
        })
    }

    fn after_commit(&self) -> HandlerAfterCommitFuture<'_> {
        Box::pin(async move {
            if let SiteFaviconOutcome::Ready {
                file_store,
                superseded_asset,
                ..
            } = &self.outcome
            {
                let old_path = superseded_asset
                    .lock()
                    .ok()
                    .and_then(|mut slot| slot.take());
                if let Some(old_path) = old_path {
                    file_store.remove_favicon_asset(&old_path).await;
                }
            }
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn encode_rgba(img: &RgbaImage) -> Vec<u8> {
        let mut buf = Cursor::new(Vec::new());
        image::DynamicImage::ImageRgba8(img.clone())
            .write_to(&mut buf, ImageFormat::Png)
            .unwrap();
        buf.into_inner()
    }

    #[test]
    fn dark_transparent_glyph_detected_while_opaque_tile_and_generated_return_false() {
        // Transparent background with centered dark glyph (like NYT / GitHub)
        let mut dark_glyph = RgbaImage::from_pixel(48, 48, Rgba([0, 0, 0, 0]));
        for y in 12..36 {
            for x in 12..36 {
                dark_glyph.put_pixel(x, y, Rgba([18, 18, 20, 255]));
            }
        }
        let normalized = decode_and_normalize_favicon(&encode_rgba(&dark_glyph), false).unwrap();
        assert!(normalized.has_dark_glyph);
        assert_eq!(normalized.source_width, 48);
        assert_eq!(normalized.content_hash.len(), 12);

        // Opaque light card with black letters (like WSJ) must NOT trigger dark rescue chip
        let mut opaque_tile = RgbaImage::from_pixel(48, 48, Rgba([250, 250, 250, 255]));
        for y in 16..32 {
            for x in 16..32 {
                opaque_tile.put_pixel(x, y, Rgba([10, 10, 10, 255]));
            }
        }
        let normalized_opaque =
            decode_and_normalize_favicon(&encode_rgba(&opaque_tile), false).unwrap();
        assert!(!normalized_opaque.has_dark_glyph);

        // Generated emblem always has has_dark_glyph = false
        let normalized_gen = decode_and_normalize_favicon(&encode_rgba(&dark_glyph), true).unwrap();
        assert!(!normalized_gen.has_dark_glyph);
    }

    #[test]
    fn rejects_tiny_favicons_and_builds_no_text_prompt() {
        let tiny = RgbaImage::from_pixel(8, 8, Rgba([200, 40, 40, 255]));
        assert!(decode_and_normalize_favicon(&encode_rgba(&tiny), false).is_err());

        let prompt = build_site_emblem_prompt("words.filippo.io", Some("Filippo Valsorda"));
        assert!(prompt.contains("no text, no letters"));
        assert!(prompt.contains("Filippo Valsorda"));
    }

    #[sqlx::test(migrations = false)]
    async fn finalizer_publishes_keeps_existing_on_refresh_and_cleans_superseded_file(
        pool: PgPool,
    ) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let temp_dir = tempfile::tempdir().unwrap();
        let store = ImageFileStore::new(temp_dir.path().to_path_buf(), 5 * 1024 * 1024).unwrap();

        let img1 = RgbaImage::from_pixel(48, 48, Rgba([20, 40, 80, 255]));
        let norm1 = decode_and_normalize_favicon(&encode_rgba(&img1), false).unwrap();
        let file1 = format!("host1-{}.png", norm1.content_hash);
        let staged1 = store
            .stage_site_favicon(&file1, &norm1.png_bytes)
            .await
            .unwrap();
        let finalizer1 = SiteFaviconFinalizer::ready(
            "example.com".to_owned(),
            "direct",
            norm1,
            staged1,
            store.clone(),
        );
        let mut tx = pool.begin().await.unwrap();
        finalizer1.apply(&mut tx).await.unwrap();
        tx.commit().await.unwrap();
        finalizer1.after_commit().await;
        assert!(temp_dir.path().join("favicons").join(&file1).exists());

        // KeepExistingReady bumps fetched_at without deleting or downgrading the working asset.
        let keep = SiteFaviconFinalizer::keep_existing_ready("example.com".to_owned());
        let mut tx = pool.begin().await.unwrap();
        keep.apply(&mut tx).await.unwrap();
        tx.commit().await.unwrap();
        let row = load_site_favicon(&pool, "example.com")
            .await
            .unwrap()
            .unwrap();
        assert_eq!(row.status, "ready");
        assert_eq!(
            row.asset_path.as_deref(),
            Some(format!("favicons/{file1}").as_str())
        );
        assert_eq!(row.attempt_count, 2);

        // Replacing with a new image publishes the new file and removes the superseded file after commit.
        let img2 = RgbaImage::from_pixel(48, 48, Rgba([180, 60, 40, 255]));
        let norm2 = decode_and_normalize_favicon(&encode_rgba(&img2), false).unwrap();
        let file2 = format!("host1-{}.png", norm2.content_hash);
        let staged2 = store
            .stage_site_favicon(&file2, &norm2.png_bytes)
            .await
            .unwrap();
        let finalizer2 =
            SiteFaviconFinalizer::ready("example.com".to_owned(), "direct", norm2, staged2, store);
        let mut tx = pool.begin().await.unwrap();
        finalizer2.apply(&mut tx).await.unwrap();
        tx.commit().await.unwrap();
        finalizer2.after_commit().await;
        assert!(temp_dir.path().join("favicons").join(&file2).exists());
        assert!(!temp_dir.path().join("favicons").join(&file1).exists());
    }
}
