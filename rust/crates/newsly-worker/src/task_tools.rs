use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::Duration;

use futures_util::{StreamExt, stream};
use newsly_agent_runtime::{
    AgentEvent, AgentEventSink, AgentRuntimeError, BoxToolFuture, ToolCall, ToolExecutor,
    ToolOutput,
};
use newsly_db::search_agent_knowledge;
use newsly_domain::sha256_hex;
use newsly_e2b::{
    BoxByteStream, CommandEvent, CommandRequest, DirectE2bProvider, E2bError, ExecutionTag,
    ExitStatus, OutputLimits, SandboxHandle, SandboxPath, SandboxUser, WorkspacePath,
};
use reqwest::Url;
use secrecy::{ExposeSecret, SecretString};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sqlx::PgPool;
use tokio::time::Instant;
use tokio_util::sync::CancellationToken;

use crate::content_body_store::ContentBodyStore;
use crate::knowledge_tools::{
    ReadKnowledgeInput, authorized_knowledge_items, knowledge_body_prefix,
    read_authorized_knowledge_item,
};

mod files;
mod schema;
pub(crate) use files::TaskFileError;
use schema::{
    EditFileInput, ExecuteBashInput, ListFilesInput, ReadFileInput, SearchKnowledgeInput,
    WebSearchInput, WriteFileInput, WriteKnowledgeInput, tool_definition,
};

mod exa_usage;
use exa_usage::{ExaSearchResponse, exa_estimated_cost_usd};

const DEFAULT_FILE_LIMIT: usize = 100_000;
const MAX_FILE_LIMIT: usize = 1_000_000;
const MAX_WRITE_BYTES: usize = 1_000_000;
const MAX_SEARCH_QUERY_CHARS: usize = 2_000;
const MAX_SEARCH_RESULTS: usize = 8;
const MAX_KNOWLEDGE_WRITE_ITEMS: usize = 20;
const MAX_KNOWLEDGE_WRITE_ITEM_BYTES: usize = 200_000;
const MAX_KNOWLEDGE_WRITE_TOTAL_BYTES: usize = 4_000_000;
const EXCLUDED_SEARCH_DOMAINS: [&str; 8] = [
    "facebook.com",
    "linkedin.com",
    "twitter.com",
    "x.com",
    "instagram.com",
    "tiktok.com",
    "pinterest.com",
    "reddit.com",
];

#[derive(Debug, Clone)]
pub(crate) struct TaskToolExecutor {
    provider: Arc<DirectE2bProvider>,
    sandbox: SandboxHandle,
    workspace_root: SandboxPath,
    deadline: Instant,
    cancellation: CancellationToken,
    max_output_chars: usize,
    exa: ExaSearchClient,
    sandbox_user: SandboxUser,
    pool: PgPool,
    user_id: i64,
    body_store: ContentBodyStore,
}

impl TaskToolExecutor {
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn new(
        provider: Arc<DirectE2bProvider>,
        sandbox: SandboxHandle,
        workspace_root: &str,
        deadline: Instant,
        cancellation: CancellationToken,
        max_output_chars: usize,
        exa: ExaSearchClient,
        pool: PgPool,
        user_id: i64,
        body_store: ContentBodyStore,
    ) -> Result<Self, E2bError> {
        if max_output_chars == 0 || user_id <= 0 {
            return Err(E2bError::InvalidInput(
                "task tool output limit and user id must be positive".to_owned(),
            ));
        }
        Ok(Self {
            provider,
            sandbox,
            workspace_root: SandboxPath::parse(workspace_root.to_owned())?,
            deadline,
            cancellation,
            max_output_chars,
            exa,
            sandbox_user: SandboxUser::parse("user")?,
            pool,
            user_id,
            body_store,
        })
    }

    pub(crate) fn definitions() -> Vec<newsly_agent_runtime::ToolDefinition> {
        let mut definitions = Self::sandbox_definitions();
        definitions.extend([
            tool_definition::<WebSearchInput>(
                "web_search",
                "Search the public web and return bounded title, URL, and snippet records.",
            ),
            tool_definition::<SearchKnowledgeInput>(
                "search_knowledge",
                "Search the user's canonical Knowledge library and return typed references.",
            ),
            tool_definition::<ReadKnowledgeInput>(
                "read_knowledge_item",
                "Read one authorized Knowledge item through the host without using the sandbox.",
            ),
        ]);
        definitions
    }

