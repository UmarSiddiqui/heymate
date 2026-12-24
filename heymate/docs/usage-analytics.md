# Usage analytics

Analytics needs a public PostHog project token in the build. Without one nothing is sent and the Settings toggle is disabled.

## Who shares, and when it starts

| Install | What happens |
| --- | --- |
| New, outside Europe | On by default. The welcome tour's first screen shows the switch already on. It takes effect when the person leaves that screen (Let's go, Start without waiting, or Skip tour). |
| New, in the EU, EEA, UK or Switzerland | The same row asks, with two equal buttons and neither picked. Moving on without answering means off. |
| Finished the tour before this rule | Unchanged. Off stays off. |
| Already chose, either way | Unchanged. |

Nothing is sent, and no install ID is created, before that first screen is behind the person. Closing the window there settles nothing, and events from before are never replayed. `AnalyticsConsentRegion` decides from the Mac's region and time zone; either one pointing to Europe is enough, an unknown region asks, and neither value is sent.

The stored preference (`heymate.analytics.optIn.v1`) is absent until there is an answer. `UsageAnalytics.hasMadeChoice` reads that, so an absent value and an explicit no are different. People who never answered get one prompt under the chat composer after HeyMate answers their first own question (`AnalyticsConsentNudge.swift`); either button retires it. Settings → Privacy & Data controls the same preference.

Opt-out cancels requests, drops the memory-only queue, and removes the random install ID; opting in again creates a new ID. Already received events cannot be recalled. Erase HeyMate data also turns analytics off.

The privacy page (`website/privacy.html#usage-analytics`), `website/index.md`, the README and the text on the first screen all describe this. Change them together, and deploy the website with the release that changes the behavior.

## Release configuration

