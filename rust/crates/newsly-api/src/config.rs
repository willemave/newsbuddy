use std::env;
use std::fmt::{self, Debug, Formatter};
use std::net::SocketAddr;
use std::time::Duration;

use newsly_db::{BetaInviteMode, DatabaseConfig};
use newsly_domain::{ApplicationSha, ReplicaId};
use reqwest::Url;
use secrecy::SecretString;
use thiserror::Error;

use crate::auth::AuthConfigInput;
use crate::{AuthConfig, AuthConfigError};

const DEFAULT_BIND_ADDRESS: &str = "0.0.0.0:8100";
const DEFAULT_SERVICE_NAME: &str = "Newsly Rust API";
const DEFAULT_ENVIRONMENT: &str = "production";
const DEFAULT_LOG_FILTER: &str = "newsly_api=info,tower_http=info";
const DEFAULT_APPLE_JWKS_URL: &str = "https://appleid.apple.com/auth/keys";
const DEFAULT_APPLE_SIGNIN_AUDIENCE: &str = "org.willemaw.newsly";
const DEFAULT_APPLE_TOKEN_URL: &str = "https://appleid.apple.com/auth/token";
const DEFAULT_APPLE_REVOKE_URL: &str = "https://appleid.apple.com/auth/revoke";
const DEFAULT_APPLE_CLIENT_ID: &str = "org.willemaw.newsly";
const DEFAULT_X_OAUTH_AUTHORIZE_URL: &str = "https://x.com/i/oauth2/authorize";
const DEFAULT_X_OAUTH_TOKEN_URL: &str = "https://api.x.com/2/oauth2/token";
const DEFAULT_X_API_BASE_URL: &str = "https://api.x.com/2";
const DEFAULT_ADMIN_SESSION_EXPIRE_MINUTES: u64 = 720;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LogFormat {
    Json,
    Pretty,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeploymentEnvironment {
    Local,
    Development,
    Test,
    Staging,
    Production,
}

impl DeploymentEnvironment {
    fn parse(value: &str) -> Result<Self, ConfigError> {
        match value.trim().to_ascii_lowercase().as_str() {
            "local" => Ok(Self::Local),
            "development" => Ok(Self::Development),
            "test" => Ok(Self::Test),
            "staging" => Ok(Self::Staging),
            "production" => Ok(Self::Production),
            _ => Err(ConfigError::InvalidValue {
                name: "ENVIRONMENT",
                value: value.to_owned(),
                expected: "local, development, test, staging, or production",
            }),
        }
    }

    pub(crate) const fn is_production(self) -> bool {
        matches!(self, Self::Production)
    }

    pub(crate) const fn requires_secure_cookies(self) -> bool {
        matches!(self, Self::Staging | Self::Production)
    }
}

impl fmt::Display for DeploymentEnvironment {
    fn fmt(&self, formatter: &mut Formatter<'_>) -> fmt::Result {
        let value = match self {
            Self::Local => "local",
            Self::Development => "development",
            Self::Test => "test",
            Self::Staging => "staging",
            Self::Production => "production",
        };
        formatter.write_str(value)
    }
}

impl LogFormat {
    fn parse(value: &str) -> Result<Self, ConfigError> {
        match value.trim().to_ascii_lowercase().as_str() {
            "json" => Ok(Self::Json),
            "pretty" | "text" => Ok(Self::Pretty),
            _ => Err(ConfigError::InvalidValue {
                name: "NEWSLY_RUST_LOG_FORMAT",
                value: value.to_owned(),
                expected: "json or pretty",
            }),
        }
    }
}

#[derive(Clone)]
pub struct ServerConfig {
    pub bind_address: SocketAddr,
    pub service_name: String,
    pub environment: DeploymentEnvironment,
    pub public_base_url: Option<Url>,
    pub beta_invite_default_mode: BetaInviteMode,
    pub testflight_public_url: Option<String>,
    pub debug: bool,
    pub log_filter: String,
    pub log_format: LogFormat,
    pub readiness_timeout: Duration,
    pub checkout_timeout: Duration,
    pub database: DatabaseConfig,
    pub auth: AuthConfig,
    pub openai_api_key: Option<SecretString>,
    pub openai_api_base: Option<String>,
    pub openai_transcription_timeout: Duration,
    pub integration_token_encryption_key: Option<SecretString>,
    pub x_client_id: Option<String>,
    pub x_client_secret: Option<SecretString>,
    pub x_oauth_redirect_uri: Option<String>,
    pub x_oauth_authorize_url: Url,
    pub x_oauth_token_url: Url,
    pub x_api_base_url: Url,
    pub replica_id: ReplicaId,
    pub application_sha: ApplicationSha,
}

impl Debug for ServerConfig {
    fn fmt(&self, formatter: &mut Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("ServerConfig")
            .field("bind_address", &self.bind_address)
            .field("service_name", &self.service_name)
            .field("environment", &self.environment)
            .field("public_base_url", &self.public_base_url)
            .field("beta_invite_default_mode", &self.beta_invite_default_mode)
            .field(
                "testflight_public_url_configured",
                &self.testflight_public_url.is_some(),
            )
            .field("debug", &self.debug)
            .field("log_filter", &self.log_filter)
            .field("log_format", &self.log_format)
            .field("readiness_timeout", &self.readiness_timeout)
            .field("checkout_timeout", &self.checkout_timeout)
            .field("database", &self.database)
            .field("auth", &self.auth)
            .field("openai_api_key_configured", &self.openai_api_key.is_some())
            .field("openai_api_base", &self.openai_api_base)
            .field(
                "openai_transcription_timeout",
                &self.openai_transcription_timeout,
            )
            .field(
                "integration_token_encryption_key_configured",
                &self.integration_token_encryption_key.is_some(),
            )
            .field("x_client_id_configured", &self.x_client_id.is_some())
            .field(
                "x_client_secret_configured",
                &self.x_client_secret.is_some(),
            )
            .field(
                "x_oauth_redirect_uri_configured",
                &self.x_oauth_redirect_uri.is_some(),
            )
            .field("x_oauth_authorize_url", &self.x_oauth_authorize_url)
            .field("x_oauth_token_url", &self.x_oauth_token_url)
            .field("x_api_base_url", &self.x_api_base_url)
            .field("replica_id", &self.replica_id)
            .field("application_sha", &self.application_sha)
            .finish()
    }
}

impl ServerConfig {
    /// Loads and validates process configuration from the environment.
    ///
    /// # Errors
    ///
    /// Returns [`ConfigError`] when a required value is absent or a value is malformed.
    #[expect(
        clippy::too_many_lines,
        reason = "startup configuration is a single linear parse-and-validate boundary"
    )]
    pub fn from_env() -> Result<Self, ConfigError> {
        let bind_address = value_or_default("NEWSLY_RUST_BIND_ADDR", DEFAULT_BIND_ADDRESS)
            .parse()
            .map_err(|source| ConfigError::InvalidSocketAddress {
                name: "NEWSLY_RUST_BIND_ADDR",
                source,
            })?;
        let service_name = value_or_default("NEWSLY_RUST_SERVICE_NAME", DEFAULT_SERVICE_NAME);
        let environment =
            DeploymentEnvironment::parse(&value_or_default("ENVIRONMENT", DEFAULT_ENVIRONMENT))?;
        let public_base_url =
            parse_public_base_url(environment, optional_string("PUBLIC_BASE_URL"))?;
        let beta_invite_default_mode =
            parse_beta_invite_mode(optional_string("NEWSLY_INVITE_MODE"))?;
        let testflight_public_url =
            parse_testflight_public_url(optional_string("TESTFLIGHT_PUBLIC_URL"))?;
        let debug = parse_bool("DEBUG", false)?;
        validate_debug_auth(environment, debug)?;
        let log_filter = env::var("RUST_LOG").unwrap_or_else(|_| DEFAULT_LOG_FILTER.to_owned());
        let log_format = LogFormat::parse(
            &env::var("NEWSLY_RUST_LOG_FORMAT").unwrap_or_else(|_| "json".to_owned()),
        )?;
        let readiness_timeout =
            Duration::from_millis(parse_u64("NEWSLY_RUST_READINESS_TIMEOUT_MS", 2_000)?);
        let checkout_timeout =
            Duration::from_secs(parse_u64("CHECKOUT_TIMEOUT_MINUTES", 30)?.saturating_mul(60));

        let database_url = env::var("DATABASE_URL")
            .map(SecretString::from)
            .map_err(|_| ConfigError::Missing("DATABASE_URL"))?;
        let mut database = DatabaseConfig::new(database_url, "newsly-api");
        database.max_connections = parse_u32("NEWSLY_RUST_DATABASE_MAX_CONNECTIONS", 5)?;
        database.min_connections = parse_u32("NEWSLY_RUST_DATABASE_MIN_CONNECTIONS", 0)?;
        database.acquire_timeout =
            Duration::from_millis(parse_u64("NEWSLY_RUST_DATABASE_ACQUIRE_TIMEOUT_MS", 5_000)?);
        let jwt_secret = env::var("JWT_SECRET_KEY")
            .map(SecretString::from)
            .map_err(|_| ConfigError::Missing("JWT_SECRET_KEY"))?;
        let admin_password = env::var("ADMIN_PASSWORD")
            .map(SecretString::from)
            .map_err(|_| ConfigError::Missing("ADMIN_PASSWORD"))?;
        let admin_session_lifetime =
            parse_admin_session_lifetime(optional_string("ADMIN_SESSION_EXPIRE_MINUTES"))?;
        let access_token_lifetime = Duration::from_secs(
            parse_u64("ACCESS_TOKEN_EXPIRE_MINUTES", 43_200)?.saturating_mul(60),
        );
        let refresh_token_lifetime = Duration::from_secs(
            parse_u64("REFRESH_TOKEN_EXPIRE_DAYS", 90)?.saturating_mul(24 * 60 * 60),
        );
        let apple_jwks_url_value = value_or_default("APPLE_JWKS_URL", DEFAULT_APPLE_JWKS_URL);
        let apple_jwks_url: Url =
            apple_jwks_url_value
                .parse()
                .map_err(|_| ConfigError::InvalidValue {
                    name: "APPLE_JWKS_URL",
                    value: apple_jwks_url_value,
                    expected: "an absolute HTTPS URL",
                })?;
        let apple_signin_audiences =
            parse_string_list("APPLE_SIGNIN_AUDIENCES", DEFAULT_APPLE_SIGNIN_AUDIENCE)?;
        let apple_token_url = parse_https_url("APPLE_TOKEN_URL", DEFAULT_APPLE_TOKEN_URL)?;
        let apple_revoke_url = parse_https_url("APPLE_REVOKE_URL", DEFAULT_APPLE_REVOKE_URL)?;
        let apple_client_id = value_or_default("APPLE_CLIENT_ID", DEFAULT_APPLE_CLIENT_ID);
        let apple_team_id = optional_string("APPLE_TEAM_ID");
        let apple_key_id = optional_string("APPLE_KEY_ID");
        let apple_private_key = optional_string("APPLE_PRIVATE_KEY").map(SecretString::from);
        let auth = AuthConfig::new(AuthConfigInput {
            jwt_secret,
            admin_password,
            admin_session_lifetime,
            access_token_lifetime,
            refresh_token_lifetime,
            apple_jwks_url,
            apple_signin_audiences,
            apple_token_url,
            apple_revoke_url,
            apple_client_id,
            apple_team_id,
            apple_key_id,
            apple_private_key,
        })?;
        let openai_api_key = optional_string("OPENAI_API_KEY").map(SecretString::from);
        let openai_api_base = optional_string("OPENAI_BASE_URL");
        let openai_transcription_timeout =
            Duration::from_secs(parse_u64("OPENAI_TRANSCRIPTION_TIMEOUT_SECONDS", 600)?);
        let integration_token_encryption_key =
            optional_string("X_TOKEN_ENCRYPTION_KEY").map(SecretString::from);
        let x_client_id = optional_string("X_CLIENT_ID");
        let x_client_secret = optional_string("X_CLIENT_SECRET").map(SecretString::from);
        let x_oauth_redirect_uri = optional_string("X_OAUTH_REDIRECT_URI");
        let x_oauth_authorize_url =
            parse_http_url("X_OAUTH_AUTHORIZE_URL", DEFAULT_X_OAUTH_AUTHORIZE_URL)?;
        let x_oauth_token_url = parse_http_url("X_OAUTH_TOKEN_URL", DEFAULT_X_OAUTH_TOKEN_URL)?;
        let x_api_base_url = parse_http_url("X_API_BASE_URL", DEFAULT_X_API_BASE_URL)?;
        let replica_id = ReplicaId::new(
            env::var("NEWSLY_REPLICA_ID")
                .or_else(|_| env::var("HOSTNAME"))
                .unwrap_or_else(|_| format!("local-{}", std::process::id())),
        )?;
        let application_sha = ApplicationSha::new(
            env::var("NEWSLY_APPLICATION_SHA")
                .ok()
                .unwrap_or_else(|| "0".repeat(40)),
        )?;

        if database.max_connections == 0 {
            return Err(ConfigError::OutOfRange {
                name: "NEWSLY_RUST_DATABASE_MAX_CONNECTIONS",
                requirement: "must be greater than zero",
            });
        }
        if database.min_connections > database.max_connections {
            return Err(ConfigError::OutOfRange {
                name: "NEWSLY_RUST_DATABASE_MIN_CONNECTIONS",
                requirement: "must not exceed NEWSLY_RUST_DATABASE_MAX_CONNECTIONS",
            });
        }
        if readiness_timeout.is_zero() {
            return Err(ConfigError::OutOfRange {
                name: "NEWSLY_RUST_READINESS_TIMEOUT_MS",
                requirement: "must be greater than zero",
            });
        }
        if checkout_timeout.is_zero() {
            return Err(ConfigError::OutOfRange {
                name: "CHECKOUT_TIMEOUT_MINUTES",
                requirement: "must be greater than zero",
            });
        }
        if openai_transcription_timeout.is_zero() {
            return Err(ConfigError::OutOfRange {
                name: "OPENAI_TRANSCRIPTION_TIMEOUT_SECONDS",
                requirement: "must be greater than zero",
            });
        }

        Ok(Self {
            bind_address,
            service_name,
            environment,
            public_base_url,
            beta_invite_default_mode,
            testflight_public_url,
            debug,
            log_filter,
            log_format,
            readiness_timeout,
            checkout_timeout,
            database,
            auth,
            openai_api_key,
            openai_api_base,
            openai_transcription_timeout,
            integration_token_encryption_key,
            x_client_id,
            x_client_secret,
            x_oauth_redirect_uri,
            x_oauth_authorize_url,
            x_oauth_token_url,
            x_api_base_url,
            replica_id,
            application_sha,
        })
    }
}

