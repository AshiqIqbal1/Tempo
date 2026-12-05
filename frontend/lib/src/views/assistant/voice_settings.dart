import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/page_header.dart';
import 'package:tempo/src/widgets/settings_group.dart';

/// What Play sample says.
const voiceSampleText = "Hi, I'm your Tempo assistant. This is how I sound.";

/// Choose which of the phone's own voices the assistant speaks with, and hear
/// it before leaving.
class VoiceSettingsPage extends ConsumerStatefulWidget {
  const VoiceSettingsPage({super.key});

  @override
  ConsumerState<VoiceSettingsPage> createState() => _VoiceSettingsPageState();
}

class _VoiceSettingsPageState extends ConsumerState<VoiceSettingsPage> {
  String? _problem;

  SpeechVoice? _current() {
    final s = ref.read(assistantSettingsProvider);
    final name = s.voiceName;
    final locale = s.voiceLocale;
    return name == null || locale == null
        ? null
        : SpeechVoice(name: name, locale: locale);
  }

  Future<void> _choose(SpeechVoice? voice) async {
    await ref
        .read(assistantSettingsProvider.notifier)
        .setVoice(voice?.name, voice?.locale);
    await ref.read(speechClientProvider).useVoice(voice);
  }

  Future<void> _playSample() async {
    final client = ref.read(speechClientProvider);
    setState(() => _problem = null);
    try {
      await client.stop();
      await client.useVoice(_current());
      await client.speak(voiceSampleText);
    } on Object {
      if (mounted) setState(() => _problem = "Couldn't play the sample");
    }
  }

  @override
  Widget build(BuildContext context) {
    final voices = ref.watch(deviceVoicesProvider);
    final settings = ref.watch(assistantSettingsProvider);
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final gutter = TempoTokens.size.gutter;
    final accent = context.accent.color;

    Widget radio(bool on) => Icon(
      on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
      color: on ? accent : c.textTertiary,
    );

    return Scaffold(
      backgroundColor: c.bg,
      body: SafeArea(
        child: ListView(
          children: [
            const PageHeader(title: 'Voice'),
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, sp.xs, gutter, 0),
              child: Text(
                "The assistant speaks with your phone's own voices. Nothing "
                'is sent anywhere to make them.',
                style: t.bodySmall.copyWith(color: c.textSecondary),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, sp.md, gutter, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  key: const Key('voice-play-sample'),
                  onPressed: () => unawaited(_playSample()),
                  icon: const Icon(Icons.volume_up_rounded),
                  label: const Text('Play sample'),
                ),
              ),
            ),
            if (_problem != null)
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, sp.xs, gutter, 0),
                child: Text(
                  _problem!,
                  style: t.bodySmall.copyWith(color: c.danger),
                ),
              ),
            SettingsGroup(
              label: 'Voice',
              cardKey: const Key('voice-options'),
              children: [
                SettingsRow(
                  key: const Key('voice-option-default'),
                  title: 'Phone default',
                  subtitle: 'Whatever voice your phone uses',
                  leading: radio(settings.voiceName == null),
                  onTap: () => unawaited(_choose(null)),
                  trailing: const SizedBox.shrink(),
                ),
                ...voices.when(
                  data: (list) => list.isEmpty
                      ? [
                          SettingsRow(
                            key: const Key('voice-none'),
                            title: 'No other voices found',
                            subtitle:
                                'Install more in your phone settings under '
                                'text to speech.',
                          ),
                        ]
                      : [
                          for (final voice in list)
                            SettingsRow(
                              key: Key('voice-option-${voice.name}'),
                              title: voice.name,
                              subtitle: voice.locale,
                              leading: radio(
                                settings.voiceName == voice.name &&
                                    settings.voiceLocale == voice.locale,
                              ),
                              onTap: () => unawaited(_choose(voice)),
                              trailing: const SizedBox.shrink(),
                            ),
                        ],
                  loading: () => [
                    SettingsRow(
                      key: const Key('voice-loading'),
                      title: 'Looking for voices',
                      leading: SizedBox.square(
                        dimension: TempoTokens.size.icon,
                        child: CircularProgressIndicator(
                          strokeWidth: TempoTokens.size.spinnerStroke,
                        ),
                      ),
                    ),
                  ],
                  error: (_, _) => [
                    SettingsRow(
                      key: const Key('voice-none'),
                      title: "Couldn't list the voices",
                    ),
                  ],
                ),
              ],
            ),
            SizedBox(height: sp.lg),
          ],
        ),
      ),
    );
  }
}
