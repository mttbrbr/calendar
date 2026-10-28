# Architecture

## Workspace

`apps/calendar` is the composition root and the Flutter presentation layer.
`packages` contains separately analyzable domain, temporal, document, layout,
storage, DAV and reconciliation code. `infra/baikal` is a disposable laboratory.

| Package | Responsibility | Forbidden dependencies |
|---|---|---|
| calendar_domain | Immutable intent, temporal identity, validation, repository contract | Flutter, storage, transport |
| calendar_time | IANA/resource-scoped timezone resolution, bounded expansion, completion planning | Flutter, storage, HTTP |
| calendar_icalendar | Preserved document tree, semantic projections, wire mapping and VTIMEZONE adapter | UI, transport |
| calendar_layout | Stable interval partitioning and time-to-coordinate mapping | Everything outside Dart |
| calendar_store | Versioned SQLite schema, transactions, FTS, outbox | Flutter, HTTP |
| calendar_caldav | Protocol operations and authentication | UI, domain orchestration |
| calendar_sync | Conservative merge and operation state transitions | UI |

`tool/check_boundaries.py` enforces these imports. Cross-package private `src`
imports are forbidden. The current app composes storage through a Riverpod provider.

## Data ownership

- A CalendarTime stores a kind: DATE, floating, UTC or zoned.
- Civil fields are a tuple encoded in a UTC DateTime, not an instant. Only the
  UTC kind denotes an instant directly. Resolve through CalendarClock.
- CalendarItem is immutable. Availability, deadline and work estimate are distinct.
- VEVENT-like blocks own scheduled time and point to a task UID and cycle.
- Completion-relative tasks have no RRULE. Their UID stays stable across cycles.
- Completion wire UID is a SHA-256 digest of task UID and cycle, scoped by collection.
- Local history IDs additionally include the calendar; task links carry an explicit
  parent calendar scope. Legacy unscoped links resolve only to a unique task UID.
- A local revision is an optimistic concurrency token; it is not a remote ETag.

## Schema v5

`items` stores indexed identity, calendar, kind and searchable text alongside
a versioned-domain JSON payload. `(calendar_id, uid)` is unique. `deleted` retains
a tombstone. Every mutation increments a revision.

`item_search` is an FTS5 index rebuilt transactionally for the edited item.
`remote_bindings` stores href, account, base ETag and original body.
`outbox` records immutable mutation intent and its base in the same transaction
as an item mutation. Fully local items do not enter the remote queue.
`conflicts` and `sync_state` reserve durable reconciliation state. Version 2 adds
`preferences`, with an explicit v1→v2 migration that does not rewrite existing
records, search indexes or queued remote mutations. A frozen v1 SQL fixture is
used to verify this migration against an actual on-disk database.
Version 3 adds the resource synchronization tables below. Both frozen v1 and v2
archives migrate without resetting preferences, legacy outbox data or checkpoints.
Version 4 adds indexed parent UID/calendar/cycle columns, backfilled without
rewriting payloads. Version 5 adds non-secret account metadata, display/component
capabilities and per-operation collection privileges. Frozen v1/v2/v3/v4 fixtures
verify actual file migrations; failed upgrades roll back DDL and can be retried.

The schema is explicit SQL managed through Drift GeneratedDatabase and
MigrationStrategy. It intentionally avoids build-time code generation. Do not
change DDL without incrementing the schema and adding a real migration test.
An empty generated allTables list means subscriptions use the repository's
serialized change stream, not Drift's generated table invalidation.

File databases open on a background isolate. Tests use isolated memory databases.
Native file-open, transaction rollback, FTS and optimistic concurrency are tested.

## Local backup and preferences

`exportLocalBackup` serializes all live local items, including task cycles,
completion history and linked blocks, with preferences in a versioned JSON archive.
It explicitly rejects remote-bound archives until their independent restore
protocol exists. Credentials and remote bindings are never exported.

