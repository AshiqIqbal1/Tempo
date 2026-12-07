import 'package:flutter/material.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_card_parts.dart';
import 'package:tempo/src/widgets/sheet_handle.dart';

// The board's sizes for the call cards: the same family as the choice cards.
const double _cardRadius = 18;
const double _disc = 40;

/// What the call cards do when they are tapped. Each answer names the
/// question it is for, so a tap on an old card cannot act on a newer one.
class CallActions {
  const CallActions({
    required this.onConfirm,
    required this.onContinue,
    required this.onContinuePhone,
    required this.onChoose,
    required this.onCancel,
    required this.onOpenSettings,
  });

  /// Call on "Call Mum, mobile?".
  final void Function(int promptId) onConfirm;

  /// Continue on the Contacts explanation.
  final void Function(int promptId) onContinue;

  /// Continue on the Phone permission explanation.
  final void Function(int promptId) onContinuePhone;

  /// A card of "Which John do you mean?" or "Which number for Priya?".
  final void Function(int promptId, int index) onChoose;

  /// Cancel, on any of the cards.
  final VoidCallback onCancel;

  /// Open settings, on "Contacts is off".
  final void Function(int promptId) onOpenSettings;
}

/// The card under the assistant's question for the call that is being
/// arranged. The question itself is the reply's own text, so it is not drawn
/// again here. Nothing is dialed by showing a card: only a tap on Call (or on
/// a person's card) hands off to the phone app.
class CallPromptView extends StatelessWidget {
  const CallPromptView({
    super.key,
    required this.prompt,
    required this.actions,
  });

  final CallPrompt prompt;
  final CallActions actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: TempoTokens.space.xs),
      child: switch (prompt) {
        final CallConfirm p => _ConfirmCard(prompt: p, actions: actions),
        final CallChoose p => _ChooseCards(prompt: p, actions: actions),
        final CallExplain p => _ExplainCard(prompt: p, actions: actions),
        final CallPhoneExplain p => _PhoneExplainCard(
          prompt: p,
          actions: actions,
        ),
        CallWho() => Align(
          alignment: Alignment.centerLeft,
          child: _CancelPill(onTap: actions.onCancel),
        ),
        final CallContactsOff p => _ContactsOffCard(
          prompt: p,
          actions: actions,
        ),
      },
    );
  }
}

