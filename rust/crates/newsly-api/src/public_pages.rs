use std::env;
use std::fmt::Write as _;
use std::path::{Component, Path as FilePath, PathBuf};

use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::Path;
use axum::http::header::{
    CACHE_CONTROL, CONTENT_TYPE, HeaderValue, REFERRER_POLICY, X_CONTENT_TYPE_OPTIONS,
};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};

use crate::admin_api_keys::escape_html;
use crate::{AppState, public_invites, request_id_from_headers};

const SITE_ASSET_VERSION: &str = "20261231";
const PUBLIC_HTML_CACHE_CONTROL: HeaderValue = HeaderValue::from_static("no-cache");
const IMMUTABLE_ASSET_CACHE_CONTROL: HeaderValue =
    HeaderValue::from_static("public, max-age=31536000, immutable");
const STRICT_REFERRER: HeaderValue = HeaderValue::from_static("strict-origin-when-cross-origin");
const NO_SNIFF: HeaderValue = HeaderValue::from_static("nosniff");

const SITE_CSS: &[u8] = include_bytes!("../../../assets/public/styles.css");
const FONT_SCHIBSTED: &[u8] = include_bytes!("../../../assets/public/SchibstedGrotesk.ttf");
const FONT_NEWSREADER: &[u8] = include_bytes!("../../../assets/public/Newsreader.ttf");
const IMG_BRANDMARK_LIGHT: &[u8] = include_bytes!("../../../assets/public/brandmark-light.webp");
const IMG_BRANDMARK_DARK: &[u8] = include_bytes!("../../../assets/public/brandmark-dark.webp");
const IMG_NEWS_LIGHT: &[u8] = include_bytes!("../../../assets/public/news-light.webp");
const IMG_NEWS_DARK: &[u8] = include_bytes!("../../../assets/public/news-dark.webp");
const IMG_ARTICLES_LIGHT: &[u8] = include_bytes!("../../../assets/public/articles-light.webp");
const IMG_ARTICLES_DARK: &[u8] = include_bytes!("../../../assets/public/articles-dark.webp");
const IMG_DETAIL_LIGHT: &[u8] = include_bytes!("../../../assets/public/detail-light.webp");
const IMG_DETAIL_DARK: &[u8] = include_bytes!("../../../assets/public/detail-dark.webp");
const IMG_DECK_LIGHT: &[u8] = include_bytes!("../../../assets/public/deck-light.webp");

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum LandingFormState {
    Idle,
    Invalid {
        email: String,
        message: &'static str,
    },
    Error {
        email: String,
        message: &'static str,
    },
    Waitlisted,
    Admitted {
        testflight_url: String,
    },
}

pub(super) fn router() -> Router<AppState> {
    Router::new()
        .route("/", get(home))
        .route("/invite", post(public_invites::submit_invite))
        .route("/assets/site/{asset_name}", get(serve_site_asset))
        .route("/privacy", get(privacy))
        .route("/support", get(support))
        .route("/terms", get(terms))
        .route("/robots.txt", get(robots))
        .route("/static/images/{*asset_path}", get(serve_image))
}

async fn home() -> Response {
    render_landing_response(StatusCode::OK, &LandingFormState::Idle)
}

async fn privacy() -> Response {
    public_html(
        StatusCode::OK,
        render_legal_page(
            "Newsbuddy Privacy Policy",
            "Privacy Policy",
            "Effective December 31, 2026.",
            PRIVACY_BODY_HTML,
        ),
    )
}

async fn support() -> Response {
    public_html(
        StatusCode::OK,
        render_legal_page("Newsbuddy Support", "Support", "", SUPPORT_BODY_HTML),
    )
}

async fn terms() -> Response {
    public_html(
        StatusCode::OK,
        render_legal_page(
            "Newsbuddy Terms",
            "Terms of Use",
            "Effective August 1, 2026.",
            TERMS_BODY_HTML,
        ),
    )
}

