# Accepted product plan

This is the implementation checklist for the plan agreed in the conversation.
It preserves the intended scope; the current increment does not reduce the MVP.

## Product decisions

- Android 12+ / iOS 18+, smartphone first; Flutter stable and SQLite.
- Full local mode, multiple calendars/accounts, no proprietary account or backend.
- Direct standards-based CalDAV; Baïkal reference, additional servers later.
- Three-day default, with day/week/month/agenda sharing occurrence projections.
- Separate fixed task occurrences, including arrears; grouped in the UI.
- Fixed VTODO recurrence uses an explicit availability/deadline window.
- Completion-relative repetition has no RRULE; days are civil calendar days.
- History uses linked completed VTODOs. Advanced semantics use versioned metadata.
- Time blocking uses a linked VEVENT while the VTODO retains task identity.
- Public core release includes events, both task recurrence modes and blocking.
- Adaptive timeline, widgets and full invitation scheduling follow the core release.

## Milestones and acceptance

| Milestone | Depends on | Objective and modules | Required acceptance / demonstration | Main risk |
|---|---|---|---|---|
| M0 | Environment | Toolchain, fixtures, lab, protocol spikes | Full codec/time corpus, remote CAS/crash probes, physical small-phone prototype | False standards confidence |
| M1 | M0 | Pure contracts, time identity, composition, design tokens | Enforced boundaries and domain scenarios without UI/network | Coupling and temporal ambiguity |
| M2 | M1 | Local persistence, outbox, backup/restore, migrations | Reopen, rollback, recovery and complete export/import | Data loss during migration |
| M3 | M2 | Auth, discovery, progressive reads | Basic/Digest, component sets, ACL, incremental and fallback inventory | Wrong capability assumptions |
| M4 | M3 | Bidirectional sync, leases, retries, tombstones, conflicts | Offline Android→Baïkal→iOS, crash after each phase, convergence | Duplicate/lost remote mutations |
| M5 | M2, M4 contracts | Three-day/day UI and event editor | Small phones, overlaps, all-day, gesture editing, 60/120 Hz budgets | Gesture and accessibility conflicts |
| M6 | M4, M5 | Full event recurrence and future-series split | Exception preservation, DST, RDATE/EXDATE/PERIOD and other clients | Corrupt series history |
| M7 | M6 | VTODO lists, fixed recurrence and arrears | Independent completion of three overdue Mondays and external round-trip | Completing the master accidentally |
| M8 | M7 | Completion-relative cycles/history/reconciliation | One next cycle after two offline completions; crash-safe archive/master procedure | Double advancement |
| M9 | M8 | Time blocking and rescheduling | 45-minute task moved and completed without changing its deadline | Broken/duplicate relationships |
| M10 | M9 | Week/month/agenda/search/calendar controls | Same occurrences in every view, offline filters and indexed search | Inconsistent view projections |
| M11 | M10 | Native reminders and opportunistic background | Reboots, permissions, DST, actions and iOS pending-notification budget | OS scheduling quotas |
| M12 | M11 | Beta and core release | E2E matrix, physical benchmarks, restore, accessibility, no data-loss defects | Long-lived state failures |
| M13 | M12 | Optional adaptive density | Only common empty spans compress; reversible mapping and stable drag | Misleading duration geometry |
| M14 | M12 | Native Android/iOS widgets | Four local snapshot families, offline and privacy tests | Stale content / battery |
| M15 | M12 + scheduling lab | Verified invitations, multiple blocks, more servers | Invite/respond/update/cancel, local and email delivery proved separately | Unintended scheduling messages |

M0 gates remain open until the standards gaps in status.md are resolved. Later
local scaffolding is preparatory work, not permission to declare dependent
milestones complete.

## Recurrence and sync invariants

- Preserve DATE, floating values, UTC instants and embedded VTIMEZONE definitions.
- Keep original RECURRENCE-ID when an occurrence is moved.
- Do not expand infinite series globally. Bound work and expose partial results.
- Support RRULE, RDATE PERIOD, EXDATE and detached exceptions without destructive rewriting.
- Future edits split series with a new UID, retaining incompatible exceptions explicitly.
- A lost PUT response requires verification, not an unconditional retry.
- Token/inventory advancement and outstanding body-download work must be durable.
- Missing from a partial inventory is not deleted.
- Merge only independent fields. Preserve both versions of unresolved conflicts.
- Cross-resource mutations are resumable procedures, not assumed server transactions.

## UX and platform requirements

Distinguish events from tasks with shape/icon as well as color. Keep single-handed
primary actions at the bottom. Expose calendar visibility and colors without
leaving the timeline. Provide accessible alternatives to every editing gesture.
Test 360 dp Android / 375 pt iPhone and text at 200%.

Uniform timeline first. Adaptive mode later compresses only common empty spans
of at least 90 minutes, never occupied time, with explicit interval labels.
DST days need a correct 23/25-hour representation before release.

Native local notifications support multiple alarms, recurring exceptions and
idempotent complete/snooze actions. Plan a finite pending-notification horizon.
Android WorkManager and iOS BGTaskScheduler are opportunistic, never guaranteed
continuous sync. Widgets read versioned atomic local snapshots.

## Benchmarks and release gates

Normal dataset: 10k events, 2k tasks, 500 series, 20 calendars, 3 accounts.
Stress: 100k resources and dense overlaps. Physical profile/release measurement:
startup p95 ≤2s, durable save ≤100ms, search ≤150ms excluding debounce,
frame build/raster p95 within refresh budget and <1% late frames during prescribed scrolling.
Verify bounded memory growth and no redundant background work on unchanged accounts.

Release requires full synchronization and recurrence matrices, tested migrations
and restore, no silent-loss defects, offline functionality, VoiceOver/TalkBack,
small-phone usability, current store SDK compliance and documented interoperability.
Do not sign distributable release artifacts with a debug key.

## Required independent interoperability

Calendar Android/iOS, Baïkal current and supported previous release, Radicale,
Thunderbird VEVENT/VTODO and Apple Calendar VEVENT. Round-trip unknown metadata,
external completion, stripping, deletion, simultaneous edits and crash recovery.
Invitations are a separate capability: Baïkal plugin presence alone is insufficient.
