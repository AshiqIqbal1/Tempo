import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_labels.dart';
import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/page_header.dart';

/// What Play sample says.
const voiceSampleText = "Hi, I'm your Tempo assistant. This is how I sound.";

// Sizes the board draws that the tokens do not have.
const double _gap = 10;
const double _cardPadding = 14;
const double _badgeHeight = 22;
const double _badgeIcon = 14;
const double _fieldMinHeight = 52;
const double _visibleOptions = 5;
const double _selectedTint = 0.14;
const double _badgeTint = 0.18;
const Duration _unfold = Duration(milliseconds: 200);

/// Settings, Assistant: the voice the assistant speaks with, the switches for
/// how voice mode behaves, whether Contacts is allowed for calls, and whether a
/// confirmed call is placed at once instead of opening the phone app.
class AssistantSettingsPage extends ConsumerStatefulWidget {
  const AssistantSettingsPage({super.key});

  @override
  ConsumerState<AssistantSettingsPage> createState() =>
      _AssistantSettingsPageState();
}

class _AssistantSettingsPageState extends ConsumerState<AssistantSettingsPage>
    with WidgetsBindingObserver {
  bool _open = false;

  /// The Contacts permission as the phone last said. Null until it answers.
  ContactsStatus? _contacts;
  String? _problem;

  /// The Phone permission as the phone last said. Null until it answers.
  bool? _callAllowed;

  /// The Phone prompt was just refused, so the switch stayed off.
  bool _directRefused = false;

  /// A Phone prompt is open, so another tap does not ask twice.
  bool _asking = false;

  /// Counts the samples played, so an older one does not undo a newer one.
  int _sample = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_readContacts());
    unawaited(_readCallPermission());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// The person may have changed the permission in the phone's settings.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_readContacts());
      unawaited(_readCallPermission());
    }
  }

  /// Only looks. It never shows the system prompt and never reads a contact.
  Future<void> _readContacts() async {
    ContactsStatus? status;
    try {
      status = await ref.read(contactsPortProvider).status();
    } on Object {
      status = null;
    }
    if (mounted) setState(() => _contacts = status);
  }

  /// Only looks. It never shows the system prompt.
  Future<void> _readCallPermission() async {
    bool? allowed;
    try {
      allowed = await ref.read(dialerPortProvider).canCallDirectly();
    } on Object {
      allowed = null;
    }
    if (mounted) setState(() => _callAllowed = allowed);
  }

  /// Turning it on asks Android for the Phone permission at this moment and
  /// only then; a refusal leaves the switch off, and calls keep opening the
  /// phone app. Turning it off never asks.
  Future<void> _setDirectCalls(bool on) async {
    final settings = ref.read(assistantSettingsProvider.notifier);
    if (!on) {
      setState(() => _directRefused = false);
      await settings.setPlaceCallsDirectly(false);
      return;
    }
    if (_asking) return;
    _asking = true;
    bool allowed;
    try {
      allowed = await ref.read(dialerPortProvider).requestCallPermission();
    } on Object {
      allowed = false;
    } finally {
      _asking = false;
    }
    if (allowed) await settings.setPlaceCallsDirectly(true);
    if (mounted) {
      setState(() {
        _callAllowed = allowed;
        _directRefused = !allowed;
      });
    }
  }

  Future<void> _openContactsSettings() async {
    try {
      await ref.read(contactsPortProvider).openSettings();
    } on Object {
      // The phone has no settings page to open. Nothing to tell.
    }
  }

  SpeechVoice? _current() {
    final s = ref.read(assistantSettingsProvider);
    final name = s.voiceName;
    final locale = s.voiceLocale;
    return name == null || locale == null
        ? null
        : SpeechVoice(name: name, locale: locale);
  }

  Future<void> _choose(SpeechVoice? voice) async {
    final settings = ref.read(assistantSettingsProvider.notifier);
    final client = ref.read(speechClientProvider);
    setState(() => _open = false);
    await settings.setVoice(voice?.name, voice?.locale);
    await client.useVoice(voice);
  }

  /// Says the sample in [voice]. A preview then puts the chosen voice back, so
  /// that trying one does not choose it.
  Future<void> _say(SpeechVoice? voice, {required bool preview}) async {
    final client = ref.read(speechClientProvider);
    final chosen = _current();
    final mine = ++_sample;
    setState(() => _problem = null);
    try {
      await client.stop();
      await client.useVoice(voice);
      await client.speak(voiceSampleText);
    } on Object {
      if (mounted && mine == _sample) {
        setState(() => _problem = "Couldn't play the sample");
      }
    } finally {
      if (preview && mine == _sample) {
        await client.useVoice(mounted ? _current() : chosen);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final voices = ref.watch(deviceVoicesProvider);
    final settings = ref.watch(assistantSettingsProvider);
    final notifier = ref.read(assistantSettingsProvider.notifier);
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final gutter = TempoTokens.size.gutter;

    final labels = voiceLabels(voices.valueOrNull ?? const []);
    final name = settings.voiceName;
    final locale = settings.voiceLocale;
    final chosen = name == null || locale == null
        ? null
        : SpeechVoice(name: name, locale: locale);
    final chosenLabel = chosen == null
        ? null
        : labels.where((l) => l.voice == chosen).firstOrNull;

    return Scaffold(
      backgroundColor: c.bg,
      body: SafeArea(
        child: Column(
          children: [
            const PageHeader(title: 'Assistant'),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(gutter, sp.sm, gutter, sp.lg),
                children: [
                  _Card(
                    label: 'Voice',
                    children: [
                      _VoiceField(
                        title: chosen == null
                            ? 'Phone default'
                            : chosenLabel?.title ?? chosen.name,
                        description: chosen == null
                            ? 'Whatever voice your phone uses'
                            : chosenLabel?.description ?? chosen.locale,
                        open: _open,
                        onTap: () => setState(() => _open = !_open),
                      ),
                      AnimatedSize(
                        duration: context.motion(_unfold),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child: _open
                            ? _VoiceList(
                                voices: voices,
                                labels: labels,
                                chosen: chosen,
                                onChoose: (v) => unawaited(_choose(v)),
                                onPreview: (v) =>
                                    unawaited(_say(v, preview: true)),
                              )
                            : const SizedBox(width: double.infinity),
                      ),
                      Padding(
                        padding: EdgeInsets.only(top: sp.sm),
                        child: Wrap(
                          spacing: _gap,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _SampleChip(
                              onPressed: () =>
                                  unawaited(_say(chosen, preview: false)),
                            ),
                            _Badge(needsNetwork: chosenLabel?.needsNetwork),
                          ],
                        ),
                      ),
                      if (_problem != null)
                        Padding(
                          padding: EdgeInsets.only(top: sp.xs),
                          child: Text(
                            _problem!,
                            style: t.bodySmall.copyWith(color: c.danger),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: _gap),
                  _SwitchCard(
                    key: const Key('settings-row-spoken'),
                    switchKey: const Key('settings-switch-spoken'),
                    icon: Icons.record_voice_over_outlined,
                    title: 'Speak replies',
                    subtitle: 'Say "Playing" and the song name',
                    value: settings.spokenReplies,
                    onChanged: (on) => unawaited(notifier.setSpokenReplies(on)),
                  ),
                  const SizedBox(height: _gap),
                  _SwitchCard(
                    key: const Key('settings-row-captions'),
                    switchKey: const Key('settings-switch-captions'),
                    icon: Icons.closed_caption_outlined,
                    title: 'Captions in voice mode',
                    subtitle: 'Show the words under the orb',
                    value: settings.captions,
                    onChanged: (on) => unawaited(notifier.setCaptions(on)),
                  ),
                  const SizedBox(height: _gap),
                  _SwitchCard(
                    key: const Key('settings-row-video-call-mic'),
                    switchKey: const Key('settings-switch-video-call-mic'),
                    icon: Icons.mic_none_outlined,
                    title: 'Video call microphone',
                    subtitle: 'Hear me from further away',
                    value: settings.videoCallMic,
                    onChanged: (on) => unawaited(notifier.setVideoCallMic(on)),
                  ),
                  const SizedBox(height: _gap),
                  _ContactsCard(
                    status: _contacts,
                    refused: ref.watch(contactsPromptRefusedProvider),
                    onOpenSettings: () => unawaited(_openContactsSettings()),
                  ),
                  const SizedBox(height: _gap),
                  _SwitchCard(
                    key: const Key('settings-row-direct-calls'),
                    switchKey: const Key('settings-switch-direct-calls'),
                    icon: Icons.phone_forwarded_outlined,
                    title: 'Place calls without opening the phone app',
                    subtitle: _directSubtitle(
                      on: settings.placeCallsDirectly,
                      allowed: _callAllowed,
                      refused: _directRefused,
                    ),
                    value: settings.placeCallsDirectly,
                    onChanged: (on) => unawaited(_setDirectCalls(on)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the direct calls row says under its name. Every line says what the
/// phone app does, since it is the way a call always works when it cannot
/// ring at once.
String _directSubtitle({
  required bool on,
  required bool? allowed,
  required bool refused,
}) {
  if (refused) {
    return 'Phone permission was not allowed, so the phone app opens instead';
  }
  if (!on) {
    return 'Off: the phone app opens with the number filled in. '
        'Turning it on asks for the Phone permission';
  }
  if (allowed == false) {
    return 'Phone permission is not allowed yet, so the phone app opens '
        'instead. You are asked at your first call';
  }
  return 'A call to a name you are sure of rings at once. '
      'Emergency numbers still open the phone app';
}

/// A rounded panel on the surface colour. Its [Material] lets the ink of
/// whatever is tapped inside show above the colour.
class _Panel extends StatelessWidget {
  const _Panel({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.surface2,
        borderRadius: TempoTokens.radius.cardAll,
      ),
      child: ClipRRect(
        borderRadius: TempoTokens.radius.cardAll,
        child: Material(type: MaterialType.transparency, child: child),
      ),
    );
  }
}

/// A panel with a small capitals label over its content.
class _Card extends StatelessWidget {
  const _Card({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      child: Padding(
        padding: const EdgeInsets.all(_cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.only(bottom: TempoTokens.space.xs),
              child: Semantics(
                header: true,
                child: Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TempoTokens.type.label.copyWith(
                    color: context.colors.textSecondary,
                  ),
                ),
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// The box that shows the voice in use and opens the list.
class _VoiceField extends StatelessWidget {
  const _VoiceField({
    required this.title,
    required this.description,
    required this.open,
    required this.onTap,
  });

  final String title;
  final String description;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    return MergeSemantics(
      key: const Key('voice-field'),
      child: Semantics(
        button: true,
        expanded: open,
        child: Material(
          color: c.bg,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: TempoTokens.radius.thumbAll,
            side: BorderSide(
              color: c.outline,
              width: TempoTokens.size.hairlineWidth,
            ),
          ),
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: _fieldMinHeight),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: _cardPadding,
                  vertical: TempoTokens.space.xs,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: t.titleSmall.copyWith(color: c.text),
                          ),
                          Text(
                            description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall.copyWith(color: c.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: _gap),
                    Icon(
                      open
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: TempoTokens.size.icon,
                      color: c.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What opens under the field: Phone default, each voice of the phone, and
/// where to get more.
class _VoiceList extends StatelessWidget {
  const _VoiceList({
    required this.voices,
    required this.labels,
    required this.chosen,
    required this.onChoose,
    required this.onPreview,
  });

  final AsyncValue<List<SpeechVoice>> voices;
  final List<VoiceLabel> labels;
  final SpeechVoice? chosen;
  final void Function(SpeechVoice? voice) onChoose;
  final void Function(SpeechVoice? voice) onPreview;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;

    Widget note(Key key, String text, {Widget? leading}) => Padding(
      key: key,
      padding: EdgeInsets.symmetric(horizontal: _cardPadding, vertical: sp.sm),
      child: Row(
        children: [
          if (leading != null) ...[leading, SizedBox(width: sp.sm)],
          Expanded(
            child: Text(
              text,
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
    );

    final rows = <Widget>[
      _VoiceOption(
        optionKey: const Key('voice-option-default'),
        previewKey: const Key('voice-preview-default'),
        title: 'Phone default',
        description: 'Whatever voice your phone uses',
        selected: chosen == null,
        onChoose: () => onChoose(null),
        onPreview: () => onPreview(null),
      ),
      ...voices.when(
        data: (list) => list.isEmpty
            ? [note(const Key('voice-none'), 'No other voices found')]
            : [
                for (final label in labels)
                  _VoiceOption(
                    optionKey: Key('voice-option-${label.voice.name}'),
                    previewKey: Key('voice-preview-${label.voice.name}'),
                    title: label.title,
                    description: label.description,
                    selected: label.voice == chosen,
                    onChoose: () => onChoose(label.voice),
                    onPreview: () => onPreview(label.voice),
                  ),
              ],
        loading: () => [
          note(
            const Key('voice-loading'),
            'Looking for voices',
            leading: SizedBox.square(
              dimension: TempoTokens.size.icon,
              child: CircularProgressIndicator(
                strokeWidth: TempoTokens.size.spinnerStroke,
              ),
            ),
          ),
        ],
        error: (_, _) => [
          note(const Key('voice-none'), "Couldn't list the voices"),
        ],
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: sp.xs),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: TempoTokens.size.listRow * _visibleOptions,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: rows,
          ),
        ),
        Padding(
          key: const Key('voice-more'),
          padding: EdgeInsets.symmetric(
            horizontal: _cardPadding,
            vertical: sp.xs,
          ),
          child: Text(
            'More voices: Android settings, Text-to-speech',
            style: t.bodySmall.copyWith(color: c.textSecondary),
          ),
        ),
      ],
    );
  }
}

/// One row of the list. The current one has a check and the accent behind it;
/// every other one has a button that plays a sample without choosing it.
class _VoiceOption extends StatelessWidget {
  const _VoiceOption({
    required this.optionKey,
    required this.previewKey,
    required this.title,
    required this.description,
    required this.selected,
    required this.onChoose,
    required this.onPreview,
  });

  final Key optionKey;
  final Key previewKey;
  final String title;
  final String description;
  final bool selected;
  final VoidCallback onChoose;
  final VoidCallback onPreview;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = context.accent.color;
    const t = TempoTokens.type;
    return Material(
      key: optionKey,
      color: selected ? accent.withValues(alpha: _selectedTint) : null,
      type: selected ? MaterialType.canvas : MaterialType.transparency,
      borderRadius: selected ? TempoTokens.radius.thumbAll : null,
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: MergeSemantics(
              child: Semantics(
                button: true,
                selected: selected,
                child: InkWell(
                  onTap: onChoose,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: TempoTokens.size.minTouch,
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: _cardPadding,
                        vertical: TempoTokens.space.xs,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.titleSmall.copyWith(color: c.text),
                                ),
                                Text(
                                  description,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.bodySmall.copyWith(
                                    color: c.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (selected)
                            Icon(
                              Icons.check_rounded,
                              size: TempoTokens.size.icon,
                              color: accent,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!selected)
            IconButton(
              key: previewKey,
              tooltip: 'Play a sample',
              onPressed: onPreview,
              icon: const Icon(Icons.play_circle_outline_rounded),
              color: c.textSecondary,
            ),
        ],
      ),
    );
  }
}

/// The Play sample chip: a 36 dp pill on the raised surface, with the tap
/// target padded out to the minimum.
class _SampleChip extends StatelessWidget {
  const _SampleChip({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return FilledButton.icon(
      key: const Key('voice-play-sample'),
      onPressed: onPressed,
      icon: Icon(Icons.play_arrow_rounded, size: TempoTokens.size.iconSmall),
      label: const Text('Play sample'),
      style: FilledButton.styleFrom(
        backgroundColor: c.surface3,
        foregroundColor: c.text,
        minimumSize: Size(0, TempoTokens.size.chipHeight),
        padding: EdgeInsets.symmetric(horizontal: TempoTokens.space.md),
        shape: const StadiumBorder(),
        textStyle: TempoTokens.type.chip,
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    );
  }
}

/// Says whether the chosen voice works offline. [needsNetwork] is null for the
/// phone default and for a voice the phone does not list, where nothing says.
class _Badge extends StatelessWidget {
  const _Badge({required this.needsNetwork});

  final bool? needsNetwork;

  @override
  Widget build(BuildContext context) {
    final accent = context.accent.color;
    final (icon, label) = switch (needsNetwork) {
      true => (Icons.cloud_outlined, 'Needs network'),
      false => (Icons.smartphone_rounded, 'On this phone, offline'),
      null => (Icons.smartphone_rounded, "Your phone's own voice"),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: accent.withValues(alpha: _badgeTint),
        borderRadius: TempoTokens.radius.pillAll,
      ),
      child: SizedBox(
        height: _badgeHeight,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: TempoTokens.space.xs),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: _badgeIcon, color: accent),
              SizedBox(width: TempoTokens.space.xxs),
              Text(
                label,
                maxLines: 1,
                style: TempoTokens.type.caption.copyWith(
                  color: accent,
                  fontWeight: FontWeight.w700,
                  fontVariations: const [FontVariation('wght', 700)],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A card with an icon, two lines and a switch. The whole card flips it, and a
/// screen reader hears one labelled switch.
class _SwitchCard extends StatelessWidget {
  const _SwitchCard({
    super.key,
    required this.switchKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final Key switchKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    return MergeSemantics(
      child: _Panel(
        child: InkWell(
          onTap: () => onChanged(!value),
          child: Padding(
            padding: const EdgeInsets.all(_cardPadding),
            child: Row(
              children: [
                Icon(icon, size: TempoTokens.size.icon, color: c.textSecondary),
                SizedBox(width: TempoTokens.space.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: t.titleSmall.copyWith(color: c.text)),
                      Text(
                        subtitle,
                        style: t.bodySmall.copyWith(color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                SizedBox(width: TempoTokens.space.sm),
                Switch(key: switchKey, value: value, onChanged: onChanged),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The Contacts row: whether "call Mum" may look in the phone's contacts, and
/// a button for the phone's settings, the one place to change it.
class _ContactsCard extends StatelessWidget {
  const _ContactsCard({
    required this.status,
    required this.refused,
    required this.onOpenSettings,
  });

  final ContactsStatus? status;

  /// The prompt was refused during this run of the app.
  final bool refused;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final (state, subtitle) = switch (status) {
      ContactsStatus.granted => ('On', 'Calls stay on this phone'),
      ContactsStatus.permanentlyDenied => (
        'Off',
        'Turn it on in the phone settings to call people',
      ),
      ContactsStatus.denied when refused => (
        'Off',
        'Turn it on in the phone settings to call people',
      ),
      ContactsStatus.denied => (
        'Not asked yet',
        'Asked the first time you say call',
      ),
      null => ('', ''),
    };
    return _Panel(
      key: const Key('settings-row-contacts'),
      child: Padding(
        padding: const EdgeInsets.all(_cardPadding),
        child: Row(
          children: [
            Icon(
              Icons.contacts_outlined,
              size: TempoTokens.size.icon,
              color: c.textSecondary,
            ),
            SizedBox(width: TempoTokens.space.sm),
            Expanded(
              child: MergeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Contacts',
                      style: t.titleSmall.copyWith(color: c.text),
                    ),
                    if (state.isNotEmpty)
                      Wrap(
                        spacing: TempoTokens.space.xs,
                        children: [
                          Text(
                            state,
                            style: t.bodySmall.copyWith(
                              color: status == ContactsStatus.granted
                                  ? context.accent.color
                                  : c.text,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            subtitle,
                            style: t.bodySmall.copyWith(color: c.textSecondary),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
            SizedBox(width: TempoTokens.space.sm),
            TextButton(
              key: const Key('settings-contacts-open'),
              onPressed: onOpenSettings,
              child: const Text('Open settings'),
            ),
          ],
        ),
      ),
    );
  }
}
