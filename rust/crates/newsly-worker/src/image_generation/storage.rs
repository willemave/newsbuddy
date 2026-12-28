use std::io::Cursor;
use std::path::{Component, Path, PathBuf};

use image::codecs::jpeg::JpegEncoder;
use image::imageops::FilterType;
use image::{DynamicImage, GenericImageView, ImageFormat, ImageReader};
use newsly_db::content_metadata::medium_image_url;
use thiserror::Error;
use tokio::fs;
use uuid::Uuid;

use super::repository::{MissingMediumImage, load_missing_medium_images, record_medium_image};

const THUMBNAIL_BOUND: u32 = 200;
/// Sharp at 3x across a phone; larger screens still get it for tiles and detail headers.
const MEDIUM_BOUND: u32 = 1_280;
const MEDIUM_JPEG_QUALITY: u8 = 80;
const MAX_IMAGE_DIMENSION: u32 = 8_192;
const MAX_IMAGE_PIXELS: u64 = 40_000_000;

#[derive(Debug, Clone)]
pub struct ImageFileStore {
    root: PathBuf,
    max_image_bytes: usize,
}

impl ImageFileStore {
    /// Resolves a filesystem root and validates the encoded-image byte bound.
    ///
    /// # Errors
    ///
    /// Returns an error when the byte bound is zero or a relative root cannot be resolved against
    /// the current process directory.
    pub fn new(root: PathBuf, max_image_bytes: usize) -> Result<Self, ImageFileStoreError> {
        if max_image_bytes == 0 {
            return Err(ImageFileStoreError::InvalidConfiguration(
                "max_image_bytes must be greater than zero".to_owned(),
            ));
        }
        if root.as_os_str().is_empty()
            || root == Path::new("/")
            || root
                .components()
                .any(|component| matches!(component, Component::ParentDir))
        {
            return Err(ImageFileStoreError::InvalidConfiguration(
                "image root must be a scoped path without parent traversal".to_owned(),
            ));
        }
        let root = if root.is_absolute() {
            root
        } else {
            std::env::current_dir()
                .map_err(ImageFileStoreError::CurrentDirectory)?
                .join(root)
        };
        Ok(Self {
            root,
            max_image_bytes,
        })
    }