    pub(crate) fn sandbox_definitions() -> Vec<newsly_agent_runtime::ToolDefinition> {
        vec![
            tool_definition::<ExecuteBashInput>(
                "execute_bash",
                "Run one bounded bash command inside the task-specific VM workspace.",
            ),
            tool_definition::<WriteFileInput>(
                "write_file",
                "Write UTF-8 text to a workspace-relative file.",
            ),
            tool_definition::<EditFileInput>(
                "edit_file",
                "Replace exact text in a workspace-relative UTF-8 file, optionally replacing every occurrence.",
            ),
            tool_definition::<ReadFileInput>(
                "read_file",
                "Read bounded UTF-8 text from a workspace-relative file.",
            ),
            tool_definition::<ListFilesInput>(
                "list_files",
                "List files recursively below a workspace-relative directory.",
            ),
            tool_definition::<WriteKnowledgeInput>(
                "write_knowledge_items",
                "Copy 1-20 authorized Knowledge items into input/knowledge in this task workspace.",
            ),
        ]
    }

    async fn execute_tool(
        &self,
        call: &ToolCall,
        events: &Arc<dyn AgentEventSink>,
    ) -> Result<ToolOutput, AgentRuntimeError> {
        match self.execute_tool_inner(call, events).await {
            Err(AgentRuntimeError::Tool(message)) => Ok(tool_failure(message)),
            result => result,
        }
    }