fn value_or_default(name: &'static str, default: &'static str) -> String {
    env::var(name).unwrap_or_else(|_| default.to_owned())
}

fn optional_string(name: &'static str) -> Option<String> {
    env::var(name)
        .ok()
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty())
}

fn parse_beta_invite_mode(value: Option<String>) -> Result<BetaInviteMode, ConfigError> {
    let Some(raw) = value else {
        return Ok(BetaInviteMode::Waitlist);
    };
    BetaInviteMode::parse(&raw).ok_or(ConfigError::InvalidValue {
        name: "NEWSLY_INVITE_MODE",
        value: raw,
        expected: "waitlist or open",
    })
}

pub(crate) fn validate_testflight_public_url(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 512 || trimmed.chars().any(char::is_control) {
        return None;
    }
    let parsed = Url::parse(trimmed).ok()?;
    if parsed.scheme() != "https" || parsed.host_str() != Some("testflight.apple.com") {
        return None;
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }
    let path = parsed.path();
    if path.len() <= 1 {
        return None;
    }
    Some(parsed.to_string())
}

fn parse_testflight_public_url(value: Option<String>) -> Result<Option<String>, ConfigError> {
    let Some(raw) = value else {
        return Ok(None);
    };
    validate_testflight_public_url(&raw)
        .map(Some)
        .ok_or(ConfigError::InvalidValue {
            name: "TESTFLIGHT_PUBLIC_URL",
            value: raw,
            expected: "an https://testflight.apple.com/... invite URL",
        })
}

