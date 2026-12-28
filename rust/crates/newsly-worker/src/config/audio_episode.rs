use super::{
    WorkerConfigError, load_queue_process, parse_f32, parse_u64, parse_url, parse_usize,
    required_secret,
};
use crate::queue_process_config::{QueueWorkerProcessConfig, QueueWorkerProcessEnv};
use newsly_providers::{ModelProvider, ModelSpec, ProviderCredentials};
use secrecy::SecretString;
use std::{
    env,
    fmt::{self, Debug, Formatter},
    ops::Deref,
    path::PathBuf,
    time::Duration,
};
use url::Url;

const DEFAULT_ELEVENLABS_API_BASE_URL: &str = "https://api.elevenlabs.io";
const TTS_MAX_WORKERS_ENV: &str = "ELEVENLABS_AUDIO_EPISODE_TTS_MAX_WORKERS";
const DEFAULT_TTS_MAX_WORKERS: usize = 2;

#[derive(Clone)]
pub struct AudioEpisodeWorkerProcessConfig {
    pub process: QueueWorkerProcessConfig,
    pub provider_credentials: ProviderCredentials,
    pub script_model: String,
    pub script_timeout: Duration,
    pub elevenlabs_api_base: Url,
    pub elevenlabs_api_key: SecretString,
    pub host_voice_id: String,
    pub guest_voice_id: String,
    pub tts_model: String,
    pub output_format: String,
    pub voice_speed: f32,
    pub max_parallel_tts_requests: usize,
    pub max_tts_response_bytes: usize,
    pub ffmpeg_binary: PathBuf,
    pub media_root: PathBuf,
}

impl Debug for AudioEpisodeWorkerProcessConfig {
    fn fmt(&self, formatter: &mut Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("AudioEpisodeWorkerProcessConfig")
            .field("process", &self.process)
            .field("provider_credentials", &self.provider_credentials)
            .field("script_model", &self.script_model)
            .field("script_timeout", &self.script_timeout)
            .field("elevenlabs_api_base", &self.elevenlabs_api_base)
            .field("elevenlabs_api_key", &"[REDACTED]")
            .field("host_voice_id", &"[REDACTED]")
            .field("guest_voice_id", &"[REDACTED]")
            .field("tts_model", &self.tts_model)
            .field("output_format", &self.output_format)
            .field("voice_speed", &self.voice_speed)
            .field("max_parallel_tts_requests", &self.max_parallel_tts_requests)
            .field("max_tts_response_bytes", &self.max_tts_response_bytes)
            .field("ffmpeg_binary", &self.ffmpeg_binary)
            .field("media_root", &self.media_root)
            .finish()
    }
}

