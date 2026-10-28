library;

import 'dart:convert';

export 'src/projection.dart';
export 'src/writer.dart';
export 'src/timezones.dart';

/// A loss-preserving document editor. Untouched physical lines are byte-for-byte
/// retained; this layer does not claim to evaluate VTIMEZONE or scheduling.
final class IcalendarDocument {
  IcalendarDocument._(this._lines);
  final List<_Line> _lines;

  factory IcalendarDocument.parse(String source) {
    if (utf8.encode(source).length > 4 * 1024 * 1024) {
      throw const FormatException('iCalendar body too large');
    }
    final physical = RegExp(r'[^\r\n]*(?:\r\n|\n|\r|$)')
        .allMatches(source)
        .map((m) => m.group(0)!)
        .where((s) => s.isNotEmpty);
    final lines = <_Line>[];
    StringBuffer? rawBuffer, logicalBuffer;
    void flush() {
      if (rawBuffer != null) {
        lines.add(_Line(rawBuffer.toString(), logicalBuffer.toString()));
      }
    }

    for (final raw in physical) {
      if (raw.startsWith(' ') || raw.startsWith('\t')) {
        final previousRaw = rawBuffer, previousLogical = logicalBuffer;
        if (previousRaw == null || previousLogical == null) {
          throw const FormatException('Orphan folded line');
        }
        previousRaw.write(raw);
        previousLogical.write(_stripEnd(raw).substring(1));
      } else {
        flush();
        rawBuffer = StringBuffer(raw);
        logicalBuffer = StringBuffer(_stripEnd(raw));
      }
    }
    flush();
    final stack = <String>[];
    var roots = 0;
    for (final line in lines) {
      if (line.logical.isEmpty) continue;
      final property = ContentProperty.parse(line.logical);
      if (property.name == 'BEGIN') {
        final name = property.value.toUpperCase();
        if (stack.isEmpty && (name != 'VCALENDAR' || ++roots != 1)) {
          throw const FormatException('Expected VCALENDAR');
        }
        if (stack.isNotEmpty && name == 'VCALENDAR') {
          throw const FormatException('Nested VCALENDAR');
        }
        stack.add(name);
        if (stack.length > 32) {
          throw const FormatException('Component nesting limit');
        }
      } else if (property.name == 'END') {
        if (stack.isEmpty ||
            stack.removeLast() != property.value.toUpperCase()) {
          throw const FormatException('Unbalanced component');
        }
      } else if (stack.isEmpty) {
        throw const FormatException('Property outside component');
      }
    }
    if (stack.isNotEmpty || lines.isEmpty || roots != 1) {
      throw const FormatException('Incomplete iCalendar document');
    }
    return IcalendarDocument._(List.of(lines));
  }

  String serialize() => _lines.map((l) => l.raw).join();

  /// Immutable semantic view; original physical lines remain owned by this
  /// document, including components the application does not understand.
  IcalendarComponent get calendar {
    var index = 0;
    IcalendarComponent read() {
      final name = ContentProperty.parse(_lines[index++].logical).value
          .toUpperCase();
      final properties = <ContentProperty>[];
      final children = <IcalendarComponent>[];
      while (index < _lines.length) {
        if (_lines[index].logical.isEmpty) {
          index++;
          continue;
        }
        final property = ContentProperty.parse(_lines[index].logical);
        if (property.name == 'END') {
          index++;
          break;
        }
        if (property.name == 'BEGIN') {
          children.add(read());
        } else {
          properties.add(property);
          index++;
        }
      }
      return IcalendarComponent(name, properties, children);
    }

    while (_lines[index].logical.isEmpty) {
      index++;
    }
    return read();
  }

  /// Edits exactly one component. A recurrence identity must be supplied to edit
  /// a detached occurrence; null selects the master, never every sibling.
  void setText({
    required String uid,
    required String property,
    required String value,
    String? recurrenceId,
  }) => setValue(
    uid: uid,
    property: property,
    value: escapeText(value),
    recurrenceId: recurrenceId,
  );

  void setValue({
    required String uid,
    required String property,
    required String value,
    String? recurrenceId,
  }) => updateProperty(
    uid: uid,
    property: property,
    value: value,
    recurrenceId: recurrenceId,
  );