    async fn execute_tool_inner(
        &self,
        call: &ToolCall,
        events: &Arc<dyn AgentEventSink>,
    ) -> Result<ToolOutput, AgentRuntimeError> {
        match call.name.as_str() {
            "execute_bash" => {
                let input = parse_arguments::<ExecuteBashInput>(call)?;
                let timeout =
                    Duration::from_secs(input.timeout_seconds.unwrap_or(120).clamp(1, 300));
                let deadline = self.bounded_deadline(timeout)?;
                let request = CommandRequest {
                    command: "/bin/bash".to_owned(),
                    args: vec!["-lc".to_owned(), input.command],
                    env: BTreeMap::new(),
                    cwd: Some(self.workspace_root.as_str().to_owned()),
                    username: Some(self.sandbox_user.clone()),
                    tag: ExecutionTag::new(),
                    stdin_enabled: false,
                    absolute_deadline: deadline,
                    idle_timeout: timeout.min(Duration::from_secs(60)),
                    output_limits: output_limits(self.max_output_chars),
                };
                let mut stream = self
                    .provider
                    .start_process(&self.sandbox, request, self.cancellation.child_token())
                    .await
                    .map_err(tool_error)?;
                let mut stdout = String::new();
                let mut stderr = String::new();
                let mut terminal = None;
                while let Some(event) = stream.next().await {
                    let event = match event {
                        Ok(event) => event,
                        // Keep what the command already printed: the model needs it to adapt
                        // (for example, to pipe through `head`) instead of retrying blind.
                        Err(error @ E2bError::OutputLimitExceeded { .. }) => {
                            return Ok(ToolOutput {
                                images: Vec::new(),
                                is_error: true,
                                content: json!({
                                    "ok": false,
                                    "error": error.to_string(),
                                    "stdout": tail_chars(&stdout, self.max_output_chars),
                                    "stderr": tail_chars(&stderr, self.max_output_chars),
                                    "truncated": true,
                                }),
                            });
                        }
                        Err(error) => return Err(tool_error(error)),
                    };
                    match event {
                        CommandEvent::Stdout { text, .. } | CommandEvent::Pty { text, .. } => {
                            stdout.push_str(&text);
                            events.publish(AgentEvent::ToolProgress {
                                id: call.id.clone(),
                                text: tail_chars(&text, 2_000),
                            })?;
                        }
                        CommandEvent::Stderr { text, .. } => {
                            stderr.push_str(&text);
                            events.publish(AgentEvent::ToolProgress {
                                id: call.id.clone(),
                                text: format!("stderr: {}", tail_chars(&text, 1_990)),
                            })?;
                        }
                        CommandEvent::Exited {
                            status,
                            exit_code,
                            error,
                            ..
                        } => terminal = Some((status, exit_code, error)),
                        CommandEvent::Started { .. }
                        | CommandEvent::KeepAlive { .. }
                        | CommandEvent::TransportDisconnected { .. } => {}
                    }
                }
                let Some((status, exit_code, error)) = terminal else {
                    return Err(AgentRuntimeError::Tool(
                        "command stream ended without a terminal event".to_owned(),
                    ));
                };
                let truncated = stdout.chars().count() > self.max_output_chars
                    || stderr.chars().count() > self.max_output_chars;
                Ok(ToolOutput {
                    images: Vec::new(),
                    is_error: exit_code != 0,
                    content: json!({
                        "ok": exit_code == 0,
                        "stdout": tail_chars(&stdout, self.max_output_chars),
                        "stderr": tail_chars(&stderr, self.max_output_chars),
                        "truncated": truncated,
                        "status": format!("{status:?}").to_ascii_lowercase(),
                        "exit_code": exit_code,
                        "error": error,
                    }),
                })
            }
            "write_file" => {
                let input = parse_arguments::<WriteFileInput>(call)?;
                if input.text.len() > MAX_WRITE_BYTES {
                    return Err(AgentRuntimeError::Tool(format!(
                        "file exceeds the {MAX_WRITE_BYTES}-byte write limit"
                    )));
                }
                self.write_text(&input.path, input.text).await?;
                Ok(ToolOutput {
                    images: Vec::new(),
                    content: json!({"ok": true, "path": input.path, "written": true}),
                    is_error: false,
                })
            }
            "edit_file" => {
                let input = parse_arguments::<EditFileInput>(call)?;
                if input.old_text.is_empty() {
                    return Err(AgentRuntimeError::Tool(
                        "old_text must not be empty".to_owned(),
                    ));
                }
                let original = self.read_text(&input.path, MAX_FILE_LIMIT).await?;
                let occurrences = original.matches(&input.old_text).count();
                if occurrences == 0 {
                    return Err(AgentRuntimeError::Tool("old_text was not found".to_owned()));
                }
                if occurrences > 1 && !input.replace_all {
                    return Err(AgentRuntimeError::Tool(format!(
                        "old_text occurs {occurrences} times; provide more context or set replace_all"
                    )));
                }
                let replacements = if input.replace_all { occurrences } else { 1 };
                let edited = if input.replace_all {
                    original.replace(&input.old_text, &input.new_text)
                } else {
                    original.replacen(&input.old_text, &input.new_text, 1)
                };
                if edited.len() > MAX_WRITE_BYTES {
                    return Err(AgentRuntimeError::Tool(format!(
                        "edited file exceeds the {MAX_WRITE_BYTES}-byte write limit"
                    )));
                }
                self.write_text(&input.path, edited).await?;
                Ok(ToolOutput {
                    images: Vec::new(),
                    content: json!({
                        "ok": true,
                        "path": input.path,
                        "edited": true,
                        "replacements": replacements,
                    }),
                    is_error: false,
                })
            }
            "read_file" => {
                let input = parse_arguments::<ReadFileInput>(call)?;
                let maximum = input
                    .max_bytes
                    .unwrap_or(DEFAULT_FILE_LIMIT)
                    .clamp(1, MAX_FILE_LIMIT);
                let text = self.read_text(&input.path, maximum).await?;
                Ok(ToolOutput {
                    images: Vec::new(),
                    content: json!({"ok": true, "path": input.path, "text": text}),
                    is_error: false,
                })
            }
            "list_files" => {
                let input = parse_arguments::<ListFilesInput>(call)?;
                let relative = input.path.unwrap_or_else(|| ".".to_owned());
                let target = self.readable_file(&relative)?;
                let timeout = Duration::from_secs(30);
                let request = CommandRequest {
                    command: "/usr/bin/find".to_owned(),
                    args: vec![
                        target.as_str().to_owned(),
                        "-type".to_owned(),
                        "f".to_owned(),
                        "-print".to_owned(),
                    ],
                    env: BTreeMap::new(),
                    cwd: Some(self.workspace_root.as_str().to_owned()),
                    username: Some(self.sandbox_user.clone()),
                    tag: ExecutionTag::new(),
                    stdin_enabled: false,
                    absolute_deadline: self.bounded_deadline(timeout)?,
                    idle_timeout: timeout,
                    output_limits: output_limits(self.max_output_chars),
                };
                let stream = self
                    .provider
                    .start_process(&self.sandbox, request, self.cancellation.child_token())
                    .await
                    .map_err(tool_error)?;
                let result = stream.collect_result().await.map_err(tool_error)?;
                if result.exit_code != 0 {
                    return Ok(ToolOutput {
                        images: Vec::new(),
                        content: json!({
                            "ok": false,
                            "error": result.output.stderr,
                            "exit_code": result.exit_code,
                        }),
                        is_error: true,
                    });
                }
                let prefix = format!("{}/", self.workspace_root.as_str());
                let files = result
                    .output
                    .stdout
                    .lines()
                    .map(str::trim)
                    .filter(|line| !line.is_empty())
                    .take(1_000)
                    .map(|line| line.strip_prefix(&prefix).unwrap_or(line).to_owned())
                    .collect::<Vec<_>>();
                Ok(ToolOutput {
                    images: Vec::new(),
                    content: json!({"ok": true, "path": relative, "files": files}),
                    is_error: false,
                })
            }
            "web_search" => {
                let input = parse_arguments::<WebSearchInput>(call)?;
                let query = input.query.trim();
                if query.is_empty() || query.chars().count() > MAX_SEARCH_QUERY_CHARS {
                    return Err(AgentRuntimeError::Tool(
                        "web_search query must contain 1-2000 characters".to_owned(),
                    ));
                }
                let category = input
                    .category
                    .as_deref()
                    .map(str::trim)
                    .filter(|value| !value.is_empty());
                if category.is_some_and(|value| value.chars().count() > 100) {
                    return Err(AgentRuntimeError::Tool(
                        "web_search category must contain at most 100 characters".to_owned(),
                    ));
                }
                let result_limit = input.num_results.unwrap_or(5).clamp(1, MAX_SEARCH_RESULTS);
                let outcome = self
                    .exa
                    .search(query, result_limit, category)
                    .await
                    .map_err(|error| {
                        AgentRuntimeError::Tool(format!("web_search failed: {error}"))
                    })?;
                record_exa_tool_usage(
                    &self.pool,
                    self.user_id,
                    &call.id,
                    "task_tool.web_search",
                    outcome.usage,
                )
                .await;
                let _ = events.publish(AgentEvent::ToolProgress {
                    id: call.id.clone(),
                    text: format!("web_search returned {} results", outcome.results.len()),
                });
                Ok(ToolOutput {
                    images: Vec::new(),
                    content: json!({"ok": true, "query": query, "results": outcome.results}),
                    is_error: false,
                })
            }
            "search_knowledge" => {
                let input = parse_arguments::<SearchKnowledgeInput>(call)?;
                let limit = i64::try_from(input.limit.unwrap_or(5).clamp(1, 10)).unwrap_or(10);
                let results =
                    search_agent_knowledge(&self.pool, self.user_id, input.query.trim(), limit)
                        .await
                        .map_err(tool_error)?;
                Ok(ToolOutput {
                    images: Vec::new(),
                    content: json!({"ok": true, "results": results}),
                    is_error: false,
                })
            }
            "read_knowledge_item" => {
                let input = parse_arguments::<ReadKnowledgeInput>(call)?;
                let output = read_authorized_knowledge_item(
                    &self.pool,
                    self.user_id,
                    &self.body_store,
                    input,
                )
                .await
                .map_err(tool_error)?;
                let mut content = serde_json::to_value(output).map_err(tool_error)?;
                content
                    .as_object_mut()
                    .expect("serialized Knowledge output is an object")
                    .insert("ok".to_owned(), serde_json::Value::Bool(true));
                Ok(ToolOutput {
                    images: Vec::new(),
                    content,
                    is_error: false,
                })
            }
            "write_knowledge_items" => {
                let input = parse_arguments::<WriteKnowledgeInput>(call)?;
                if input.references.is_empty() || input.references.len() > MAX_KNOWLEDGE_WRITE_ITEMS
                {
                    return Err(AgentRuntimeError::Tool(
                        "write_knowledge_items requires 1-20 references".to_owned(),
                    ));
                }
                let directory = input
                    .directory
                    .unwrap_or_else(|| "input/knowledge".to_owned());
                validate_knowledge_directory(&directory)?;
                let items = authorized_knowledge_items(&self.pool, self.user_id, &input.references)
                    .await
                    .map_err(tool_error)?;
                let staging_directory =
                    format!("{directory}.staging-{}", uuid::Uuid::new_v4().simple());
                let mut prepared = Vec::with_capacity(items.len());
                let mut total_bytes = 0usize;
                for item in items {
                    let (text, truncated) = knowledge_body_prefix(
                        &self.body_store,
                        &item,
                        MAX_KNOWLEDGE_WRITE_ITEM_BYTES,
                    )
                    .await
                    .map_err(tool_error)?;
                    total_bytes = total_bytes.saturating_add(text.len());
                    if total_bytes > MAX_KNOWLEDGE_WRITE_TOTAL_BYTES {
                        return Err(AgentRuntimeError::Tool(format!(
                            "Knowledge selection exceeds the {MAX_KNOWLEDGE_WRITE_TOTAL_BYTES}-byte aggregate limit"
                        )));
                    }
                    let checksum = sha256_hex(text.as_bytes());
                    prepared.push((item, text, truncated, checksum));
                }
                let mut manifest = Vec::with_capacity(prepared.len());
                let mut paths = Vec::with_capacity(prepared.len());
                for (index, (item, text, truncated, checksum)) in prepared.into_iter().enumerate() {
                    let path = format!(
                        "{staging_directory}/{:02}-content-{}.md",
                        index + 1,
                        item.content_id
                    );
                    let published_path = format!(
                        "{directory}/{:02}-content-{}.md",
                        index + 1,
                        item.content_id
                    );
                    let byte_count = text.len();
                    if let Err(error) = self.write_text(&path, text).await {
                        self.remove_directory_best_effort(&staging_directory).await;
                        return Err(error);
                    }
                    paths.push(published_path.clone());
                    manifest.push(json!({
                        "reference": {"kind": "content", "id": item.content_id},
                        "title": item.title,
                        "source_url": item.url,
                        "checksum_sha256": checksum,
                        "byte_count": byte_count,
                        "truncated": truncated,
                        "path": published_path,
                    }));
                }
                let staging_manifest_path = format!("{staging_directory}/manifest.json");
                let manifest_path = format!("{directory}/manifest.json");
                if let Err(error) = self
                    .write_text(
                        &staging_manifest_path,
                        serde_json::to_string_pretty(&json!({"version": 1, "items": manifest}))
                            .map_err(tool_error)?,
                    )
                    .await
                {
                    self.remove_directory_best_effort(&staging_directory).await;
                    return Err(error);
                }
                if let Err(error) = self.publish_directory(&staging_directory, &directory).await {
                    self.remove_directory_best_effort(&staging_directory).await;
                    return Err(error);
                }
                Ok(ToolOutput {
                    images: Vec::new(),
                    content: json!({
                        "ok": true,
                        "paths": paths,
                        "manifest_path": manifest_path,
                        "item_count": paths.len(),
                        "total_bytes": total_bytes,
                    }),
                    is_error: false,
                })
            }
            other => Err(AgentRuntimeError::Tool(format!(
                "unsupported task tool {other}"
            ))),
        }
    }