`restoreLocalBackup` validates format, identity uniqueness and all domain values
before starting a transaction. It only accepts a fresh archive, restores all
records and search rows together, and resets local revision counters to one.
Limits are 64 MiB and 100,000 items, with explicit failure instead of truncation.
The app now provides native document export, preview, explicit restore confirmation
and immediate reloading of restored preferences. The stream is limited to 64 MiB
and decoded as strict UTF-8. Large JSON parsing/encoding runs in isolates; SQLite
checks archive sizes before loading export payloads. Remote resource archives are
explicitly excluded until an independent account-aware restore format exists.
Backup format 2 carries scoped relationships; versions 1 and 2 can be restored.
History cannot be edited/deleted as an ordinary item. Local task moves update
linked blocks/history atomically; a deleted canonical block can be rescheduled
through the dedicated revision-checked command without resetting its tombstone.

Theme, view, timezone and calendar visibility are read before the first app frame
and persisted when changed. Malformed UI preferences fall back to a usable default
without deleting or rewriting user records.

## Write protocol

1. Validate input, writable state and expected local revision.
2. Begin a database transaction.
3. Persist the next local revision, FTS update and applicable outbox record.
4. Commit before reporting success or publishing a repository change.
5. The wire coordinator consumes resource jobs with conditional DAV requests.

The DAV transport batches multiget requests, validates every returned href and
verifies omitted resources with GET. This handles the observed Baïkal omission
without inferring deletions from an incomplete report.

### Durable wire resource synchronization

`dav_collections` stores capabilities, a committed sync token and an exclusive
expiring lease. `dav_resources` retains original acknowledged body/ETag, desired
body and independent resource revisions; null bodies denote tombstones.
`dav_jobs` stores immutable wire intent per resource revision. `dav_conflicts`
retains base/local/remote snapshots instead of overwriting either version.

Claiming an operation persists its request snapshot before I/O. A fresh operation
uses the latest acknowledged base; an interrupted operation first verifies with
GET. A lost PUT/DELETE response therefore cannot blindly replay an overwrite.
Acknowledgement updates the base and removes only that job, preserving edits made
during the request. Requests require a strong ETag for existing resources.

Lease renewal cannot reacquire an expired/replaced lease. Job attempts fence stale
acknowledgements. Retries retain uncertain request snapshots and exponential
jittered backoff. Pending uncertain writes are verified before remote downloads
can classify their own committed body as a competing edit.

Downloads commit in batches of sixteen resources. The token advances only after
all batches succeed; inventory-based deletions happen at that final boundary.
Recovery captures a fresh checkpoint before inventory, then replays changes since
that checkpoint so racing deletions cannot disappear. Partial downloads replay
idempotently after interruption. Accepting remote or keeping local is an explicit
revision-checked resolution; keeping local creates another conditional job.

The original domain-JSON `outbox` is preserved and is never sent as iCalendar.
The app now composes remote operations through `DavDocumentRepository`. The desired
wire body is the authoritative remote state: no independently persisted domain row
can diverge from the outbox. `LocalCalendarRepository` routes remote commands through
a small port; local commands retain their existing SQL/FTS protocol. Schema v5 is
unchanged. Derived remote views are rebuilt after restart from committed bodies.

Only changed bodies/revisions/permissions are parsed, in an isolate. Views carry
the resource clock, RDATE/EXDATE and detached overrides into every calendar view.
Unsupported documents remain raw and surface an account warning. Duplicate live
UIDs within a collection quarantine every competing resource; no arbitrary winner
is edited. A clean href rename keeps collection+UID item identity, while an opaque
UI revision includes the resource identity so a stale editor cannot target its
replacement. Domain/UI revisions remain distinct from SQL resource revisions.
Remote search currently filters the cached projection in memory; FTS indexing for
large remote archives is a future optimization, not a claimed current capability.

