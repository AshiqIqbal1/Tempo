import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';

/// Full-screen voice mode slides up over everything, including the nav bar.
/// With Motion off, or Remove animations on, it simply appears.
Route<void> voicePageRoute(BuildContext context) {
  final slide = context.motion(const Duration(milliseconds: 280));
  return PageRouteBuilder<void>(
    fullscreenDialog: true,
    transitionDuration: slide,
    reverseTransitionDuration: slide,
    pageBuilder: (_, _, _) => const VoicePage(),
    transitionsBuilder: (context, animation, _, child) => SlideTransition(
      position: Tween(
        begin: const Offset(0, 1),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: child,
    ),
  );
}

/// Voice mode: an orb that listens, thinks and speaks, hands free. Tap the orb
/// to talk over the voice. Swipe down, press back or close to leave.
class VoicePage extends ConsumerStatefulWidget {
  const VoicePage({super.key});

  @override
  ConsumerState<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends ConsumerState<VoicePage>
    with WidgetsBindingObserver {
  late final VoiceController _voice;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _voice = ref.read(voiceControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_voice.start());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// A phone that is locked, or an app that went to the background, cannot
  /// keep the microphone: leave rather than sit on a dead orb.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _close();
    }
  }

  void _leave() {
    if (_leaving) return;
    _leaving = true;
    unawaited(_voice.leave());
  }

  void _close() {
    _leave();
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final voice = ref.watch(voiceControllerProvider);
    final settings = ref.watch(assistantSettingsProvider);
    ref.listen(voiceControllerProvider.select((s) => s.closing), (_, closing) {
      if (closing) _close();
    });
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final accent = context.accent.color;
    final errorLine =
        !settings.captions &&
            voice.orb.phase == OrbPhase.paused &&
            voice.orb.reason == PauseReason.error &&
            voice.reply.isNotEmpty
        ? voice.reply
        : null;
    final notice = voice.notice;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: c.bg,
        body: GestureDetector(
          key: const Key('voice-page'),
          behavior: HitTestBehavior.opaque,
          onVerticalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0) > 350) _close();
          },
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [accent.withValues(alpha: 0.30), c.bg],
                stops: const [0, 0.8],
              ),
            ),
            child: SafeArea(
              child: Column(
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.all(sp.xs),
                      child: IconButton(
                        key: const Key('voice-close'),
                        tooltip: 'Close voice mode',
                        onPressed: _close,
                        icon: const Icon(Icons.keyboard_arrow_down_rounded),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.symmetric(
                          horizontal: TempoTokens.size.gutter,
                          vertical: sp.md,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: TempoTokens.size.maxContentWidth,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              VoiceOrb(
                                phase: voice.orb.phase,
                                accent: accent,
                                level: voice.level,
                                onTap: () => unawaited(_voice.onOrbTap()),
                              ),
                              SizedBox(height: sp.lg),
                              if (settings.captions &&
                                  (voice.heard.isNotEmpty ||
                                      voice.reply.isNotEmpty))
                                Semantics(
                                  liveRegion: true,
                                  child: Column(
                                    key: const Key('voice-caption'),
                                    children: [
                                      if (voice.heard.isNotEmpty)
                                        Text(
                                          voice.heard,
                                          textAlign: TextAlign.center,
                                          style: t.body.copyWith(
                                            color: c.textSecondary,
                                          ),
                                        ),
                                      if (voice.reply.isNotEmpty)
                                        Padding(
                                          padding: EdgeInsets.only(top: sp.sm),
                                          child: Text(
                                            voice.reply,
                                            textAlign: TextAlign.center,
                                            style: t.titleMedium.copyWith(
                                              color: c.text,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              if (voice.undoId != null)
                                Padding(
                                  padding: EdgeInsets.only(top: sp.sm),
                                  child: OutlinedButton(
                                    key: const Key('voice-undo'),
                                    onPressed: () => unawaited(_voice.undo()),
                                    child: const Text('Undo'),
                                  ),
                                ),
                              if (errorLine != null)
                                Text(
                                  errorLine,
                                  textAlign: TextAlign.center,
                                  style: t.titleSmall.copyWith(color: c.warn),
                                ),
                              if (notice != null)
                                Padding(
                                  padding: EdgeInsets.only(top: sp.sm),
                                  child: Text(
                                    notice,
                                    key: const Key('voice-notice'),
                                    textAlign: TextAlign.center,
                                    style: t.bodySmall.copyWith(
                                      color: c.textTertiary,
                                    ),
                                  ),
                                ),
                              if (voice.pending != null)
                                _PendingLine(
                                  key: ValueKey(voice.pending),
                                  text: voice.pending!,
                                  onSend: (text) =>
                                      unawaited(_voice.confirmTranscript(text)),
                                  onDiscard: () =>
                                      unawaited(_voice.discardTranscript()),
                                ),
                              if (voice.canOpenSettings)
                                Padding(
                                  padding: EdgeInsets.only(top: sp.md),
                                  child: OutlinedButton(
                                    key: const Key('voice-open-settings'),
                                    onPressed: () =>
                                        unawaited(_voice.openMicSettings()),
                                    child: const Text('Open settings'),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A sentence the recognizer was unsure of, as a line the person can fix
/// before it is sent.
class _PendingLine extends StatefulWidget {
  const _PendingLine({
    super.key,
    required this.text,
    required this.onSend,
    required this.onDiscard,
  });

  final String text;
  final void Function(String text) onSend;
  final VoidCallback onDiscard;

  @override
  State<_PendingLine> createState() => _PendingLineState();
}

class _PendingLineState extends State<_PendingLine> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.text,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return Padding(
      padding: EdgeInsets.only(top: sp.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Did I hear that right?',
            textAlign: TextAlign.center,
            style: t.bodySmall.copyWith(color: c.textSecondary),
          ),
          SizedBox(height: sp.xs),
          TextField(
            key: const Key('voice-pending-field'),
            controller: _controller,
            minLines: 1,
            maxLines: 4,
            textInputAction: TextInputAction.send,
            onSubmitted: widget.onSend,
            style: t.body.copyWith(color: c.text),
          ),
          SizedBox(height: sp.xs),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton(
                key: const Key('voice-pending-discard'),
                onPressed: widget.onDiscard,
                child: const Text('Discard'),
              ),
              SizedBox(width: sp.xs),
              FilledButton(
                key: const Key('voice-pending-send'),
                onPressed: () => widget.onSend(_controller.text),
                child: const Text('Send'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
