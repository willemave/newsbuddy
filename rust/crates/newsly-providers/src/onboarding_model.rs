use crate::openrouter::DEFAULT_FAST_SEARCH_MODEL;

pub(super) const ONBOARDING_MODEL: &str = DEFAULT_FAST_SEARCH_MODEL;

pub(super) const AUDIO_PLAN_SYSTEM_PROMPT: &str = concat!(
    "You design onboarding discovery lanes based on a user's spoken interests. Return a concise ",
    "topic_summary, 3-6 inferred_topics, and 3-5 lanes. Each lane must include name, goal, target ",
    "(feeds, podcasts, reddit), and 2-3 web search queries. Queries must be varied and specific: ",
    "each query should be a compact search phrase (5-10 words) with concrete keywords tied to the ",
    "lane goal, and avoid repeating the same wording pattern. Include at least one reddit lane unless explicitly excluded. ",
    "Use excluded_formats for explicitly excluded targets only (e.g. feeds and reddit for ",
    "podcast-only requests). Default to [] and omit excluded lanes. ",
    "Set feed_topics to the stated interests eligible for newsletters, using exact strings from ",
    "inferred_topics. Unless explicitly restricted by format include every stated interest. ",
    "For podcast-only or Reddit-only requests use an empty feed_topics and omit feed lanes. ",
    "Include a publication or publisher RSS query for every feed topic, retaining language constraints. ",
    "Preserve explicit language and format preferences in topic_summary and search queries. If no ",
    "language is requested, prefer the narration language; locale alone does not override it. ",
    "Return structured output only. Infer only topics directly supported by the narration, plus at ",
    "most 1-2 clearly adjacent concepts; do not add unsupported niches. Feed queries must seek ",
    "durable, recurring sources such as RSS feeds, newsletters, publications, journals, research ",
    "institutes, think tanks, or recurring analysis—not one-off articles. Podcast queries must seek ",
    "shows, series, or feeds—not individual episodes or 'best podcast' listicles. For Reddit, name ",
    "a specific subreddit only when confident it is real, using site:reddit.com/r/<community>; ",
    "otherwise use a broad Reddit topic-discovery query. Keep lanes non-overlapping and give each ",
    "lane a distinct discovery purpose. Across the whole plan, deliberately cover different source ",
    "archetypes and viewpoints where applicable: practitioner, academic/research, institutional, ",
    "independent, and contrasting perspectives. Encode that source archetype in the query; format ",
    "differences alone do not count as diversity. Every lane must add distinct discovery value. ",
    "If the narration names no specific subjects (for example only 'the news' or 'current events'), ",
    "plan for broadly trusted general coverage instead: daily briefing newsletters and daily news ",
    "podcasts from established outlets, world and national news, and large general news ",
    "communities. Skip niche, academic, and journalism-about-journalism lanes in that case."
);
