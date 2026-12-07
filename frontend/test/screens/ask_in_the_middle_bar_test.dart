import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/widgets/mini_player.dart';
import 'package:tempo/src/widgets/nav_bar.dart';

import '../assistant/ui_support.dart';
import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// The bottom bar on every page, as the captain picked it ("Ask in the
/// middle"): the mini player on top, then Library, Search, a middle Ask tab,
/// Playlists and Settings. The Ask tab is the Assistant, so it comes and goes
/// with the server, and the other four stay in the same order without it.
void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  final navBar = find.byType(TempoNavBar);

  /// The icons of the bar's slots, left to right. The selected tab draws its
  /// filled icon, the others their outlined one.
  List<IconData> slots(WidgetTester tester) {
    final icons = find
        .descendant(of: navBar, matching: find.byType(Icon))
        .evaluate()
        .map((e) => e.widget as Icon)
        .toList();
    final withX = [
      for (final i in icons)
        (icon: i.icon!, x: tester.getCenter(find.byWidget(i)).dx),
    ]..sort((a, b) => a.x.compareTo(b.x));
    return [for (final s in withX) s.icon];
  }

  void shellTest(
    String name,
    Future<void> Function(WidgetTester tester, AssistantUi ui) body, {
    AssistantUi Function()? make,
  }) {
    clientTestWidgets(name, (tester) async {
      final ui = make?.call() ?? AssistantUi();
      addTearDown(ui.dispose);
      await body(tester, ui);
    }, respond: LibraryServer().call);
  }

  Future<void> openShell(
    WidgetTester tester,
    AssistantUi ui, {
    FakeHandler? handler,
  }) async {
    await showAssistant(
      tester,
      ui,
      const HomeScreen(),
      handler: handler ?? FakeHandler(),
    );
    await settleScreen(tester);
  }

  group('the five slots', () {
    shellTest('Library, Search, Ask, Playlists, Settings, in that order', (
      tester,
      ui,
    ) async {
      await openShell(tester, ui);
      expect(slots(tester), [
        Icons.library_music_rounded, // selected: the page is the Library
        Icons.search_rounded,
        Icons.auto_awesome_outlined,
        Icons.queue_music_outlined,
        Icons.settings_outlined,
      ]);
    });

    shellTest('Ask is the third of five, with two tabs each side', (
      tester,
      ui,
    ) async {
      await openShell(tester, ui);
      final all = slots(tester);
      expect(all, hasLength(5));
      expect(all[2], Icons.auto_awesome_outlined);
      expect(all.sublist(0, 2), [
        Icons.library_music_rounded,
        Icons.search_rounded,
      ]);
      expect(all.sublist(3), [
        Icons.queue_music_outlined,
        Icons.settings_outlined,
      ]);
    });

    shellTest('the Assistant tab is called Ask, not Assistant', (
      tester,
      ui,
    ) async {
      await openShell(tester, ui);
      await tester.tap(find.byIcon(Icons.auto_awesome_outlined));
      await settleScreen(tester);
      final pill = find.byKey(const Key('nav-selected-pill'));
      expect(
        find.descendant(of: pill, matching: find.text('Ask')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: navBar, matching: find.text('Assistant')),
        findsNothing,
      );
      // The selected tab is the middle one.
      expect(slots(tester), [
        Icons.library_music_outlined,
        Icons.search_rounded,
        Icons.auto_awesome_rounded,
        Icons.queue_music_outlined,
        Icons.settings_outlined,
      ]);
    });

    shellTest('the selected tab is an accent pill with its name', (
      tester,
      ui,
    ) async {
      await openShell(tester, ui);
      final pill = find.byKey(const Key('nav-selected-pill'));
      expect(pill, findsOneWidget);
      expect(
        find.descendant(of: pill, matching: find.text('Library')),
        findsOneWidget,
      );
      // The other four are bare icons.
      expect(find.byKey(const Key('nav-item')), findsNWidgets(4));
    });

    shellTest('each tab opens its page and the bar stays', (tester, ui) async {
      await openShell(tester, ui);
      for (final icon in [
        Icons.search_rounded,
        Icons.queue_music_outlined,
        Icons.settings_outlined,
        Icons.library_music_outlined,
      ]) {
        await tester.tap(
          find.descendant(of: navBar, matching: find.byIcon(icon)),
        );
        await settleScreen(tester);
        expect(navBar.hitTestable(), findsOneWidget, reason: '$icon');
        expect(slots(tester), hasLength(5), reason: '$icon');
      }
    });
  });

  group('without the Assistant', () {
    shellTest(
      'Ask stays in the middle when the server has no assistant',
      (tester, ui) async {
        await openShell(tester, ui);
        expect(slots(tester), [
          Icons.library_music_rounded,
          Icons.search_rounded,
          Icons.auto_awesome_outlined,
          Icons.queue_music_outlined,
          Icons.settings_outlined,
        ]);
      },
      make: () => AssistantUi(fakeBackend: false),
    );
  });

  group('the mini player sits above the bar', () {
    shellTest('mini player first, then the bar, at the bottom of every page', (
      tester,
      ui,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(7, title: 'Nenjukkule'));
      await openShell(tester, ui, handler: handler);
      handler.markPlaying(true);
      await tester.pump();

      final mini = find.byKey(const Key('mini-card'));
      expect(mini, findsOneWidget);
      expect(find.byType(MiniPlayer), findsOneWidget);

      void expectStacked(String page) {
        final miniBottom = tester.getBottomLeft(mini).dy;
        final barTop = tester.getTopLeft(navBar).dy;
        expect(miniBottom, lessThanOrEqualTo(barTop), reason: page);
        expect(
          tester.getBottomLeft(navBar).dy,
          lessThanOrEqualTo(tester.view.physicalSize.height / 2),
          reason: '$page: the bar is on screen',
        );
      }

      expectStacked('Library');
      for (final entry in {
        'Search': Icons.search_rounded,
        'Playlists': Icons.queue_music_outlined,
        'Settings': Icons.settings_outlined,
      }.entries) {
        await tester.tap(
          find.descendant(of: navBar, matching: find.byIcon(entry.value)),
        );
        await settleScreen(tester);
        expectStacked(entry.key);
      }
    });
  });

  group('the Ask page has the bottom to itself', () {
    final mini = find.byKey(const Key('mini-card'));
    final input = find.byKey(const Key('assistant-input'));

    Future<void> openTab(WidgetTester tester, IconData icon) async {
      await tester.tap(
        find.descendant(of: navBar, matching: find.byIcon(icon)),
      );
      await settleScreen(tester);
    }

    shellTest('no mini player on Ask while a song plays, back on the rest', (
      tester,
      ui,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(7, title: 'Nenjukkule'));
      await openShell(tester, ui, handler: handler);
      handler.markPlaying(true);
      await tester.pump();
      expect(mini, findsOneWidget);

      await openTab(tester, Icons.auto_awesome_outlined);
      expect(mini, findsNothing);
      expect(find.byType(MiniPlayer), findsNothing);

      for (final icon in [
        Icons.search_rounded,
        Icons.queue_music_outlined,
        Icons.settings_outlined,
        Icons.library_music_outlined,
      ]) {
        await openTab(tester, icon);
        expect(mini, findsOneWidget, reason: '$icon');
      }
    });

    shellTest('playback keeps going and the mini player returns as it was', (
      tester,
      ui,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(7, title: 'Nenjukkule'));
      await openShell(tester, ui, handler: handler);
      handler.markPlaying(true);
      await tester.pump();

      await openTab(tester, Icons.auto_awesome_outlined);
      await openTab(tester, Icons.search_rounded);
      expect(mini, findsOneWidget);
      expect(
        find.descendant(of: mini, matching: find.text('Nenjukkule')),
        findsOneWidget,
      );
      expect(handler.playbackState.value.playing, isTrue);
    });

    shellTest('the chat box sits right above the bar, with no gap', (
      tester,
      ui,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(7, title: 'Nenjukkule'));
      await openShell(tester, ui, handler: handler);
      handler.markPlaying(true);
      await tester.pump();

      await openTab(tester, Icons.auto_awesome_outlined);
      expect(input, findsOneWidget);
      final gap = tester.getTopLeft(navBar).dy - tester.getBottomLeft(input).dy;
      // Only the composer's own padding, well under a mini player's height.
      expect(gap, lessThan(48));
    });
  });
}