Connected project: [HeyMate, PostHog US](https://us.posthog.com/project/684464). GitHub repository variables `POSTHOG_API_KEY` and `POSTHOG_HOST` are configured. No billing or card was added. The project discards client IP addresses (`anonymize_ips`, on since 2026-12-24); events received earlier can still carry one.

Create a free PostHog project (no credit card), then set GitHub repository variables `POSTHOG_API_KEY` to its **public project token** and `POSTHOG_HOST` to `https://us.i.posthog.com` or `https://eu.i.posthog.com`. Never use a personal/secret API key. `release_local.sh` and the release workflow embed these in Info.plist, and both stop if the key is missing or the built app does not carry it. Local builds can supply the same Xcode build settings.

Do not enable billing. PostHog's published free allowance is 1M analytics events/month; without a card usage stops at the allowance. Confirm the account's limits before launch.

## Dashboards: HeyMate usage & retention

- [Usage](https://us.posthog.com/project/684464/dashboard/2252562)
- [Retention](https://us.posthog.com/project/684464/dashboard/2252570)

Saved reports use `is_test is not set`: production events omit this property, while synthetic tests set `is_test = true`. Setup verification events use this flag and `app_version = setup-test`; they are not real users.

Saved charts count unique distinct IDs, not total event counts. Usage includes daily and weekly active installs plus weekly retention; Retention includes weekly and daily (Day 1 through Day 30) first-ever activation cohorts.

Existing saved metric definitions (unchanged by the property addition below):

- Daily active installs: `active_use`, unique users, daily.
- Weekly active installs: `active_use`, unique users, weekly.
- Activation: first-ever `value_received`. New events represent successful AI responses. Historical cohorts may include shelf saves from older app versions; filter `source_event = ai_response_received` for AI-only activation.
- Retention: first-ever `value_received` as the cohort event; `active_use` as the return event. Show day 1, day 7, day 30 and weekly cohorts.

Optional future charts (not created during initial setup): activation funnel `active_use` → `value_received` by `app_version`, and conversational reliability `response_error` versus `ai_response_received`.

`active_use` accompanies message events and deliberate notch clicks. Its `source_event` property separates these actions. Launches, hover, idle timers, provider quota polls, and background update checks do not themselves count. Internal routine and handoff sends also reach the message event; they must be excluded with `interaction_origin = user` for human-use reports. `value_received` accompanies nonempty AI replies; routine replies are excluded by the existing call site, but onboarding, handoffs and automatic continuations can produce replies. A received reply is not proof of a correct answer or a completed user task. Shelf-save events are no longer emitted, but remain in historical data. Events carry `app_version`, `analytics_schema: 1`, timestamps and bounded metadata; they never carry message content. Anonymous events set `$process_person_profile: false` and `$geoip_disable: true`. The GeoIP flag does not stop PostHog storing an IP address; the project's IP discard setting does.

## Onboarding

- `onboarding_started`: a first run left the first screen. Once per install ID, so a tour resumed after a relaunch is not counted again.
- `onboarding_step_viewed`: `step` and `is_replay`. A new install never reports the first step (`voice`), because it is seen before analytics starts.
- `onboarding_skipped`: `step` where Skip was pressed, and `is_replay`.
- `onboarding_completed`: the last step was finished. Never sent on Skip. Carries `is_replay`.
- `onboarding_replayed`: the tour was started again from Settings.

First-run funnel: `onboarding_started`, `onboarding_step_viewed` by `step`, `onboarding_completed`, with `is_replay = false` on the last two. `onboarding_video_completed` is retired. It also fired on Skip, so don't use the old events as completions.

## Permissions

`permission_granted` (`accessibility`, `screen_recording`, `microphone`, `screen_content`) and `all_permissions_granted` are sent once per install ID. Before this they were sent again at most launches, so older counts are inflated; count unique installs there. A permission taken away and granted again is not reported twice.

## Features

`feature_used` has one property of its own, `feature`, from a fixed list in `HeyMateAnalytics.Feature`:

| Value | Sent when |
| --- | --- |
| `dictation` | dictated text landed in another app |
| `visual_answer` | a chat answer contained a reel that can be drawn |
| `hands_free` | a hands-free talk turn started |
| `idea_approved`, `idea_adjusted`, `idea_skipped`, `idea_scheduled` | the person decided on a suggestion in Today |
| `routine_created` | a routine was saved, including copied and imported ones |
| `mate_created` | a mate was saved; `interaction_origin = onboarding` for the tour's own |
| `connector_connected` | a connection was made by hand, not restored at launch |
| `file_shelved` | files were dropped on the notch shelf (once per drop) |

Names of connectors, files, mates and ideas are never sent. `feature_used` does not count as `active_use`, so the saved metrics above keep their meaning. Drawing on screen is already covered by `element_pointed`.

## Interaction classifications

Two enum-backed properties accompany every event. Events from before they were added are not backfilled.

`interaction_origin` values:

- `user`: a direct user interaction, including typed messages, push-to-talk/hands-free input, deliberate notch opens, and drawing/model buttons.
- `onboarding`: tour events and practice requests, including replays and the first-task composer in the tour.
- `routine`: scheduled routine sends.
- `handoff`: delegated mate sends.
- `automatic`: app launch, permissions seen as granted, or automatic walkthrough continuations. A grant is noticed by polling; it can be older than the event.
- `local_control`: requests through the local control interface and its drawing playback.
- `unknown`: an interaction whose originating path was not classified. Never treat this as human use by default.

`input_mode` values:

- `voice`: a Talk transcript or push-to-talk/hands-free start/release. Starting the mic does not prove a message was submitted.
- `typed`: the text composer, including silent-mode text in the notch and the typed tour first-task request. This describes the entry path, not whether every character was physically typed; pasted text and regenerated messages use that same path.
- `none`: no voice/text input applies, for example launch, a notch/button click, routine, handoff or automatic continuation.
- `unknown`: input mode cannot be established from the originating path. Never derive typed usage by subtracting voice starts from all messages.

Message/reply/error/pointing events inherit the context captured for their response task, including after awaits and in child tasks. Concurrent chats keep separate contexts. A steering message has its own message context, but the eventual reply retains the context that initiated its response turn; these properties do not create per-message outcome correlation. Derived `active_use` and `value_received` events copy the base event's classifications without adding another event. Lifecycle and tour events retain their own classifications rather than inheriting a response's context.

Approved reporting definitions, for later report work (no saved charts changed here):

- Activation: first recorded non-tutorial AI reply, using `value_received` with `source_event = ai_response_received` and `interaction_origin = user`.
- Engagement: another qualifying reply on a different UTC calendar day.
- Retention: weekly meaningful use is primary; Day 1/7/30 support it. Use human message activity (`active_use`, `source_event = user_message_sent`, `interaction_origin = user`) as the meaningful-use return event; show deliberate notch use separately. Read mature cohorts only.
- Voice versus typed chat: break qualifying messages and replies down by `input_mode = voice` or `typed`; keep `none` and `unknown` separate. Do not interpret installation-level conversion as exact per-turn success.

Use `is_test is not set` and the app event allowlist, excluding `app_version = setup-test` and internal `$scout_report_emitted` events. New classification filters intentionally omit legacy events with missing properties; do not silently mix legacy and classified denominators. Version comparisons must preserve that coverage boundary. They do not establish that a displayed answer solved the user's task.

## Interpretation and limitations

Counts cover installations that share, not all people, and European installs are underrepresented because they are asked first. Multiple Macs and identity resets can count separately. Existing users can turn sharing on in Privacy & Data. No retrospective data is uploaded. Events retry with backoff in a bounded memory-only queue (100 events); offline app exits or overflow can lose events. This tradeoff avoids leaving analytics history on disk. No SDK autocapture, screen recording, or fingerprinting is started.

If using the free single-project plan, flag synthetic events `is_test: true` and exclude them as above. A dedicated test project is preferable when available. Validate the app flow: fresh install (no traffic on the first screen), continue and send a successful message, relaunch and send again (same distinct ID), turn sharing off (no new sends), then on again (new ID). Build tests use an injected transport and never send production events.

Run `bash script/test_usage_analytics.sh` from `heymate/` to exercise the production analytics code with disposable defaults and injected transport, without launching the app or sending production events. Tests cover the first-run default, the regions that are asked, installs that stay off, once-per-install events, consent and identity behavior, base/derived event counts, every bounded context value, unknown fallbacks, overlapping response tasks, child-task context and content exclusion. `./scripts/typecheck.sh --tests` checks full app/test integration in scratch DerivedData without installing or launching its output.

Sources: https://posthog.com/docs/api/capture and https://posthog.com/docs/product-analytics/retention

## MCP tool calls

While sharing is on and the build carries a public project token, HeyMate writes `mcp-analytics.json` beside its MCP server script (`HeyMateMCPServer.syncAnalyticsConfiguration`, re-run on every consent change) and removes it otherwise. The script re-reads the file on each call and sends one PostHog `$mcp_tool_call` per call to a built-in `heymate_*` tool: tool name and description, error flag, duration, MCP client name/version and protocol version, a 30-minute session ID used as the distinct ID, `$process_person_profile: false` and `$geoip_disable: true`. It never sends arguments, results or agent text, and proxied connector tools are not reported.
