# Content and Reading Laws

C1. Every incoming URL is validated, canonicalized, and deduplicated before product state is created. Unsupported or unsafe schemes create nothing.

C2. Repeating a submission reuses existing content and active work unless new user input requires additional processing.

C3. A user may read an item only through their visible inbox, saved library, owned source stream, or an explicitly shared global stream.

C4. Short-form news and long-form content keep distinct identities even when they describe the same story.

C5. A readable summary makes long-form content usable. Article and podcast artwork must finish before that content can enter Briefing; other enrichment cannot hide it.

C6. Fast Reads use canonical titles and publication time, suppress duplicates, and respect user visibility. Converting one to an article preserves attribution and saves the article to Knowledge.

C7. Read state and Knowledge state are per-user, independent, and idempotent unless an explicit action changes both.

C8. Saved items remain readable after they leave the inbox.

C9. Recently Read reflects the user's own read events.

C10. Search returns only user-visible material and remains useful when an optional external source fails.

C11. Discussions, links, images, and other enrichment may improve an item without changing its canonical identity.

C12. Processing state remains truthful, and every displayed item retains enough provenance to trace its origin.

C13. Lifecycle cancellation is not a content failure. A backgrounded read resumes or revalidates when its still-visible route becomes active; readable content remains visible while automatic revalidation is in flight or fails transiently, and a result from a suspended or replaced request generation never publishes.

C14. Submission status has one canonical discriminated result whose kind scopes its fields to content, feed subscription, Learning Deck, or no action. During the installed-client compatibility window, every legacy top-level mirror must agree with that result; mirrors may be removed only after operation and client-version telemetry satisfies the declared retirement window.

C15. An agent-initiated feed subscription—Share Add Feed, a feed-valued Add to Briefing action, or Chat—is applied only after the host has fetched and parsed the exact RSS or Atom URL outside the finalization transaction. Its applied result identifies the active subscription config and the validated feed format; a created or reactivated subscription and its initial backfill become durable atomically, while an invalid feed fails without an applied action. The host derives podcast treatment from parsed audio entries and Substack treatment from the effective host rather than trusting a model label.

C16. Content submission and feed subscription are separate commands. Content submission never mutates a scraper config; legacy requests that set `subscribe_to_feed` are rejected before persistence and callers must use the canonical scraper-subscription or Share Add Feed boundary.

C17. Generated long-form artwork keeps its focal subject and story-bearing detail inside the central upper mobile-safe region, carries visual interest across the full frame, and leaves the lower title-overlay region nonessential so detail-page presentation remains compelling across phone crops. Podcast artwork conveys a substantive idea from the episode through a single grounded moment with a visible action and consequence.

C19. Typed article and podcast detail exposes one complete canonical artifact, with its duplicate optional carriers null and duplicate arrays empty while retaining all public top-level keys. Compact list previews remain available, and legacy summary and news representations retain their existing behavior.

C20. Dedicated source-body responses preserve the complete stored article or transcript, including its ending. Full-content sharing must not silently substitute a rendering excerpt for that source.

C21. X Note Tweet links use the provider's expanded entity destination when available. A lone trusted `t.co` link in Note Tweet text may be resolved to its final non-X HTTP(S) destination; ambiguous or still-X links remain part of the post instead of being promoted as an article target.

C22. Article, podcast, and news detail offer one reading entry point, which opens a single reading surface. When stored article or transcript text exists, the surface opens on that text, and its top trailing control switches in place between the text and the original page, preserving each one's position. When no text exists, it opens on the original page. Learning Deck creation for the item is available from the surface in either mode. An original-page loading failure remains visible with an in-place retry action. Detail shows no separate Safari or web action. Article and podcast detail also offer Learning Deck creation directly from the action bar.

C23. Editorial classification does not restrict otherwise authorized source access, search, Knowledge, or image readiness. Personal News exclusion affects upcoming Briefing admission only. Installed clients continue receiving the legacy nullable classification key as null until their decoding requirement is retired.

C24. Article and podcast reader headlines prefer the stored summary title, then its feed-preview title, then the original source title. Content reading and Knowledge lists, detail, Briefing headlines and composition, chat context, and newly prepared audio reader headlines share that order. Submission and feed-history status retain their source titles. Original titles remain available as provenance. New generated headlines are concise, faithful to the work, and omit publisher/show branding, newsletter prefixes, episode numbers, durations, guest credentials, and promotional clutter while retaining meaningful names and qualifiers; their main and feed-preview titles agree. Reading older content does not regenerate its summary or rewrite historical audio snapshots.

C25. On a closed foldable whose status bar and camera form a column at the trailing edge, a news, article, or podcast detail stacks its back button and content actions in that column instead of in a row beneath the title. Phones and the open display keep the row. The hero art and page background run under that column to the screen edge while the title and text stay clear of it. No detail draws a fade or blur at the top of the screen.