    pub(crate) async fn write_text(
        &self,
        relative: &str,
        text: String,
    ) -> Result<(), AgentRuntimeError> {
        let path = self.workspace_file(relative)?;
        let length = text.len();
        let source: BoxByteStream = Box::pin(stream::once(async move { Ok(text.into()) }));
        let upload = self.provider.file_client().upload_sandbox_path(
            &self.sandbox,
            &path,
            self.sandbox_user.as_str(),
            u64::try_from(length).unwrap_or(u64::MAX),
            source,
            self.remaining()?,
        );
        tokio::select! {
            () = self.cancellation.cancelled() => Err(AgentRuntimeError::Tool("task sandbox operation was cancelled".to_owned())),
            result = upload => result.map_err(tool_error),
        }
    }

    async fn publish_directory(
        &self,
        staging: &str,
        destination: &str,
    ) -> Result<(), AgentRuntimeError> {
        let staging = self.workspace_file(staging)?;
        let destination = self.workspace_file(destination)?;
        let timeout = Duration::from_secs(30);
        let stream = self
            .provider
            .start_process(
                &self.sandbox,
                CommandRequest {
                    command: "/bin/bash".to_owned(),
                    args: vec![
                        "-c".to_owned(),
                        "test ! -e \"$2\" && /bin/mv -- \"$1\" \"$2\"".to_owned(),
                        "newsly-publish-knowledge".to_owned(),
                        staging.as_str().to_owned(),
                        destination.as_str().to_owned(),
                    ],
                    env: BTreeMap::new(),
                    cwd: Some(self.workspace_root.as_str().to_owned()),
                    username: Some(self.sandbox_user.clone()),
                    tag: ExecutionTag::new(),
                    stdin_enabled: false,
                    absolute_deadline: self.bounded_deadline(timeout)?,
                    idle_timeout: timeout,
                    output_limits: output_limits(4_000),
                },
                self.cancellation.child_token(),
            )
            .await
            .map_err(tool_error)?;
        let result = stream.collect_result().await.map_err(tool_error)?;
        if result.status != ExitStatus::Exited || result.exit_code != 0 {
            return Err(AgentRuntimeError::Tool(
                "Knowledge output directory already exists or could not be published".to_owned(),
            ));
        }
        Ok(())
    }

