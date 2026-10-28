# Implementation status

## Current increment

Development implementation with usable CalDAV account connection and foreground sync.
No milestone is declared complete and the public MVP is not ready.

Launcher branding now uses a monochrome calendar with three event blocks, with
an editable SVG and regeneration script in `tool/generate_icons.py`. Android
includes density-specific PNGs, adaptive icons and a themed monochrome layer;
iOS includes opaque RGB PNGs for every entry in its asset catalog. All 24 catalog
entries/density assets passed dimension checks and the Android XML parses.
Android `aapt2` compiled the complete resource directory, and regenerating the
25 generated files produced identical bytes. `tool/check.sh` passed again on
2026-10-28: 245 unit/widget tests, 8 host-zone executions, 5 Python generator
tests, clean analysis/format/boundaries (`.tools/icon-check-full.log`).
An arm64 Android profile APK also built successfully with the new icons
(`.tools/icon-android-build.log`); this is a development build, not a release.
The opt-in Baïkal integration suite was not rerun for this branding change.
Launcher appearance on physical devices and iOS compilation remain unverified.

Implemented: modular workspace; immutable temporal/domain values; SQLite local
CRUD with revisions, FTS5 and transactional outbox scaffolding; native-document local
backup/restore UI; completion-relative
local history; linked local time blocks; three-day prototype and initial other
views with shared occurrence projection; animated drag/drop previews and continuous resize; conservative iCalendar
reader/writer and resource-scoped VTIMEZONE clocks; Basic/Digest DAV transport;
durable wire-resource sync coordinator with conflicts and crash recovery; merge primitives;
isolated Baïkal laboratory and CI configuration.
Account connection is available from the cloud icon and calendar settings. Accounts,
calendar capabilities, secure-vault access, foreground sync, offline document edits,
remote VTODO completion and explicit conflict selection are composed in the app.
Advanced remote task/series/time-block protocols remain protected separately.
The event editor now authors daily/weekly/weekday/monthly/yearly recurrence with
interval and optional occurrence count. Unknown/custom rules retain their exact
original value; fixed-task title edits do not invent an effort estimate.

## Current increment evidence

UI/UX increment (2026-10-27): monochrome solid theme, two-row header (month title,
view menu, today, period arrows), month grid with per-day markers above the selected
day's agenda, agenda grouped by day, solid event blocks, day-snapping horizontal
timeline, per-minute "now" line without rebuilding columns, larger day-projection
cache for the week view, CalDAV onboarding accepting a bare host with same-origin
`/dav.php/` fallback.

- New regressions: month markers for weekly recurrences and exclusive DATE ends plus
  month swipe; timeline flings settle on a column boundary, also after a 3→7 day
  change (verified failing against the previous captured-width physics); bare-host
  parsing refuses HTTP/credentials/query; Baïkal fallback discovers `/dav.php/`
  while a 401 never probes another path.
- Agenda assertions now check the accessible row label for resolved dates, deadline
  and all-day classification, because the visible row shows only times.
- Range creation (2026-10-27): long press + drag on empty grid selects a civil range
  on one day with 15-minute snapping, edge auto-scroll and a preview kept until the
  editor closes; a plain long press keeps the previous single-slot creation. Six
  gesture regressions cover down/up drags, jitter under slop, edge auto-scroll,
  unchanged vertical scrolling and deselection; an app test draws a range and saves
  the event from the keyboard action. New items can switch event/task; a drawn
  range becomes task availability, deadline and estimate.
- Revision-checked undo for timeline moves/resizes: restores times only while the
  item still has the moved times (later title edits kept, newer moves and deletions
  never overwritten). Verified on the real Baïkal lab: an independent device read
  the original times from the server after the undo synced.
- Day projections expand only nearby single-occurrence series (`TimelineIndex`);
  a seeded property test compares 46 indexed day windows with full projections,
  including week-long and recurring items, and fails against an end-ignoring index.
- Explicit HTTP opt-in ("Connessione HTTP" switch): client/store refuse `http://`
  without the flag and any scheme/origin change with it; the form refuses
  `http://` until the switch is on. A runtime connection over plain HTTP (no
  loopback flag) to the real Baïkal lab discovered three calendars and synced.
- Rendered light/dark screenshots at 390×844 were inspected with real Roboto fonts.
  No physical-device frame timing was measured for this increment.

- Four composed repository regressions pass: preserved exceptions/unknown data,
  atomic rollback on queue failure, reconstruction of offline edits, UID/href rename
  and duplicate quarantine, VTODO completion/search/delete, ACL/pause and conflicts.