Remote create/edit/delete and ordinary VTODO completion stage preserved documents
and jobs atomically. A wire codec error precedes staging; queue failure rolls back
the document. Cross-calendar transfers, temporal series edits, completion-relative
remote cycles, fixed-task completion and remote time blocks stay protected until
their dedicated protocols exist. Existing scheduling resources are read-only.
Conflicts expose both versions and an explicit revision/ETag-checked choice; keeping
local is disabled for unparseable/scheduling-protected remote bodies.

### Accounts and discovery

Discovery starts at the supplied DAV endpoint or the well-known URI for a bare
origin. Same-origin read-only redirects are bounded; another HTTPS origin is
returned as a typed trust decision before credentials are forwarded. TLS downgrade
and mutation redirects are refused. Discovery retains effective principal/home
URLs, multiple homes, unrestricted component sets and namespace-aware reports/ACL.
Transport timeouts abort the HTTP request, retaining uncertain write semantics.
XML/UTF-8 failures discard response content from their exception messages.

Account/collection IDs derive from canonical discovery identities instead of
installation UUIDs. Principal-based identity survives endpoint/login alias changes.
Servers without a principal use the sorted first home and login spelling; changes
to that fallback require explicit rebinding, not an inferred account merge.
Discovery snapshots commit atomically and do not initialize a sync checkpoint from
the advertised token. Missing collections are marked unavailable, not deleted.
Disabled accounts retain queued edits. Read-only or operation-blocked jobs do not
spin; allowed independent resources can proceed. Legacy collections retain their
prior writable policy until refreshed with known privileges.

The app's CredentialVault uses flutter_secure_storage 11.2.0 with OS protection:
no Android reset-on-error, no iCloud keychain sync, iOS device-only first-unlock
accessibility. Native error messages are replaced with a fixed non-secret failure.
The app discovers/authenticates before storing the secret, writes the vault before
committing non-secret metadata, and restores the previous secret on a metadata
failure. A crash may leave an orphan vault key, recoverable by repeating onboarding;
SQL and the OS vault cannot share a transaction. Reauthentication verifies account
identity before replacing credentials. No password is written to SQL or preferences.
The account form is widget-tested with an HTTP fixture and fake vault; actual OS
Keychain/Keystore behavior still requires device verification.

The runtime coalesces local edits, syncs on open/resume and at bounded foreground
intervals, exposes queue/error/conflict state and allows pausing accounts. 401 or a
missing/unavailable vault secret persists authentication suspension until successful
reauthentication. Retry timers stop when the app leaves the foreground; an in-flight
bounded pass may finish. This is not a guaranteed OS background service. Collection
capabilities refresh when access/calendars are refreshed in the account screen. Passwords never enter the SQL account API.

## Document and timezone authority

`IcalendarDocument` retains untouched physical lines and exposes an immutable
tree. Mutations select a master or original RECURRENCE-ID uniquely and preserve
unknown parameters. The reader retains RDATE/EXDATE, detached overrides and
cancellations; the writer patches known changed properties in the original body.
VTODO effort is a private property, separate from standard DURATION.

Each projection owns a `CalendarClock`. Its embedded VTIMEZONE definitions override
IANA only within that resource, including identical TZIDs with different rules in
other resources. Supported observances use DTSTART/RDATE and bounded annual RRULE;
UTC UNTIL is compared after applying TZOFFSETFROM. Gaps/folds use RFC 5545 rules.
Unsupported observances fail explicitly and never fall back to a similarly named
IANA zone. Consumers must use the projection's clock to expand that resource.

New zoned documents use the pinned IANA-to-VTIMEZONE authority by default; callers
can supply another authority or explicitly disable it. Mixed-zone endpoints, point
events, RDATE PERIOD, non-Monday WKST/BYWEEKNO and recurring nominal zoned durations
remain unsupported representations retained at the raw-resource layer.
Participant resources remain protected from writes that could send scheduling.

