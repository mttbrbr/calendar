# Calendar extensions — draft v1, block identity v2

These are private extensions, not standards interpreted by arbitrary CalDAV clients.
The local model, deterministic identities and initial wire reader/writer are
implemented. Full remote reconciliation must still pass the M0/M8 gates.

## Standard representation

- Events and scheduled blocks: VEVENT.
- Current task and completion records: VTODO.
- Completion records: STATUS:COMPLETED, UTC COMPLETED and PERCENT-COMPLETE:100.
- Relationships: RELATED-TO with the referenced component UID.
- Availability/deadline: DTSTART/DUE. They must not mean booked time.
- Estimated effort must not be serialized as VTODO DURATION.

## Private properties

| Property | Value / meaning |
|---|---|
| X-CALENDAR-META-VERSION | Integer 1 |
| X-CALENDAR-RECORD-KIND | BLOCK for a linked VEVENT; COMPLETION for a historical VTODO |
| X-CALENDAR-ESTIMATED-DURATION | Positive iCalendar duration, effort only |
| X-CALENDAR-REPEAT-MODE | AFTER-COMPLETION |
| X-CALENDAR-REPEAT-INTERVAL | Positive integer |
| X-CALENDAR-REPEAT-BASIS | CALENDAR-DAYS or ELAPSED-HOURS |
| X-CALENDAR-REPEAT-TZID | IANA identifier for civil arithmetic |
| X-CALENDAR-CYCLE-ID | Opaque cycle identity |
| X-CALENDAR-LAST-COMPLETION-UID | Completion already applied to current task |
| X-CALENDAR-BLOCK-OCCURRENCE | Original recurrence identity or cycle token |
| X-CALENDAR-PARENT-CALENDAR-ID | Explicit parent calendar scope; absent on legacy links |
| X-CALENDAR-BLOCK-IDENTITY-VERSION | 2 for newly scoped block identities |

The codec encodes and folds these properties using iCalendar rules. Completing a
cycle whose next token is a SHA-256 digest writes LAST-COMPLETION-UID accordingly;
the token alone is not evidence that the linked history record exists remotely.
Unknown versions are preserved and disable automatic advancement.
Unversioned record metadata and unknown block identity versions protect the
resource from edits. Legacy unscoped links are actionable only when the parent
UID identifies exactly one task across calendars.

## Scoped identities

New block UID uses `block2-<SHA-256 of UTF-8 JSON [parent calendar ID, task UID,
cycle-or-single]>@calendar.invalid`. Existing block UIDs/hrefs remain stable;
rescheduling reuses their identity. Parent scope is also written separately so
the relationship can be resolved without reverse-engineering the UID.
Local history IDs hash `[parent calendar ID, history UID]`. This prevents two
calendars containing the same task UID/cycle from colliding in local storage.
Completion wire UIDs retain the original v1 format below, scoped by collection.

Remote collection IDs hash `['collection-v1', account ID, absolute collection
href]`; principal-based account IDs hash `['account-v1', absolute principal URI]`.
Without a principal the account tuple additionally includes exact login spelling
and uses the lexically first canonical home URI. Aliases/home configuration changes
in that fallback require explicit rebinding. Server moves cannot be inferred safely.
Before account-enabled editing, local-to-remote task moves must update referring
resources through the dedicated resumable protocol. Local moves are transactional.

## Canonical history

Hash UTF-8 JSON `[task UID, cycle]` with SHA-256. The history UID is
`completion-<hex digest>@calendar.invalid`. The next cycle token is that digest.
This is the initial format; changing it requires a metadata version migration.
The record contains the prior deadline and actual UTC completion instant.
Wire timestamps have iCalendar's whole-second precision.

The canonical resource file name is lower-case SHA-256 of the exact UTF-8 UID,
followed by `.ics`. UID comparison remains case-sensitive and is not normalized.
Each collection scopes this name independently. Clients with existing arbitrary
hrefs keep their bindings rather than renaming remote files implicitly.

Only one record for a cycle may win conditional creation. If another device
submits a different instant, retain it in a durable conflict; do not increment
the task again. Uncertain write responses require GET verification.

Days add civil dates in the rule's zone. Hours add elapsed time. Date-only
deadlines remain date-only. A task's availability offset is preserved.

## External clients

Other clients may show the current task and historical completed tasks separately.
A block appears as a normal event; it is rendered once in Calendar.
Loss of metadata must never be inferred as a valid next completion.
Deletion of a link target must not automatically erase the referring event.

Required probes: no-op round-trip, edit from Thunderbird, completion from another
client, property stripping, dual-device offline completion, lost responses,
crash between history and master, and divergent offline descendant chains.