    pub(super) fn start_cleanup(&self, pool: sqlx::PgPool) {
        let store = self.clone();
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(std::time::Duration::from_secs(3600));
            let mut converted = false;
            loop {
                interval.tick().await;
                if pool.is_closed() {
                    break;
                }
                if let Err(error) = store.cleanup_unreferenced(&pool).await {
                    tracing::warn!(error = %error, "image cleanup will retry");
                }
                // New artwork always gets a medium image, so one full pass per process is enough.
                if !converted {
                    match store.create_missing_medium_images(&pool).await {
                        Ok(()) => converted = true,
                        Err(error) => {
                            tracing::warn!(error = %error, "medium image conversion will retry");
                        }
                    }
                }
            }
        });
    }

    async fn cleanup_unreferenced(&self, pool: &sqlx::PgPool) -> Result<(), ImageFileStoreError> {
        for key in newsly_db::artifact_cleanup_candidates(pool, "image").await? {
            let path = Path::new(&key);
            if path.is_absolute()
                || path
                    .components()
                    .any(|c| !matches!(c, Component::Normal(_)))
            {
                tracing::warn!("invalid image cleanup key retained for inspection");
                continue;
            }
            // A medium image has no ledger entry of its own: it goes with its original.
            let medium = medium_image_url(&format!("/static/images/{key}"))
                .and_then(|url| self.asset_path(&url));
            let mut removed = true;
            for path in medium.into_iter().chain([self.root.join(path)]) {
                match fs::remove_file(path).await {
                    Ok(()) => {}
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                    Err(error) => {
                        tracing::warn!(error = %error, "image deletion retained for retry");
                        removed = false;
                    }
                }
            }
            if !removed {
                continue;
            }
            newsly_db::forget_cleaned_artifact(pool, &key).await?;
        }
        Ok(())
    }

    fn asset_path(&self, url: &str) -> Option<PathBuf> {
        let relative = Path::new(url.strip_prefix("/static/images/")?);
        relative
            .components()
            .all(|component| matches!(component, Component::Normal(_)))
            .then(|| self.root.join(relative))
    }

    /// Converts stored originals that have no medium image, newest first and one at a time.
    ///
    /// Safe to stop, repeat or run twice at once: file names are fixed by the original, writes are
    /// atomic, and a row is only marked while it still shows the original that was converted.
    pub(super) async fn create_missing_medium_images(
        &self,
        pool: &sqlx::PgPool,
    ) -> Result<(), ImageFileStoreError> {
        let (mut converted, mut failed) = (0_u32, 0_u32);
        let mut before_id = Some(i64::MAX);
        while let Some(id) = before_id {
            let page = load_missing_medium_images(pool, id).await?;
            before_id = page.next_before_id;
            for original in page.images {
                match self.create_medium_image(pool, &original).await {
                    Ok(()) => converted += 1,
                    Err(ImageFileStoreError::Database(error)) => return Err(error.into()),
                    Err(error) => {
                        failed += 1;
                        tracing::debug!(
                            content_id = original.content_id,
                            error = %error,
                            "medium image conversion skipped"
                        );
                    }
                }
            }
        }
        if converted + failed > 0 {
            tracing::info!(converted, failed, "medium image conversion pass finished");
        }
        Ok(())
    }

    async fn create_medium_image(
        &self,
        pool: &sqlx::PgPool,
        original: &MissingMediumImage,
    ) -> Result<(), ImageFileStoreError> {
        let (Some(source), Some(destination)) = (
            self.asset_path(&original.image_url),
            self.asset_path(&original.medium_url),
        ) else {
            return Err(std::io::Error::from(std::io::ErrorKind::InvalidInput).into());
        };
        if !fs::try_exists(&destination).await? {
            let bytes = fs::read(&source).await?;
            let medium =
                tokio::task::spawn_blocking(move || encode_medium(&decode_bounded(&bytes)?))
                    .await
                    .map_err(ImageFileStoreError::TransformTask)??;
            let medium_dir = self.root.join("medium");
            fs::create_dir_all(&medium_dir).await?;
            let temporary = medium_dir.join(format!(".tmp-{}", Uuid::new_v4().simple()));
            let published = match fs::write(&temporary, medium).await {
                Ok(()) => publish_one(&temporary, &destination).await,
                Err(error) => Err(error.into()),
            };
            if published.is_err() {
                let _ = fs::remove_file(&temporary).await;
            }
            published?;
        }
        record_medium_image(pool, original).await?;
        Ok(())
    }

    pub(super) async fn stage(
        &self,
        pool: &sqlx::PgPool,
        content_id: i64,
        task_id: i64,
        bytes: &[u8],
    ) -> Result<StagedImage, ImageFileStoreError> {
        if bytes.is_empty() {
            return Err(ImageFileStoreError::EmptyImage);
        }
        if bytes.len() > self.max_image_bytes {
            return Err(ImageFileStoreError::ImageTooLarge {
                actual: bytes.len(),
                limit: self.max_image_bytes,
            });
        }
        let source = bytes.to_vec();
        let max_image_bytes = self.max_image_bytes;
        let transformed =
            tokio::task::spawn_blocking(move || transform_image(&source, max_image_bytes))
                .await
                .map_err(ImageFileStoreError::TransformTask)??;

        let content_dir = self.root.join("content");
        let thumbnail_dir = self.root.join("thumbnails");
        let medium_dir = self.root.join("medium");
        let staging_dir = self.root.join(".staging");
        fs::create_dir_all(&content_dir).await?;
        fs::create_dir_all(&thumbnail_dir).await?;
        fs::create_dir_all(&medium_dir).await?;
        fs::create_dir_all(&staging_dir).await?;
        let nonce = Uuid::new_v4().simple();
        let staged_image_path =
            staging_dir.join(format!("content-{content_id}-task-{task_id}-{nonce}.png"));
        let staged_thumbnail_path =
            staging_dir.join(format!("thumbnail-{content_id}-task-{task_id}-{nonce}.png"));
        let staged_medium_path =
            staging_dir.join(format!("medium-{content_id}-task-{task_id}-{nonce}.jpg"));
        for path in [
            &staged_image_path,
            &staged_thumbnail_path,
            &staged_medium_path,
            &content_dir.join(format!("{content_id}-{nonce}.png")),
            &thumbnail_dir.join(format!("{content_id}-{nonce}.png")),
        ] {
            let key = path
                .strip_prefix(&self.root)
                .expect("constructed beneath image root")
                .to_string_lossy();
            newsly_db::track_image_artifact(pool, &key, task_id).await?;
        }
        // Dropping this on a failed write removes whatever was already staged.
        let staged = StagedImage {
            image_temp: staged_image_path,
            thumbnail_temp: staged_thumbnail_path,
            medium_temp: staged_medium_path,
            image_destination: content_dir.join(format!("{content_id}-{nonce}.png")),
            thumbnail_destination: thumbnail_dir.join(format!("{content_id}-{nonce}.png")),
            medium_destination: medium_dir.join(format!("{content_id}-{nonce}.jpg")),
        };
        fs::write(&staged.image_temp, transformed.normalized).await?;
        fs::write(&staged.thumbnail_temp, transformed.thumbnail).await?;
        fs::write(&staged.medium_temp, transformed.medium).await?;
        Ok(staged)
    }

    /// Stages a normalized 64×64 site favicon PNG directly under `favicons/` without registering
    /// it in `artifact_cleanup` (which only retains paths referenced by `contents.content_metadata`).
    pub(super) async fn stage_site_favicon(
        &self,
        file_name: &str,
        png_bytes: &[u8],
    ) -> Result<StagedFavicon, ImageFileStoreError> {
        if png_bytes.is_empty() {
            return Err(ImageFileStoreError::EmptyImage);
        }
        if png_bytes.len() > self.max_image_bytes {
            return Err(ImageFileStoreError::ImageTooLarge {
                actual: png_bytes.len(),
                limit: self.max_image_bytes,
            });
        }
        let favicons_dir = self.root.join("favicons");
        fs::create_dir_all(&favicons_dir).await?;
        let nonce = Uuid::new_v4().simple();
        let temp_path = favicons_dir.join(format!(".tmp-{nonce}-{file_name}"));
        let destination = favicons_dir.join(file_name);
        fs::write(&temp_path, png_bytes).await?;
        Ok(StagedFavicon {
            temp_path,
            destination,
            asset_path: format!("favicons/{file_name}"),
        })
    }

    /// Removes a superseded relative `favicons/...` file best-effort after DB commit.
    pub(super) async fn remove_favicon_asset(&self, asset_path: &str) {
        let relative = Path::new(asset_path);
        if !asset_path.starts_with("favicons/")
            || relative.is_absolute()
            || relative
                .components()
                .any(|component| !matches!(component, Component::Normal(_)))
        {
            return;
        }
        let _ = fs::remove_file(self.root.join(relative)).await;
    }
}

