import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/settings_group.dart';

/// The Assistant group in Settings for a server that has no assistant: one
/// row that says so, instead of a group that is simply missing.
///
/// Shown only once the server has answered, so it never claims the assistant
/// is off while that is still not known.
class AssistantOffSettingsGroup extends ConsumerWidget {
  const AssistantOffSettingsGroup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final known = ref.watch(
      assistantAvailabilityProvider.select((a) => a.loaded),
    );
    if (!known) return const SizedBox.shrink();
    return const SettingsGroup(
      label: 'Assistant',
      cardKey: Key('settings-group-Assistant'),
      children: [AssistantOffSettingsRow()],
    );
  }
}

/// "Assistant", "Not set up on this server" and an Off tag. Read only: no
/// switches, no voice, nothing to open.
class AssistantOffSettingsRow extends StatelessWidget {
  const AssistantOffSettingsRow({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SettingsRow(
      key: const Key('settings-row-assistant-off'),
      leading: Icon(
        Icons.auto_awesome_rounded,
        color: c.textSecondary,
        size: TempoTokens.size.icon,
      ),
      title: 'Assistant',
      subtitle: 'Not set up on this server',
      trailing: const _OffTag(),
    );
  }
}

/// The small "Off" badge, in the secondary colours so it does not look like
/// something to act on.
class _OffTag extends StatelessWidget {
  const _OffTag();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface3,
        borderRadius: TempoTokens.radius.pillAll,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: TempoTokens.space.xs,
          vertical: TempoTokens.space.xxs,
        ),
        child: Text(
          'Off',
          style: TempoTokens.type.caption.copyWith(color: c.textSecondary),
        ),
      ),
    );
  }
}