async fn robots() -> Response {
    let mut response = concat!(
        "User-agent: *\n",
        "Allow: /\n",
        "Disallow: /admin\n",
        "Disallow: /api\n",
        "Disallow: /auth\n",
        "Disallow: /invite\n",
    )
    .into_response();
    response.headers_mut().insert(
        CONTENT_TYPE,
        HeaderValue::from_static("text/plain; charset=utf-8"),
    );
    add_public_headers(response.headers_mut());
    response
}

async fn serve_site_asset(headers: HeaderMap, Path(asset_name): Path<String>) -> Response {
    let Some((bytes, content_type)) = embedded_site_asset(&asset_name) else {
        return not_found(request_id_from_headers(&headers));
    };
    let mut response = Response::new(Body::from(Bytes::from_static(bytes)));
    response
        .headers_mut()
        .insert(CONTENT_TYPE, HeaderValue::from_static(content_type));
    response
        .headers_mut()
        .insert(CACHE_CONTROL, IMMUTABLE_ASSET_CACHE_CONTROL);
    response
        .headers_mut()
        .insert(X_CONTENT_TYPE_OPTIONS, NO_SNIFF);
    response
}

fn embedded_site_asset(name: &str) -> Option<(&'static [u8], &'static str)> {
    match name {
        "styles.css" => Some((SITE_CSS, "text/css; charset=utf-8")),
        "SchibstedGrotesk.ttf" => Some((FONT_SCHIBSTED, "font/ttf")),
        "Newsreader.ttf" => Some((FONT_NEWSREADER, "font/ttf")),
        "brandmark-light.webp" => Some((IMG_BRANDMARK_LIGHT, "image/webp")),
        "brandmark-dark.webp" => Some((IMG_BRANDMARK_DARK, "image/webp")),
        "news-light.webp" => Some((IMG_NEWS_LIGHT, "image/webp")),
        "news-dark.webp" => Some((IMG_NEWS_DARK, "image/webp")),
        "articles-light.webp" => Some((IMG_ARTICLES_LIGHT, "image/webp")),
        "articles-dark.webp" => Some((IMG_ARTICLES_DARK, "image/webp")),
        "detail-light.webp" => Some((IMG_DETAIL_LIGHT, "image/webp")),
        "detail-dark.webp" => Some((IMG_DETAIL_DARK, "image/webp")),
        "deck-light.webp" => Some((IMG_DECK_LIGHT, "image/webp")),
        _ => None,
    }
}

pub(crate) fn render_landing_response(
    status: StatusCode,
    form_state: &LandingFormState,
) -> Response {
    public_html(status, render_landing_html(form_state))
}

