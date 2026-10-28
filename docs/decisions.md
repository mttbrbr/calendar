# Architecture decisions

## ADR-001 — Offline authoritative UI

UI reads local persisted state. A successful save means a durable local transaction.
Remote confirmation is a different state. No network request may gate local editing.
Alternative: server-first writes. Rejected because unavailable offline and prone
to ambiguous save outcomes after timeouts.

## ADR-002 — Explicit Drift schema for the first increment

The newest build_runner required analyzer 14, while Flutter's pinned test_api and
the compatible test release required analyzer below 14. Do not force an override.
Use Drift transactions/migrations with explicit parameterized SQL and typed
domain serialization. The lockfile records the resolved compatible set.
Revisit generated tables when compatible generators can replace SQL without
changing storage or repository semantics.

## ADR-003 — Loss-preserving iCalendar before semantic adoption

The document editor stores original physical lines and mutates a uniquely
identified component. Unknown properties, parameters, alarms and timezone
components survive untouched edits. This is a conservative editing primitive,
not a claim of complete RFC 5545 parsing or VTIMEZONE evaluation.
enough_icalendar remains a candidate for semantic mapping after corpus validation;
it is not an installed runtime dependency in this increment.

## ADR-004 — Isolated RRULE adapter

Use rrule 0.2.18 behind a bounded interface. Resolve generated civil values into
IANA instants after generation and do not count nonexistent generated times.
Non-Monday WKST explicitly fails pending a validated upstream fix/fork. The
upstream negative BYWEEKNO mapping also requires correction; week-number rules
are rejected until independently validated. A query before DTSTART is clamped
to valid iterator bounds rather than triggering upstream assertions.
Do not present unsupported rules as empty calendars or silently substitute Monday.

## ADR-008 — Verify omitted multiget members

The Baïkal 0.13.0 lab omitted a missing resource from calendar-multiget, even though
RFC 4791 requires a response per requested href. The client verifies omitted
resources individually with GET. A verified 404 is a per-resource failure; an
existing resource is recovered; 5xx/authentication/transport failures propagate
and never become deletions. Duplicate or unexpected hrefs remain protocol errors.
GET must return a complete 200 response. Multiget sends no Depth header, as
recommended by RFC 4791 section 7.9. Unit tests and the real lab cover this behavior.

## ADR-005 — Task identity and booked time

Keep VTODO identity independent of VEVENT-like blocks. Deadline changes do not
move bookings and moving bookings does not change deadlines. First UI increment
offers one active block per task cycle. More blocks can use the same relationship
model later. No external task manager or OS calendar provider is required.

## ADR-006 — Direct secure DAV

Use HTTP and namespace-aware XML with explicit conditional requests. Support
Basic over HTTPS and MD5/SHA-256 Digest variants, including auth-int and session
variants. Never forward credentials through redirects or accept a different
origin implicitly. External entities are rejected. There is no production TLS
verification bypass. The loopback-only laboratory uses HTTP and public test credentials.

## ADR-007 — No milestone inflation

The local demonstration is useful but does not complete M0, M2, M5 or the MVP.
Standard coverage, device behavior, migrations, remote replay, credentials,
background and release readiness each require their own evidence.

## ADR-009 — Persist raw aggregate intent before network I/O

Schema v3 introduces a separate wire-resource queue instead of sending the first
domain-JSON outbox as if it were iCalendar. Raw resources own masters, exceptions,
zones and unknown data. Acknowledged base, desired body and immutable claimed
request are persisted independently. Interrupted requests verify before replay;
conflicts retain both documents. Fenced expiring leases prevent old workers from
committing after takeover. Resource names derive from exact UID identity.

Alternative: regenerate whole resources from a lossy local projection. Rejected
because that could erase external-client fields, alarms or recurrence exceptions.
The app projection adapter and cross-resource dependency protocol remain required.

## ADR-010 — Resource-scoped timezone authority