fn parse_https_url(name: &'static str, default: &'static str) -> Result<Url, ConfigError> {
    let value = value_or_default(name, default);
    let url: Url = value.parse().map_err(|_| ConfigError::InvalidValue {
        name,
        value: value.clone(),
        expected: "an absolute HTTPS URL",
    })?;
    if url.scheme() != "https" || url.cannot_be_a_base() {
        return Err(ConfigError::InvalidValue {
            name,
            value,
            expected: "an absolute HTTPS URL",
        });
    }
    Ok(url)
}

fn parse_http_url(name: &'static str, default: &'static str) -> Result<Url, ConfigError> {
    let value = value_or_default(name, default);
    let url: Url = value.parse().map_err(|_| ConfigError::InvalidValue {
        name,
        value: value.clone(),
        expected: "an absolute http or https URL",
    })?;
    if !matches!(url.scheme(), "http" | "https") || url.cannot_be_a_base() {
        return Err(ConfigError::InvalidValue {
            name,
            value,
            expected: "an absolute http or https URL",
        });
    }
    Ok(url)
}

fn parse_u32(name: &'static str, default: u32) -> Result<u32, ConfigError> {
    parse_number(name, default)
}

fn parse_bool(name: &'static str, default: bool) -> Result<bool, ConfigError> {
    let Ok(value) = env::var(name) else {
        return Ok(default);
    };
    match value.trim().to_ascii_lowercase().as_str() {
        "1" | "true" | "yes" | "on" => Ok(true),
        "0" | "false" | "no" | "off" => Ok(false),
        _ => Err(ConfigError::InvalidValue {
            name,
            value,
            expected: "a boolean",
        }),
    }
}

