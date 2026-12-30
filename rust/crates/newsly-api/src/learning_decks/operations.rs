use axum::Json;
use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use newsly_contracts::{
    LearningDeckCreateRequest, LearningDeckListResponse, LearningDeckResponse,
    LearningDeckShareResponse, LearningDeckUrlResponse,
};
use newsly_db::{
    ContentSourceOutcome, ContentSubmissionInput, CreateLearningDeckOutcome,
    DisableLearningDeckShareOutcome, EnableLearningDeckShareOutcome, RetryLearningDeckOutcome,
    SubmissionTaskResolution, apply_content_submission, convert_news_item_to_learning_deck_source,
    create_or_rerun_learning_deck, delete_learning_deck as persist_deck_deletion,
    disable_learning_deck_share, find_visible_news_item_for_learning_deck,
    learning_deck_source_needing_summary, list_learning_decks as load_learning_decks,
    load_submitted_content_learning_deck_source, persist_learning_deck_share,
    prepare_enable_learning_deck_share, resolve_content_learning_deck_source,
    retry_learning_deck as persist_deck_retry,
};
use newsly_queue::{EnqueueRequest, LlmTaskDeliveryKind, QueueKernel, TaskType};

use crate::auth::AuthenticatedUser;
use crate::error::ApiError;
use crate::gateway::RouteOwnershipStamp;
use crate::learning_deck_tokens::{generate_share_nonce, hash_learning_deck_token};
use crate::write_support::{decode_json, internal_error};
use crate::{AppState, request_id_from_headers};

use super::presentation::{
    PrivateDeckTarget, load_and_present_deck, present_deck, private_deck_url,
};
use super::source::{
    CreateSource, ValidatedCreateRequest, github_learning_deck_source, normalize_news_article_url,
    normalize_submitted_url,
};
use super::support::{
    content_task_request, create_repository_error, deck_error, external_url, queue_error,
    repository_error, sandbox_root, submission_error, valid_deck_id,
};

#[utoipa::path(
    get,
    path = "/api/learning/decks",
    operation_id = "listLearningDecks",
    tag = "learning",
    summary = "List current user's Learning Decks",
    security(("HTTPBearer" = [])),
    responses(
        (status = 200, description = "Successful Response", body = LearningDeckListResponse),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(crate) async fn list_decks(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
) -> Result<Json<LearningDeckListResponse>, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let signer = state.learning_deck_token_signer.as_ref();
    let decks = load_learning_decks(state.database.pool(), current_user.id)
        .await
        .map_err(|error| repository_error(error, &request_id))?
        .into_iter()
        .map(|deck| present_deck(deck, signer, &request_id))
        .collect::<Result<Vec<_>, _>>()?;
    Ok(Json(LearningDeckListResponse { decks }))
}

