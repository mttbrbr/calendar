part of '../calendar_store.dart';

// No credential values are accepted by the account store or schema.
const _accountsTable = '''CREATE TABLE dav_accounts (
  id TEXT PRIMARY KEY, identity_uri TEXT NOT NULL, endpoint TEXT NOT NULL,
  username TEXT NOT NULL, credential_key TEXT NOT NULL UNIQUE,
  enabled INTEGER NOT NULL, revision INTEGER NOT NULL CHECK(revision>0),UNIQUE(identity_uri,username))''';

const _collectionMetadataColumns = [
  "display_name TEXT NOT NULL DEFAULT ''",
  "components TEXT NOT NULL DEFAULT '[]'",
  'unrestricted_components INTEGER NOT NULL DEFAULT 0',
  'privileges_known INTEGER NOT NULL DEFAULT 0',
  'can_create INTEGER NOT NULL DEFAULT 0',
  'can_modify INTEGER NOT NULL DEFAULT 0',
  'can_delete INTEGER NOT NULL DEFAULT 0',
  'available INTEGER NOT NULL DEFAULT 1',
];