fn render_landing_html(form_state: &LandingFormState) -> String {
    let mut html = String::with_capacity(8_192);
    let _ = write!(
        html,
        r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Newsbuddy: a calm edition you can finish</title>
<meta name="description" content="Newsbuddy gathers the feeds, newsletters, podcasts and links you follow into a daily Briefing with a real end. Get an invite for the iPhone beta on TestFlight.">
<link rel="stylesheet" href="/assets/site/styles.css?v={v}">
</head>
<body>
{header}
<hr class="rule">
<main class="wrap">
<section class="hero" id="invite">
  <div>
    <p class="status"><b>Beta</b> · for iPhone, on TestFlight</p>
    <h1>Your news, articles and podcasts as one calm edition you can finish.</h1>
    <p class="deck">Newsbuddy gathers the feeds, newsletters, podcasts and links you follow into a daily Briefing with a real end. Read it, listen to it, ask questions about any piece, and save what's worth keeping.</p>
    {form_top}
  </div>
  <div class="shots">
    <figure><img class="shot light-only rise" src="/assets/site/news-light.webp?v={v}" width="520" height="1131" alt="Briefing showing News story rows"><img class="shot dark-only rise" src="/assets/site/news-dark.webp?v={v}" width="520" height="1131" alt="Briefing showing News story rows"><figcaption>News, as story rows</figcaption></figure>
    <figure><img class="shot light-only rise" src="/assets/site/articles-light.webp?v={v}" width="520" height="1131" alt="Briefing showing the Articles grid with artwork"><img class="shot dark-only rise" src="/assets/site/articles-dark.webp?v={v}" width="520" height="1131" alt="Briefing showing the Articles grid with artwork"><figcaption>Articles and podcasts, as a contents grid</figcaption></figure>
  </div>
</section>
</main>
<hr class="rule">
<div class="wrap">
<section class="contents" id="contents">
  <div>
    <h2>What's in it</h2>
    <dl class="index">
      <div><dt>Briefing</dt><dd>A finite edition of unread news, articles and podcasts that you can finish.</dd></div>
      <div><dt>News two ways</dt><dd>Clustered story rows, or short newspaper-style roundups by category.</dd></div>
      <div><dt>News Filter</dt><dd>Say in plain language what you don't want, and still see what was held back.</dd></div>
      <div><dt>Listen</dt><dd>A spoken edition of any unread Briefing tier, plus narrations of individual pieces.</dd></div>
      <div><dt>Ask</dt><dd>A chat attached to any item, deck or your whole library, with answers that cite their sources.</dd></div>
      <div><dt>Learning Decks</dt><dd>Illustrated, interactive slide decks that teach an article, podcast or story through a running example.</dd></div>
      <div><dt>Knowledge</dt><dd>A saved library where each source keeps its chats, decks and narrations together.</dd></div>
      <div><dt>Sources</dt><dd>RSS and Atom, podcasts, Substack, YouTube, Hacker News, Reddit, Techmeme, arXiv, X bookmarks, and anything you send from the iOS share sheet.</dd></div>
    </dl>
  </div>
  <div class="shots">
    <figure><img class="shot light-only" src="/assets/site/detail-light.webp?v={v}" width="520" height="1131" alt="Article detail with Save, Read, Ask and Deck actions above the summary"><img class="shot dark-only" src="/assets/site/detail-dark.webp?v={v}" width="520" height="1131" alt="Article detail with Save, Read, Ask and Deck actions above the summary"><figcaption>Any piece: save, read, ask, or make a deck</figcaption></figure>
    <figure><img class="shot" src="/assets/site/deck-light.webp?v={v}" width="520" height="1131" alt="Learning Deck slide with a five-step diagram"><figcaption>A Learning Deck slide</figcaption></figure>
  </div>
</section>
</div>
<hr class="rule">
<div class="wrap">
<section class="end">
  <p class="endmark">End of page</p>
  <h2>You're caught up.</h2>
  <p class="deck">That was all of it. The Briefing ends the same way.</p>
  {form_bottom}
</section>
</div>
<hr class="rule">
{footer}
<script>{script}</script>
</body></html>"#,
        v = SITE_ASSET_VERSION,
        header = render_site_header(true),
        form_top = render_invite_form("1", form_state),
        form_bottom = render_invite_form("2", form_state),
        footer = SITE_FOOTER_HTML,
        script = INVITE_FORM_SCRIPT,
    );
    html
}

