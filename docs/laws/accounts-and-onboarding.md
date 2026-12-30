# Accounts and Onboarding Laws

A1. Private product data belongs to the authenticated user. Matching numeric IDs never grant cross-user access, and device caches are cleared when the account changes.

A2. Apple sign-in is the production identity boundary. Account email comes only from Apple's verified identity token, while the user's name comes from Apple's one-time client payload. When a client supplies a sign-in nonce, the server binds the identity token to that nonce; the nonce becomes mandatory only after the installed-client migration window closes. Debug users require an explicit non-production server flag.

A3. Refresh tokens rotate once. A consumed token cannot mint another session; for a short bounded window, repeating the same recorded rotation attempt may retrieve the one already-issued replacement. Expired replay payloads and consumed-token records are retired by bounded recurring maintenance, with a one-minute safety margin before deleting token records.

A4. Account deletion requires fresh authorization and deactivates the account only after durable cleanup work has been accepted. Cleanup removes all account-owned state, including user identity and request data from every persisted metadata namespace, diagnostic attempts, cooldowns, and CLI-link approvals with their device names and unclaimed secrets.

A5. API keys are hashed and revocable; provider tokens and user-managed model keys are encrypted and revocable. Secrets never enter logs. A newly minted API key may be returned once. CLI-link approval holds that one-time key only until claim or session expiry; expired unclaimed keys are revoked and cleared, while claimed keys remain valid. Abandoned sessions are retired in bounded recurring cleanup.

A6. Personalized onboarding suggestions are server-owned proposals with stable IDs scoped to one authenticated user's discovery run. They remain proposals until that user confirms their IDs.

A7. Personalized completion names the completed discovery run and selected persisted suggestion IDs; it never echoes source URLs, subreddit names, or inferred profile text. The server derives canonical source data, revalidates run ownership and every selected ID in the final transaction, saves the full selection atomically, and queues the initial source work. The explicit non-personalized path has no discovery run and cannot select discovered suggestions.

A8. Onboarding failures never leave half-applied selections or report false completion. Progress from independent successful sources remains durable.

A9. Onboarding leads into the real Briefing, where usable sources and categories may appear incrementally.

A10. Product preferences travel with the account, while purely visual preferences may remain on the device.

A11. A cached authenticated shell may be shown only for the identity bound to the stored credentials. Transient validation failure preserves that matching shell; only definitive credential rejection transitions it to signed out.

A12. A credential publication binds one complete access/refresh pair to one user and generation. Legacy loose credentials must be server-validated before they can establish cached identity, a stale plaintext mirror cannot resurrect credentials after the bound record exists, and an interrupted one-leg publication cannot be treated as or overwritten by an atomic pair. The App Group plaintext token mirror exists only for Share Extension compatibility during the shared-Keychain migration window and is retired once all supported installed builds read credentials exclusively from the shared Keychain access group.

A13. Completing a discovery run never schedules that discovery again. Later source expansion belongs to the separate durable feed-discovery workflow.

A14. Onboarding guidance never obscures or intercepts actionable controls. The welcome presents the complete interactive ring and Buddy until Personalize or Skip for now is tapped, then transitions to the small upper-left guide for the remaining flow. The guide holds its own place beside the step progress and never covers step content; progress is shown only once a start has been chosen. Left alone, the sculpture turns slowly, a full turn about every 20 seconds, slowing as Buddy faces the reader. Dragging turns the sculpture with bounded displacement; releasing adds damped momentum and returns it toward center and its slow turn. Advancing never waits on animation. Resumed flows start with the small guide, and loading states use the centered Buddy indicator. Reduced Motion presents a settled static logo without ambient, inertial, or docking motion.

A15. The signed-out landing presents the complete slate ring and Buddy as an interactive matte 3D sculpture, on transparency so it sits on the surface rather than in a field of its own, with no glow behind it. It stays on screen while a sign-in started there is in progress, with progress shown on the sign-in button. Sign-in stays immediately available; interaction is confined to the logo stage. Reduced Motion uses the settled static brand mark. Decorative motion stops while the app is inactive and is released when the screen leaves. The icon's own square field is reserved for places that are showing the app icon as an icon. The standalone Buddy is reserved for in-flow guidance and loading feedback.

A16. The signed-out landing offers sign-in and nothing else. Legal and support destinations, and the disclosure that external AI services process submitted content, live in Settings, which must keep reachable links to the privacy policy, terms and support.

A17. While the session is restored at launch, the ring paints itself in one stroke, the Buddy settles into it, and the landing's wordmark and tagline follow, on the launch surface colour so the system launch screen hands over without a flash. The intro never delays whatever screen is ready next. Startup views that replace one another continue a single intro rather than restarting it, and a later loading pass, such as after sign-in, shows the settled mark. Reduced Motion presents the settled mark.

A18. Personalized discovery proposes only sources it has grounded: newsletters and podcasts as feeds that validate (podcast feeds must carry audio), and subreddits as real, public, established communities. Each category covers the user's stated topics where sources exist; a category that ends empty is explained in logs, never silently. When the user names no specific subjects, suggestions favor broadly trusted general news over niche or meta-journalism sources.

Discovery preserves the user's language and source-format preferences. Explicit language requests take precedence; otherwise the narration's language guides selection. Publisher descriptions and recent episode titles can establish a likely fit, while a feed's language tag alone is insufficient. Unknown or mixed evidence does not justify exclusion by itself, and suggestions do not claim verified spoken language without supporting evidence.
