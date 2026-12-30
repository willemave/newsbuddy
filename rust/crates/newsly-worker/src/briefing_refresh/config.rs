use std::env;

use newsly_db::BriefingRefreshConfig;
use thiserror::Error;

const DEFAULT_MASTHEAD_TITLE: &str = "The Unread Times";
pub(super) const MAX_COMPOSE_ATTEMPTS: usize = 3;

#[derive(Debug, Clone, PartialEq)]
pub struct BriefingRefreshWorkerConfig {
    pub repository: BriefingRefreshConfig,
    pub compose_parallelism: usize,
    pub embedding_batch_size: usize,
    pub event_similarity: f64,
}

impl BriefingRefreshWorkerConfig {
    pub fn from_env() -> Result<Self, BriefingRefreshWorkerConfigError> {
        let config = Self {
            repository: BriefingRefreshConfig {
                masthead_title: env::var("BRIEFING_MASTHEAD_TITLE")
                    .unwrap_or_else(|_| DEFAULT_MASTHEAD_TITLE.to_owned()),
                window_min: parse_usize("BRIEFING_WINDOW_MIN", 3)?,
                news_window_max: parse_usize("BRIEFING_NEWS_WINDOW_MAX", 4)?,
                new_lens_min_items: parse_usize("BRIEFING_NEW_LENS_MIN_ITEMS", 3)?,
                pending_max_age_seconds: parse_i64("BRIEFING_PENDING_MAX_AGE_SECONDS", 1_500)?,
                story_group_coalesce_seconds: parse_i64(
                    "BRIEFING_STORY_GROUP_COALESCE_SECONDS",
                    120,
                )?,
                max_news_lenses: parse_usize("BRIEFING_MAX_NEWS_LENSES", 10)?,
                category_cluster_similarity: parse_f64(
                    "BRIEFING_CATEGORY_CLUSTER_SIMILARITY",
                    0.62,
                )?,
                centroid_max_weight: parse_i32("BRIEFING_CENTROID_MAX_WEIGHT", 32)?,
                sweep_seconds: parse_i64("BRIEFING_SWEEP_SECONDS", 300)?,
                lens_idle_days: parse_i64("BRIEFING_LENS_IDLE_DAYS", 7)?,
            },
            compose_parallelism: bounded_compose_parallelism(parse_usize(
                "BRIEFING_COMPOSE_PARALLELISM",
                6,
            )?)?,
            embedding_batch_size: parse_usize("BRIEFING_CATEGORY_EMBEDDING_BATCH_SIZE", 32)?,
            event_similarity: parse_f64("BRIEFING_NEWS_EVENT_SIMILARITY", 0.78)?,
        };
        config.validate()?;
        Ok(config)
    }

    pub fn validate(&self) -> Result<(), BriefingRefreshWorkerConfigError> {
        self.repository
            .validate()
            .map_err(|_| BriefingRefreshWorkerConfigError::Range("Briefing repository settings"))?;
        if !(1..=6).contains(&self.compose_parallelism) {
            return Err(BriefingRefreshWorkerConfigError::Range(
                "BRIEFING_COMPOSE_PARALLELISM",
            ));
        }
        if !(1..=128).contains(&self.embedding_batch_size) {
            return Err(BriefingRefreshWorkerConfigError::Range(
                "BRIEFING_CATEGORY_EMBEDDING_BATCH_SIZE",
            ));
        }
        if !(0.0..=1.0).contains(&self.event_similarity) || !self.event_similarity.is_finite() {
            return Err(BriefingRefreshWorkerConfigError::Range(
                "BRIEFING_NEWS_EVENT_SIMILARITY",
            ));
        }
        Ok(())
    }
}