fn render_invite_form(suffix: &str, state: &LandingFormState) -> String {
    let (data_state, email_value, error_msg, done_outcome, testflight_url) = match state {
        LandingFormState::Idle => ("idle", "", "", "waitlisted", ""),
        LandingFormState::Invalid { email, message } => {
            ("invalid", email.as_str(), *message, "waitlisted", "")
        }
        LandingFormState::Error { email, message } => {
            ("error", email.as_str(), *message, "waitlisted", "")
        }
        LandingFormState::Waitlisted => ("confirmed", "", "", "waitlisted", ""),
        LandingFormState::Admitted { testflight_url } => {
            ("confirmed", "", "", "admitted", testflight_url.as_str())
        }
    };
    let aria_invalid = if data_state == "invalid" {
        " aria-invalid=\"true\""
    } else {
        ""
    };
    let escaped_email = escape_html(email_value);
    let escaped_error = escape_html(error_msg);
    let escaped_url = escape_html(testflight_url);

    format!(
        r#"<form class="invite" method="post" action="/invite" data-state="{data_state}" novalidate>
  <label for="email-{suffix}">Email address</label>
  <div class="field">
    <input id="email-{suffix}" name="email" type="email" inputmode="email" autocomplete="email" autocapitalize="off" spellcheck="false" placeholder="you@example.com" value="{escaped_email}" required aria-describedby="note-{suffix}"{aria_invalid}>
    <input name="website" type="text" tabindex="-1" autocomplete="off" hidden>
    <button class="btn" type="submit">Get an invite</button>
  </div>
  <p class="hint" id="note-{suffix}">Get your TestFlight link right away, or save your spot when demand is high.</p>
  <p class="msg" role="alert"><svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" aria-hidden="true"><circle cx="8" cy="8" r="6.25"/><path d="M8 4.75v3.75M8 11v.25"/></svg><span>{escaped_error}</span></p>
</form>
<div class="done" role="status" tabindex="-1" data-outcome="{done_outcome}">
  <div class="waitlisted-only">
    <h3><svg width="18" height="18" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="9" cy="9" r="7.25"/><path d="M5.75 9.25l2.25 2.25 4.25-4.75"/></svg>You're on the waitlist</h3>
    <p>Demand is high right now. We saved your email and will reach out when a spot opens.</p>
  </div>
  <div class="admitted-only">
    <h3><svg width="18" height="18" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="9" cy="9" r="7.25"/><path d="M5.75 9.25l2.25 2.25 4.25-4.75"/></svg>Your invite is ready</h3>
    <p>Install the Newsbuddy beta on your iPhone through TestFlight.</p>
    <p class="cta"><a class="btn js-tf-link" href="{escaped_url}" target="_blank" rel="noopener noreferrer">Open your TestFlight invite</a></p>
    <ol>
      <li>Install TestFlight from the App Store, if you don't have it.</li>
      <li>Open the invite link above, then tap Accept and Install.</li>
      <li>Open Newsbuddy and sign in with Apple.</li>
    </ol>
    <p class="fallback">Direct link: <a class="js-tf-fallback" href="{escaped_url}" target="_blank" rel="noopener noreferrer">{escaped_url}</a></p>
  </div>
</div>"#
    )
}

fn render_site_header(is_home: bool) -> String {
    let contents_href = if is_home { "#contents" } else { "/#contents" };
    format!(
        r#"<header class="wrap top">
  <a class="brand" href="/"><img class="light-only" src="/assets/site/brandmark-light.webp?v={SITE_ASSET_VERSION}" width="40" height="40" alt=""><img class="dark-only" src="/assets/site/brandmark-dark.webp?v={SITE_ASSET_VERSION}" width="40" height="40" alt="">Newsbuddy</a>
  <nav aria-label="Site"><a href="{contents_href}">What's in it</a><a href="https://github.com/willemave/newsbuddy">GitHub</a></nav>
</header>"#,
    )
}

fn render_legal_page(title: &str, heading: &str, meta: &str, body_html: &str) -> String {
    let meta_html = if meta.is_empty() {
        String::new()
    } else {
        format!(r#"<p class="meta">{}</p>"#, escape_html(meta))
    };
    format!(
        r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title}</title>
<link rel="stylesheet" href="/assets/site/styles.css?v={v}">
</head>
<body>
{header}
<hr class="rule">
<main class="wrap">
<article class="legal">
  <h1>{heading}</h1>
  {meta_html}
  {body_html}
</article>
</main>
<hr class="rule">
{footer}
</body></html>"#,
        title = escape_html(title),
        heading = escape_html(heading),
        v = SITE_ASSET_VERSION,
        header = render_site_header(false),
        footer = SITE_FOOTER_HTML,
    )
}

fn public_html(status: StatusCode, body: String) -> Response {
    let mut response = (status, Html(body)).into_response();
    add_public_headers(response.headers_mut());
    response
}

fn add_public_headers(headers: &mut HeaderMap) {
    headers.insert(CACHE_CONTROL, PUBLIC_HTML_CACHE_CONTROL);
    headers.insert(REFERRER_POLICY, STRICT_REFERRER);
    headers.insert(X_CONTENT_TYPE_OPTIONS, NO_SNIFF);
}

async fn serve_image(headers: HeaderMap, Path(asset_path): Path<String>) -> Response {
    let configured =
        env::var_os("IMAGES_BASE_DIR").map_or_else(|| PathBuf::from("data/images"), PathBuf::from);
    serve_bounded_file(
        configured,
        &asset_path,
        true,
        request_id_from_headers(&headers),
    )
    .await
}

