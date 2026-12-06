import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/history.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/sheet_handle.dart';

/// Opens the list of earlier chats from the bottom of the screen.
Future<void> showChatHistory(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.7,
    ),
    builder: (_) => const ChatHistorySheet(),
  );
}

/// How long ago, in the words the list uses: "Just now", "5 min ago",
/// "2 hours ago", "Yesterday", "3 days ago", then the date.
String chatAgo(BuildContext context, DateTime now, DateTime at) {
  final passed = now.difference(at);
  if (passed.inMinutes < 1) return 'Just now';
  if (passed.inMinutes < 60) return '${passed.inMinutes} min ago';
  if (passed.inHours < 24) {
    return passed.inHours == 1 ? '1 hour ago' : '${passed.inHours} hours ago';
  }
  if (passed.inDays == 1) return 'Yesterday';
  if (passed.inDays < 7) return '${passed.inDays} days ago';
  return MaterialLocalizations.of(context).formatShortDate(at.toLocal());
}

/// The earlier chats, newest first. Tapping one opens it in the thread and
/// closes the list.
class ChatHistorySheet extends ConsumerStatefulWidget {
  const ChatHistorySheet({super.key});

  @override
  ConsumerState<ChatHistorySheet> createState() => _ChatHistorySheetState();
}

class _ChatHistorySheetState extends ConsumerState<ChatHistorySheet> {
  late Future<List<ChatSummary>> _chats;

  /// The chat being opened, so a second tap does nothing meanwhile.
  int? _opening;

  ChatController get _controller => ref.read(chatControllerProvider.notifier);

  @override
  void initState() {
    super.initState();
    _chats = _controller.listChats();
  }

  void _reload() {
    final chats = _controller.listChats();
    setState(() {
      _chats = chats;
    });
  }

  Future<void> _open(ChatSummary chat) async {
    if (_opening != null) return;
    setState(() => _opening = chat.id);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    var opened = false;
    try {
      opened = await _controller.openChat(chat.id);
    } on Object {
      opened = false;
    }
    if (mounted) navigator.pop();
    if (!opened) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text("Couldn't open that chat")),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final now = ref.watch(assistantNowProvider)();
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SheetHandle(),
          SizedBox(height: sp.md),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: TempoTokens.size.gutter),
            child: Semantics(
              header: true,
              child: Text(
                'Earlier chats',
                style: t.titleMedium.copyWith(color: c.text),
              ),
            ),
          ),
          SizedBox(height: sp.xs),
          Flexible(
            child: FutureBuilder<List<ChatSummary>>(
              future: _chats,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const _Centered(child: CircularProgressIndicator());
                }
                if (snap.hasError) {
                  return _Centered(
                    child: _Message(
                      icon: Icons.cloud_off_rounded,
                      text: "Couldn't load your chats",
                      action: TextButton(
                        key: const Key('assistant-history-retry'),
                        onPressed: _reload,
                        child: const Text('Try again'),
                      ),
                    ),
                  );
                }
                final chats = snap.data ?? const <ChatSummary>[];
                if (chats.isEmpty) {
                  return const _Centered(
                    child: _Message(
                      icon: Icons.history_rounded,
                      text: 'No earlier chats yet',
                    ),
                  );
                }
                return ListView.builder(
                  shrinkWrap: true,
                  padding: EdgeInsets.only(bottom: sp.md),
                  itemCount: chats.length,
                  itemBuilder: (context, i) => _ChatRow(
                    chat: chats[i],
                    ago: chatAgo(context, now, chats[i].updatedAt),
                    opening: _opening == chats[i].id,
                    onTap: () => _open(chats[i]),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SizedBox(height: 180, child: Center(child: child));
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: TempoTokens.size.icon, color: c.textSecondary),
        SizedBox(height: sp.xs),
        Text(text, style: t.body.copyWith(color: c.textSecondary)),
        if (action != null) ...[SizedBox(height: sp.xs), action!],
      ],
    );
  }
}

class _ChatRow extends StatelessWidget {
  const _ChatRow({
    required this.chat,
    required this.ago,
    required this.opening,
    required this.onTap,
  });

  final ChatSummary chat;
  final String ago;
  final bool opening;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final questions = chat.turns == 1
        ? '1 question'
        : '${chat.turns} questions';
    return InkWell(
      key: Key('assistant-history-item-${chat.id}'),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: TempoTokens.size.listRow),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: TempoTokens.size.gutter,
            vertical: sp.xs,
          ),
          child: Row(
            spacing: sp.sm,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      chat.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleSmall.copyWith(color: c.text),
                    ),
                    Text(
                      '$ago · $questions',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
              if (opening)
                SizedBox.square(
                  dimension: TempoTokens.size.iconSmall,
                  child: CircularProgressIndicator(
                    strokeWidth: TempoTokens.size.spinnerStroke,
                  ),
                )
              else
                Icon(Icons.chevron_right_rounded, color: c.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}
