import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/audio/stream_quality.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/views/settings.dart';
import 'package:frontend/src/views/streaming_quality.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/screen_harness.dart';

/// C5: Settings > Streaming quality. Two groups, Mobile quality and Wi-Fi
/// quality, each one radio list. Every choice applies at once and is kept.
const _c = TempoTokens.colors;

Future<void> _open(
  WidgetTester tester, {
  StreamingStorage? storage,
  Widget? home,
}) async {
  SharedPreferences.setMockInitialValues({});
  setPhone(tester);
  await tester.pumpWidget(
    host(home ?? const StreamingQualityPage(), streaming: storage),
  );
  await settleScreen(tester);
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.tap(f);
  await settleScreen(tester, rounds: 2);
}

bool _selected(WidgetTester tester, String key) => find
    .descendant(
      of: find.byKey(Key(key)),
      matching: find.byIcon(Icons.radio_button_checked_rounded),
    )
    .evaluate()
    .isNotEmpty;

void main() {
  setUpAll(() async {
    await loadBundledFonts();
  });

  group('layout', () {
    testWidgets('a back button, the title and two labelled groups', (
      tester,
    ) async {
      await _open(tester);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.text('Streaming quality'), findsOneWidget);
      expect(find.text('MOBILE QUALITY'), findsOneWidget);
      expect(find.text('WI-FI QUALITY'), findsOneWidget);
    });

    testWidgets('four choices in each group, with what each one is', (
      tester,
    ) async {
      await _open(tester);
      for (final name in ['original', 'high', 'medium', 'low']) {
        for (final side in ['mobile', 'wifi']) {
          expect(
            find.byKey(Key('streaming-$side-$name')),
            findsOneWidget,
            reason: '$side $name',
          );
        }
      }
      expect(find.text('Opus 128 kbps'), findsNWidgets(2));
      expect(find.text('Opus 96 kbps'), findsNWidgets(2));
      expect(find.text('Opus 64 kbps'), findsNWidgets(2));
      expect(
        find.text('The file as it is, never re-encoded'),
        findsNWidgets(2),
      );
    });

    testWidgets('says when a change takes effect', (tester) async {
      await _open(tester);
      expect(
        find.text(
          'Applies to the next queue you start. A queue already playing '
          'keeps its quality.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('groups are 20 dp cards on the second surface', (tester) async {
      await _open(tester);
      for (final g in ['mobile', 'wifi']) {
        final deco =
            tester
                    .widget<DecoratedBox>(find.byKey(Key('streaming-group-$g')))
                    .decoration
                as BoxDecoration;
        expect(deco.color, _c.surface2, reason: g);
        expect(deco.borderRadius, TempoTokens.radius.cardAll, reason: g);
      }
    });

    testWidgets('rows are at least 64 dp tall', (tester) async {
      await _open(tester);
      for (final side in ['mobile', 'wifi']) {
        for (final name in ['original', 'high', 'medium', 'low']) {
          expect(
            tester.getSize(find.byKey(Key('streaming-$side-$name'))).height,
            greaterThanOrEqualTo(64),
            reason: '$side $name',
          );
        }
      }
    });
  });

  group('choices', () {
    testWidgets('Medium on mobile data and Original on Wi-Fi to begin with', (
      tester,
    ) async {
      await _open(tester);
      expect(_selected(tester, 'streaming-mobile-medium'), isTrue);
      expect(_selected(tester, 'streaming-mobile-original'), isFalse);
      expect(_selected(tester, 'streaming-wifi-original'), isTrue);
      expect(_selected(tester, 'streaming-wifi-medium'), isFalse);
    });

    testWidgets('choosing a mobile quality applies and saves it', (
      tester,
    ) async {
      final storage = MemoryStreamingStorage();
      await _open(tester, storage: storage);
      await _tap(tester, 'streaming-mobile-high');
      expect(_selected(tester, 'streaming-mobile-high'), isTrue);
      expect(_selected(tester, 'streaming-mobile-medium'), isFalse);
      expect(storage.read().mobile, StreamQuality.high);
    });

    testWidgets('choosing a Wi-Fi quality leaves mobile alone', (tester) async {
      final storage = MemoryStreamingStorage();
      await _open(tester, storage: storage);
      await _tap(tester, 'streaming-wifi-low');
      expect(_selected(tester, 'streaming-wifi-low'), isTrue);
      expect(_selected(tester, 'streaming-mobile-medium'), isTrue);
      expect(storage.read(), const StreamingSettings(wifi: StreamQuality.low));
    });

    testWidgets('a choice made here is shown again on the next visit', (
      tester,
    ) async {
      final storage = MemoryStreamingStorage();
      await _open(tester, storage: storage);
      await _tap(tester, 'streaming-mobile-low');
      await _open(tester, storage: storage);
      expect(_selected(tester, 'streaming-mobile-low'), isTrue);
    });

    testWidgets('the back button goes back', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const StreamingQualityPage(),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(StreamingQualityPage), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(StreamingQualityPage), findsNothing);
    });
  });

  group('the audio handler', () {
    testWidgets('is told the quality in force, and again when the network '
        'changes', (tester) async {
      SharedPreferences.setMockInitialValues({});
      setPhone(tester);
      final handler = FakeHandler();
      final network = StreamController<NetworkKind>();
      addTearDown(network.close);
      await tester.pumpWidget(
        host(
          const Scaffold(body: SizedBox()),
          handler: handler,
          network: network.stream,
        ),
      );
      await settleScreen(tester);
      // Before the phone reports its network: the data-saving quality.
      expect(handler.streamQuality, StreamQuality.medium);

      network.add(NetworkKind.wifi);
      await settleScreen(tester);
      expect(handler.streamQuality, StreamQuality.original);

      network.add(NetworkKind.mobile);
      await settleScreen(tester);
      expect(handler.streamQuality, StreamQuality.medium);
    });
  });

  group('Settings row', () {
    Future<void> openSettings(
      WidgetTester tester, {
      StreamingStorage? storage,
    }) async {
      SharedPreferences.setMockInitialValues({});
      setPhone(tester);
      await tester.pumpWidget(
        host(const Scaffold(body: SettingsView()), streaming: storage),
      );
      await settleScreen(tester);
    }

    testWidgets('names both qualities', (tester) async {
      await openSettings(tester);
      expect(find.text('Mobile Medium · Wi-Fi Original'), findsOneWidget);
    });

    testWidgets('follows a change made on the page', (tester) async {
      final storage = MemoryStreamingStorage();
      await openSettings(tester, storage: storage);
      await tester.tap(find.byKey(const Key('settings-row-streaming')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settleScreen(tester);
      await _tap(tester, 'streaming-mobile-high');
      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await settleScreen(tester);
      expect(find.text('Mobile High · Wi-Fi Original'), findsOneWidget);
    });

    testWidgets('opens the Streaming quality page', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('settings-row-streaming')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settleScreen(tester);
      expect(find.byType(StreamingQualityPage), findsOneWidget);
    });
  });
}