/// "Opened the phone app for Mum" (or "Calling Mum" when the call was placed
/// directly): what is left of a call once it is under way. There is no Undo:
/// a call cannot be taken back, and with the dialer the app cannot know
/// whether Call was pressed.
class CallOpenedNote extends StatelessWidget {
  const CallOpenedNote({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: Semantics(
        container: true,
        label: label,
        excludeSemantics: true,
        child: Row(
          key: const Key('call-opened-note'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.call_rounded, size: 16, color: context.accent.color),
            SizedBox(width: sp.xs),
            Flexible(
              child: Text(
                label,
                style: t.bodySmall.copyWith(color: c.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A button with the words a screen reader says in place of the short ones
/// on it ("Call" becomes "Call Mum, mobile").
class _Labelled extends StatelessWidget {
  const _Labelled({
    required this.label,
    required this.onTap,
    required this.child,
  });

  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    onTap: onTap,
    child: child,
  );
}

class _Shell extends StatelessWidget {
  const _Shell({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surface1,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(_cardRadius),
    ),
    child: Padding(padding: const EdgeInsets.all(14), child: child),
  );
}

class _Person extends StatelessWidget {
  const _Person();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.surface2,
        shape: BoxShape.circle,
      ),
      child: SizedBox.square(
        dimension: _disc,
        child: Icon(Icons.person_rounded, size: 22, color: context.colors.text),
      ),
    ),
  );
}

/// "Mobile · +61 400 000 121", then International when it applies.
List<Widget> _numberLines(
  BuildContext context, {
  required String? label,
  required String? number,
  required bool international,
}) {
  final c = context.colors;
  const t = TempoTokens.type;
  final parts = [
    if (label != null && label.trim().isNotEmpty) label.trim(),
    if (number != null && number.isNotEmpty) number,
  ];
  return [
    if (parts.isNotEmpty)
      Text(
        parts.join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: t.bodySmall.copyWith(color: c.textSecondary),
      ),
    if (international)
      Text(
        'International',
        style: t.bodySmall.copyWith(color: context.accent.color),
      ),
  ];
}

/// Who will be called: the name, the number's label and the number, with Call
/// and Cancel. A guess is said in the reply's words above it.
class _ConfirmCard extends StatelessWidget {
  const _ConfirmCard({required this.prompt, required this.actions});

  final CallConfirm prompt;
  final CallActions actions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final label = prompt.label?.trim();
    final who = label == null || label.isEmpty
        ? prompt.name
        : '${prompt.name}, ${label.toLowerCase()}';
    return _Shell(
      key: const Key('call-confirm-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const _Person(),
              SizedBox(width: sp.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      prompt.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleSmall.copyWith(color: c.text),
                    ),
                    ..._numberLines(
                      context,
                      label: prompt.label,
                      number: prompt.number,
                      international: prompt.international,
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: sp.sm),
          Wrap(
            spacing: sp.xs,
            runSpacing: sp.xs,
            children: [
              _Labelled(
                label: 'Call $who',
                onTap: () => actions.onConfirm(prompt.id),
                child: CardPill(
                  key: const Key('call-confirm'),
                  kind: PillKind.solid,
                  icon: Icons.call_rounded,
                  label: 'Call',
                  onTap: () => actions.onConfirm(prompt.id),
                ),
              ),
              _CancelPill(onTap: actions.onCancel),
            ],
          ),
        ],
      ),
    );
  }
}

class _CancelPill extends StatelessWidget {
  const _CancelPill({required this.onTap, this.label = 'Cancel'});

  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) => _Labelled(
    label: 'Cancel the call',
    onTap: onTap,
    child: CardPill(
      key: const Key('call-cancel'),
      kind: PillKind.quiet,
      label: label,
      onTap: onTap,
    ),
  );
}

/// Several people, or one person's several numbers, each a card with Call. A
/// tap on a card is the confirmation.
class _ChooseCards extends StatelessWidget {
  const _ChooseCards({required this.prompt, required this.actions});

  final CallChoose prompt;
  final CallActions actions;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final o in prompt.options)
          Padding(
            padding: EdgeInsets.only(bottom: sp.xs),
            child: _OptionCard(
              option: o,
              forNumbers: prompt.forNumbers,
              onTap: () => actions.onChoose(prompt.id, o.index),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: _CancelPill(onTap: actions.onCancel),
        ),
      ],
    );
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({
    required this.option,
    required this.forNumbers,
    required this.onTap,
  });

  final CallOption option;
  final bool forNumbers;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final label = option.label?.trim();
    final hasLabel = label != null && label.isNotEmpty;
    final title = forNumbers && hasLabel ? label : option.name;
    final spoken = StringBuffer('Call ${option.name}');
    if (hasLabel) spoken.write(', ${label.toLowerCase()}');
    final masked = option.maskedNumber;
    if (masked != null) {
      final end = masked.replaceAll(RegExp(r'[^0-9]'), '');
      if (end.isNotEmpty) spoken.write(', number ending $end');
    }
    if (option.international) spoken.write(', international');
    return Semantics(
      button: true,
      label: spoken.toString(),
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: c.surface1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_cardRadius),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('call-option-${option.index}'),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.all(sp.xs),
            child: Row(
              children: [
                const _Person(),
                SizedBox(width: sp.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleSmall.copyWith(color: c.text),
                      ),
                      ..._numberLines(
                        context,
                        label: forNumbers ? null : option.label,
                        number: masked,
                        international: option.international,
                      ),
                    ],
                  ),
                ),
                SizedBox(width: sp.xs),
                RoundPlayButton(
                  key: Key('call-option-call-${option.index}'),
                  background: context.accent.color,
                  iconColor: context.accent.onColor,
                  icon: Icons.call_rounded,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "To call someone I need to look in your contacts": Continue asks Android
/// for the permission, and More says what happens to names and numbers.
class _ExplainCard extends StatelessWidget {
  const _ExplainCard({required this.prompt, required this.actions});

  final CallExplain prompt;
  final CallActions actions;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    return Wrap(
      spacing: sp.xs,
      runSpacing: sp.xs,
      children: [
        CardPill(
          key: const Key('call-explain-continue'),
          kind: PillKind.solid,
          label: 'Continue',
          onTap: () => actions.onContinue(prompt.id),
        ),
        CardPill(
          key: const Key('call-explain-more'),
          kind: PillKind.ghost,
          label: 'More',
          onTap: () async {
            final go = await showCallContactsSheet(context);
            if (go) actions.onContinue(prompt.id);
          },
        ),
        _CancelPill(onTap: actions.onCancel),
      ],
    );
  }
}

