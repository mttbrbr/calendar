library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

export 'src/coordinator.dart';
export 'src/document_repository.dart';
export 'src/account_discovery.dart';

/// All devices use one name per UID in a collection. Conditional creation can
/// select one history record instead of creating device-specific duplicates.
String resourceNameForUid(String uid) {
  if (uid.isEmpty) throw ArgumentError('Resource UID is required');
  return '${sha256.convert(utf8.encode(uid))}.ics';
}

/// Conservative three-way merge. Nested values (time, recurrence, scheduling)
/// should be passed as one atomic field, not individually flattened.
final class MergeResult {
  MergeResult(Map<String, Object?> values, Set<String> conflicts)
    : values = Map.unmodifiable(values),
      conflicts = Set.unmodifiable(conflicts);
  final Map<String, Object?> values;
  final Set<String> conflicts;
  bool get resolved => conflicts.isEmpty;
}

const _absent = Object();
MergeResult mergeFields(
  Map<String, Object?> base,
  Map<String, Object?> local,
  Map<String, Object?> remote, {
  Set<String> protected = const {
    'time',
    'recurrence',
    'completion',
    'participants',
  },
}) {
  final result = <String, Object?>{};
  final conflicts = <String>{};
  Object? value(Map<String, Object?> source, String key) =>
      source.containsKey(key) ? source[key] : _absent;
  for (final key in {...base.keys, ...local.keys, ...remote.keys}) {
    final b = value(base, key), l = value(local, key), r = value(remote, key);
    Object? selected;
    if (_equal(l, r)) {
      selected = l;
    } else if (_equal(l, b)) {
      selected = r;
    } else if (_equal(r, b)) {
      selected = l;
    } else {
      conflicts.add(key);
      selected = l;
    }
    if (protected.contains(key) &&
        !_equal(l, r) &&
        !_equal(l, b) &&
        !_equal(r, b)) {
      conflicts.add(key);
    }
    if (!identical(selected, _absent)) result[key] = selected;
  }
  return MergeResult(result, conflicts);
}

bool _equal(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every((k) => b.containsKey(k) && _equal(a[k], b[k]));
  }
  if (a is List && b is List) {
    return a.length == b.length &&
        Iterable.generate(a.length).every((i) => _equal(a[i], b[i]));
  }
  return a == b;
}

enum OperationPhase { pending, writing, verifying, complete, retry, conflict }

/// A lost response is uncertain, not a failed mutation. Its next action must be
/// verification; a conditional creation cannot safely be repeated as overwrite.
final class OperationState {
  const OperationState(this.phase, {this.attempts = 0});
  final OperationPhase phase;
  final int attempts;
  OperationState begin() {
    if (phase != OperationPhase.pending && phase != OperationPhase.retry) {
      throw StateError('Operation cannot start');
    }
    return OperationState(OperationPhase.writing, attempts: attempts + 1);
  }

  OperationState interrupted() => OperationState(
    phase == OperationPhase.writing ? OperationPhase.verifying : phase,
    attempts: attempts,
  );
  OperationState verified({
    required bool sameIntent,
    required bool changedRemotely,
  }) => OperationState(
    sameIntent
        ? OperationPhase.complete
        : changedRemotely
        ? OperationPhase.conflict
        : OperationPhase.retry,
    attempts: attempts,
  );
}
