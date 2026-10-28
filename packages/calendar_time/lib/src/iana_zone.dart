part of '../calendar_time.dart';

late Map<String, int> _ianaNames;
late List<Map<String, dynamic>> _ianaRecords;
final _ianaDefinitions = <String, EmbeddedTimeZone>{};

void _initializeIana() {
  final decoded = jsonDecode(
    utf8.decode(base64Decode(iana.encodedData)),
  ) as Map<String, dynamic>;
  _ianaNames = (decoded['n'] as Map<String, dynamic>).cast<String, int>();
  _ianaRecords = (decoded['d'] as List).cast<Map<String, dynamic>>();
}

EmbeddedTimeZone _ianaDefinition(String id) {
  final cached = _ianaDefinitions[id];
  if (cached != null) return cached;
  final index = _ianaNames[id];
  if (index == null) throw const UnsupportedRecurrence('Unknown IANA timezone');
  final record = _ianaRecords[index];
  final times = (record['t'] as List).cast<int>();
  final indices = (record['i'] as List).cast<int>();
  final zones = (record['z'] as List).cast<List>();
  final initial = record['o'] as int;
  var before = initial;
  final onsets = <(int, int, bool, String), List<DateTime>>{};
  for (var i = 0; i < times.length; i++) {
    final after = indices[i];
    final from = zones[before][0] as int, to = zones[after][0] as int;
    final key = (from, to, zones[after][1] == 1, zones[after][2] as String);
    (onsets[key] ??= []).add(
      DateTime.fromMillisecondsSinceEpoch(
        (times[i] + from) * 1000,
        isUtc: true,
      ),
    );
    before = after;
  }
  final observances = <ZoneObservance>[];
  for (final entry in onsets.entries) {
    final (from, to, daylight, name) = entry.key;
    observances.add(
      ZoneObservance(
        start: entry.value.first,
        offsetFrom: Duration(seconds: from),
        offsetTo: Duration(seconds: to),
        daylight: daylight,
        name: name,
        rdates: entry.value.skip(1),
      ),
    );
  }
  final future = record['f'] as Map<String, dynamic>?;
  if (future != null && future.containsKey('d')) {
    final standard = future['s'] as List, daylight = future['d'] as List;
    final cutoff = times.isEmpty
        ? DateTime.utc(1).subtract(const Duration(days: 2))
        : DateTime.fromMillisecondsSinceEpoch(times.last * 1000, isUtc: true);
    final start = _PosixDateRule.fromJson(future['a'] as List);
    final end = _PosixDateRule.fromJson(future['b'] as List);
    final toDaylight = start.observance(
      cutoff,
      standard[1] as int,
      daylight[1] as int,
      true,
      daylight[0] as String,
    );
    final toStandard = end.observance(
      cutoff,
      daylight[1] as int,
      standard[1] as int,
      false,
      standard[0] as String,
    );
    if (toDaylight != null) observances.add(toDaylight);
    if (toStandard != null) observances.add(toStandard);
  } else if (future != null && (future['s'] as List)[1] != zones[before][0]) {
    throw const UnsupportedRecurrence('Inconsistent IANA fixed future offset');
  }
  if (observances.isEmpty) {
    final zone = zones[initial];
    observances.add(
      ZoneObservance(
        start: DateTime.utc(1970),
        offsetFrom: Duration(seconds: zone[0] as int),
        offsetTo: Duration(seconds: zone[0] as int),
        daylight: zone[1] == 1,
        name: zone[2] as String,
      ),
    );
  }
  final result = EmbeddedTimeZone(id: id, observances: observances);
  _ianaDefinitions[id] = result;
  return result;
}

/// TZif future M.m.w rules are wall times before the transition. Extended times
/// such as -1, 24, 26 or 50 hours may cross day/month boundaries. Those rules
/// become explicit RDATEs through year 9999 instead of an approximate BYDAY.
final class _PosixDateRule {
  const _PosixDateRule(this.month, this.week, this.weekday, this.seconds);
  factory _PosixDateRule.fromJson(List value) => _PosixDateRule(
    value[0] as int,
    value[1] as int,
    value[2] as int,
    value[3] as int,
  );
  final int month, week, weekday, seconds;
  DateTime _date(int year) {
    final first = DateTime.utc(year, month);
    var day = 1 + (weekday - first.weekday % 7 + 7) % 7 + (week - 1) * 7;
    final last = DateTime.utc(year, month + 1, 0).day;
    if (day > last) day -= 7;
    return DateTime.utc(year, month, day).add(Duration(seconds: seconds));
  }

  ZoneObservance? observance(
    DateTime cutoff,
    int from,
    int to,
    bool daylight,
    String name,
  ) {
    var year = (cutoff.year - 1).clamp(1, 9999);
    DateTime? first;
    while (year <= 9999) {
      final local = _date(year);
      if (local.year <= 9999 &&
          local.subtract(Duration(seconds: from)).isAfter(cutoff)) {
        first = local;
        break;
      }
      year++;
    }
    if (first == null) return null;
    String? rule;
    final dates = <DateTime>[];
    if (seconds >= 0 && seconds < 86400) {
      const names = ['SU', 'MO', 'TU', 'WE', 'TH', 'FR', 'SA'];
      rule =
          'FREQ=YEARLY;BYMONTH=$month;BYDAY=${week == 5 ? -1 : week}${names[weekday]}';
    } else {
      for (var next = year + 1; next <= 9999; next++) {
        final value = _date(next);
        if (value.year <= 9999) dates.add(value);
      }
    }
    return ZoneObservance(
      start: first,
      offsetFrom: Duration(seconds: from),
      offsetTo: Duration(seconds: to),
      daylight: daylight,
      name: name,
      rrule: rule,
      rdates: dates,
    );
  }
}
