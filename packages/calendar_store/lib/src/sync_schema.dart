part of '../calendar_store.dart';

// Resource aggregates are deliberately separate from the early domain-JSON
// outbox. Only this queue contains wire documents that may be sent over DAV.
const _syncSchema = [
  '''CREATE TABLE dav_collections (
    id TEXT PRIMARY KEY, account_id TEXT NOT NULL, href TEXT NOT NULL,
    incremental INTEGER NOT NULL, writable INTEGER NOT NULL,
    token TEXT, lease_owner TEXT, lease_until INTEGER,
    display_name TEXT NOT NULL DEFAULT '',components TEXT NOT NULL DEFAULT '[]',
    unrestricted_components INTEGER NOT NULL DEFAULT 0,
    privileges_known INTEGER NOT NULL DEFAULT 0,can_create INTEGER NOT NULL DEFAULT 0,
    can_modify INTEGER NOT NULL DEFAULT 0,can_delete INTEGER NOT NULL DEFAULT 0,
    available INTEGER NOT NULL DEFAULT 1,
    UNIQUE(account_id, href))''',
  '''CREATE TABLE dav_resources (
    id TEXT PRIMARY KEY, collection_id TEXT NOT NULL REFERENCES dav_collections(id),
    href TEXT NOT NULL, base_body TEXT, base_etag TEXT, body TEXT,
    revision INTEGER NOT NULL, synced_revision INTEGER NOT NULL,
    UNIQUE(collection_id, href))''',
  '''CREATE TABLE dav_jobs (
    id TEXT PRIMARY KEY, resource_id TEXT NOT NULL REFERENCES dav_resources(id),
    revision INTEGER NOT NULL, body TEXT, base_body TEXT, base_etag TEXT,
    phase TEXT NOT NULL DEFAULT 'pending', attempts INTEGER NOT NULL DEFAULT 0,
    retry_at INTEGER NOT NULL DEFAULT 0, error_code TEXT,
    UNIQUE(resource_id, revision))''',
  'CREATE INDEX dav_jobs_resource ON dav_jobs(resource_id, revision)',
  '''CREATE TABLE dav_conflicts (
    resource_id TEXT PRIMARY KEY REFERENCES dav_resources(id),
    base_body TEXT, local_body TEXT, remote_body TEXT, remote_etag TEXT,
    reason TEXT NOT NULL)''',
];