#[derive(Debug)]
pub(super) struct StagedFavicon {
    temp_path: PathBuf,
    destination: PathBuf,
    asset_path: String,
}

impl StagedFavicon {
    pub(super) fn asset_path(&self) -> &str {
        &self.asset_path
    }

    pub(super) async fn publish(&self) -> Result<(), ImageFileStoreError> {
        publish_one(&self.temp_path, &self.destination).await
    }

    pub(super) async fn cleanup(&self) {
        let _ = fs::remove_file(&self.temp_path).await;
    }
}

impl Drop for StagedFavicon {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.temp_path);
    }
}

#[derive(Debug)]
struct TransformedImage {
    normalized: Vec<u8>,
    thumbnail: Vec<u8>,
    medium: Vec<u8>,
}

fn decode_bounded(bytes: &[u8]) -> Result<DynamicImage, ImageFileStoreError> {
    let dimensions = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()?
        .into_dimensions()?;
    validate_dimensions(dimensions.0, dimensions.1)?;
    let source_format = image::guess_format(bytes)?;
    let image = image::load_from_memory_with_format(bytes, source_format)?;
    let (width, height) = image.dimensions();
    validate_dimensions(width, height)?;
    Ok(image)
}

/// Encodes a JPEG no larger than [`MEDIUM_BOUND`] on its longest side. Originals are opaque.
fn encode_medium(image: &DynamicImage) -> Result<Vec<u8>, ImageFileStoreError> {
    let (width, height) = image.dimensions();
    let (medium_width, medium_height) = bounded_dimensions(width, height, MEDIUM_BOUND);
    let medium = image
        .resize(medium_width, medium_height, FilterType::Lanczos3)
        .to_rgb8();
    let mut bytes = Vec::new();
    medium.write_with_encoder(JpegEncoder::new_with_quality(
        &mut bytes,
        MEDIUM_JPEG_QUALITY,
    ))?;
    Ok(bytes)
}

