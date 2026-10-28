import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/material.dart';

class CompletionDetails extends StatelessWidget {
  const CompletionDetails({
    required this.item,
    required this.zone,
    required this.clock,
    super.key,
  });
  final CalendarItem item;
  final String zone;
  final CalendarClock clock;
  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    final completed = clock.display(CalendarTime.utc(item.completedAt!), zone);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.task_alt, size: 32),
            const SizedBox(height: 16),
            Text(item.title, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 12),
            Text(
              'Completata il ${localizations.formatFullDate(completed)} alle ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(completed), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}',
            ),
            if (item.description.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(item.description),
            ],
            const SizedBox(height: 20),
            const Text(
              'Questa registrazione conserva il completamento dell’attività.',
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Chiudi'),
            ),
          ],
        ),
      ),
    );
  }
}