fn validate_debug_auth(environment: DeploymentEnvironment, debug: bool) -> Result<(), ConfigError> {
    if debug && environment.is_production() {
        return Err(ConfigError::InvalidValue {
            name: "DEBUG",
            value: "true".to_owned(),
            expected: "false when ENVIRONMENT is production",
        });
    }
    Ok(())
}

fn parse_public_base_url(
    environment: DeploymentEnvironment,
    configured: Option<String>,
) -> Result<Option<Url>, ConfigError> {
    let Some(raw) = configured else {
        if environment.is_production() {
            return Err(ConfigError::Missing("PUBLIC_BASE_URL"));
        }
        return Ok(None);
    };
    let parsed = Url::parse(&raw).map_err(|_| ConfigError::InvalidValue {
        name: "PUBLIC_BASE_URL",
        value: raw.clone(),
        expected: "an absolute origin URL without path, query, or credentials",
    })?;
    if parsed.host().is_none()
        || !matches!(parsed.scheme(), "http" | "https")
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.query().is_some()
        || parsed.fragment().is_some()
        || !matches!(parsed.path(), "" | "/")
        || (environment.is_production() && parsed.scheme() != "https")
    {
        return Err(ConfigError::InvalidValue {
            name: "PUBLIC_BASE_URL",
            value: raw,
            expected: if environment.is_production() {
                "an HTTPS origin URL without path, query, or credentials"
            } else {
                "an HTTP or HTTPS origin URL without path, query, or credentials"
            },
        });
    }
    Ok(Some(parsed))
}