  /// Null removes a known optional property. Parameter changes affect only the
  /// named keys; unknown parameters are retained when the value is changed.
  void updateProperty({
    required String uid,
    required String property,
    String? value,
    String? recurrenceId,
    Map<String, String?> parameterChanges = const {},
  }) {
    if (!RegExp(r'^[A-Za-z0-9-]+$').hasMatch(property) ||
        (value?.contains(RegExp(r'[\r\n]')) ?? false)) {
      throw ArgumentError('Invalid content line');
    }
    final stack = <int>[];
    final matches = <(int, int)>[];
    for (var i = 0; i < _lines.length; i++) {
      final p = ContentProperty.parse(_lines[i].logical);
      if (p.name == 'BEGIN') stack.add(i);
      if (p.name == 'END') {
        final begin = stack.removeLast();
        final component = ContentProperty.parse(_lines[begin].logical).value
            .toUpperCase();
        if (component != 'VEVENT' && component != 'VTODO') continue;
        final props = _directProperties(begin, i);
        if (props.where((p) => p.name == 'UID').singleOrNull?.value == uid &&
            props.where((p) => p.name == 'RECURRENCE-ID').singleOrNull?.value ==
                recurrenceId) {
          matches.add((begin, i));
        }
      }
    }
    if (matches.length != 1) {
      throw StateError('Expected exactly one matching component');
    }
    final (begin, end) = matches.single;
    var depth = 0;
    final targets = <int>[];
    for (var i = begin + 1; i < end; i++) {
      final p = ContentProperty.parse(_lines[i].logical);
      if (p.name == 'BEGIN') depth++;
      if (p.name == 'END') depth--;
      if (depth == 0 && p.name == property.toUpperCase()) targets.add(i);
    }
    if (targets.length > 1) throw StateError('Ambiguous multi-valued property');
    if (value == null) {
      if (targets.isNotEmpty) _lines.removeAt(targets.single);
      return;
    }
    final index = targets.singleOrNull ?? end;
    var prefix = targets.isEmpty
        ? property.toUpperCase()
        : _lines[index].logical.substring(
            0,
            _separator(_lines[index].logical, ':'),
          );
    if (parameterChanges.isNotEmpty) {
      final parameters = targets.isEmpty
          ? <MapEntry<String, String>>[]
          : ContentProperty.parse(_lines[index].logical).parameterEntries
                .toList();
      for (final entry in parameterChanges.entries) {
        if (!RegExp(r'^[A-Za-z0-9-]+$').hasMatch(entry.key) ||
            (entry.value?.contains(RegExp(r'[\r\n]')) ?? false)) {
          throw ArgumentError('Invalid property parameter');
        }
        final key = entry.key.toUpperCase();
        final original = parameters.indexWhere((p) => p.key == key);
        parameters.removeWhere((p) => p.key == key);
        if (entry.value != null) {
          parameters.insert(
            original < 0 ? parameters.length : original,
            MapEntry(key, entry.value!),
          );
        }
      }
      prefix =
          property.toUpperCase() +
          parameters.map((e) => ';${e.key}=${e.value}').join();
      final checked = ContentProperty.parse('$prefix:$value');
      if (checked.value != value ||
          checked.parameterEntries.length != parameters.length ||
          List.generate(parameters.length, (i) => i).any(
            (i) =>
                checked.parameterEntries[i].key != parameters[i].key ||
                checked.parameterEntries[i].value != parameters[i].value,
          )) {
        throw ArgumentError('Invalid property parameters');
      }
    }
    final logical = '$prefix:$value';
    final line = _Line('${foldLine(logical)}\r\n', logical);
    if (targets.isEmpty) {
      _lines.insert(index, line);
    } else {
      _lines[index] = line;
    }
  }

  List<ContentProperty> _directProperties(int begin, int end) {
    final result = <ContentProperty>[];
    var depth = 0;
    for (var i = begin + 1; i < end; i++) {
      final p = ContentProperty.parse(_lines[i].logical);
      if (p.name == 'BEGIN') {
        depth++;
      } else if (p.name == 'END') {
        depth--;
      } else if (depth == 0) {
        result.add(p);
      }
    }
    return result;
  }
}