    async fn remove_directory_best_effort(&self, relative: &str) {
        let Ok(path) = self.workspace_file(relative) else {
            return;
        };
        let Ok(deadline) = self.bounded_deadline(Duration::from_secs(15)) else {
            return;
        };
        let request = CommandRequest {
            command: "/bin/rm".to_owned(),
            args: vec!["-rf".to_owned(), "--".to_owned(), path.as_str().to_owned()],
            env: BTreeMap::new(),
            cwd: Some(self.workspace_root.as_str().to_owned()),
            username: Some(self.sandbox_user.clone()),
            tag: ExecutionTag::new(),
            stdin_enabled: false,
            absolute_deadline: deadline,
            idle_timeout: Duration::from_secs(15),
            output_limits: output_limits(2_000),
        };
        if let Ok(stream) = self
            .provider
            .start_process(&self.sandbox, request, CancellationToken::new())
            .await
        {
            let _ = stream.collect_result().await;
        }
    }

    pub(crate) async fn read_text(
        &self,
        relative: &str,
        maximum: usize,
    ) -> Result<String, AgentRuntimeError> {
        let bytes = self.read_bytes(relative, maximum).await?;
        String::from_utf8(bytes)
            .map_err(|_| AgentRuntimeError::Tool("file is not valid UTF-8".to_owned()))
    }