async fn serve_bounded_file(
    configured_root: PathBuf,
    asset_path: &str,
    immutable_when_versioned: bool,
    request_id: String,
) -> Response {
    const MAX_STATIC_FILE_BYTES: u64 = 32 * 1_024 * 1_024;

    let relative = FilePath::new(asset_path);
    if asset_path.is_empty()
        || asset_path.len() > 2_048
        || asset_path.contains(['\0', '\\'])
        || relative.is_absolute()
        || relative
            .components()
            .any(|component| !matches!(component, Component::Normal(_)))
    {
        return not_found(request_id);
    }
    let root = if configured_root.is_absolute() {
        configured_root
    } else {
        match env::current_dir() {
            Ok(current) => current.join(configured_root),
            Err(error) => return file_error(&error, request_id),
        }
    };
    let canonical_root = match tokio::fs::canonicalize(&root).await {
        Ok(path) => path,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return not_found(request_id),
        Err(error) => return file_error(&error, request_id),
    };
    let requested = root.join(relative);
    let canonical_path = match tokio::fs::canonicalize(&requested).await {
        Ok(path) => path,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return not_found(request_id),
        Err(error) => return file_error(&error, request_id),
    };
    if !canonical_path.starts_with(&canonical_root) {
        return not_found(request_id);
    }
    let metadata = match tokio::fs::metadata(&canonical_path).await {
        Ok(metadata) if metadata.is_file() && metadata.len() <= MAX_STATIC_FILE_BYTES => metadata,
        Ok(_) => return not_found(request_id),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return not_found(request_id),
        Err(error) => return file_error(&error, request_id),
    };
    let bytes = match tokio::fs::read(&canonical_path).await {
        Ok(bytes) if u64::try_from(bytes.len()).ok() == Some(metadata.len()) => bytes,
        Ok(_) => {
            return file_error(
                &std::io::Error::other("static file changed while it was being read"),
                request_id,
            );
        }
        Err(error) => return file_error(&error, request_id),
    };
    let mut response = Response::new(Body::from(Bytes::from(bytes)));
    response.headers_mut().insert(
        CONTENT_TYPE,
        HeaderValue::from_static(content_type_for(&canonical_path)),
    );
    response.headers_mut().insert(
        CACHE_CONTROL,
        if immutable_when_versioned {
            HeaderValue::from_static("public, max-age=86400")
        } else {
            HeaderValue::from_static("public, max-age=3600")
        },
    );
    response
}

fn not_found(request_id: String) -> Response {
    crate::error::ApiError::new(
        StatusCode::NOT_FOUND,
        "not_found",
        "Static asset not found",
        request_id,
    )
    .into_response()
}

fn file_error(error: &std::io::Error, request_id: String) -> Response {
    tracing::error!(error = %error, "static asset read failed");
    crate::error::ApiError::new(
        StatusCode::INTERNAL_SERVER_ERROR,
        "internal_error",
        "Static asset could not be read",
        request_id,
    )
    .into_response()
}

fn content_type_for(path: &FilePath) -> &'static str {
    match path
        .extension()
        .and_then(|value| value.to_str())
        .map(str::to_ascii_lowercase)
        .as_deref()
    {
        Some("css") => "text/css; charset=utf-8",
        Some("js") => "text/javascript; charset=utf-8",
        Some("html") => "text/html; charset=utf-8",
        Some("json") => "application/json",
        Some("svg") => "image/svg+xml",
        Some("png") => "image/png",
        Some("jpg" | "jpeg") => "image/jpeg",
        Some("webp") => "image/webp",
        Some("gif") => "image/gif",
        Some("ico") => "image/x-icon",
        Some("woff") => "font/woff",
        Some("woff2") => "font/woff2",
        Some("ttf") => "font/ttf",
        _ => "application/octet-stream",
    }
}

const SITE_FOOTER_HTML: &str = r#"<footer class="wrap">
  <span>Newsbuddy</span>
  <nav aria-label="Footer"><a href="/privacy">Privacy</a><a href="/terms">Terms</a><a href="/support">Support</a><a href="https://github.com/willemave/newsbuddy">GitHub</a></nav>