fn transform_image(
    bytes: &[u8],
    max_image_bytes: usize,
) -> Result<TransformedImage, ImageFileStoreError> {
    let image = decode_bounded(bytes)?;
    let (width, height) = image.dimensions();
    let mut normalized = Cursor::new(Vec::new());
    image.write_to(&mut normalized, ImageFormat::Png)?;
    let normalized = normalized.into_inner();
    if normalized.len() > max_image_bytes {
        return Err(ImageFileStoreError::ImageTooLarge {
            actual: normalized.len(),
            limit: max_image_bytes,
        });
    }

    let (thumbnail_width, thumbnail_height) = bounded_dimensions(width, height, THUMBNAIL_BOUND);
    let thumbnail = image.resize(thumbnail_width, thumbnail_height, FilterType::Lanczos3);
    let mut thumbnail_bytes = Cursor::new(Vec::new());
    thumbnail.write_to(&mut thumbnail_bytes, ImageFormat::Png)?;
    Ok(TransformedImage {
        normalized,
        thumbnail: thumbnail_bytes.into_inner(),
        medium: encode_medium(&image)?,
    })
}

#[derive(Debug)]
pub(super) struct StagedImage {
    image_temp: PathBuf,
    thumbnail_temp: PathBuf,
    medium_temp: PathBuf,
    image_destination: PathBuf,
    thumbnail_destination: PathBuf,
    medium_destination: PathBuf,
}

impl StagedImage {
    pub(super) fn image_url(&self) -> String {
        format!(
            "/static/images/content/{}",
            self.image_destination
                .file_name()
                .unwrap()
                .to_string_lossy()
        )
    }
    pub(super) fn thumbnail_url(&self) -> String {
        format!(
            "/static/images/thumbnails/{}",
            self.thumbnail_destination
                .file_name()
                .unwrap()
                .to_string_lossy()
        )
    }

    pub(super) fn medium_url(&self) -> String {
        format!(
            "/static/images/medium/{}",
            self.medium_destination
                .file_name()
                .unwrap()
                .to_string_lossy()
        )
    }

    /// Publishes only after the worker kernel has locked the exact live queue lease. The three local
    /// renames are bounded filesystem operations; no provider or unbounded file work occurs while
    /// `PostgreSQL` is held.
    pub(super) async fn publish(&self) -> Result<(), ImageFileStoreError> {
        publish_one(&self.image_temp, &self.image_destination).await?;
        publish_one(&self.thumbnail_temp, &self.thumbnail_destination).await?;
        publish_one(&self.medium_temp, &self.medium_destination).await?;
        Ok(())
    }

    pub(super) async fn cleanup(&self) {
        let _ = fs::remove_file(&self.image_temp).await;
        let _ = fs::remove_file(&self.thumbnail_temp).await;
        let _ = fs::remove_file(&self.medium_temp).await;
    }
}