final class IcalendarComponent {
  IcalendarComponent(
    this.name,
    Iterable<ContentProperty> properties,
    Iterable<IcalendarComponent> children,
  ) : properties = List.unmodifiable(properties),
      children = List.unmodifiable(children);
  final String name;
  final List<ContentProperty> properties;
  final List<IcalendarComponent> children;
  List<ContentProperty> all(String name) =>
      properties.where((p) => p.name == name.toUpperCase()).toList();
  ContentProperty? one(String name) {
    final found = all(name);
    if (found.length > 1) throw FormatException('Repeated single-valued $name');
    return found.singleOrNull;
  }
}

final class ContentProperty {
  const ContentProperty(
    this.name,
    this.parameters,
    this.value, {
    this.parameterEntries = const [],
  });
  final String name, value;

  /// Convenience lookup for single-valued standard parameters. Unknown repeated
  /// parameters retain every occurrence in [parameterEntries], in source order.
  final Map<String, String> parameters;
  final List<MapEntry<String, String>> parameterEntries;
  factory ContentProperty.parse(String line) {
    final colon = _separator(line, ':');
    if (colon < 1) {
      throw const FormatException('Missing content-line separator');
    }
    final head = line.substring(0, colon);
    final parts = <String>[];
    var quoted = false, start = 0;
    for (var i = 0; i < head.length; i++) {
      if (head[i] == '"') quoted = !quoted;
      if (!quoted && head[i] == ';') {
        parts.add(head.substring(start, i));
        start = i + 1;
      }
    }
    if (quoted) throw const FormatException('Unclosed parameter quote');
    parts.add(head.substring(start));
    final parameters = <String, String>{};
    final entries = <MapEntry<String, String>>[];
    const standard = {
      'ALTREP',
      'CN',
      'CUTYPE',
      'DELEGATED-FROM',
      'DELEGATED-TO',
      'DIR',
      'ENCODING',
      'FMTTYPE',
      'FBTYPE',
      'LANGUAGE',
      'MEMBER',
      'PARTSTAT',
      'RANGE',
      'RELATED',
      'RELTYPE',
      'ROLE',
      'RSVP',
      'SENT-BY',
      'TZID',
      'VALUE',
    };
    for (final part in parts.skip(1)) {
      final eq = part.indexOf('=');
      if (eq < 1) throw const FormatException('Invalid parameter');
      final key = part.substring(0, eq).toUpperCase();
      if (parameters.containsKey(key) && standard.contains(key)) {
        throw const FormatException('Repeated content parameter');
      }
      final value = part.substring(eq + 1);
      parameters.putIfAbsent(key, () => value);
      entries.add(MapEntry(key, value));
    }
    return ContentProperty(
      parts.first.toUpperCase(),
      Map.unmodifiable(parameters),
      line.substring(colon + 1),
      parameterEntries: List.unmodifiable(entries),
    );
  }
}

final class _Line {
  const _Line(this.raw, this.logical);
  final String raw, logical;
}

String _stripEnd(String value) => value.replaceFirst(RegExp(r'[\r\n]+$'), '');
int _separator(String value, String separator) {
  var quoted = false;
  for (var i = 0; i < value.length; i++) {
    if (value[i] == '"') quoted = !quoted;
    if (!quoted && value[i] == separator) return i;
  }
  if (quoted) throw const FormatException('Unclosed parameter quote');
  return -1;
}

String escapeText(String text) => text
    .replaceAll('\\', '\\\\')
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .replaceAll('\n', r'\n')
    .replaceAll(';', r'\;')
    .replaceAll(',', r'\,');

String unescapeText(String value) {
  final result = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    if (value[i] != '\\') {
      result.write(value[i]);
      continue;
    }
    if (++i == value.length) {
      throw const FormatException('Incomplete TEXT escape');
    }
    final char = value[i];
    if (char == 'n' || char == 'N') {
      result.write('\n');
    } else if (char == '\\' || char == ';' || char == ',') {
      result.write(char);
    } else {
      throw const FormatException('Invalid TEXT escape');
    }
  }
  return result.toString();
}

/// Fold on UTF-8 octet boundaries, including the continuation whitespace.
String foldLine(String line) {
  final result = StringBuffer();
  var octets = 0;
  for (final rune in line.runes) {
    final char = String.fromCharCode(rune);
    final length = utf8.encode(char).length;
    if (octets + length > 75) {
      result.write('\r\n ');
      octets = 1;
    }
    result.write(char);
    octets += length;
  }
  return result.toString();
}