</footer>"#;

const INVITE_FORM_SCRIPT: &str = r#"(function(){
  const forms = [...document.querySelectorAll("form.invite")];
  function set(form, state, msg) {
    form.dataset.state = state;
    const input = form.querySelector("input[type=email]");
    const button = form.querySelector("button[type=submit]");
    input.toggleAttribute("aria-invalid", state === "invalid");
    button.disabled = state === "submitting";
    button.textContent = state === "submitting" ? "Checking…" : "Get an invite";
    if (msg !== undefined) {
      form.querySelector(".msg span").textContent = msg;
    }
  }
  function confirmAll(outcome, testflightUrl) {
    forms.forEach(function(form) {
      set(form, "confirmed", "");
      const box = form.nextElementSibling;
      if (!box) return;
      box.dataset.outcome = outcome;
      if (outcome === "admitted" && testflightUrl) {
        const cta = box.querySelector(".js-tf-link");
        const fallback = box.querySelector(".js-tf-fallback");
        if (cta) cta.href = testflightUrl;
        if (fallback) {
          fallback.href = testflightUrl;
          fallback.textContent = testflightUrl;
        }
      }
    });
  }
  forms.forEach(function(form) {
    const input = form.querySelector("input[type=email]");
    input.addEventListener("input", function() {
      if (form.dataset.state === "invalid" || form.dataset.state === "error") {
        set(form, "idle", "");
      }
    });
    form.addEventListener("submit", async function(event) {
      event.preventDefault();
      const email = input.value.trim();
      const website = (form.querySelector("input[name=website]") || {}).value || "";
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) {
        set(form, "invalid", "Enter an email address like name@example.com.");
        input.focus();
        return;
      }
      set(form, "submitting", "");
      try {
        const res = await fetch("/invite", {
          method: "POST",
          headers: { "Content-Type": "application/json", "Accept": "application/json" },
          body: JSON.stringify({ email: email, website: website })
        });
        const data = await res.json().catch(function() { return {}; });
        if (res.ok && data.status === "admitted" && data.testflight_url) {
          confirmAll("admitted", data.testflight_url);
          if (form.nextElementSibling) form.nextElementSibling.focus();
          return;
        }
        if (res.ok && data.status === "waitlisted") {
          confirmAll("waitlisted", "");
          if (form.nextElementSibling) form.nextElementSibling.focus();
          return;
        }
        if (res.status === 422) {
          set(form, "invalid", data.error || "Enter an email address like name@example.com.");
          input.focus();
          return;
        }
        set(form, "error", data.error || "We couldn't check your invite just now. Try again in a minute.");
      } catch (_) {
        set(form, "error", "We couldn't check your invite just now. Try again in a minute.");
      }
    });
  });
})();"#;

const PRIVACY_BODY_HTML: &str = r#"<p>Newsbuddy is a personal news reading and learning service. This policy explains the data the service processes to provide the app and manage beta access.</p>
<h2>Data we process</h2>
<ul>
  <li>Email addresses submitted on this page to request a beta invite or join the waitlist, used solely to manage beta access and share TestFlight invitations.</li>
  <li>Apple account identifiers, name, and email supplied through Sign in with Apple.</li>
  <li>Articles, links, feeds, X bookmarks, prompts, chats, voice transcripts, preferences, and feedback you submit or choose to synchronize.</li>
  <li>Generated summaries, briefings, learning materials, images, and audio.</li>
  <li>Operational records such as request identifiers, error details, task status, and provider usage needed to operate and secure the service.</li>