#[utoipa::path(
    post,
    path = "/api/learning/decks",
    operation_id = "createLearningDeck",
    tag = "learning",
    summary = "Create or rerun a Learning Deck",
    request_body = LearningDeckCreateRequest,
    security(("HTTPBearer" = [])),
    responses(
        (status = 202, description = "Successful Response", body = LearningDeckResponse),
        (status = 400, description = "Invalid source", body = newsly_contracts::ErrorEnvelope),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "Source not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Source or generation state conflict", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 429, description = "Daily limit reached", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
#[expect(
    clippy::too_many_lines,
    reason = "deck creation keeps source resolution, immutable staging, and enqueue ownership explicit"
)]
pub(crate) async fn create_deck(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
    stamp: RouteOwnershipStamp,
    payload: Result<Json<LearningDeckCreateRequest>, JsonRejection>,
) -> Result<(StatusCode, Json<LearningDeckResponse>), ApiError> {
    let request_id = request_id_from_headers(&headers);
    let Json(payload) = decode_json(payload, &request_id)?;
    let request = ValidatedCreateRequest::try_from(payload, &request_id)?;
    let sandbox_root = sandbox_root(&request_id)?;
    let queue = QueueKernel::new(state.database.pool().clone());
    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;

    let (source, mut queue_requests) = match request.source {
        CreateSource::Content(content_id) => {
            let source = match resolve_content_learning_deck_source(
                &mut transaction,
                current_user.id,
                content_id,
            )
            .await
            .map_err(|error| repository_error(error, &request_id))?
            {
                ContentSourceOutcome::Ready(source) => source,
                ContentSourceOutcome::NotFoundOrNotReady => {
                    return Err(deck_error(
                        StatusCode::NOT_FOUND,
                        "Content not found or not ready",
                        &request_id,
                    ));
                }
                ContentSourceOutcome::TextUnavailable => {
                    return Err(deck_error(
                        StatusCode::CONFLICT,
                        "Content source text is not available",
                        &request_id,
                    ));
                }
            };
            (source, Vec::new())
        }
        CreateSource::NewsItem(news_item_id) => {
            let item = find_visible_news_item_for_learning_deck(
                &mut transaction,
                current_user.id,
                news_item_id,
            )
            .await
            .map_err(|error| repository_error(error, &request_id))?
            .ok_or_else(|| deck_error(StatusCode::NOT_FOUND, "Fast Read not found", &request_id))?;
            let article_url = normalize_news_article_url(&item, &request_id)?;
            let converted = convert_news_item_to_learning_deck_source(
                &mut transaction,
                current_user.id,
                &item,
                &article_url,
            )
            .await
            .map_err(|error| repository_error(error, &request_id))?;
            let mut requests = Vec::new();
            if converted.enqueue_process_content {
                requests.push(content_task_request(
                    TaskType::ProcessContent,
                    converted
                        .source
                        .source_content_id
                        .expect("converted source has content id"),
                ));
            }
            (converted.source, requests)
        }
        CreateSource::Url(url) => {
            if let Some(source) = github_learning_deck_source(&url, &request_id)? {
                (source, Vec::new())
            } else {
                let normalized_url = normalize_submitted_url(&url, &request_id)?;
                let applied = apply_content_submission(
                    &mut transaction,
                    &ContentSubmissionInput {
                        url: &normalized_url,
                        title: None,
                        platform: None,
                        instruction: None,
                        crawl_links: false,
                        subscribe_to_feed: false,
                        share_and_chat: false,
                        chat_initial_message: None,
                        save_to_knowledge_and_mark_read: true,
                        deck_source_only: true,
                        user_id: current_user.id,
                        submitted_via: "learning_deck",
                    },
                )
                .await
                .map_err(|error| submission_error(error, &request_id))?;
                let mut requests = Vec::new();
                match applied.task_resolution {
                    SubmissionTaskResolution::None => {}
                    SubmissionTaskResolution::Reuse(task_id) => {
                        queue
                            .grant_access_in_transaction(&mut transaction, task_id, current_user.id)
                            .await
                            .map_err(|error| queue_error(error, &request_id))?;
                    }
                    SubmissionTaskResolution::EnqueueAnalyze => {
                        requests.push(EnqueueRequest::analyze_submission(
                            applied.content_id,
                            current_user.id,
                            None,
                            false,
                        ));
                    }
                }
                if applied.enqueue_generated_image {
                    requests.push(content_task_request(
                        TaskType::GenerateImage,
                        applied.content_id,
                    ));
                }
                let source = load_submitted_content_learning_deck_source(
                    &mut transaction,
                    applied.content_id,
                )
                .await
                .map_err(|error| repository_error(error, &request_id))?;
                (source, requests)
            }
        }
    };

    if let Some(content_id) =
        learning_deck_source_needing_summary(&mut transaction, source.source_content_id)
            .await
            .map_err(|error| repository_error(error, &request_id))?
    {
        queue_requests.push(content_task_request(TaskType::Summarize, content_id));
    }
    let outcome = create_or_rerun_learning_deck(
        &mut transaction,
        current_user.id,
        &source,
        request.interests_prompt.as_deref(),
        &sandbox_root,
    )
    .await
    .map_err(|error| create_repository_error(error, &request_id))?;
    let deck_id = match outcome {
        CreateLearningDeckOutcome::AttemptCreated { deck_id, task_id } => {
            crate::user_limits::enforce_daily_cap_in_tx(
                &mut transaction,
                current_user.id,
                newsly_db::DailyCapKind::LearningDecks,
                Some(&deck_id.to_string()),
                serde_json::json!({"source_kind": source.source_kind}),
                &request_id,
            )
            .await?;
            queue_requests.push(EnqueueRequest::run_llm_task(
                task_id,
                current_user.id,
                LlmTaskDeliveryKind::LearningDeck,
            ));
            deck_id
        }
        CreateLearningDeckOutcome::ExistingActiveAttempt { deck_id } => deck_id,
    };
    if !queue_requests.is_empty() {
        queue
            .enqueue_many_in_transaction(&mut transaction, queue_requests)
            .await
            .map_err(|error| queue_error(error, &request_id))?;
    }
    crate::write_support::commit(transaction, &request_id).await?;
    let response = load_and_present_deck(&state, current_user.id, deck_id, &request_id).await?;
    Ok((StatusCode::ACCEPTED, Json(response)))
}

