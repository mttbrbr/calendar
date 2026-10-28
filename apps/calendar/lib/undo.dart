import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';

/// Restores the times of a moved or resized item, but only while it still has
/// the times written by that move: an edit made meanwhile, here or synced from
/// another device, is never overwritten. The revert is an ordinary
/// revision-checked save, so remote items get a new conditional request.
Future<bool> revertMove(
  LocalCalendarRepository repository, {
  required CalendarItem before,
  required CalendarItem after,
}) async {
  final current = await repository.find(after.id);
  if (current == null ||
      current.start != after.start ||
      current.end != after.end) {
    return false;
  }
  await repository.save(
    current.copyWith(start: before.start, end: before.end),
    expectedRevision: current.revision,
  );
  return true;
}