Embedded definitions have precedence within their document and never modify the
global IANA registry. DTSTART/RDATE and bounded annual RRULE observances build
explicit transition tables; UTC UNTIL uses the pre-transition offset. Unknown
observance rules fail explicitly. P1D applies civil days before elapsed clock
components, while PT24H applies elapsed hours. This follows
[RFC 5545 timezone rules](https://www.rfc-editor.org/rfc/rfc5545.html#section-3.6.5)
and its [duration semantics](https://www.rfc-editor.org/rfc/rfc5545.html#section-3.3.6).
Recurring nominal zoned durations remain gated until occurrence projection can
retain that distinction. New zoned serialization uses a verified pinned IANA
authority by default (ADR-012); there is no fixed-offset substitute.

## ADR-011 — User-controlled document backups

Use file_picker 13.3.0 with a narrow app-owned interface; the resolved platform
implementations are locked in pubspec.lock. It is MIT-licensed, maintained under
the current publisher, and provides native open/save on both mobile platforms
([package and maintenance information](https://pub.dev/packages/file_picker),
[save API](https://pub.dev/documentation/file_picker/13.3.0/file_picker/FilePicker/saveFile.html)).
The Android implementation manifest was inspected: document intents need no broad
storage permission. Actual picker behavior on Android/iOS remains a device gate.

Use strict bounded streams, preview/confirmation and a transaction into a fresh
archive. Large JSON work runs off the UI isolate. Automatic OS backup is excluded;
plain-text exports are explicitly chosen by the user. iOS exclusion uses
[URLResourceValues.isExcludedFromBackup](https://developer.apple.com/documentation/foundation/urlresourcevalues/isexcludedfrombackup)
before SQLite opens, with a fail-closed Dart bridge. Native Swift compilation and
OS-level backup tests remain unverified on Linux.

## ADR-012 — Preserve IANA future policy beyond explicit transitions

An executable probe of timezone 0.11.2 found that Rome/New York stop explicit
seasonal transitions after 2037 and the runtime does not evaluate their POSIX tail.
Using the `latest_all` variant does not fix this. Inferring an eternal final offset
would change future appointments. Calendar therefore bundles checksum-verified
[IANA 2026e source data](https://www.iana.org/time-zones/releases/2026e), retaining
64-bit transitions and structured future policy. The existing timezone package
continues to provide location/instant primitives without its truncated data.

The generator builds the matching official zic, deduplicates aliases and generates
independent Python-zoneinfo vectors. All 597 names match across 2026/2038/2040/2099.
Annual rules are used only where exact; extended wall times crossing dates become
RDATEs through year 9999. No system zone database, network download at startup,
unreviewed data update or offset extrapolation is involved. Data is public domain;
source checksums, generation and update gates are in `tool/iana/README.md`.

## ADR-013 — Scope links without changing existing remote identities

Task UIDs are unique within a collection, not across accounts/calendars. Explicit
parent scope and block identity v2 prevent copied UIDs from linking to another
task. Existing UIDs/hrefs are retained on reschedule, and local history IDs add
collection scope without changing completion wire UIDs. Ambiguous legacy links
have no automatic completion action. Local moves update linked records atomically;
remote moves require the separate resumable protocol. Schema v4 indexes these
references without rewriting the original payload; backups advance to format 2.

## ADR-014 — Discovery snapshots and operation privileges before account UI

Use the explicit URL or the well-known bootstrap from [RFC 6764](https://www.rfc-editor.org/rfc/rfc6764.html),
bounded same-origin read-only redirects and multiple calendar homes. A different
HTTPS origin is surfaced before credentials are sent there. Write redirects never
follow automatically. Missing component restrictions follow
[RFC 4791 §5.2.3](https://www.rfc-editor.org/rfc/rfc4791.html#section-5.2.3).
Distinguish bind/write-content/unbind as defined by
[RFC 3744 §3](https://www.rfc-editor.org/rfc/rfc3744.html#section-3); aggregate write/all
grants all three. Unknown ACL remains explicit rather than inferred writable.
Collection ACL is a discovery hint; per-resource/server authorization still applies.

Schema v5 stores only non-secret account metadata and complete discovery snapshots.
Missing collections pause without deletion; refresh preserves checkpoints, leases,
conflicts and queue. Checkpoints begin only after complete ingestion. Principal-based
scope is stable across devices; the documented no-principal fallback is weaker.
Credential protection uses the pinned BSD-3-Clause
[flutter_secure_storage 11.2.0](https://pub.dev/packages/flutter_secure_storage/versions/11.2.0),
with no reset-on-error/device sync and sanitized errors. Account UI waits for atomic
projection/wire composition, credential lifecycle and multi-resource convergence.

## ADR-015 — Shared bounded windows and device-independent civil input

Use one pure calendar window projection for timeline/all-day/agenda/month results.
Task deadlines are points independent of availability; sorting compares instants.
Moved exceptions retain RECURRENCE-ID, including EXDATE precedence. Unsupported
rules or expansion budgets produce explicit issues and never partial silent series.
Recurrence expansion and UI datetime fields are separate from DST-day geometry.

The UI uses UTC-encoded civil tuples and a Gregorian picker delegate. Phone-local
constructors can normalize a 02:30 selected in the app's UTC zone when the phone
uses Rome's spring gap, or skip 2011-12-30 in Apia. Actual picker/long-press tests
run in both process zones. Binary-exact 1/64 dp strides avoid a Flutter fixed-extent
list assertion caused by accumulated fractional width error across 36,525 days.


## ADR-016 — Authoritative wire documents and disposable app projections

Connect ordinary account flows without introducing a second persistent copy of
remote domain state. The v5 resource/body/job transaction already provides the
atomic boundary; projections are cached views that can be discarded and rebuilt.
This avoids a schema migration and synchronization of two authoritative stores.
The tradeoff is startup parsing and in-memory remote search, mitigated by worker
isolate parsing and identity-preserving caches. Persistent remote FTS and viewport
expansion workers remain future performance work requiring physical measurements.

Local records remain in `items`; a store-owned port routes remote commands to the
sync/document adapter without adding a parser dependency to storage. A clean href
rename preserves collection+UID identity; concurrent duplicate UIDs are quarantined.
A UI revision incorporates resource identity, preventing an old editor from writing
a replacement resource whose SQL revision happens to match. Raw documents retain
unknown properties, alarms and exceptions. Full resource series reach the views.

Account UI is enabled for ordinary events/tasks after composed repository/server
verification. This supersedes the blanket onboarding gate in ADR-014; advanced
multi-resource protocols remain gated independently. Remote recurring tasks,
completion-relative cycles, time blocks and invitations are protected. Credentials
use compensating vault operations around the non-secret SQL registration; durable
401 suspension prevents automatic authentication loops. Sync remains foreground-only.