/// "To ring people straight away I need permission to make phone calls":
/// Continue asks Android. The explanation is the reply's own text above it.
class _PhoneExplainCard extends StatelessWidget {
  const _PhoneExplainCard({required this.prompt, required this.actions});

  final CallPhoneExplain prompt;
  final CallActions actions;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    return Wrap(
      spacing: sp.xs,
      runSpacing: sp.xs,
      children: [
        CardPill(
          key: const Key('call-phone-continue'),
          kind: PillKind.solid,
          label: 'Continue',
          onTap: () => actions.onContinuePhone(prompt.id),
        ),
        _CancelPill(onTap: actions.onCancel),
      ],
    );
  }
}

/// "Contacts is off": the way to the phone's Settings.
class _ContactsOffCard extends StatelessWidget {
  const _ContactsOffCard({required this.prompt, required this.actions});

  final CallContactsOff prompt;
  final CallActions actions;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    return Wrap(
      spacing: sp.xs,
      runSpacing: sp.xs,
      children: [
        CardPill(
          key: const Key('call-open-settings'),
          kind: PillKind.solid,
          label: 'Open settings',
          onTap: () => actions.onOpenSettings(prompt.id),
        ),
        _CancelPill(onTap: actions.onCancel, label: 'Not now'),
      ],
    );
  }
}

/// What looking in the contacts means, from the bottom of the screen. True
/// when the person tapped Continue.
Future<bool> showCallContactsSheet(BuildContext context) async {
  final go = await showModalBottomSheet<bool>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    builder: (_) => const CallContactsSheet(),
  );
  return go ?? false;
}

/// The Contacts explanation: where names and numbers go, what the phone app
/// does, and that the phone maker's speech service may hear a spoken name.
class CallContactsSheet extends StatelessWidget {
  const CallContactsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    Widget line(String text) => Padding(
      padding: EdgeInsets.only(bottom: sp.sm),
      child: Text(text, style: t.body.copyWith(color: c.textSecondary)),
    );
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SheetHandle(),
            SizedBox(height: sp.md),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: TempoTokens.size.gutter,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Calling from your contacts',
                      style: t.titleMedium.copyWith(color: c.text),
                    ),
                  ),
                  SizedBox(height: sp.xs),
                  line(
                    'Tempo looks in your contacts only when you ask it to call '
                    'someone. Names and numbers stay on this phone. They are '
                    'never sent to the Tempo server or the AI model, and '
                    'nothing is saved.',
                  ),
                  line(
                    'Tempo then rings that number straight away. If that is '
                    'turned off or not allowed, it opens the phone app with '
                    'the number filled in, and you press Call.',
                  ),
                  line(
                    "If you say a name, the phone maker's speech service may "
                    'use its online service to hear it. That is part of your '
                    "phone, not of Tempo. Typing a name does not use it.",
                  ),
                  SizedBox(height: sp.xs),
                  Wrap(
                    spacing: sp.xs,
                    runSpacing: sp.xs,
                    children: [
                      CardPill(
                        key: const Key('call-sheet-continue'),
                        kind: PillKind.solid,
                        label: 'Continue',
                        onTap: () => Navigator.of(
                          context,
                          rootNavigator: true,
                        ).pop(true),
                      ),
                      CardPill(
                        key: const Key('call-sheet-close'),
                        kind: PillKind.quiet,
                        label: 'Not now',
                        onTap: () => Navigator.of(
                          context,
                          rootNavigator: true,
                        ).pop(false),
                      ),
                    ],
                  ),
                  SizedBox(height: sp.md),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