    pub(crate) async fn read_bytes(
        &self,
        relative: &str,
        maximum: usize,
    ) -> Result<Vec<u8>, AgentRuntimeError> {
        self.read_bytes_typed(relative, maximum)
            .await
            .map_err(tool_error)
    }

    fn workspace_file(&self, relative: &str) -> Result<SandboxPath, AgentRuntimeError> {
        if relative.trim().is_empty() || relative.trim() == "." {
            return Ok(self.workspace_root.clone());
        }
        let relative = WorkspacePath::parse(relative.to_owned()).map_err(tool_error)?;
        SandboxPath::parse(format!(
            "{}/{}",
            self.workspace_root.as_str(),
            relative.as_str()
        ))
        .map_err(tool_error)
    }

    fn readable_file(&self, path: &str) -> Result<SandboxPath, AgentRuntimeError> {
        self.workspace_file(path.trim())
    }

    fn bounded_deadline(&self, requested: Duration) -> Result<Instant, AgentRuntimeError> {
        let requested = Instant::now()
            .checked_add(requested)
            .ok_or(AgentRuntimeError::DeadlineExceeded)?;
        Ok(requested.min(self.deadline))
    }

    fn remaining(&self) -> Result<Duration, AgentRuntimeError> {
        self.deadline
            .checked_duration_since(Instant::now())
            .filter(|value| !value.is_zero())
            .ok_or(AgentRuntimeError::DeadlineExceeded)
    }
}

impl ToolExecutor for TaskToolExecutor {
    fn execute(&self, call: ToolCall, events: Arc<dyn AgentEventSink>) -> BoxToolFuture<'_> {
        Box::pin(async move { self.execute_tool(&call, &events).await })
    }
}

