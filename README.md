<p align="center"><img src="docs/images/icon.png" width="96" alt="Calendar icon"></p>
<h1 align="center">Calendar</h1>
<p align="center">An offline-first Flutter calendar for Android 12+ and iOS 18+ that needs no account<br>and syncs directly with CalDAV / Baïkal.</p>

<p align="center">
  <img src="docs/images/days.webp" width="260" alt="Three-day view">
  <img src="docs/images/month.webp" width="260" alt="Month view with the agenda of the selected day">
</p>
<p align="center"><sub>Screenshots use the built-in sample data.</sub></p>

**Status: first development implementation, not a release-ready MVP.**
The app manages local data and CalDAV accounts from its interface: discovery, remote calendars,
offline changes and two-way sync of simple events and tasks. Advanced remote features stay
protected. Milestones are tracked in [docs/status.md](docs/status.md).

Only the source code is distributed: there is no prebuilt app.

## What works

- Minimal monochrome interface (light/dark) where calendar colours are the only tint; solid event
  blocks with white text at AA contrast.
- Three-day view with virtualised columns, horizontal scrolling that always snaps to a whole day,
  vertical scrolling, overlaps, current-time indicator and all-day area.
- Local creation, editing and deletion of events and tasks.
- Daily, weekly, weekday, monthly and yearly recurring events with interval and number of
  occurrences; existing custom rules are preserved.
- Drag and resize for non-recurring events, with an undo that never overwrites later changes; zoom
  and alternative controls.
- Draw to create: long-press an empty slot and drag up or down to select the interval (it scrolls
  by itself at the edges); on release the editor is already filled in and only needs a title. It
  can become an event or a task.
- Tasks completed with a swipe to the right; the timeline opens at the current time and dims events
  that are over.
- Task planning through linked blocks, without changing the due date.
- Local recurrence after completion, history and protection against advancing twice.
- SQLite/Drift with transactions, revisions, tombstones, an FTS5 index and an outbox.
- Local backup/restore from the interface, with the native document picker, a preview and a
  transactional restore into a new store.
- SQLite migrations v1/v2/v3/v4→v5 that delete no data or pending operations.
- Persistent preferences for theme, view, time zone and calendar visibility.
- Month view with a grid and per-day markers (swipe to change month) and an agenda grouped by day.
- Day/week, month and agenda views sharing one recurrence projection, all-day recurrences included.
- DAV transport with Basic/Digest, discovery, ETag, multiget, inventory and incremental reports.
- Conservative iCalendar reading and writing; VEVENT/VTODO, exceptions, task metadata and VTIMEZONE
  with yearly/RDATE observances.
- Persistent DAV coordinator, verified separately: conditional writes, resume after interruptions,
  backoff, progressive import and conflicts.
- Multiple CalDAV accounts from the cloud icon or the settings: HTTPS URL, user name and password in
  secure storage, discovery and dynamic calendars.
- Creation, editing and deletion of simple remote events and tasks, VTODO completion, offline
  search, persistent queue and explicit conflict comparison.
- Sync on open/resume, after changes and periodically in the foreground; local/pending/error state,
  account pause and credential updates.
- Changed documents parsed in isolates, cached projections, and drag/resize updates kept separate
  from the cards and the static grid.
- Live time preview while dragging, animated moves and continuous resizing, honouring the
  reduce-motion preference.

Still open: full fixed recurrence, editing exceptions, remote tasks after completion, remote blocks,
new reminders, background sync and widgets. Invitations and advanced remote tasks are read-only.
Do not use this build as the only copy of important data.

## Getting started

Install stable Flutter **3.47.8** (Dart 3.13.7 included), Android SDK 36 and JDK 17. iOS needs macOS
and a version of Xcode accepted by App Store Connect. No server credentials are needed to run the app.

```sh
flutter pub get --enforce-lockfile
cd apps/calendar
flutter run
```

To connect Baïkal, open the cloud icon → “Connect CalDAV account” and enter the server address, user
name and password. The domain is enough (`calendar.example.org`): the app uses HTTPS, tries
`/.well-known/caldav` and, if missing, `/dav.php/` on the same origin. A full URL
(`https://calendar.example.org/dav.php/`) works too. Calendars are discovered automatically and can
be shown or hidden in “Calendars and settings”. The editor tells CalDAV calendars apart and defaults
to the last one used. Existing local data stays local; moving it between stores needs a separate
feature. Over HTTPS the device must trust the server certificate. For servers reachable only over
`http://` (for example through Tailscale) turn on “HTTP connection” in the form: a bare address then
uses HTTP. Without an already encrypted network the password would travel in the clear.

The first start is empty. “Explore with sample data” adds data only on request and only to an empty
store. The initial time zone is Europe/Rome and can be changed in the calendars panel.

For an SDK isolated in the repository, clone the official tag and add it to your shell PATH:
`git clone --depth 1 --branch 3.47.8 https://github.com/flutter/flutter.git .tools/flutter`, then
`export PATH="$PWD/.tools/flutter/bin:$PATH"`. Git ignores `.tools`.

## Your data

Everything is stored on the device and goes only to the CalDAV servers you connect. Backups are under
“Calendars and settings” → “Backup and restore”: exported files contain the data unencrypted and do
not include credentials. The database is never deleted automatically to work around an error.

## Checks

```sh
bash tool/check.sh
docker compose -f infra/baikal/compose.yaml up --build -d --wait
bash tool/check-baikal.sh
docker compose -f infra/baikal/compose.yaml down
```

The Flutter runner uses a loopback socket and must be allowed to open it. The script also checks
pickers and gestures with the process time zones Europe/Rome and Pacific/Apia, independent of the
zone chosen in the app. SQLite tests must be started from the app directory, as the script does, so
that Flutter builds the native assets. Linux uses the system SQLite; on mobile the sqlite3 package
ships its own binary.

To render a review screenshot:

```sh
cd apps/calendar
CALENDAR_CAPTURE=/tmp/calendar-preview.png flutter test --no-pub test/calendar_test.dart --plain-name 'seeded timeline renders and can produce a review artifact'
```

## Documentation

- [Architecture and invariants](docs/architecture.md)
- [Plan and milestone criteria](docs/plan.md)
- [Status, evidence and limitations](docs/status.md)
- [Extension format](docs/extensions.md)
- [Technical decisions](docs/decisions.md)
- [Baïkal laboratory](infra/baikal/README.md)

## License

[MIT](LICENSE). Dependencies keep their own licences.
