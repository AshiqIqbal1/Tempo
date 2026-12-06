import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/appearance.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/appearance.dart';
import 'package:tempo/src/views/settings.dart';
import 'package:tempo/src/widgets/equalizer.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/screen_harness.dart';

/// S12 Settings: grouped cards (Playback, Appearance, Library). The account,
/// server, streaming quality, users and about rows of the mockup need
/// features this app does not have, so they are not drawn.
const _c = TempoTokens.colors;

final _posts = <Uri>[];
Completer<http.Response>? _hold;
Future<http.Response> Function(http.Request) _reply = (r) async =>
    http.Response('{}', 200);

Future<void> _open(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
  double width = 360,
  double height = 800,
  double textScale = 1.0,
  AppearanceStorage? appearance,
  FakeHandler? handler,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  setPhone(tester, width: width, height: height, textScale: textScale);
  await tester.pumpWidget(
    host(
      const Scaffold(body: SettingsView()),
      handler: handler,
      appearance: appearance,
    ),
  );
  await settleScreen(tester);
}

void _test(String name, Future<void> Function(WidgetTester tester) body) {
  testWidgets(name, (tester) {
    _posts.clear();
    _hold = null;
    _reply = (r) async => http.Response('{}', 200);
    return http.runWithClient(
      () => body(tester),
      () => MockClient((req) {
        if (req.method == 'POST') _posts.add(req.url);
        final hold = _hold;
        return hold != null ? hold.future : _reply(req);
      }),
    );
  });
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  group('layout', () {
    _test('a 40 sp display title and three groups of cards', (tester) async {
      await _open(tester);
      final title = tester.widget<Text>(find.text('Settings'));
      expect(title.style!.fontSize, 40);
      expect(title.style!.fontFamily, contains('Space Grotesk'));
      for (final label in ['PLAYBACK', 'APPEARANCE', 'LIBRARY']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('Equalizer'), findsOneWidget);
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Rescan library'), findsOneWidget);
    });

    _test('each group is a 20 dp card on the second surface', (tester) async {
      await _open(tester);
      for (final g in ['Playback', 'Appearance', 'Library']) {
        final card = tester.widget<DecoratedBox>(
          find.byKey(Key('settings-group-$g')),
        );
        final deco = card.decoration as BoxDecoration;
        expect(deco.color, _c.surface2, reason: g);
        expect(deco.borderRadius, TempoTokens.radius.cardAll, reason: g);
        expect(
          tester.getSize(find.byKey(Key('settings-group-$g'))).width,
          360 - 2 * TempoTokens.size.gutter,
          reason: g,
        );
      }
    });

    _test('rows are at least 60 dp, with an icon and a chevron', (
      tester,
    ) async {
      await _open(tester);
      for (final row in ['equalizer', 'appearance', 'scan']) {
        final f = find.byKey(Key('settings-row-$row'));
        expect(tester.getSize(f).height, greaterThanOrEqualTo(60), reason: row);
        expect(
          find.descendant(
            of: f,
            matching: find.byIcon(Icons.chevron_right_rounded),
          ),
          findsOneWidget,
          reason: row,
        );
      }
    });

    _test('labels are small capitals in the secondary colour', (tester) async {
      await _open(tester);
      final label = tester.widget<Text>(find.text('PLAYBACK'));
      expect(label.style!.fontSize, 12);
      expect(label.style!.color, _c.textSecondary);
    });
  });

  group('Equalizer row', () {
    _test('says Off until it is switched on', (tester) async {
      await _open(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-row-equalizer')),
          matching: find.text('Off'),
        ),
        findsOneWidget,
      );
    });

    _test('says On and the preset when it is on', (tester) async {
      await _open(tester, prefs: {'eq_enabled': true, 'eq_preset': 'Rock'});
      expect(find.text('On · Rock'), findsOneWidget);
    });

    _test('opens the equalizer sheet', (tester) async {
      await _open(tester);
      await tester.tap(find.byKey(const Key('settings-row-equalizer')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settleScreen(tester);
      expect(find.byType(EqualizerSheet), findsOneWidget);
    });

    _test('the subtitle follows a change made in the sheet', (tester) async {
      await _open(tester);
      await tester.tap(find.byKey(const Key('settings-row-equalizer')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settleScreen(tester);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      await tester.tapAt(const Offset(180, 20)); // the scrim above the sheet
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await settleScreen(tester);
      expect(find.byType(EqualizerSheet), findsNothing);
      expect(find.text('On · Flat'), findsOneWidget);
    });
  });

  group('Appearance row', () {
    _test('names the accent source in use', (tester) async {
      await _open(tester);
      expect(find.text('Cover colour'), findsOneWidget);
    });

    _test('names a fixed accent', (tester) async {
      await _open(
        tester,
        appearance: MemoryAppearanceStorage(
          const Appearance(accentSource: AccentSource.fixed),
        ),
      );
      expect(find.text('Tempo orange'), findsOneWidget);
    });

    _test('names the colour you picked', (tester) async {
      await _open(
        tester,
        appearance: MemoryAppearanceStorage(
          const Appearance(
            accentSource: AccentSource.fixed,
            accentPreset: AccentPreset.deepBlue,
          ),
        ),
      );
      expect(find.text('Deep blue'), findsOneWidget);
      expect(find.text('Tempo orange'), findsNothing);
    });

    _test('names every colour you can pick', (tester) async {
      for (final p in AccentPreset.values) {
        await _open(
          tester,
          appearance: MemoryAppearanceStorage(
            Appearance(accentSource: AccentSource.fixed, accentPreset: p),
          ),
        );
        expect(find.text(p.label), findsOneWidget, reason: p.label);
      }
    });

    _test('ignores the picked colour while the cover is the source', (
      tester,
    ) async {
      await _open(
        tester,
        appearance: MemoryAppearanceStorage(
          const Appearance(accentPreset: AccentPreset.rose),
        ),
      );
      expect(find.text('Cover colour'), findsOneWidget);
      expect(find.text('Rose'), findsNothing);
    });

    _test('opens the Appearance page', (tester) async {
      await _open(tester);
      await tester.tap(find.byKey(const Key('settings-row-appearance')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(AppearancePage), findsOneWidget);
    });
  });

  group('Rescan library row', () {
    _test('asks the server to scan and says it started', (tester) async {
      await _open(tester);
      await tester.tap(find.byKey(const Key('settings-row-scan')));
      await settleScreen(tester);
      expect(_posts.map((u) => u.path), ['/scan']);
      expect(
        find.text('Scan started. Pull to refresh the library.'),
        findsOneWidget,
      );
    });

    _test('shows a spinner and cannot be tapped twice while it waits', (
      tester,
    ) async {
      await _open(tester);
      _hold = Completer<http.Response>();
      await tester.tap(find.byKey(const Key('settings-row-scan')));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-row-scan')));
      await tester.pump();
      expect(_posts, hasLength(1));
      _hold!.complete(http.Response('{}', 200));
      await settleScreen(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    _test('says so when the server cannot be reached', (tester) async {
      await _open(tester);
      _reply = (r) => throw http.ClientException('down');
      await tester.tap(find.byKey(const Key('settings-row-scan')));
      await settleScreen(tester);
      expect(find.text('Could not reach the server'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });

  group('small screens and big text', () {
    for (final scale in [1.0, 1.3]) {
      for (final w in [360.0, 320.0]) {
        _test('${w.toInt()} dp at ${scale}x does not overflow', (tester) async {
          await _open(
            tester,
            width: w,
            height: 568,
            textScale: scale,
            prefs: {'eq_enabled': true, 'eq_preset': 'Electronic'},
          );
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -300),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        });
      }
    }

    _test('every row is a 48 dp touch target', (tester) async {
      await _open(tester);
      for (final row in ['equalizer', 'appearance', 'scan']) {
        expect(
          tester.getSize(find.byKey(Key('settings-row-$row'))).height,
          greaterThanOrEqualTo(TempoTokens.size.minTouch),
        );
      }
    });
  });
}