- Account form passes discovery, vault-only secret storage and persistent 401
  suspension with fixtures. This does not verify native vault behavior.
- Existing eight drag/resize behavioral regressions pass after notifier/repaint
  separation; a physical frame-time comparison is still required.
- Real Baïkal laboratory passes two scenarios, including two independent app
  repositories creating/editing/syncing a resource, preserving an offline conflict,
  accepting the remote version, completing a VTODO and propagating deletion.
- Final `tool/check.sh`: 224 package/widget tests, eight separate Rome/Apia
  executions and five Python generator tests pass; analyzer, format and boundaries
  are clean. The account form also runs at 390×844; the remote timezone regression
  verifies that an embedded zone cannot override the user’s IANA display zone.

## Evidence already obtained

- Flutter 3.47.8 / Dart 3.13.7 resolved the workspace and executed package/widget tests.
- Database reopen, stale-revision protection, rollback of failed outbox writes,
  completion retry, deterministic overlap layout, UTF-8 folding and metadata
  preservation have passed targeted tests.
- Small-phone and 200% text widget checks passed, including the event editor.
- Ambiguous explicit Europe/Rome time originally exposed a timezone-library
  default selecting the second fold. The adapter was corrected; the targeted
  temporal/UI suite then passed (15 tests).
- Real Baïkal 0.13.0 probes passed with both Basic and Digest: discovery,
  supported component sets, stale ETag rejection, VEVENT edit with VALARM/custom
  property retention, incremental deletion, and recurring VTODO exception storage.
- A rendered prototype was inspected with actual Flutter fonts.
- The user confirmed that the implemented local flows work, requesting smoother
  event movement. This is user acceptance of those flows, not a frame-time benchmark.
- Gesture tests cover grab-offset preservation, snapped drop preview, one mutation
  on release, cancellation, reduced motion, live resize and read-only restrictions.
- Backup tests cover document-service export, preview-before-restore, cancellation,
  invalid files, strict bounded UTF-8 streams and immediate theme/view/data reload.
- Resource queue tests cover lost create/delete responses, edits during upload,
  process-equivalent on-disk reopen, lease takeover, stale worker fencing,
  progressive download failure, checkpoint rollback and explicit conflict resolution.
- Embedded timezone tests cover resource isolation, annual rules, UTC UNTIL/policy
  changes, RDATE, explicit folds/gaps and P1D versus PT24H across spring DST.
- A dependency probe exposed missing future-rule evaluation after 2037. The pinned
  IANA authority now passes 4,776 independent zic/Python-zoneinfo vectors for all
  597 names through 2099, plus far-future and wire round-trip checks. Generator
  grammar has five Python tests. The day cache and dense overlap layout are tested.
- Frozen v1/v2/v3/v4 databases migrate to v5, retaining FTS, payloads, preferences,
  writing jobs and checkpoints; a failed migration rolls back and retries safely.
- Scoped links separate copied UIDs across calendars; local task moves and block
  revival preserve history, deadlines and booking identity transactionally.
- Discovery tests cover well-known/multiple homes, same-origin redirects, no
  cross-origin credentials, namespace-aware capabilities, aborting timeouts and
  redacted errors. Account snapshots retain active leases, queues and tokens.
  Separate create/modify/delete privileges block only the affected operations.
- Timeline/all-day/agenda/month projections cover recurring all-day events,
  UTC-to-local day crossings, deadline boundaries, moved task exceptions,
  EXDATE precedence and explicit expansion warnings. Multiple all-day items are
  individually accessible. Actual picker/long-press tests run in Rome and Apia;
  device-zone gaps/date skips no longer normalize selected app-zone fields.

The SDK and dependency cache were restored under ignored `.tools` from the
official Flutter 3.47.8 tag (737ba8f885dc774b53b442759999a312c9461e4e).
The full check script, Android build and latest real-server probe are recorded
in `.tools/check.log`, `.tools/android-build.log` and `.tools/baikal-test.log`.

