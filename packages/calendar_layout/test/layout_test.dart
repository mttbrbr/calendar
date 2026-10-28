import 'dart:math';

import 'package:calendar_layout/calendar_layout.dart';
import 'package:test/test.dart';

void main() {
  test(
    'touching events share a lane, transitive overlap shares group width',
    () {
      final result = arrangeEvents([
        const LayoutEvent('a', 0, 60),
        const LayoutEvent('b', 30, 90),
        const LayoutEvent('c', 60, 120),
        const LayoutEvent('d', 120, 150),
      ]);
      expect(result.take(3).map((p) => p.columns), everyElement(2));
      expect(result.last.columns, 1);
      expect(result[0].column, result[2].column);
    },
  );
  test('layout is deterministic regardless of input order', () {
    final source = [
      const LayoutEvent('a', 0, 90),
      const LayoutEvent('b', 0, 90),
      const LayoutEvent('c', 10, 60),
    ];
    expect(
      arrangeEvents(source).map((p) => (p.event.id, p.column, p.columns)),
      arrangeEvents(source.reversed)
          .map((p) => (p.event.id, p.column, p.columns)),
    );
  });
  test('generated overlaps never occupy the same lane', () {
    final random = Random(20261026);
    for (var run = 0; run < 100; run++) {
      final source = List.generate(40, (i) {
        final start = random.nextInt(1380).toDouble();
        return LayoutEvent('$i', start, start + random.nextInt(180) + 1);
      });
      final result = arrangeEvents(source);
      for (var i = 0; i < result.length; i++) {
        for (var j = i + 1; j < result.length; j++) {
          final a = result[i], b = result[j];
          if (a.event.startMinute < b.event.endMinute &&
              b.event.startMinute < a.event.endMinute) {
            expect(a.column, isNot(b.column));
          }
        }
      }
    }
  });
  test('zoom mapping remains invertible and snap stays in day', () {
    for (final height in [40.0, 64.0, 120.0]) {
      final scale = TimelineScale(height);
      expect(scale.minute(scale.y(713)), closeTo(713, .0001));
      expect(scale.snap(1439), 1440);
      expect(scale.snap(-40), 0);
    }
  });
  test(
    'freed lanes reuse the lowest visual column rather than earliest end',
    () {
      final result = arrangeEvents([
        const LayoutEvent('a', 0, 10),
        const LayoutEvent('b', 0, 5),
        const LayoutEvent('c', 0, 20),
        const LayoutEvent('d', 11, 19),
      ]);
      expect(result.last.event.id, 'd');
      expect(result.last.column, 1);
      expect(result.last.columns, 3);
    },
  );
  test('dense groups retain one distinct lane per simultaneous event', () {
    final result = arrangeEvents(
      List.generate(5000, (i) => LayoutEvent('dense-$i', 540, 600)),
    );
    expect(result, hasLength(5000));
    expect(result.map((p) => p.column).toSet(), hasLength(5000));
    expect(result.map((p) => p.columns), everyElement(5000));
  });
}
