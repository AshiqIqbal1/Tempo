import 'package:flutter/material.dart';

/// A tab's own stack of screens. Screens opened from the tab go on this
/// navigator, inside the app shell, so the mini player and the tab bar stay
/// below them. A screen pushed on the app's root navigator would cover both.
///
/// The system back button pops this stack first while [active] and it has
/// something to pop, then falls through to the app.
class TabNavigator extends StatefulWidget {
  const TabNavigator({super.key, required this.root, required this.active});

  /// The tab's first screen.
  final WidgetBuilder root;

  /// Whether this tab is the one showing. Back never pops a hidden tab.
  final bool active;

  @override
  State<TabNavigator> createState() => _TabNavigatorState();
}

class _TabNavigatorState extends State<TabNavigator> {
  final _key = GlobalKey<NavigatorState>();
  late final _observer = _DepthObserver(_depthChanged);
  bool _canPop = false;

  void _depthChanged() {
    final canPop = _key.currentState?.canPop() ?? false;
    if (canPop == _canPop || !mounted) return;
    // Observers fire during a navigator's own build or transition.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _canPop = canPop);
    });
  }

  @override
  Widget build(BuildContext context) {
    return NavigatorPopHandler(
      enabled: widget.active && _canPop,
      onPopWithResult: (_) => _key.currentState?.maybePop(),
      child: Navigator(
        key: _key,
        observers: [_observer],
        onGenerateRoute: (_) => MaterialPageRoute<void>(builder: widget.root),
      ),
    );
  }
}

class _DepthObserver extends NavigatorObserver {
  _DepthObserver(this._changed);

  final VoidCallback _changed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _changed();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _changed();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _changed();

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _changed();
}
