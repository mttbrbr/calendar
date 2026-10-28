import 'package:calendar_sync/calendar_sync.dart';
import 'package:test/test.dart';

void main() {
  test(
    'resource names are stable across devices and preserve exact UID identity',
    () {
      expect(
        resourceNameForUid('one@example.test'),
        matches(RegExp(r'^[a-f0-9]{64}\.ics$')),
      );
      expect(
        resourceNameForUid('one@example.test'),
        isNot(resourceNameForUid('other@example.test')),
      );
      expect(
        resourceNameForUid('A@example.test'),
        isNot(resourceNameForUid('a@example.test')),
      );
      expect(() => resourceNameForUid(''), throwsArgumentError);
    },
  );
  test('independent fields merge without discarding either device edit', () {
    final result = mergeFields(
      {'title': 'A', 'description': 'B'},
      {'title': 'New', 'description': 'B'},
      {'title': 'A', 'description': 'Remote'},
    );
    expect(result.resolved, isTrue);
    expect(result.values, {'title': 'New', 'description': 'Remote'});
  });
  test('two incompatible time edits retain a conflict', () {
    final result = mergeFields(
      {
        'time': [9, 10],
      },
      {
        'time': [10, 11],
      },
      {
        'time': [11, 12],
      },
    );
    expect(result.conflicts, {'time'});
  });
  test('missing fields and explicit null are not interchangeable', () {
    final result = mergeFields({'a': 'x'}, {}, {'a': null});
    expect(result.conflicts, {'a'});
  });
  test('a lost response requires verification before retry', () {
    final uncertain = const OperationState(OperationPhase.pending)
        .begin()
        .interrupted();
    expect(uncertain.phase, OperationPhase.verifying);
    expect(uncertain.attempts, 1);
    expect(() => uncertain.begin(), throwsStateError);
    expect(
      uncertain.verified(sameIntent: true, changedRemotely: false).phase,
      OperationPhase.complete,
    );
    expect(
      uncertain.verified(sameIntent: false, changedRemotely: true).phase,
      OperationPhase.conflict,
    );
  });
}
