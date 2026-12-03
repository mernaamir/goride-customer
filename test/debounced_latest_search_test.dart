import 'dart:async';

import 'package:customer/services/debounced_latest_search.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> searched;
  late List<String> delivered;
  late int cleared;
  late Map<String, Completer<String>> pending;
  late DebouncedLatestSearch<String> runner;

  setUp(() {
    searched = [];
    delivered = [];
    cleared = 0;
    pending = {};
    runner = DebouncedLatestSearch<String>(
      search: (query) {
        searched.add(query);
        return (pending[query] = Completer<String>()).future;
      },
      onResult: (query, result) => delivered.add(result),
      onCleared: () => cleared++,
    );
  });

  tearDown(() => runner.dispose());

  testWidgets('typing quickly sends one request for the final text',
      (tester) async {
    for (final text in ['m', 'mo', 'mos', 'mosq', 'mosqu']) {
      runner.queryChanged(text);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(searched, isEmpty);
    await tester.pump(const Duration(milliseconds: 350));
    expect(searched, ['mosqu']);
  });

  testWidgets('short or empty queries never hit the network', (tester) async {
    runner.queryChanged('a');
    await tester.pump(const Duration(milliseconds: 400));
    runner.queryChanged('   ');
    await tester.pump(const Duration(milliseconds: 400));
    expect(searched, isEmpty);
    expect(cleared, 2);
  });

  testWidgets('a slow stale response cannot overwrite a newer one',
      (tester) async {
    runner.queryChanged('mos');
    await tester.pump(const Duration(milliseconds: 400));
    runner.queryChanged('mosque');
    await tester.pump(const Duration(milliseconds: 400));
    expect(searched, ['mos', 'mosque']);

    pending['mosque']!.complete('new');
    await tester.pump();
    pending['mos']!.complete('stale');
    await tester.pump();
    expect(delivered, ['new']);
  });

  testWidgets('cancel drops pending and in-flight work (place selected)',
      (tester) async {
    runner.queryChanged('mos');
    await tester.pump(const Duration(milliseconds: 400));
    runner.queryChanged('mosque');
    runner.cancel();
    await tester.pump(const Duration(milliseconds: 400));
    pending['mos']!.complete('late');
    await tester.pump();
    expect(searched, ['mos']);
    expect(delivered, isEmpty);
  });

  testWidgets('dispose stops pending timers and late results', (tester) async {
    runner.queryChanged('mosque');
    runner.dispose();
    await tester.pump(const Duration(milliseconds: 400));
    expect(searched, isEmpty);
  });
}
