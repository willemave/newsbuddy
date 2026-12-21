//! Durable queue specifications and lease-fenced worker orchestration.
//!
//! The implementation preserves the `PostgreSQL` compare-and-set lease, retry-generation,
//! deferral, and notification rules.

#![forbid(unsafe_code)]

mod compatibility_json;
mod kernel;
mod model;
mod news_lens;
mod notifications;
mod ownership;
mod site_favicon;
mod submission;

pub use compatibility_json::compatibility_canonical_json;
pub use kernel::{
    ClaimRequest, EnqueueBatchResult, FencedFinalization, PrepareWorkOutcome, QueueError,
    QueueKernel, notify_queue_in_transaction,
};
pub use model::{
    ClaimedTask, EnqueueRequest, FinalizationOutcome, LlmTaskDeliveryKind, OwnedWorkPlan,
    PayloadError, QueueModelError, ResolvedFinalization, TaskQueue, TaskResult, TaskSpec,
    TaskStatus, TaskTransition, TaskType, UnknownQueueValue,
};
pub use notifications::{QueueNotificationHub, QueueNotificationWaiter, QueueWakeOutcome};

pub use ownership::{ClaimRuntimeScope, ExecutorFenceError, TaskExecutorStamp};
