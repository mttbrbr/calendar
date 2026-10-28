# Calendar engineering rules

Read README.md, docs/architecture.md and docs/status.md before modifying a subsystem.

- Domain and layout packages must not import Flutter, database, network or platform code.
- Persist user actions and their outbox records in one transaction before reporting success.
- Never overwrite a remote resource without a conditional request and a persisted base.
- Keep unknown iCalendar properties, parameters and components. Never silently downgrade a recurrence.
- Distinguish DATE, floating, UTC and zoned values. Never use VTODO DURATION as an effort estimate.
- Completion-relative repetition is not RRULE. A retry must not advance a cycle twice.
- Never delete a database to recover from migration failure.
- Never log credentials, event bodies or task descriptions.
- No production server in automated tests; fixtures use reserved example domains.
- Do not label a milestone complete without its acceptance evidence in docs/status.md.
- Run tool/check.sh before handing off. State unavailable physical-device and server checks explicitly.
- Do not publish, deploy, send invitations or commit credentials as part of routine development.

Each change must include meaningful regression tests when it affects persistence, time,
recurrence, sync, or gestures. Golden files are not a substitute for behavioral checks.