fn bounded_compose_parallelism(
    requested: usize,
) -> Result<usize, BriefingRefreshWorkerConfigError> {
    // Existing installations may retain the previous 12-call setting. Keep that
    // configuration startable while enforcing the two-consumer total of 12.
    if !(1..=16).contains(&requested) {
        return Err(BriefingRefreshWorkerConfigError::Range(
            "BRIEFING_COMPOSE_PARALLELISM",
        ));
    }
    if requested > 6 {
        tracing::warn!(
            requested,
            effective = 6,
            code = "briefing_compose_parallelism_capped",
            "Capping legacy Briefing composition concurrency for two consumers"
        );
    }
    Ok(requested.min(6))
}

fn parse_usize(
    name: &'static str,
    default: usize,
) -> Result<usize, BriefingRefreshWorkerConfigError> {
    env::var(name).map_or(Ok(default), |value| {
        value
            .parse::<usize>()
            .map_err(|_| BriefingRefreshWorkerConfigError::Invalid { name, value })
    })
}

fn parse_i64(name: &'static str, default: i64) -> Result<i64, BriefingRefreshWorkerConfigError> {
    env::var(name).map_or(Ok(default), |value| {
        value
            .parse::<i64>()
            .map_err(|_| BriefingRefreshWorkerConfigError::Invalid { name, value })
    })
}

fn parse_i32(name: &'static str, default: i32) -> Result<i32, BriefingRefreshWorkerConfigError> {
    env::var(name).map_or(Ok(default), |value| {
        value
            .parse::<i32>()
            .map_err(|_| BriefingRefreshWorkerConfigError::Invalid { name, value })
    })
}

fn parse_f64(name: &'static str, default: f64) -> Result<f64, BriefingRefreshWorkerConfigError> {
    env::var(name).map_or(Ok(default), |value| {
        value
            .parse::<f64>()
            .map_err(|_| BriefingRefreshWorkerConfigError::Invalid { name, value })
    })
}

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum BriefingRefreshWorkerConfigError {
    #[error("{name} has invalid numeric value {value:?}")]
    Invalid { name: &'static str, value: String },
    #[error("{0} is outside its supported range")]
    Range(&'static str),
}

#[cfg(test)]
mod tests {
    use super::*;

    fn valid_config() -> BriefingRefreshWorkerConfig {
        BriefingRefreshWorkerConfig {
            repository: BriefingRefreshConfig {
                masthead_title: DEFAULT_MASTHEAD_TITLE.to_owned(),
                window_min: 3,
                news_window_max: 4,
                new_lens_min_items: 3,
                pending_max_age_seconds: 1_500,
                story_group_coalesce_seconds: 120,
                max_news_lenses: 10,
                category_cluster_similarity: 0.62,
                centroid_max_weight: 32,
                sweep_seconds: 3_600,
                lens_idle_days: 7,
            },
            compose_parallelism: 6,
            embedding_batch_size: 32,
            event_similarity: 0.78,
        }
    }

    #[test]
    fn minimum_membership_must_fit_the_naming_sample() {
        let mut config = valid_config();
        config.repository.new_lens_min_items = newsly_domain::NEWS_NAMING_SAMPLE_SIZE;
        config.validate().unwrap();
        config.repository.new_lens_min_items += 1;
        assert!(config.validate().is_err());
    }

    #[test]
    fn legacy_compose_configuration_is_capped_without_disabling_workers() {
        for requested in 1..=16 {
            assert_eq!(
                bounded_compose_parallelism(requested).unwrap(),
                requested.min(6)
            );
        }
        assert!(bounded_compose_parallelism(0).is_err());
        assert!(bounded_compose_parallelism(17).is_err());
    }

    #[test]
    fn accepts_six_calls_and_rejects_larger_per_refresh_budget() {
        let mut config = valid_config();
        assert!(config.validate().is_ok());
        config.compose_parallelism = 7;
        assert!(config.validate().is_err());
    }

    #[test]
    fn rejects_unbounded_parallelism_and_similarity() {
        let mut config = valid_config();
        config.compose_parallelism = 0;
        assert!(config.validate().is_err());
        config.compose_parallelism = 1;
        config.event_similarity = f64::NAN;
        assert!(config.validate().is_err());
    }
}