impl Drop for StagedImage {
    fn drop(&mut self) {
        // A rejected finalization never reaches `after_commit`. Best-effort synchronous cleanup
        // prevents lost-lease attempts from accumulating unpublished image payloads.
        let _ = std::fs::remove_file(&self.image_temp);
        let _ = std::fs::remove_file(&self.thumbnail_temp);
        let _ = std::fs::remove_file(&self.medium_temp);
    }
}

async fn publish_one(staged: &Path, canonical: &Path) -> Result<(), ImageFileStoreError> {
    fs::rename(staged, canonical).await?;
    Ok(())
}

fn validate_dimensions(width: u32, height: u32) -> Result<(), ImageFileStoreError> {
    if width == 0 || height == 0 {
        return Err(ImageFileStoreError::InvalidDimensions { width, height });
    }
    let pixels = u64::from(width).saturating_mul(u64::from(height));
    if width > MAX_IMAGE_DIMENSION || height > MAX_IMAGE_DIMENSION || pixels > MAX_IMAGE_PIXELS {
        return Err(ImageFileStoreError::InvalidDimensions { width, height });
    }
    Ok(())
}

fn bounded_dimensions(width: u32, height: u32, bound: u32) -> (u32, u32) {
    let largest = width.max(height);
    if largest <= bound {
        return (width, height);
    }
    let largest = u64::from(largest);
    let scaled = |dimension: u32| {
        let rounded = u64::from(dimension)
            .saturating_mul(u64::from(bound))
            .saturating_add(largest / 2)
            / largest;
        u32::try_from(rounded.max(1)).unwrap_or(bound)
    };
    (scaled(width), scaled(height))
}