#[derive(Debug, Clone)]
pub(crate) struct ExaSearchClient {
    client: reqwest::Client,
    api_key: Option<SecretString>,
    endpoint: Url,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct ExaSearchUsage {
    pub(crate) request_count: u64,
    pub(crate) result_count: u64,
    pub(crate) summary_count: u64,
    pub(crate) text_count: u64,
    pub(crate) summary_requested: bool,
    pub(crate) text_requested: bool,
    pub(crate) livecrawl_fallback: bool,
    pub(crate) estimated_cost_usd: Option<f64>,
    pub(crate) known_estimated_cost_usd: f64,
}

impl From<newsly_providers::ExaSearchUsage> for ExaSearchUsage {
    fn from(usage: newsly_providers::ExaSearchUsage) -> Self {
        Self {
            request_count: usage.request_count,
            result_count: usage.result_count,
            summary_count: usage.summary_count,
            text_count: usage.text_count,
            summary_requested: false,
            text_requested: true,
            livecrawl_fallback: false,
            estimated_cost_usd: usage.estimated_cost_usd,
            known_estimated_cost_usd: usage.known_estimated_cost_usd,
        }
    }
}

#[derive(Debug)]
pub(crate) struct ExaSearchOutcome {
    pub(crate) results: Vec<ExaSearchResult>,
    pub(crate) usage: ExaSearchUsage,
}

impl ExaSearchClient {
    pub(crate) fn new(
        api_key: Option<SecretString>,
        endpoint: Url,
        timeout: Duration,
    ) -> Result<Self, reqwest::Error> {
        Ok(Self {
            client: reqwest::Client::builder().timeout(timeout).build()?,
            api_key,
            endpoint,
        })
    }