Latest completed verification (2026-10-27): `tool/check.sh` passed with
**245 unit/widget tests**, 8 host-zone executions, 5 Python generator tests, clean
analysis/format/boundaries; the opt-in Baïkal suite passed both scenarios again.
Previous verification: `tool/check.sh` passed with **224 unit/widget tests**,
**8 additional host-zone executions** (four each in Rome/Apia) and **5 Python generator tests**,
clean static analysis, formatting and architecture boundaries. The opt-in Baïkal
suite passed both real-server integration scenarios, including multiget omission,
queued resource updates, simultaneous remote edits, explicit conflict acceptance
and remote deletion, IANA VTIMEZONE recurrence in 2040, discovery account persistence
and granular ACL. The second scenario uses the composed app repository on two
independent databases, including offline conflict acceptance and VTODO completion.
CI is configured but has not been executed on GitHub.

## Open acceptance gates

| Milestone | State | Remaining work |
|---|---|---|
| M0 | Partial | Full standard corpus, non-Monday WKST/BYWEEKNO, rare timezone observances, external clients and physical prototype; bounded annual/RDATE embedded zones are implemented |
| M1 | Partial | Expanded command contracts and design-system extraction |
| M2 | Partial | Native picker/device restore verification and broader recovery corpus; backup UI and v1/v2/v3/v4→v5 preservation tests are implemented |
| M3 | Account UI and document projections | Physical Keychain/Keystore and broader server/client interoperability; HTTPS onboarding, offline projections and authentication suspension implemented |
| M4 | Ordinary app sync implemented | Cross-resource dependencies, external-client/full multi-device corpus and native lifecycle; document/outbox atomicity, UID/href handling and conflict UI implemented |
| M5 | Prototype with gesture regressions | DST-day presentation, cross-day/edge scrolling, dense overlaps and physical frame timings |
| M6 | Event recurrence authoring | Existing-series temporal editing, UNTIL, individual exceptions and future-series split; preset interval/count creation and exact custom-rule preservation are tested |
| M7 | Not complete | Fixed-task recurrence editing and independent occurrence completion/arrears |
| M8 | Local only | Canonical remote completion, conflict persistence and descendant chains |
| M9 | Local prototype | Remote relationship consistency and simultaneous device scheduling |
| M10 | Shared local/remote projections | Complete filters and persistent remote FTS; source clocks and exceptions reach timeline/agenda/month, remote search uses cached views |
| M11–M15 | Not implemented | Notifications, background, release beta, adaptive timeline, widgets and scheduling |

## Build and release limits

Android SDK 36 and NDK 28.2.13676358 are isolated inside `.tools`. An Android arm64
profile APK (AOT, for local evaluation) was successfully built at
`apps/calendar/build/app/outputs/flutter-apk/app-profile.apk`.
The stable review copy is `.tools/artifacts/calendar-0.1.0+7-arm64-profile.apk`
(SHA-256 `c9b3fd4644501e9516098e109050b07280783f27c60eb71cbdbbd80d3a254403`); version 6
was `9b38a1bfca9c9e024019ad5b499b1a12af552c07893c81085ee80cd04ecce582`. Manifest
`usesCleartextTraffic=true`, 16 KiB zipalign verified. The previous copy was version 5
(SHA-256 `e83952a7fa324e4f78bf1e127570d820a045c0c8b91dcfc9becb29454154b3f2`).
Version codes 5, 6 and 7 use the same development signing certificate as the previous APK;
it is an installable development update, not a store release.
Its manifest declares minSdk 31 and targetSdk 36. APK ZIP alignment at 16 KiB and
ELF load alignment of the packaged 64-bit native libraries passed static checks;
this does not replace running on a 16 KiB device/emulator. No release artifact
has been signed or published.
iOS compilation, native document pickers/backup exclusion on devices,
native Keychain/Keystore behavior,
native notifications/background, physical 60/120 Hz measurements,
VoiceOver/TalkBack, external-client round-trips and store release checks remain
unverified. Never interpret unit-test success as these platform checks passing.

## Deliberate safeguards

- Account onboarding is enabled for ordinary events and tasks; advanced remote operations remain protected.
- Unsupported WKST fails explicitly rather than silently substituting Monday.
- BYWEEKNO is quarantined until the upstream week-number calculation is corrected.
- CalendarItem's first range model restricts endpoints to compatible kinds/zones;
  mixed-zone imported ranges are preserved raw with a visible account issue until the model is extended.
- Zoned export uses the verified pinned IANA authority. Unsupported resource
  representations remain preserved as raw documents.
- The raw wire queue does not by itself prove multi-resource completion convergence;
  history/master ordering and canonical competing completions remain M8 gates.
- The timeline currently uses a uniform 24-hour civil axis and is not a validated
  DST 23/25-hour presentation.
- No production server, real credentials or outgoing invitations are used in tests.