#[derive(Debug, Error)]
pub enum ImageFileStoreError {
    #[error("image cleanup ledger failed")]
    Database(#[from] sqlx::Error),
    #[error("invalid image storage configuration: {0}")]
    InvalidConfiguration(String),
    #[error("could not resolve the current directory for image storage")]
    CurrentDirectory(#[source] std::io::Error),
    #[error("image provider returned an empty image")]
    EmptyImage,
    #[error("image has {actual} bytes, exceeding the {limit}-byte bound")]
    ImageTooLarge { actual: usize, limit: usize },
    #[error("image dimensions {width}x{height} exceed the worker bound")]
    InvalidDimensions { width: u32, height: u32 },
    #[error("image data could not be decoded or encoded")]
    Image(#[from] image::ImageError),
    #[error("image transform task failed")]
    TransformTask(#[source] tokio::task::JoinError),
    #[error("image storage operation failed")]
    Io(#[from] std::io::Error),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_oversized_dimensions_before_decode() {
        assert!(validate_dimensions(10_000, 100).is_err());
        assert!(validate_dimensions(8_192, 8_192).is_err());
        assert!(validate_dimensions(1_600, 900).is_ok());
    }

    #[test]
    fn transforms_webp_infographic_to_png_and_16_9_thumbnail() {
        let source = image::DynamicImage::ImageRgb8(image::RgbImage::from_pixel(
            320,
            180,
            image::Rgb([182, 91, 68]),
        ));
        let mut webp = Cursor::new(Vec::new());
        source
            .write_to(&mut webp, ImageFormat::WebP)
            .expect("WebP fixture should encode");
        let transformed =
            transform_image(webp.get_ref(), 2_000_000).expect("WebP infographic should transform");
        let normalized =
            image::load_from_memory_with_format(&transformed.normalized, ImageFormat::Png)
                .expect("normalized infographic should be PNG");
        assert_eq!(normalized.dimensions(), (320, 180));
        let thumb = image::load_from_memory_with_format(&transformed.thumbnail, ImageFormat::Png)
            .expect("thumbnail should be PNG");
        assert_eq!(thumb.dimensions(), (200, 113));
    }

    #[sqlx::test]
    async fn stages_normalized_image_and_thumbnail_before_canonical_publish(pool: sqlx::PgPool) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let temporary = tempfile::tempdir().expect("temporary image root should exist");
        let source = image::DynamicImage::ImageRgb8(image::RgbImage::from_pixel(
            640,
            360,
            image::Rgb([24, 80, 160]),
        ));
        let mut bytes = Cursor::new(Vec::new());
        source
            .write_to(&mut bytes, ImageFormat::Png)
            .expect("source image should encode");
        let store = ImageFileStore::new(temporary.path().to_path_buf(), 2_000_000)
            .expect("store configuration should be valid");

        let staged = store
            .stage(&pool, 42, 99, bytes.get_ref())
            .await
            .expect("valid image should stage");
        assert!(staged.image_temp.is_file());
        assert!(staged.thumbnail_temp.is_file());
        assert!(!staged.image_destination.exists());

        staged.publish().await.expect("staged image should publish");
        assert!(staged.image_destination.is_file());
        let thumbnail =
            image::open(&staged.thumbnail_destination).expect("thumbnail should decode");
        assert_eq!(thumbnail.dimensions(), (200, 113));
        let medium = std::fs::read(&staged.medium_destination).unwrap();
        assert_eq!(image::guess_format(&medium).unwrap(), ImageFormat::Jpeg);
        assert_eq!(
            medium_image_url(&staged.image_url()),
            Some(staged.medium_url())
        );
        let replacement = store.stage(&pool, 42, 99, bytes.get_ref()).await.unwrap();
        assert_ne!(staged.image_destination, replacement.image_destination);
        fs::remove_file(&replacement.thumbnail_temp).await.unwrap();
        assert!(replacement.publish().await.is_err());
        assert!(staged.image_destination.is_file());
        sqlx::query("INSERT INTO contents (content_type, url, is_aggregate, content_metadata) VALUES ('article', 'https://example.com/image', FALSE, $1)")
            .bind(serde_json::json!({"image_url": staged.image_url(), "thumbnail_url": staged.thumbnail_url()})).execute(&pool).await.unwrap();
        sqlx::query(
            "UPDATE artifact_cleanup_candidates SET created_at = now() - interval '2 days'",
        )
        .execute(&pool)
        .await
        .unwrap();
        // A corrupt/unremovable candidate must not block the healthy orphan behind it.
        fs::create_dir(temporary.path().join("cannot-delete-as-file"))
            .await
            .unwrap();
        newsly_db::track_image_artifact(&pool, "cannot-delete-as-file", 99)
            .await
            .unwrap();
        sqlx::query("UPDATE artifact_cleanup_candidates SET created_at = now() - interval '3 days' WHERE object_key = 'cannot-delete-as-file'").execute(&pool).await.unwrap();
        store.cleanup_unreferenced(&pool).await.unwrap();
        assert!(staged.image_destination.is_file());
        assert!(staged.thumbnail_destination.is_file());
        assert!(!replacement.image_destination.exists());
        assert!(staged.medium_destination.is_file());

        // Once nothing shows the original, its medium image goes with it.
        sqlx::query("DELETE FROM contents")
            .execute(&pool)
            .await
            .unwrap();
        store.cleanup_unreferenced(&pool).await.unwrap();
        assert!(!staged.image_destination.exists());
        assert!(!staged.medium_destination.exists());
    }

    #[test]
    fn medium_image_is_a_smaller_jpeg_and_never_upscaled() {
        let large = DynamicImage::ImageRgba8(image::RgbaImage::from_pixel(
            2_848,
            1_600,
            image::Rgba([24, 80, 160, 255]),
        ));
        let medium = encode_medium(&large).unwrap();
        assert_eq!(image::guess_format(&medium).unwrap(), ImageFormat::Jpeg);
        let medium = image::load_from_memory(&medium).unwrap();
        assert_eq!(medium.dimensions(), (1_280, 719));

        let small = encode_medium(&DynamicImage::new_rgb8(1_024, 576)).unwrap();
        let small = image::load_from_memory(&small).unwrap();
        assert_eq!(small.dimensions(), (1_024, 576));
    }

    async fn insert_content(pool: &sqlx::PgPool, kind: &str, metadata: serde_json::Value) -> i64 {
        sqlx::query_scalar(
            "INSERT INTO contents (content_type, url, is_aggregate, content_metadata) VALUES ($1, 'https://example.com/' || gen_random_uuid(), FALSE, $2) RETURNING id::bigint",
        )
        .bind(kind)
        .bind(metadata)
        .fetch_one(pool)
        .await
        .unwrap()
    }

    async fn medium_of(pool: &sqlx::PgPool, id: i64) -> Option<String> {
        sqlx::query_scalar(
            "SELECT content_metadata ->> 'medium_image_url' FROM contents WHERE id = $1::bigint",
        )
        .bind(id)
        .fetch_one(pool)
        .await
        .unwrap()
    }

    #[sqlx::test]
    async fn converts_existing_originals_once_and_skips_broken_ones(pool: sqlx::PgPool) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let temporary = tempfile::tempdir().unwrap();
        let store = ImageFileStore::new(temporary.path().to_path_buf(), 2_000_000).unwrap();
        let content_dir = temporary.path().join("content");
        std::fs::create_dir_all(&content_dir).unwrap();
        let mut png = Cursor::new(Vec::new());
        DynamicImage::new_rgb8(32, 18)
            .write_to(&mut png, ImageFormat::Png)
            .unwrap();
        let generated_at = "2026-09-05T12:00:00Z";
        let shows = |url: &str| serde_json::json!({"domain": {"image_generated_at": generated_at, "image_url": url}});

        let named = insert_content(&pool, "article", shows("/static/images/content/a-1.png")).await;
        std::fs::write(content_dir.join("a-1.png"), png.get_ref()).unwrap();
        // Rows from before image URLs were stored show `{id}.png`.
        let legacy = insert_content(
            &pool,
            "podcast",
            serde_json::json!({"image_generated_at": generated_at}),
        )
        .await;
        std::fs::write(content_dir.join(format!("{legacy}.png")), png.get_ref()).unwrap();
        let remote = insert_content(&pool, "article", shows("https://cdn.example/a.png")).await;
        let corrupt =
            insert_content(&pool, "article", shows("/static/images/content/bad.png")).await;
        std::fs::write(content_dir.join("bad.png"), b"not an image").unwrap();
        // More missing files than one page, all newer than the rows that can be converted.
        for index in 0..40 {
            let url = format!("/static/images/content/gone-{index}.png");
            insert_content(&pool, "article", shows(&url)).await;
        }

        store.create_missing_medium_images(&pool).await.unwrap();
        assert_eq!(
            medium_of(&pool, named).await.as_deref(),
            Some("/static/images/medium/a-1.jpg")
        );
        assert_eq!(
            medium_of(&pool, legacy).await,
            Some(format!("/static/images/medium/{legacy}.jpg"))
        );
        assert_eq!(medium_of(&pool, remote).await, None);
        assert_eq!(medium_of(&pool, corrupt).await, None);
        let medium = temporary.path().join("medium");
        assert_eq!(std::fs::read_dir(&medium).unwrap().count(), 2);

        // A converted row is finished: a second pass does not make its file again.
        std::fs::remove_file(medium.join("a-1.jpg")).unwrap();
        store.create_missing_medium_images(&pool).await.unwrap();
        assert!(!medium.join("a-1.jpg").exists());
    }

    #[sqlx::test]
    async fn does_not_record_a_medium_for_a_replaced_original(pool: sqlx::PgPool) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let id = insert_content(
            &pool,
            "article",
            serde_json::json!({"image_generated_at": "2026-09-05T12:00:00Z", "image_url": "/static/images/content/new.png"}),
        )
        .await;
        let outdated = MissingMediumImage {
            content_id: id,
            image_url: "/static/images/content/old.png".to_owned(),
            medium_url: "/static/images/medium/old.jpg".to_owned(),
        };
        record_medium_image(&pool, &outdated).await.unwrap();
        assert_eq!(medium_of(&pool, id).await, None);
    }
}