fn parse_admin_session_lifetime(raw: Option<String>) -> Result<Duration, ConfigError> {
    let minutes = match raw {
        Some(value) => value
            .trim()
            .parse::<u64>()
            .map_err(|_| ConfigError::InvalidNumber {
                name: "ADMIN_SESSION_EXPIRE_MINUTES",
                value,
            })?,
        None => DEFAULT_ADMIN_SESSION_EXPIRE_MINUTES,
    };
    if minutes == 0 {
        return Err(ConfigError::OutOfRange {
            name: "ADMIN_SESSION_EXPIRE_MINUTES",
            requirement: "must be at least 1 minute",
        });
    }
    Ok(Duration::from_secs(minutes.saturating_mul(60)))
}

fn parse_u64(name: &'static str, default: u64) -> Result<u64, ConfigError> {
    parse_number(name, default)
}

fn parse_number<T>(name: &'static str, default: T) -> Result<T, ConfigError>
where
    T: std::str::FromStr,
{
    match env::var(name) {
        Ok(value) => value
            .parse()
            .map_err(|_| ConfigError::InvalidNumber { name, value }),
        Err(_) => Ok(default),
    }
}

fn parse_string_list(
    name: &'static str,
    default: &'static str,
) -> Result<Vec<String>, ConfigError> {
    let value = env::var(name).unwrap_or_else(|_| default.to_owned());
    let trimmed = value.trim();
    if trimmed.starts_with('[') {
        let values: Vec<serde_json::Value> =
            serde_json::from_str(trimmed).map_err(|_| ConfigError::InvalidValue {
                name,
                value: value.clone(),
                expected: "a comma-separated list or JSON string list",
            })?;
        let mut parsed = Vec::with_capacity(values.len());
        for item in values {
            let Some(item) = item.as_str() else {
                return Err(ConfigError::InvalidValue {
                    name,
                    value,
                    expected: "a comma-separated list or JSON string list",
                });
            };
            let item = item.trim();
            if !item.is_empty() {
                parsed.push(item.to_owned());
            }
        }
        return Ok(parsed);
    }
    Ok(trimmed
        .split(',')
        .map(str::trim)
        .filter(|item| !item.is_empty())
        .map(str::to_owned)
        .collect())
}

#[derive(Debug, Error)]
pub enum ConfigError {
    #[error("required environment variable {0} is missing")]
    Missing(&'static str),
    #[error("{name} is not a valid socket address")]
    InvalidSocketAddress {
        name: &'static str,
        #[source]
        source: std::net::AddrParseError,
    },
    #[error("{name} must be a number, got {value:?}")]
    InvalidNumber { name: &'static str, value: String },
    #[error("invalid {name} value {value:?}; expected {expected}")]
    InvalidValue {
        name: &'static str,
        value: String,
        expected: &'static str,
    },
    #[error("{name} {requirement}")]
    OutOfRange {
        name: &'static str,
        requirement: &'static str,
    },
    #[error(transparent)]
    Auth(#[from] AuthConfigError),
    #[error(transparent)]
    OwnershipIdentity(#[from] newsly_domain::InvalidOwnershipValue),
}

#[cfg(test)]
mod tests {
    use super::{DeploymentEnvironment, validate_debug_auth};

    #[test]
    fn deployment_environment_is_explicit_and_fail_closed() {
        assert_eq!(
            DeploymentEnvironment::parse("development").expect("development parses"),
            DeploymentEnvironment::Development
        );
        assert_eq!(
            DeploymentEnvironment::parse("production").expect("production parses"),
            DeploymentEnvironment::Production
        );
        assert!(DeploymentEnvironment::parse("preview").is_err());
    }

    #[test]
    fn only_remote_environments_require_secure_cookies() {
        assert!(!DeploymentEnvironment::Local.requires_secure_cookies());
        assert!(!DeploymentEnvironment::Development.requires_secure_cookies());
        assert!(!DeploymentEnvironment::Test.requires_secure_cookies());
        assert!(DeploymentEnvironment::Staging.requires_secure_cookies());
        assert!(DeploymentEnvironment::Production.requires_secure_cookies());
    }

    #[test]
    fn production_rejects_debug_auth() {
        assert!(validate_debug_auth(DeploymentEnvironment::Production, true).is_err());
        assert!(validate_debug_auth(DeploymentEnvironment::Production, false).is_ok());
        assert!(validate_debug_auth(DeploymentEnvironment::Development, true).is_ok());
    }

    #[test]
    fn public_base_url_is_validated_at_startup() {
        assert!(super::parse_public_base_url(DeploymentEnvironment::Production, None).is_err());
        assert!(
            super::parse_public_base_url(
                DeploymentEnvironment::Production,
                Some("http://news.example.com".to_owned())
            )
            .is_err()
        );
        assert!(
            super::parse_public_base_url(
                DeploymentEnvironment::Production,
                Some("https://news.example.com/extra".to_owned())
            )
            .is_err()
        );
        assert_eq!(
            super::parse_public_base_url(
                DeploymentEnvironment::Production,
                Some("https://news.example.com".to_owned())
            )
            .unwrap()
            .unwrap()
            .as_str(),
            "https://news.example.com/"
        );
        assert!(
            super::parse_public_base_url(DeploymentEnvironment::Development, None)
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn beta_invite_env_config_validates_unset_default_and_unknown_values() {
        assert_eq!(
            super::parse_beta_invite_mode(None).unwrap(),
            newsly_db::BetaInviteMode::Waitlist
        );
        assert_eq!(
            super::parse_beta_invite_mode(Some("open".to_owned())).unwrap(),
            newsly_db::BetaInviteMode::Open
        );
        assert!(super::parse_beta_invite_mode(Some("invalid".to_owned())).is_err());

        assert_eq!(super::parse_testflight_public_url(None).unwrap(), None);
        assert_eq!(
            super::parse_testflight_public_url(Some(
                "https://testflight.apple.com/join/AbCdEf12".to_owned()
            ))
            .unwrap()
            .as_deref(),
            Some("https://testflight.apple.com/join/AbCdEf12")
        );
        assert!(
            super::parse_testflight_public_url(Some(
                "http://testflight.apple.com/join/x".to_owned()
            ))
            .is_err()
        );
        assert!(
            super::parse_testflight_public_url(Some("https://example.com/join/x".to_owned()))
                .is_err()
        );
        assert!(
            super::parse_testflight_public_url(Some("javascript:alert(1)".to_owned())).is_err()
        );
    }

    #[test]
    fn admin_session_lifetime_defaults_to_twelve_hours_and_validates_overrides() {
        assert_eq!(
            super::parse_admin_session_lifetime(None).unwrap(),
            std::time::Duration::from_secs(12 * 60 * 60)
        );
        assert_eq!(
            super::parse_admin_session_lifetime(Some("90".to_owned())).unwrap(),
            std::time::Duration::from_secs(90 * 60)
        );
        assert!(super::parse_admin_session_lifetime(Some("0".to_owned())).is_err());
        assert!(super::parse_admin_session_lifetime(Some("nope".to_owned())).is_err());
    }
}
