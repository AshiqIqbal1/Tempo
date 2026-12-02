import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/views/search.dart';

import '../support/fakes.dart';

/// Answers each search with one track titled `Result for <q>`, after a
/// per-query delay, so later queries can be answered before earlier ones.
FakeServer _searchServer(Map<String, Duration> delays) {
  final server = FakeServer()..healthyEmpty();
  server.on('GET', '/tracks/search', (req) {
    final q = req.url.queryParameters['q']!;
    return FakeResponse([
      track(q.length, 'Result for $q'),
    ], delay: delays[q] ?? Duration.zero);
  });
  return server;
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  // Past the debounce, so the query is sent.
  await tester.pump(const Duration(milliseconds: 200));
}

void _expectOnlyResultsFor(String? query) {
  for (final q in ['a', 'ab', 'abc']) {
    expect(
      find.text('Result for $q'),
      q == query ? findsOneWidget : findsNothing,
      reason: 'results for "$q" while the field says "$query"',
    );
  }
}

Future<void> _pumpSearch(WidgetTester tester, FakeServer server) => pumpTempo(
  tester,
  server: server,
  savedServerUrl: 'http://192.168.1.10:8081',
  home: const Scaffold(body: SearchView()),
);

void main() {
  testWidgets('slow early answers never replace the current query results', (
    tester,
  ) async {
    final server = _searchServer({
      'a': const Duration(milliseconds: 1500),
      'ab': const Duration(milliseconds: 1000),
      'abc': const Duration(milliseconds: 300),
    });
    await _pumpSearch(tester, server);

    await _type(tester, 'a');
    await _type(tester, 'ab');
    await _type(tester, 'abc');
    expect(
      server
          .requestsTo('/tracks/search')
          .map((r) => r.url.queryParameters['q']),
      ['a', 'ab', 'abc'],
    );

    // abc answers first, then ab, then a. Only abc may ever show.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      final abcVisible = find.text('Result for abc').evaluate().isNotEmpty;
      _expectOnlyResultsFor(abcVisible ? 'abc' : null);
    }
    await tester.pumpAndSettle();
    _expectOnlyResultsFor('abc');
    expect(tester.takeException(), isNull);
  });

  testWidgets('an early answer that arrives while typing is not shown', (
    tester,
  ) async {
    final server = _searchServer({
      'a': const Duration(milliseconds: 500),
      'ab': const Duration(milliseconds: 2000),
    });
    await _pumpSearch(tester, server);

    await _type(tester, 'a');
    await _type(tester, 'ab');
    // "a" has answered by now, but the field says "ab".
    await tester.pump(const Duration(milliseconds: 600));
    _expectOnlyResultsFor(null);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    _expectOnlyResultsFor('ab');
  });

  testWidgets('typing faster than the debounce sends only the final query', (
    tester,
  ) async {
    final server = _searchServer({});
    await _pumpSearch(tester, server);

    await tester.enterText(find.byType(TextField), 'a');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.pumpAndSettle();

    expect(
      server
          .requestsTo('/tracks/search')
          .map((r) => r.url.queryParameters['q']),
      ['abc'],
    );
    _expectOnlyResultsFor('abc');
  });

  testWidgets('clearing the field ignores answers still in flight', (
    tester,
  ) async {
    final server = _searchServer({'abc': const Duration(seconds: 1)});
    await _pumpSearch(tester, server);

    await _type(tester, 'abc');
    await tester.enterText(find.byType(TextField), '');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    _expectOnlyResultsFor(null);
    expect(find.text('Search your library'), findsOneWidget);
  });

  testWidgets('an empty answer shows No results', (tester) async {
    final server = FakeServer()..healthyEmpty();
    await _pumpSearch(tester, server);

    await _type(tester, 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No results'), findsOneWidget);
  });
}
