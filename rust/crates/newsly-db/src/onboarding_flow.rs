use crate::content_metadata::{json_truthy, runtime_metadata, summary_is_readable};
use std::collections::HashSet;

use serde_json::Value;
use sqlx::{FromRow, PgPool, Postgres, Transaction};
use thiserror::Error;

use crate::{
    OnboardingDiscoveryLaneProjection, OnboardingDiscoveryStatusProjection, canonicalize_feed_url,
};

mod first_edition;
use first_edition::start_first_edition;

const NEWS_SEED_LIMIT: i64 = 100;
const FEED_CONTENT_SEED_LIMIT: i64 = 30;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OnboardingAudioLaneInput {
    pub name: String,
    pub goal: String,
    pub target: String,
    pub queries: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OnboardingAudioRunInput {
    pub user_id: i64,
    pub topic_summary: String,
    pub original_input_text: String,
    pub original_input_kind: String,
    pub inferred_topics: Vec<String>,
    pub lanes: Vec<OnboardingAudioLaneInput>,
}

#[derive(Debug, Clone, PartialEq, FromRow)]
pub struct AgentOnboardingSuggestionProjection {
    pub id: i64,
    pub suggestion_type: String,
    pub title: Option<String>,
    pub feed_url: Option<String>,
    pub subreddit: Option<String>,
}

#[derive(Debug, Clone, PartialEq, FromRow)]
pub struct ExistingOnboardingFeedConfig {
    pub id: i64,
    pub scraper_type: String,
    pub feed_url: Option<String>,
    pub config: Value,
}

#[derive(Debug, Clone, PartialEq)]
pub struct OnboardingCompletionSource {
    pub scraper_type: String,
    pub title: Option<String>,
    pub feed_url: String,
    pub seed_feed_url: String,
    pub config: Value,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OnboardingCompletionAggregator {
    pub key: String,
    pub title: Option<String>,
    pub topics: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct OnboardingCompletionInput {
    pub user_id: i64,
    pub discovery_run_id: Option<i64>,
    pub selected_suggestion_ids: Vec<i64>,
    pub news_filter_seed: Option<(String, bool)>,
    pub sources: Vec<OnboardingCompletionSource>,
    pub subreddits: Vec<String>,
    pub aggregators: Vec<OnboardingCompletionAggregator>,
    pub twitter_username: Option<Option<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OnboardingCompletionProjection {
    pub configured_source_count: i64,
    pub feed_config_ids: Vec<i64>,
    pub first_edition_run_id: i64,
    pub sources_to_scrape: Vec<String>,
    pub generate_image_content_ids: Vec<i64>,
    pub inbox_count: i64,
    pub tutorial_complete: bool,
    pub has_feed_discovery_task: bool,
}

/// Creates the durable audio-discovery run and lanes inside the caller's short transaction.
/// Queue insertion must be performed by the caller before committing this transaction.
pub async fn create_onboarding_audio_run(
    transaction: &mut Transaction<'_, Postgres>,
    input: &OnboardingAudioRunInput,
) -> Result<OnboardingDiscoveryStatusProjection, OnboardingFlowRepositoryError> {
    let user_exists = sqlx::query_scalar::<_, bool>(
        "SELECT EXISTS(SELECT 1 FROM users WHERE id = $1::bigint AND is_active = TRUE)",
    )
    .bind(input.user_id)
    .fetch_one(&mut **transaction)
    .await?;
    if !user_exists {
        return Err(OnboardingFlowRepositoryError::UserMissingOrInactive);
    }

    let run_id = sqlx::query_scalar::<_, i64>(
        r#"
        INSERT INTO onboarding_discovery_runs (
            user_id,
            status,
            topic_summary,
            original_input_text,
            original_input_kind,
            inferred_topics,
            created_at
        )
        VALUES (
            $1::bigint::integer,
            'pending',
            $2,
            $3,
            $4,
            $5,
            timezone('UTC', now())
        )
        RETURNING id::bigint
        "#,
    )
    .bind(input.user_id)
    .bind(&input.topic_summary)
    .bind(&input.original_input_text)
    .bind(&input.original_input_kind)
    .bind(serde_json::to_value(&input.inferred_topics)?)
    .fetch_one(&mut **transaction)
    .await?;

    let mut lanes = Vec::with_capacity(input.lanes.len());
    for lane in &input.lanes {
        let query_count = i32::try_from(lane.queries.len()).unwrap_or(i32::MAX);
        sqlx::query(
            r#"
            INSERT INTO onboarding_discovery_lanes (
                run_id,
                lane_name,
                goal,
                target,
                status,
                query_count,
                completed_queries,
                queries,
                created_at,
                updated_at
            )
            VALUES (
                $1::bigint::integer,
                $2,
                $3,
                $4,
                'queued',
                $5,
                0,
                $6,
                timezone('UTC', now()),
                timezone('UTC', now())
            )
            "#,
        )
        .bind(run_id)
        .bind(&lane.name)
        .bind(&lane.goal)
        .bind(&lane.target)
        .bind(query_count)
        .bind(serde_json::to_value(&lane.queries)?)
        .execute(&mut **transaction)
        .await?;
        lanes.push(OnboardingDiscoveryLaneProjection {
            name: lane.name.clone(),
            status: "queued".to_owned(),
            completed_queries: 0,
            query_count,
        });
    }

    Ok(OnboardingDiscoveryStatusProjection {
        run_id,
        run_status: "pending".to_owned(),
        topic_summary: Some(input.topic_summary.clone()),
        original_input_text: Some(input.original_input_text.clone()),
        original_input_kind: Some(input.original_input_kind.clone()),
        inferred_topics: input.inferred_topics.clone(),
        lanes,
        suggestions: None,
        error_message: None,
    })
}

/// Loads all suggestions for one authenticated agent-onboarding run in insertion order.
pub async fn load_agent_onboarding_suggestions(
    pool: &PgPool,
    user_id: i64,
    run_id: i64,
) -> Result<Vec<AgentOnboardingSuggestionProjection>, OnboardingFlowRepositoryError> {
    require_completed_discovery_run(pool, user_id, run_id).await?;
    Ok(sqlx::query_as::<_, AgentOnboardingSuggestionProjection>(
        r#"
        SELECT
            id::bigint AS id,
            suggestion_type,
            title,
            feed_url,
            subreddit
        FROM onboarding_discovery_suggestions
        WHERE run_id = $1::bigint
          AND user_id = $2::bigint
          AND status = 'new'
        ORDER BY id ASC
        "#,
    )
    .bind(run_id)
    .bind(user_id)
    .fetch_all(pool)
    .await?)
}

/// Resolves a completion request only from persisted proposals owned by the authenticated user's
/// completed discovery run. Client-supplied URLs, titles, subreddit names, and profile text never
/// participate in this boundary.
pub async fn load_onboarding_completion_suggestions(
    pool: &PgPool,
    user_id: i64,
    run_id: i64,
    selected_suggestion_ids: &[i64],
) -> Result<Vec<AgentOnboardingSuggestionProjection>, OnboardingFlowRepositoryError> {
    let suggestions = load_agent_onboarding_suggestions(pool, user_id, run_id).await?;
    let selected_ids = selected_suggestion_ids
        .iter()
        .copied()
        .collect::<HashSet<_>>();
    if selected_ids.len() != selected_suggestion_ids.len() {
        return Err(OnboardingFlowRepositoryError::InvalidSuggestionSelection);
    }
    let selected = suggestions
        .into_iter()
        .filter(|suggestion| selected_ids.contains(&suggestion.id))
        .collect::<Vec<_>>();
    if selected.len() != selected_ids.len() {
        return Err(OnboardingFlowRepositoryError::InvalidSuggestionSelection);
    }
    Ok(selected)
}

async fn require_completed_discovery_run(
    pool: &PgPool,
    user_id: i64,
    run_id: i64,
) -> Result<(), OnboardingFlowRepositoryError> {
    let status = sqlx::query_scalar::<_, String>(
        r#"
        SELECT status
        FROM onboarding_discovery_runs
        WHERE id = $1::bigint
          AND user_id = $2::bigint
        "#,
    )
    .bind(run_id)
    .bind(user_id)
    .fetch_optional(pool)
    .await?
    .ok_or(OnboardingFlowRepositoryError::DiscoveryRunNotFound)?;
    if status != "completed" {
        return Err(OnboardingFlowRepositoryError::DiscoveryRunNotCompleted);
    }
    Ok(())
}

/// Loads owned feed identities before external validation. The final transaction repeats the
/// canonical identity check while holding the user row, so this prepare read cannot authorize a
/// stale write.
pub async fn list_existing_onboarding_feed_configs(
    pool: &PgPool,
    user_id: i64,
) -> Result<Vec<ExistingOnboardingFeedConfig>, OnboardingFlowRepositoryError> {
    Ok(sqlx::query_as::<_, ExistingOnboardingFeedConfig>(
        r#"
        SELECT
            id::bigint AS id,
            scraper_type,
            feed_url,
            COALESCE(config, '{}'::json) AS config
        FROM user_scraper_configs
        WHERE user_id = $1::bigint
          AND scraper_type IN ('substack', 'atom', 'podcast_rss')
        ORDER BY id ASC
        "#,
    )
    .bind(user_id)
    .fetch_all(pool)
    .await?)
}

/// Atomically persists onboarding selections and projects the durable task handoff.
///
/// The caller must enqueue every projected task with `QueueKernel` in this same transaction before
/// committing. No provider, feed validation, filesystem, or sandbox work occurs here.
///
/// # Panics
///
/// Panics only if the internally constructed Reddit or aggregator JSON objects violate their
/// local object/string invariants.
pub async fn complete_onboarding_selection(
    transaction: &mut Transaction<'_, Postgres>,
    input: &OnboardingCompletionInput,
) -> Result<OnboardingCompletionProjection, OnboardingFlowRepositoryError> {
    let tutorial_complete = lock_active_user(transaction, input.user_id).await?;
    validate_completion_selection(transaction, input).await?;
    initialize_news_filter(transaction, input).await?;
    let mut configured_source_count = 0_i64;
    let mut feed_config_ids = Vec::new();
    let mut source_names = HashSet::new();
    let mut sources_to_scrape = Vec::new();

    for source in &input.sources {
        let id = persist_config(
            transaction,
            input.user_id,
            &source.scraper_type,
            source.title.as_deref(),
            &source.feed_url,
            &source.config,
        )
        .await?;
        configured_source_count += 1;
        feed_config_ids.push(id);
    }

    for subreddit in &input.subreddits {
        let feed_url = format!("https://www.reddit.com/r/{subreddit}/");
        let config = serde_json::json!({
            "subreddit": subreddit,
            "feed_url": feed_url,
            "limit": 1,
        });
        persist_config(
            transaction,
            input.user_id,
            "reddit",
            Some(subreddit),
            config
                .get("feed_url")
                .and_then(Value::as_str)
                .expect("reddit feed URL is a string"),
            &config,
        )
        .await?;
        configured_source_count += 1;
        push_unique(&mut sources_to_scrape, &mut source_names, "Reddit");
    }

    for aggregator in &input.aggregators {
        let feed_url = format!("aggregator://{}", aggregator.key);
        let mut config = serde_json::json!({"key": aggregator.key, "limit": 1});
        if !aggregator.topics.is_empty() {
            config
                .as_object_mut()
                .expect("aggregator config is an object")
                .insert(
                    "topics".to_owned(),
                    serde_json::to_value(&aggregator.topics)?,
                );
        }
        persist_config(
            transaction,
            input.user_id,
            "aggregator",
            aggregator.title.as_deref().or(Some(&aggregator.key)),
            &feed_url,
            &config,
        )
        .await?;
        configured_source_count += 1;
    }

    feed_config_ids.sort_unstable();
    feed_config_ids.dedup();
    sources_to_scrape.sort();

    seed_recent_news(transaction, input.user_id).await?;
    let raw_feed_urls = normalized_seed_feed_urls(&input.sources);
    let seeded_feed_content_ids =
        seed_selected_feed_content(transaction, input.user_id, &raw_feed_urls).await?;

    complete_user_onboarding(transaction, input.user_id, input.twitter_username.as_ref()).await?;

    // Acquire briefing_states FOR UPDATE before touching briefing_lenses or briefing_segments
    // to preserve the canonical lock order shared with briefing_refresh and read marks.
    crate::briefing::ensure_briefing_state_version_locked(transaction, input.user_id).await?;
    crate::briefing_refresh::preparation::ensure_fixed_lenses(transaction, input.user_id).await?;
    clone_existing_feed_cards(transaction, input.user_id, &seeded_feed_content_ids).await?;
    let first_edition_run_id = start_first_edition(transaction, input.user_id).await?;
    crate::first_edition_progress::attach_content(
        transaction,
        first_edition_run_id,
        input.user_id,
        &seeded_feed_content_ids,
    )
    .await?;
    let has_feed_discovery_task = has_feed_discovery_task(transaction, input.user_id).await?;
    let generate_image_content_ids =
        eligible_image_content_ids(transaction, &seeded_feed_content_ids).await?;
    let inbox_count = count_unread_inbox(transaction, input.user_id).await?;

    Ok(OnboardingCompletionProjection {
        configured_source_count,
        feed_config_ids,
        first_edition_run_id,
        sources_to_scrape,
        generate_image_content_ids,
        inbox_count,
        tutorial_complete,
        has_feed_discovery_task,
    })
}

async fn initialize_news_filter(
    transaction: &mut Transaction<'_, Postgres>,
    input: &OnboardingCompletionInput,
) -> Result<(), OnboardingFlowRepositoryError> {
    let Some(run_id) = input.discovery_run_id else {
        return Ok(());
    };
    let (original, kind) = sqlx::query_as::<_, (Option<String>, Option<String>)>(
        "SELECT original_input_text, original_input_kind FROM onboarding_discovery_runs WHERE id = $1::bigint::integer AND user_id = $2::bigint::integer"
    ).bind(run_id).bind(input.user_id).fetch_one(&mut **transaction).await?;
    let seed = input
        .news_filter_seed
        .clone()
        .or_else(|| original.map(|text| (text, false)));
    if let Some((text, enabled)) = seed {
        crate::news_filter_preferences::initialize(
            transaction,
            input.user_id,
            &text,
            enabled,
            kind.as_deref(),
            run_id,
        )
        .await
        .map_err(|error| match error {
            crate::news_filter_preferences::NewsFilterPreferenceError::Database(error) => {
                OnboardingFlowRepositoryError::Sqlx(error)
            }
            _ => OnboardingFlowRepositoryError::InvalidSuggestionSelection,
        })?;
    }
    Ok(())
}

async fn complete_user_onboarding(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    twitter_username: Option<&Option<String>>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        r#"
        UPDATE users
        SET twitter_username = CASE WHEN $2 THEN $3 ELSE twitter_username END,
            has_completed_onboarding = TRUE,
            updated_at = timezone('UTC', now())
        WHERE id = $1::bigint
        "#,
    )
    .bind(user_id)
    .bind(twitter_username.is_some())
    .bind(twitter_username.and_then(Option::as_ref))
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

async fn validate_completion_selection(
    transaction: &mut Transaction<'_, Postgres>,
    input: &OnboardingCompletionInput,
) -> Result<(), OnboardingFlowRepositoryError> {
    let Some(run_id) = input.discovery_run_id else {
        return if input.selected_suggestion_ids.is_empty() && input.news_filter_seed.is_none() {
            Ok(())
        } else {
            Err(OnboardingFlowRepositoryError::InvalidSuggestionSelection)
        };
    };
    let status = sqlx::query_scalar::<_, String>(
        r#"
        SELECT status
        FROM onboarding_discovery_runs
        WHERE id = $1::bigint
          AND user_id = $2::bigint
        FOR UPDATE
        "#,
    )
    .bind(run_id)
    .bind(input.user_id)
    .fetch_optional(&mut **transaction)
    .await?
    .ok_or(OnboardingFlowRepositoryError::DiscoveryRunNotFound)?;
    if status != "completed" {
        return Err(OnboardingFlowRepositoryError::DiscoveryRunNotCompleted);
    }
    let requested_ids = input
        .selected_suggestion_ids
        .iter()
        .copied()
        .collect::<HashSet<_>>();
    if requested_ids.len() != input.selected_suggestion_ids.len() {
        return Err(OnboardingFlowRepositoryError::InvalidSuggestionSelection);
    }
    if requested_ids.is_empty() {
        return Ok(());
    }
    let persisted_ids = sqlx::query_scalar::<_, i64>(
        r#"
        SELECT id::bigint
        FROM onboarding_discovery_suggestions
        WHERE run_id = $1::bigint
          AND user_id = $2::bigint
          AND status = 'new'
          AND id = ANY($3::bigint[])
        "#,
    )
    .bind(run_id)
    .bind(input.user_id)
    .bind(&input.selected_suggestion_ids)
    .fetch_all(&mut **transaction)
    .await?
    .into_iter()
    .collect::<HashSet<_>>();
    if persisted_ids != requested_ids {
        return Err(OnboardingFlowRepositoryError::InvalidSuggestionSelection);
    }
    Ok(())
}

async fn lock_active_user(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<bool, OnboardingFlowRepositoryError> {
    sqlx::query_scalar::<_, bool>(
        r#"
        SELECT has_completed_new_user_tutorial
        FROM users
        WHERE id = $1::bigint AND is_active = TRUE
        FOR UPDATE
        "#,
    )
    .bind(user_id)
    .fetch_optional(&mut **transaction)
    .await?
    .ok_or(OnboardingFlowRepositoryError::UserMissingOrInactive)
}

async fn persist_config(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    scraper_type: &str,
    display_name: Option<&str>,
    feed_url: &str,
    config: &Value,
) -> Result<i64, OnboardingFlowRepositoryError> {
    let canonical = canonicalize_feed_url(feed_url);
    let candidates = sqlx::query_as::<_, ExistingOnboardingFeedConfig>(
        r#"
        SELECT
            id::bigint AS id,
            scraper_type,
            feed_url,
            COALESCE(config, '{}'::json) AS config
        FROM user_scraper_configs
        WHERE user_id = $1::bigint AND scraper_type = $2
        ORDER BY id ASC
        FOR UPDATE
        "#,
    )
    .bind(user_id)
    .bind(scraper_type)
    .fetch_all(&mut **transaction)
    .await?;
    if let Some(existing) = candidates.into_iter().find(|candidate| {
        candidate
            .feed_url
            .as_deref()
            .or_else(|| candidate.config.get("feed_url").and_then(Value::as_str))
            .is_some_and(|stored| canonicalize_feed_url(stored) == canonical)
    }) {
        return Ok(existing.id);
    }

    let inserted = sqlx::query_scalar::<_, i64>(
        r#"
        INSERT INTO user_scraper_configs (
            user_id,
            scraper_type,
            display_name,
            feed_url,
            config,
            is_active,
            created_at,
            updated_at
        )
        VALUES (
            $1::bigint::integer,
            $2,
            $3,
            $4,
            $5,
            TRUE,
            timezone('UTC', now()),
            timezone('UTC', now())
        )
        ON CONFLICT (user_id, scraper_type, feed_url) DO NOTHING
        RETURNING id::bigint
        "#,
    )
    .bind(user_id)
    .bind(scraper_type)
    .bind(display_name)
    .bind(&canonical)
    .bind(config)
    .fetch_optional(&mut **transaction)
    .await?;
    if let Some(id) = inserted {
        return Ok(id);
    }
    sqlx::query_scalar::<_, i64>(
        r#"
        SELECT id::bigint
        FROM user_scraper_configs
        WHERE user_id = $1::bigint
          AND scraper_type = $2
          AND feed_url = $3
        ORDER BY id ASC
        LIMIT 1
        "#,
    )
    .bind(user_id)
    .bind(scraper_type)
    .bind(canonical)
    .fetch_optional(&mut **transaction)
    .await?
    .ok_or(OnboardingFlowRepositoryError::LostConfigRace)
}

async fn seed_recent_news(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        r#"
        WITH candidates AS (
            SELECT content.id
            FROM contents AS content
            WHERE content.content_type = 'news'
              AND content.status = 'completed'
              AND NOT EXISTS (
                  SELECT 1
                  FROM content_status AS status
                  WHERE status.user_id = $1::bigint
                    AND status.content_id = content.id
              )
            ORDER BY content.created_at DESC
            LIMIT $2
        )
        INSERT INTO content_status (user_id, content_id, status, created_at, updated_at)
        SELECT
            $1::bigint::integer,
            candidates.id,
            'inbox',
            timezone('UTC', now()),
            timezone('UTC', now())
        FROM candidates
        ON CONFLICT (user_id, content_id) DO NOTHING
        "#,
    )
    .bind(user_id)
    .bind(NEWS_SEED_LIMIT)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

fn normalized_seed_feed_urls(sources: &[OnboardingCompletionSource]) -> Vec<String> {
    let mut urls = HashSet::new();
    for source in sources {
        for raw in [source.feed_url.trim(), source.seed_feed_url.trim()] {
            if raw.is_empty() {
                continue;
            }
            let trimmed = raw.trim_end_matches('/');
            if !trimmed.is_empty() {
                urls.insert(trimmed.to_owned());
            }
            let canonical = canonicalize_feed_url(raw);
            let canonical_trimmed = canonical.trim_end_matches('/');
            if !canonical_trimmed.is_empty() {
                urls.insert(canonical_trimmed.to_owned());
            }
        }
    }
    urls.into_iter().collect()
}

async fn seed_selected_feed_content(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    feed_urls: &[String],
) -> Result<Vec<i64>, sqlx::Error> {
    if feed_urls.is_empty() {
        return Ok(Vec::new());
    }
    sqlx::query_scalar::<_, i64>(
        r#"
        WITH candidates AS (
            SELECT content.id
            FROM contents AS content
            WHERE RTRIM(BTRIM(content.content_metadata::jsonb ->> 'feed_url'), '/') = ANY($2::text[])
              AND content.status = 'completed'
              AND content.content_type IN ('article', 'podcast')
              AND NOT EXISTS (
                  SELECT 1
                  FROM content_status AS status
                  WHERE status.user_id = $1::bigint
                    AND status.content_id = content.id
              )
            ORDER BY content.created_at DESC
            LIMIT $3
        ), inserted AS (
            INSERT INTO content_status (user_id, content_id, status, created_at, updated_at)
            SELECT
                $1::bigint::integer,
                candidates.id,
                'inbox',
                timezone('UTC', now()),
                timezone('UTC', now())
            FROM candidates
            ON CONFLICT (user_id, content_id) DO NOTHING
            RETURNING content_id::bigint
        )
        SELECT content_id FROM inserted ORDER BY content_id
        "#,
    )
    .bind(user_id)
    .bind(feed_urls)
    .bind(FEED_CONTENT_SEED_LIMIT)
    .fetch_all(&mut **transaction)
    .await
}

async fn clone_existing_feed_cards(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    content_ids: &[i64],
) -> Result<usize, sqlx::Error> {
    if content_ids.is_empty() {
        return Ok(0);
    }
    let cloned = sqlx::query(
        r#"
        WITH target_lenses AS (
            SELECT key, id
            FROM briefing_lenses
            WHERE user_id = $1::bigint
              AND status = 'active'
              AND key IN ('articles', 'podcasts')
        ), reusable_cards AS (
            SELECT DISTINCT ON (content.id)
                content.id AS content_id,
                COALESCE(content.publication_date, content.created_at) AS sort_at,
                CASE WHEN content.content_type = 'podcast' THEN 'podcasts' ELSE 'articles' END AS lens_key,
                source_segment.blocks,
                source_segment.markdown_raw,
                source_segment.narration_text,
                source_segment.source_keys,
                source_segment.event_groups,
                source_segment.model,
                source_segment.prompt_version,
                source_segment.interest_score
            FROM contents AS content
            JOIN briefing_segments AS source_segment
              ON source_segment.segment_kind = 'card'
             AND source_segment.prompt_version = $3
             AND source_segment.status IN ('active', 'retired')
             AND source_segment.source_keys::jsonb = jsonb_build_array('content:' || content.id::text)
            WHERE content.id = ANY($2::bigint[])
              AND content.status = 'completed'
              AND content.content_type IN ('article', 'podcast')
              AND COALESCE(
                  content.content_metadata::jsonb #>> '{domain,artwork_status}',
                  content.content_metadata::jsonb ->> 'artwork_status',
                  ''
              ) <> 'failed'
              AND NULLIF(COALESCE(
                  content.content_metadata::jsonb #> '{domain,image_generated_at}',
                  content.content_metadata::jsonb -> 'image_generated_at'
              ), 'null'::jsonb) IS NOT NULL
              AND NULLIF(COALESCE(
                  content.content_metadata::jsonb #> '{domain,image_url}',
                  content.content_metadata::jsonb -> 'image_url',
                  content.content_metadata::jsonb #> '{domain,thumbnail_url}',
                  content.content_metadata::jsonb -> 'thumbnail_url'
              ), 'null'::jsonb) IS NOT NULL
              AND NOT EXISTS (
                  SELECT 1
                  FROM content_read_status AS read_status
                  WHERE read_status.user_id = $1::bigint
                    AND read_status.content_id = content.id
              )
              AND NOT EXISTS (
                  SELECT 1
                  FROM briefing_segments AS existing
                  WHERE existing.user_id = $1::bigint
                    AND existing.status IN ('active', 'degraded')
                    AND existing.source_keys::jsonb ? ('content:' || content.id::text)
              )
            ORDER BY content.id, source_segment.id DESC
        )
        INSERT INTO briefing_segments (
            lens_id, user_id, segment_kind, blocks, markdown_raw, narration_text,
            source_keys, event_groups, status, model, prompt_version, interest_score,
            warnings, created_at, updated_at
        )
        SELECT
            lens.id,
            $1::bigint::integer,
            'card',
            card.blocks,
            card.markdown_raw,
            card.narration_text,
            card.source_keys,
            card.event_groups,
            'active',
            card.model,
            card.prompt_version,
            card.interest_score,
            '[]'::jsonb,
            timezone('UTC', clock_timestamp()),
            timezone('UTC', clock_timestamp())
        FROM reusable_cards AS card
        JOIN target_lenses AS lens ON lens.key = card.lens_key
        ORDER BY card.sort_at ASC, card.content_id ASC
        "#,
    )
    .bind(user_id)
    .bind(content_ids)
    .bind(crate::briefing_refresh::BRIEFING_CARD_PROMPT_VERSION)
    .execute(&mut **transaction)
    .await?
    .rows_affected() as usize;
    if cloned > 0 {
        sqlx::query("UPDATE briefing_states SET version = version + 1 WHERE user_id = $1::bigint")
            .bind(user_id)
            .execute(&mut **transaction)
            .await?;
    }
    Ok(cloned)
}

async fn has_feed_discovery_task(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar::<_, bool>(
        r#"
        SELECT EXISTS(
            SELECT 1
            FROM processing_tasks
            WHERE owner_user_id = $1::bigint
              AND task_type = 'discover_feeds'
              AND status IN ('pending', 'processing', 'completed')
        )
        "#,
    )
    .bind(user_id)
    .fetch_one(&mut **transaction)
    .await
}

async fn count_unread_inbox(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<i64, sqlx::Error> {
    sqlx::query_scalar::<_, i64>(
        r#"
        SELECT count(*)::bigint
        FROM contents AS content
        WHERE content.status = 'completed'
          AND EXISTS (
              SELECT 1
              FROM content_status AS status
              WHERE status.user_id = $1::bigint
                AND status.content_id = content.id
                AND status.status = 'inbox'
          )
          AND NOT EXISTS (
              SELECT 1
              FROM content_read_status AS read
              WHERE read.user_id = $1::bigint
                AND read.content_id = content.id
          )
        "#,
    )
    .bind(user_id)
    .fetch_one(&mut **transaction)
    .await
}

#[derive(Debug, FromRow)]
struct ImageCandidateRow {
    id: i64,
    content_type: String,
    content_metadata: Value,
}

async fn eligible_image_content_ids(
    transaction: &mut Transaction<'_, Postgres>,
    content_ids: &[i64],
) -> Result<Vec<i64>, sqlx::Error> {
    if content_ids.is_empty() {
        return Ok(Vec::new());
    }
    let candidates = sqlx::query_as::<_, ImageCandidateRow>(
        r#"
        SELECT
            content.id::bigint AS id,
            content.content_type,
            COALESCE(content.content_metadata, '{}'::json) AS content_metadata
        FROM contents AS content
        WHERE content.id = ANY($1::bigint[])
          AND content.content_type IN ('article', 'podcast')
          AND content.status IN ('awaiting_image', 'completed')
          AND NOT EXISTS (
              SELECT 1
              FROM processing_tasks AS task
              WHERE task.content_id = content.id
                AND task.task_type = 'generate_image'
                AND task.status IN ('pending', 'processing')
          )
        ORDER BY content.id
        "#,
    )
    .bind(content_ids)
    .fetch_all(&mut **transaction)
    .await?;
    Ok(candidates
        .into_iter()
        .filter(|candidate| {
            let metadata = runtime_metadata(
                &candidate
                    .content_metadata
                    .as_object()
                    .cloned()
                    .unwrap_or_default(),
            );
            !metadata.get("image_generated_at").is_some_and(json_truthy)
                && summary_is_readable(&metadata, &candidate.content_type)
        })
        .map(|candidate| candidate.id)
        .collect())
}

fn push_unique(values: &mut Vec<String>, seen: &mut HashSet<String>, value: &str) {
    let key = value.to_lowercase();
    if seen.insert(key) {
        values.push(value.to_owned());
    }
}

#[derive(Debug, Error)]
pub enum OnboardingFlowRepositoryError {
    #[error("onboarding database operation failed")]
    Sqlx(#[from] sqlx::Error),
    #[error("onboarding JSON projection failed")]
    Json(#[from] serde_json::Error),
    #[error("onboarding user is missing or inactive")]
    UserMissingOrInactive,
    #[error("onboarding discovery run was not found for this user")]
    DiscoveryRunNotFound,
    #[error("onboarding discovery run has not completed")]
    DiscoveryRunNotCompleted,
    #[error("onboarding suggestion selection does not belong to this discovery run")]
    InvalidSuggestionSelection,
    #[error("a concurrent onboarding source insert could not be resolved")]
    LostConfigRace,
}

#[cfg(test)]
mod tests;