impl AudioEpisodeWorkerProcessConfig {
    /// Loads fail-closed provider, storage, queue, and `PostgreSQL` settings for the isolated audio
    /// partition worker.
    pub fn from_env() -> Result<Self, WorkerConfigError> {
        let process = load_queue_process(
            "newsly-audio-worker",
            "rust-audio",
            QueueWorkerProcessEnv::dedicated(
                "NEWSLY_AUDIO_DATABASE_MAX_CONNECTIONS",
                "NEWSLY_AUDIO_DATABASE_MIN_CONNECTIONS",
                "NEWSLY_AUDIO_DATABASE_ACQUIRE_TIMEOUT_MS",
                "NEWSLY_AUDIO_DATABASE connection bounds",
                "NEWSLY_AUDIO_WORKER_ID",
                "NEWSLY_AUDIO_WORKER_LEASE_SECONDS",
                "newsly_worker=info,newsly_queue=info,newsly_providers=info",
            ),
        )?;

        let script_model =
            env::var("AUDIO_EPISODE_MODEL").unwrap_or_else(|_| "openai:gpt-6-luna".to_owned());
        let parsed_model =
            ModelSpec::parse(&script_model).map_err(|_| WorkerConfigError::InvalidValue {
                name: "AUDIO_EPISODE_MODEL",
                value: script_model.clone(),
                expected: "a supported provider:model specification",
            })?;
        let provider_credentials = ProviderCredentials::from_env();
        if provider_credentials
            .key_for(parsed_model.provider)
            .is_none()
        {
            return Err(WorkerConfigError::Missing(match parsed_model.provider {
                ModelProvider::OpenAi => "OPENAI_API_KEY",
                ModelProvider::OpenRouter => "OPENROUTER_API_KEY",
            }));
        }
        let script_timeout =
            Duration::from_secs(parse_u64("AUDIO_EPISODE_SCRIPT_TIMEOUT_SECONDS", 180)?);
        if !(Duration::from_secs(1)..=Duration::from_secs(300)).contains(&script_timeout) {
            return Err(WorkerConfigError::InvalidRange(
                "AUDIO_EPISODE_SCRIPT_TIMEOUT_SECONDS",
            ));
        }

        let host_voice_id = env::var("ELEVENLABS_PODCAST_HOST_VOICE_ID")
            .ok()
            .filter(|value| !value.trim().is_empty())
            .or_else(|| {
                env::var("ELEVENLABS_TTS_VOICE_ID")
                    .ok()
                    .filter(|value| !value.trim().is_empty())
            })
            .unwrap_or_else(|| "JBFqnCBsd6RMkjVDRZzb".to_owned());
        let guest_voice_id = env::var("ELEVENLABS_PODCAST_GUEST_VOICE_ID")
            .ok()
            .filter(|value| !value.trim().is_empty())
            .unwrap_or_else(|| host_voice_id.clone());
        let tts_model = env::var("ELEVENLABS_NARRATION_TTS_MODEL")
            .unwrap_or_else(|_| "eleven_v4_turbo".to_owned());
        let output_format = env::var("ELEVENLABS_NARRATION_TTS_OUTPUT_FORMAT")
            .unwrap_or_else(|_| "mp3_44100_128".to_owned());
        let voice_speed = parse_f32("ELEVENLABS_NARRATION_TTS_SPEED", 1.0)?;
        if !(0.7..=1.2).contains(&voice_speed) {
            return Err(WorkerConfigError::InvalidRange(
                "ELEVENLABS_NARRATION_TTS_SPEED",
            ));
        }
        let max_parallel_tts_requests =
            parse_max_parallel_tts_requests(env::var(TTS_MAX_WORKERS_ENV).ok().as_deref())?;
        let max_tts_response_bytes =
            parse_usize("NEWSLY_AUDIO_TTS_MAX_RESPONSE_BYTES", 20_000_000)?;
        if !(1_024..=100_000_000).contains(&max_tts_response_bytes) {
            return Err(WorkerConfigError::InvalidRange(
                "NEWSLY_AUDIO_TTS_MAX_RESPONSE_BYTES",
            ));
        }
        let configured_media_root = env::var_os("MEDIA_BASE_DIR")
            .map_or_else(|| PathBuf::from("data/media"), PathBuf::from);
        let media_root = if configured_media_root.is_absolute() {
            configured_media_root
        } else {
            env::current_dir()
                .map_err(|_| WorkerConfigError::InvalidPath("MEDIA_BASE_DIR"))?
                .join(configured_media_root)
        };

        Ok(Self {
            process,
            provider_credentials,
            script_model,
            script_timeout,
            elevenlabs_api_base: parse_url(
                "ELEVENLABS_API_BASE_URL",
                env::var("ELEVENLABS_API_BASE_URL")
                    .unwrap_or_else(|_| DEFAULT_ELEVENLABS_API_BASE_URL.to_owned()),
            )?,
            elevenlabs_api_key: required_secret("ELEVENLABS_API_KEY")?,
            host_voice_id,
            guest_voice_id,
            tts_model,
            output_format,
            voice_speed,
            max_parallel_tts_requests,
            max_tts_response_bytes,
            ffmpeg_binary: env::var_os("FFMPEG_BINARY")
                .map_or_else(|| PathBuf::from("ffmpeg"), PathBuf::from),
            media_root,
        })
    }

    pub const fn database_url(&self) -> &SecretString {
        self.process.database_url()
    }
}

impl Deref for AudioEpisodeWorkerProcessConfig {
    type Target = QueueWorkerProcessConfig;

    fn deref(&self) -> &Self::Target {
        &self.process
    }
}

fn parse_max_parallel_tts_requests(value: Option<&str>) -> Result<usize, WorkerConfigError> {
    let parsed = match value {
        Some(raw) => raw
            .parse::<usize>()
            .map_err(|_| WorkerConfigError::InvalidNumber(TTS_MAX_WORKERS_ENV, raw.to_owned()))?,
        None => DEFAULT_TTS_MAX_WORKERS,
    };
    if !(1..=8).contains(&parsed) {
        return Err(WorkerConfigError::InvalidRange(TTS_MAX_WORKERS_ENV));
    }
    Ok(parsed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn audio_episode_tts_max_workers_defaults_to_two_when_unset() {
        assert_eq!(parse_max_parallel_tts_requests(None).unwrap(), 2);
    }

    #[test]
    fn audio_episode_tts_max_workers_accepts_valid_override_and_rejects_invalid_values() {
        assert_eq!(parse_max_parallel_tts_requests(Some("1")).unwrap(), 1);
        assert_eq!(parse_max_parallel_tts_requests(Some("4")).unwrap(), 4);
        assert_eq!(parse_max_parallel_tts_requests(Some("8")).unwrap(), 8);

        assert!(matches!(
            parse_max_parallel_tts_requests(Some("0")),
            Err(WorkerConfigError::InvalidRange(TTS_MAX_WORKERS_ENV))
        ));
        assert!(matches!(
            parse_max_parallel_tts_requests(Some("9")),
            Err(WorkerConfigError::InvalidRange(TTS_MAX_WORKERS_ENV))
        ));
        assert!(matches!(
            parse_max_parallel_tts_requests(Some("")),
            Err(WorkerConfigError::InvalidNumber(TTS_MAX_WORKERS_ENV, _))
        ));
        assert!(matches!(
            parse_max_parallel_tts_requests(Some("two")),
            Err(WorkerConfigError::InvalidNumber(TTS_MAX_WORKERS_ENV, _))
        ));
    }
}