The IANA authority includes 64-bit historical transitions and POSIX future policy
from checksum-pinned tzdb 2026e. The dependency's embedded dataset omitted future
tail evaluation, causing seasonal offsets to stop after 2037. Calendar's generated
data and adapter avoid that fallback. There are 4,776 independent reference vectors
for 597 names across 2026/2038/2040/2099. Extended transition times become exact
RDATEs through year 9999; ordinary rules remain annual RRULE. Generation/provenance
and update procedure are documented in `tool/iana/README.md`.

## Completion protocol

Local completion planning produces a history record and next task state.
The repository checks the cycle and revision, then commits both atomically.
An identical retry is a no-op. A different timestamp for the same cycle is
rejected with RevisionConflict; the previous state is retained.

Remote completion reconciliation must still implement the documented archive-first
conditional creation, canonical completion selection, master CAS and descendant
chain conflict handling. Local idempotence is not proof of multi-device convergence.

## Rendering

The layout package assigns lanes to connected overlap groups deterministically.
Balanced ordered sets reuse the lowest available lane without scanning every
occupied lane. The timeline caches twelve day projections, invalidated when items
or display zone change, and rescales pixel geometry separately during zoom/drag.
Horizontal columns are built lazily. The timeline shares a vertical scroll and
separates the date header from the time grid. The current implementation uses a
uniform civil 24-hour axis; a correct 23/25-hour presentation remains a release gate.
Do not enable adaptive compression until occupied intervals retain their scale.

Binary-exact subpixel strides avoid precision accumulation across the century-long
virtual list. Day headers, timeline, agenda and selected-day month results share
the bounded calendar window projection. It retains original occurrence identity,
resource clocks, RDATE/EXDATE/cancellations and overrides; deadlines are points and
task availability never books time. Budgets and unsupported rules produce explicit
UI warnings. Agenda spans 31 days with period navigation; month navigation clamps
day-of-month. All-day lists expose every item.

Civil UI fields and Gregorian picker arithmetic use UTC tuples, never phone-local
constructors. The phone's DST gap/date skip therefore cannot normalize input before
the app timezone resolves it. Italian/English text-date parsing validates Gregorian
fields without a host-local DateTime constructor. Tests run in separate Rome/Apia
processes and exercise actual pickers/long presses. This concerns field integrity;
the 23/25-hour geometry remains a release gate.

The event editor authors a deliberately bounded RRULE vocabulary (daily, weekly,
weekdays, monthly, yearly; interval/count). Title-only edits retain the exact
original rule. Rules outside this vocabulary stay protected from simplification;
fixed VTODO edits also retain an unspecified effort instead of inventing one.
Existing-series temporal editing, individual/future occurrences and UNTIL authoring
remain M6 gates; changing the supported rule applies to the entire series.

Drag hover uses a notifier for the preview alone. Resize ticks update position/size
without rebuilding card content; cards and the static grid have separate repaint
boundaries. Unchanged local JSON reuses the decoded item identity, preventing a
sync-status refresh from invalidating all timeline caches. Physical frame timings
remain unmeasured. Source TZIDs resolve through the resource clock; the resulting
instant displays through the user's IANA zone, including when the embedded zone
uses the same name with different rules.

## Privacy

No proprietary account, analytics, remote logging, invitation sending or cloud
backend is integrated. The production transport refuses cross-origin credential forwarding and uses
HTTPS unless the user explicitly enables "Connessione HTTP" for an account (e.g. a
server reached through Tailscale/VPN). That opt-in is persisted as the account's
`http://` endpoint; the client still rejects any scheme, host or port change, so an
HTTPS account is never downgraded. Android declares cleartext traffic and iOS
allows arbitrary loads only so this opt-in can work.
Android automatic backup is disabled. The app database is not SQLCipher-encrypted.
Android 12+ cloud backup and device-transfer rules exclude application data.
iOS prepares and verifies Application Support backup exclusion before opening
SQLite; failure preserves the archive and stops startup. The Dart bridge is tested,
but Swift compilation and OS backup/restore behavior still require macOS/devices.
