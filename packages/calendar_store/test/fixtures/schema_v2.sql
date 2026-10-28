-- Frozen schema v2 from the preferences development increment. Never update this file
-- when the current schema changes: it is the source for migration tests.
CREATE TABLE items (
  id TEXT PRIMARY KEY, uid TEXT NOT NULL, calendar_id TEXT NOT NULL,
  kind TEXT NOT NULL, title TEXT NOT NULL, description TEXT NOT NULL,
  location TEXT NOT NULL, payload TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK(revision > 0), deleted INTEGER NOT NULL DEFAULT 0,
  UNIQUE(calendar_id, uid)
);
CREATE INDEX items_calendar_kind ON items(calendar_id, kind, deleted);
CREATE VIRTUAL TABLE item_search USING fts5(
  id UNINDEXED, title, description, location, tokenize='unicode61 remove_diacritics 2'
);
CREATE TABLE remote_bindings (
  item_id TEXT PRIMARY KEY REFERENCES items(id), href TEXT NOT NULL,
  etag TEXT, base_body TEXT, account_id TEXT NOT NULL
);
CREATE TABLE outbox (
  id TEXT PRIMARY KEY, item_id TEXT NOT NULL REFERENCES items(id),
  operation TEXT NOT NULL, revision INTEGER NOT NULL,
  body TEXT, base_etag TEXT, base_body TEXT, href TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'pending', attempts INTEGER NOT NULL DEFAULT 0,
  UNIQUE(item_id, revision)
);
CREATE TABLE conflicts (
  item_id TEXT PRIMARY KEY REFERENCES items(id), local_body TEXT,
  remote_body TEXT, remote_etag TEXT, reason TEXT NOT NULL
);
CREATE TABLE sync_state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL);
PRAGMA user_version = 2;