    pub(crate) async fn search(
        &self,
        query: &str,
        num_results: usize,
        category: Option<&str>,
    ) -> Result<ExaSearchOutcome, ExaSearchError> {
        let key = self.api_key.as_ref().ok_or(ExaSearchError::NotConfigured)?;
        let mut request = json!({
            "query": query,
            "numResults": num_results,
            "excludeDomains": EXCLUDED_SEARCH_DOMAINS,
            "contents": {
                "livecrawl": "fallback",
                "summary": {"query": "Key points and main takeaways"},
                "text": {"maxCharacters": 1500}
            }
        });
        if let Some(category) = category {
            request["category"] = json!(category);
        }
        let response = self
            .client
            .post(self.endpoint.clone())
            .header("x-api-key", key.expose_secret())
            .json(&request)
            .send()
            .await?
            .error_for_status()?;
        let body: ExaSearchResponse = response.json().await?;
        let summary_count = body
            .results
            .iter()
            .filter(|result| nonempty(result.summary.clone()).is_some())
            .count();
        let text_count = body
            .results
            .iter()
            .filter(|result| nonempty(result.text.clone()).is_some())
            .count();
        let results = body
            .results
            .into_iter()
            .filter(|result| !result.url.trim().is_empty())
            .take(num_results)
            .map(|result| ExaSearchResult {
                title: nonempty(Some(result.title)).unwrap_or_else(|| result.url.clone()),
                url: result.url,
                snippet: nonempty(result.summary).or_else(|| nonempty(result.text)),
                published_date: nonempty(result.published_date),
            })
            .collect::<Vec<_>>();
        let estimated_cost_usd = exa_estimated_cost_usd(body.cost_dollars.as_ref());
        Ok(ExaSearchOutcome {
            usage: ExaSearchUsage {
                request_count: 1,
                result_count: u64::try_from(results.len()).unwrap_or(u64::MAX),
                summary_count: u64::try_from(summary_count).unwrap_or(u64::MAX),
                text_count: u64::try_from(text_count).unwrap_or(u64::MAX),
                summary_requested: true,
                text_requested: true,
                livecrawl_fallback: true,
                estimated_cost_usd,
                known_estimated_cost_usd: estimated_cost_usd.unwrap_or_default(),
            },
            results,
        })
    }
}

pub(crate) async fn record_exa_tool_usage(
    pool: &PgPool,
    user_id: i64,
    request_id: &str,
    operation: &str,
    usage: ExaSearchUsage,
) {
    if usage.request_count == 0 {
        return;
    }
    let metadata = json!({
        "result_count": usage.result_count,
        "summary_count": usage.summary_count,
        "text_count": usage.text_count,
        "search_type": "auto",
        "contents_text_requested": usage.text_requested,
        "contents_summary_requested": usage.summary_requested,
        "livecrawl": if usage.livecrawl_fallback { "fallback" } else { "never" },
        "cost_status": if usage.estimated_cost_usd.is_some() { "provider_estimate" } else { "unpriced" },
        "cost_reason": usage.estimated_cost_usd.is_none().then_some("Exa response omitted a valid costDollars.total estimate"),
        "known_provider_estimate_usd": usage.known_estimated_cost_usd,
        "cost_source_url": "https://docs.exa.ai/reference/search"
    });
    let result = sqlx::query(
        r"
        INSERT INTO vendor_usage_records (
            provider, model, feature, operation, source, request_id, user_id,
            request_count, resource_count, cost_usd, currency, pricing_version,
            cost_basis, metadata, idempotency_key, created_at
        )
        SELECT
            'exa', 'search', 'agent_tool', $1, 'worker', $2, users.id,
            $4, $5, $6, 'USD', $7,
            $8, $9,
            concat('exa:', $1::text, ':', $3::text, ':', $2::text),
            timezone('UTC', clock_timestamp())
        FROM users
        WHERE users.id = $3
          AND users.is_active IS TRUE
        ON CONFLICT (idempotency_key) WHERE idempotency_key IS NOT NULL DO NOTHING
        ",
    )
    .bind(operation)
    .bind(request_id)
    .bind(user_id)
    .bind(i32::try_from(usage.request_count).unwrap_or(i32::MAX))
    .bind(i32::try_from(usage.result_count).unwrap_or(i32::MAX))
    .bind(usage.estimated_cost_usd)
    .bind(usage.estimated_cost_usd.map(|_| "exa-response-estimate"))
    .bind(usage.estimated_cost_usd.map(|_| "provider_estimate"))
    .bind(metadata)
    .execute(pool)
    .await;
    if let Err(error) = result {
        tracing::error!(error = %error, operation, request_id, "failed to record Exa tool usage");
    }
}

#[derive(Debug, Serialize)]
pub(crate) struct ExaSearchResult {
    pub(crate) title: String,
    pub(crate) url: String,
    pub(crate) snippet: Option<String>,
    pub(crate) published_date: Option<String>,
}

#[derive(Debug, thiserror::Error)]
pub(crate) enum ExaSearchError {
    #[error("Exa is not configured")]
    NotConfigured,
    #[error("Exa request failed")]
    Request(#[from] reqwest::Error),
}

fn parse_arguments<T: for<'de> Deserialize<'de>>(call: &ToolCall) -> Result<T, AgentRuntimeError> {
    serde_json::from_value(call.arguments.clone()).map_err(|error| {
        AgentRuntimeError::Tool(format!("invalid {} arguments: {error}", call.name))
    })
}

pub(crate) fn output_limits(maximum_chars: usize) -> OutputLimits {
    let channel = maximum_chars.saturating_mul(4).clamp(4_000, 800_000);
    OutputLimits {
        stdout_bytes: channel,
        stderr_bytes: channel,
        combined_bytes: channel.saturating_mul(2),
        event_bytes: channel,
        channel_capacity: 32,
    }
}

fn tail_chars(value: &str, maximum: usize) -> String {
    let count = value.chars().count();
    if count <= maximum {
        value.to_owned()
    } else {
        value.chars().skip(count - maximum).collect()
    }
}

fn tool_error(error: impl std::fmt::Display) -> AgentRuntimeError {
    AgentRuntimeError::Tool(error.to_string())
}

fn tool_failure(message: String) -> ToolOutput {
    ToolOutput {
        images: Vec::new(),
        content: json!({"ok": false, "error": message}),
        is_error: true,
    }
}

fn nonempty(value: Option<String>) -> Option<String> {
    value.and_then(|value| {
        let trimmed = value.trim();
        (!trimmed.is_empty()).then(|| trimmed.chars().take(1_500).collect())
    })
}

fn validate_knowledge_directory(value: &str) -> Result<(), AgentRuntimeError> {
    let path = WorkspacePath::parse(value.to_owned()).map_err(tool_error)?;
    if path.as_str() != "input/knowledge" && !path.as_str().starts_with("input/knowledge/") {
        return Err(AgentRuntimeError::Tool(
            "Knowledge output directory must be input/knowledge or a child directory".to_owned(),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{tail_chars, validate_knowledge_directory};

    #[test]
    fn tool_output_keeps_the_trailing_characters_on_char_boundaries() {
        assert_eq!(tail_chars("short", 10), "short");
        assert_eq!(tail_chars("abcdef", 3), "def");
        assert_eq!(tail_chars("ééééé", 2), "éé");
    }

    #[test]
    fn knowledge_output_stays_below_the_canonical_task_directory() {
        assert!(validate_knowledge_directory("input/knowledge").is_ok());
        assert!(validate_knowledge_directory("input/knowledge/research").is_ok());
        assert!(validate_knowledge_directory("input").is_err());
        assert!(validate_knowledge_directory("input/knowledge-elsewhere").is_err());
        assert!(validate_knowledge_directory("../input/knowledge").is_err());
        assert!(validate_knowledge_directory("/data").is_err());
    }
}