#[utoipa::path(
    get,
    path = "/api/learning/decks/{deck_id}",
    operation_id = "getLearningDeck",
    tag = "learning",
    summary = "Get one Learning Deck",
    params(("deck_id" = i64, Path, description = "Learning Deck ID")),
    security(("HTTPBearer" = [])),
    responses(
        (status = 200, description = "Successful Response", body = LearningDeckResponse),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "Learning Deck not found", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(crate) async fn get_deck(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Json<LearningDeckResponse>, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let deck_id = valid_deck_id(path, &request_id)?;
    Ok(Json(
        load_and_present_deck(&state, current_user.id, deck_id, &request_id).await?,
    ))
}

#[utoipa::path(
    post,
    path = "/api/learning/decks/{deck_id}/retry",
    operation_id = "retryLearningDeck",
    tag = "learning",
    summary = "Retry a failed Learning Deck",
    params(("deck_id" = i64, Path, description = "Learning Deck ID")),
    security(("HTTPBearer" = [])),
    responses(
        (status = 202, description = "Successful Response", body = LearningDeckResponse),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "Learning Deck not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Learning Deck cannot be retried", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 429, description = "Daily limit reached", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(crate) async fn retry_deck(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
    stamp: RouteOwnershipStamp,
    path: Result<Path<i64>, PathRejection>,
) -> Result<(StatusCode, Json<LearningDeckResponse>), ApiError> {
    let request_id = request_id_from_headers(&headers);
    let deck_id = valid_deck_id(path, &request_id)?;
    let sandbox_root = sandbox_root(&request_id)?;
    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    let outcome = persist_deck_retry(&mut transaction, current_user.id, deck_id, &sandbox_root)
        .await
        .map_err(|error| create_repository_error(error, &request_id))?;
    match outcome {
        RetryLearningDeckOutcome::AttemptCreated { task_id, .. } => {
            crate::user_limits::enforce_daily_cap_in_tx(
                &mut transaction,
                current_user.id,
                newsly_db::DailyCapKind::LearningDecks,
                Some(&deck_id.to_string()),
                serde_json::json!({"retry": true}),
                &request_id,
            )
            .await?;
            QueueKernel::new(state.database.pool().clone())
                .enqueue_many_in_transaction(
                    &mut transaction,
                    vec![EnqueueRequest::run_llm_task(
                        task_id,
                        current_user.id,
                        LlmTaskDeliveryKind::LearningDeck,
                    )],
                )
                .await
                .map_err(|error| queue_error(error, &request_id))?;
        }
        RetryLearningDeckOutcome::ExistingActiveRetry { .. } => {}
        RetryLearningDeckOutcome::DeckNotFound => {
            return Err(deck_error(
                StatusCode::NOT_FOUND,
                "Learning Deck not found",
                &request_id,
            ));
        }
        RetryLearningDeckOutcome::NoFailedAttempt => {
            return Err(deck_error(
                StatusCode::CONFLICT,
                "Learning Deck does not have a failed attempt",
                &request_id,
            ));
        }
    }
    crate::write_support::commit(transaction, &request_id).await?;
    let response = load_and_present_deck(&state, current_user.id, deck_id, &request_id).await?;
    Ok((StatusCode::ACCEPTED, Json(response)))
}

#[utoipa::path(
    delete,
    path = "/api/learning/decks/{deck_id}",
    operation_id = "deleteLearningDeck",
    tag = "learning",
    summary = "Delete a Learning Deck",
    params(("deck_id" = i64, Path, description = "Learning Deck ID")),
    security(("HTTPBearer" = [])),
    responses(
        (status = 204, description = "Successful Response"),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "Learning Deck not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(crate) async fn delete_deck(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
    stamp: RouteOwnershipStamp,
    path: Result<Path<i64>, PathRejection>,
) -> Result<StatusCode, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let deck_id = valid_deck_id(path, &request_id)?;
    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    let deletion = persist_deck_deletion(&mut transaction, current_user.id, deck_id)
        .await
        .map_err(|error| repository_error(error, &request_id))?
        .ok_or_else(|| {
            deck_error(
                StatusCode::NOT_FOUND,
                "Learning Deck not found",
                &request_id,
            )
        })?;
    crate::write_support::commit(transaction, &request_id).await?;

    // Deletion is durable. Failed external cleanup is retried by the artifact sweeper;
    // repeating this HTTP command cannot recover cleanup after the deck is hidden.
    let cleanup = state
        .learning_deck_artifact_store
        .delete_many(&deletion.object_keys)
        .await;
    if let Err(error) = cleanup {
        tracing::warn!(
            %request_id,
            deck_id,
            error = %error,
            error_code = "learning_deck_cleanup_deferred",
            "Deleted deck artifact cleanup deferred to the sweeper"
        );
    }
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(
    post,
    path = "/api/learning/decks/{deck_id}/viewer-url",
    operation_id = "createLearningDecksViewerUrl",
    tag = "learning",
    summary = "Create a short-lived private viewer URL",
    params(("deck_id" = i64, Path, description = "Learning Deck ID")),
    security(("HTTPBearer" = [])),
    responses(
        (status = 200, description = "Successful Response", body = LearningDeckUrlResponse),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "Learning Deck not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Learning Deck is not ready", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(crate) async fn create_viewer_url(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
    stamp: RouteOwnershipStamp,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Json<LearningDeckUrlResponse>, ApiError> {
    private_deck_url(
        &state,
        &headers,
        current_user.id,
        &stamp,
        path,
        PrivateDeckTarget::Viewer,
    )
    .await
}

#[utoipa::path(
    post,
    path = "/api/learning/decks/{deck_id}/source-notes-url",
    operation_id = "createLearningDecksSourceNotesUrl",
    tag = "learning",
    summary = "Create a short-lived private source-notes URL",
    params(("deck_id" = i64, Path, description = "Learning Deck ID")),
    security(("HTTPBearer" = [])),
    responses(
        (status = 200, description = "Successful Response", body = LearningDeckUrlResponse),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "Learning Deck not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Learning Deck is not ready", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(crate) async fn create_source_notes_url(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
    stamp: RouteOwnershipStamp,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Json<LearningDeckUrlResponse>, ApiError> {
    private_deck_url(
        &state,
        &headers,
        current_user.id,
        &stamp,
        path,
        PrivateDeckTarget::SourceNotes,
    )
    .await
}

#[utoipa::path(
    post,
    path = "/api/learning/decks/{deck_id}/share",
    operation_id = "enableLearningDecksShare",
    tag = "learning",
    summary = "Enable public sharing for a Learning Deck",
    params(("deck_id" = i64, Path, description = "Learning Deck ID")),
    security(("HTTPBearer" = [])),
    responses(
        (status = 200, description = "Successful Response", body = LearningDeckShareResponse),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "Learning Deck not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Learning Deck is not ready to share", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(crate) async fn enable_share(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
    stamp: RouteOwnershipStamp,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Json<LearningDeckShareResponse>, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let deck_id = valid_deck_id(path, &request_id)?;
    let generated_nonce =
        generate_share_nonce().map_err(|error| internal_error(error, &request_id))?;
    let signer = state.learning_deck_token_signer.as_ref();
    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    let outcome = prepare_enable_learning_deck_share(
        &mut transaction,
        current_user.id,
        deck_id,
        &generated_nonce,
    )
    .await
    .map_err(|error| repository_error(error, &request_id))?;
    let nonce = match outcome {
        EnableLearningDeckShareOutcome::Ready { nonce, .. } => nonce,
        EnableLearningDeckShareOutcome::DeckNotFound => {
            return Err(deck_error(
                StatusCode::NOT_FOUND,
                "Learning Deck not found",
                &request_id,
            ));
        }
        EnableLearningDeckShareOutcome::DeckNotReady => {
            return Err(deck_error(
                StatusCode::CONFLICT,
                "Learning Deck is not ready to share",
                &request_id,
            ));
        }
    };
    let token = signer
        .share_token(deck_id, &nonce)
        .map_err(|error| internal_error(error, &request_id))?;
    persist_learning_deck_share(
        &mut transaction,
        deck_id,
        &nonce,
        &hash_learning_deck_token(&token),
    )
    .await
    .map_err(|error| repository_error(error, &request_id))?;
    crate::write_support::commit(transaction, &request_id).await?;
    Ok(Json(LearningDeckShareResponse {
        share_enabled: true,
        share_url: Some(external_url(
            &state,
            &headers,
            &format!("/learning/share/{token}/"),
            &request_id,
        )?),
    }))
}

#[utoipa::path(
    delete,
    path = "/api/learning/decks/{deck_id}/share",
    operation_id = "disableLearningDecksShare",
    tag = "learning",
    summary = "Disable public sharing for a Learning Deck",
    params(("deck_id" = i64, Path, description = "Learning Deck ID")),
    security(("HTTPBearer" = [])),
    responses(
        (status = 200, description = "Successful Response", body = LearningDeckShareResponse),
        (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "Learning Deck not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(crate) async fn disable_share(
    State(state): State<AppState>,
    headers: HeaderMap,
    current_user: AuthenticatedUser,
    stamp: RouteOwnershipStamp,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Json<LearningDeckShareResponse>, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let deck_id = valid_deck_id(path, &request_id)?;
    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    match disable_learning_deck_share(&mut transaction, current_user.id, deck_id)
        .await
        .map_err(|error| repository_error(error, &request_id))?
    {
        DisableLearningDeckShareOutcome::Disabled => {}
        DisableLearningDeckShareOutcome::DeckNotFound => {
            return Err(deck_error(
                StatusCode::NOT_FOUND,
                "Learning Deck not found",
                &request_id,
            ));
        }
    }
    crate::write_support::commit(transaction, &request_id).await?;
    Ok(Json(LearningDeckShareResponse {
        share_enabled: false,
        share_url: None,
    }))
}