</ul>
<h2>External processing</h2>
<p>To provide requested features, Newsbuddy may send relevant content and instructions to service providers for artificial-intelligence processing, search and retrieval, transcription, speech, image generation, web extraction, hosting, and error monitoring. Providers currently used by configured features can include OpenAI, Anthropic, Google, OpenRouter, ElevenLabs, Exa, E2B, Firecrawl, Sentry, Cloudflare, and X. Only data needed for the requested operation is sent.</p>
<h2>X synchronization</h2>
<p>If you connect X, Newsbuddy stores encrypted OAuth credentials on its server and periodically imports your bookmarks in the background. You can disconnect X in Settings. Disconnecting stops future synchronization and revokes the connection; deleting your Newsbuddy account also removes the connection and associated credentials.</p>
<h2>Retention and deletion</h2>
<p>Data is retained while your account is active and as needed to operate requested features. You can delete your account in the app. Deletion deactivates access, revokes connected services, cancels pending work, and removes account-linked records and files, subject to short-lived backups and legal obligations.</p>
<h2>Your choices</h2>
<p>You control whether to connect X, submit voice recordings, or use features that send content to external processors. You may disconnect X or delete your account from Settings.</p>
<h2>Contact</h2>
<p>Questions or invite-email removal requests may be sent to <a href="mailto:willem.ave@gmail.com">willem.ave@gmail.com</a>.</p>"#;

const SUPPORT_BODY_HTML: &str = r#"<p>For help with Newsbuddy, email <a href="mailto:willem.ave@gmail.com">willem.ave@gmail.com</a>.</p>
<h2>Account and integrations</h2>
<p>Sign in with Apple is required. X can be connected or disconnected from Settings. Account deletion is available in Settings under Account.</p>
<h2>Processing time</h2>
<p>New articles, bookmarks, briefings, and learning materials may take several minutes to prepare. The app shows their processing state while work is underway.</p>"#;

const TERMS_BODY_HTML: &str = r#"<p>Newsbuddy provides personal tools for collecting, summarizing, and learning from content you choose. You remain responsible for the links, feeds, accounts, and instructions you submit and for complying with applicable laws and third-party terms.</p>
<p>Generated material may be incomplete or inaccurate and should not be relied on as professional advice. The service may change or be unavailable, and abusive or unlawful use may result in account suspension.</p>
<p>You may stop using the service and delete your account at any time from Settings. Questions may be sent to <a href="mailto:willem.ave@gmail.com">willem.ave@gmail.com</a>.</p>"#;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn content_type_mapping_is_bounded_and_explicit() {
        assert_eq!(
            content_type_for(FilePath::new("app.css")),
            "text/css; charset=utf-8"
        );
        assert_eq!(content_type_for(FilePath::new("image.webp")), "image/webp");
        assert_eq!(content_type_for(FilePath::new("font.ttf")), "font/ttf");
        assert_eq!(
            content_type_for(FilePath::new("unknown.bin")),
            "application/octet-stream"
        );
    }

    #[test]
    fn all_landing_assets_are_embedded() {
        for name in [
            "styles.css",
            "SchibstedGrotesk.ttf",
            "Newsreader.ttf",
            "brandmark-light.webp",
            "brandmark-dark.webp",
            "news-light.webp",
            "news-dark.webp",
            "articles-light.webp",
            "articles-dark.webp",
            "detail-light.webp",
            "detail-dark.webp",
            "deck-light.webp",
        ] {
            let (bytes, _) = embedded_site_asset(name).expect("embedded asset exists");
            assert!(!bytes.is_empty(), "{name} should be non-empty");
        }
        assert!(embedded_site_asset("../secret").is_none());
    }

    #[test]
    fn landing_html_renders_both_admitted_and_waitlisted_states() {
        let idle = render_landing_html(&LandingFormState::Idle);
        assert!(idle.contains("Get an invite"));
        assert!(idle.contains("action=\"/invite\""));
        assert!(!idle.contains("testflight.apple.com/join/"));

        let admitted = render_landing_html(&LandingFormState::Admitted {
            testflight_url: "https://testflight.apple.com/join/Test1234".to_owned(),
        });
        assert!(admitted.contains("data-state=\"confirmed\""));
        assert!(admitted.contains("data-outcome=\"admitted\""));
        assert!(admitted.contains("https://testflight.apple.com/join/Test1234"));

        let waitlisted = render_landing_html(&LandingFormState::Waitlisted);
        assert!(waitlisted.contains("data-state=\"confirmed\""));
        assert!(waitlisted.contains("data-outcome=\"waitlisted\""));
    }
}
