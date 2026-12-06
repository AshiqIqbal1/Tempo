import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/models/smart_rules.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/page_header.dart';
import 'package:tempo/src/widgets/sheet_handle.dart';
import 'package:tempo/src/widgets/state_views.dart';

/// The rules a person can add to a smart playlist, in the order they are
/// offered. [key] is the name the server uses for the rule.
enum _Field {
  artist('artist', 'Artist', _Kind.text),
  album('album', 'Album', _Kind.text),
  genre('genre', 'Genre', _Kind.text),
  year('year', 'Year', _Kind.number, hint: 'For example 1997'),
  yearMin('year_min', 'Year from', _Kind.number, hint: 'For example 1990'),
  yearMax('year_max', 'Year to', _Kind.number, hint: 'For example 1999'),
  decade('decade', 'Decade', _Kind.decade),
  playedWithinDays(
    'played_within_days',
    'Played in the last (days)',
    _Kind.number,
    hint: 'Number of days',
  ),
  addedWithinDays(
    'added_within_days',
    'Added in the last (days)',
    _Kind.number,
    hint: 'Number of days',
  ),
  minPlays(
    'min_plays',
    'Played at least (times)',
    _Kind.number,
    hint: 'Number of plays',
  ),
  maxPlays(
    'max_plays',
    'Played at most (times)',
    _Kind.number,
    hint: 'Number of plays',
    note: '0 means never played.',
  ),
  liked('liked', 'Liked', _Kind.flag);

  const _Field(this.key, this.label, this.kind, {this.hint, this.note});

  final String key;
  final String label;
  final _Kind kind;
  final String? hint;
  final String? note;
}

enum _Kind { text, number, decade, flag }

/// One rule the person has added: its value lives in a controller, or in
/// [decade] or [on].
class _Rule {
  _Rule(this.field, {String text = '', this.decade})
    : controller = TextEditingController(text: text);

  final _Field field;
  final TextEditingController controller;
  int? decade;

  /// Whether a Liked rule is on. It starts on: adding the rule is asking for it.
  bool on = true;

  void dispose() => controller.dispose();
}

/// Makes a smart playlist or changes the rules of one: a name, rules the
/// person adds one by one, a limit and an order, with how many tracks the
/// rules keep shown as they change.
///
/// Pops with the saved [PlaylistModel] when it saved, else with nothing.
class SmartPlaylistEditor extends ConsumerStatefulWidget {
  const SmartPlaylistEditor({
    super.key,
    this.playlist,
    this.previewDelay = const Duration(milliseconds: 350),
  });

  /// The playlist whose rules are changed, or null for a new one.
  final PlaylistModel? playlist;

  /// How long to wait after a change before counting again, so typing a word
  /// asks once and not once per letter.
  final Duration previewDelay;

  @override
  ConsumerState<SmartPlaylistEditor> createState() =>
      _SmartPlaylistEditorState();
}

class _SmartPlaylistEditorState extends ConsumerState<SmartPlaylistEditor> {
  static const _maxDigits = 6;
  static const _maxTextLength = 200;
  static const _maxNameLength = 120;
  static const _firstDecade = 1900;

  final _name = TextEditingController();
  final _limit = TextEditingController();
  final _rules = <_Rule>[];
  String? _order;

  Timer? _pause;
  int _asked = 0;
  String? _lastAsked;
  int? _count;
  String? _countError;
  bool _counting = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final playlist = widget.playlist;
    if (playlist != null) {
      _name.text = playlist.name;
      _fill(playlist.rules ?? const SmartRules());
    }
    _recount();
  }

  @override
  void dispose() {
    _pause?.cancel();
    _name.dispose();
    _limit.dispose();
    for (final rule in _rules) {
      rule.dispose();
    }
    super.dispose();
  }

  /// Shows [rules] as rows, fields and chips.
  void _fill(SmartRules rules) {
    void text(_Field f, String? v) {
      if (v != null) _rules.add(_Rule(f, text: v));
    }

    void number(_Field f, int? v) {
      if (v != null) _rules.add(_Rule(f, text: '$v'));
    }

    text(_Field.artist, rules.artist);
    text(_Field.album, rules.album);
    text(_Field.genre, rules.genre);
    number(_Field.year, rules.year);
    number(_Field.yearMin, rules.yearMin);
    number(_Field.yearMax, rules.yearMax);
    final decade = rules.decade;
    if (decade != null) _rules.add(_Rule(_Field.decade, decade: decade));
    number(_Field.playedWithinDays, rules.playedWithinDays);
    number(_Field.addedWithinDays, rules.addedWithinDays);
    number(_Field.minPlays, rules.minPlays);
    number(_Field.maxPlays, rules.maxPlays);
    if (rules.liked) _rules.add(_Rule(_Field.liked));
    _order = rules.order;
    final limit = rules.limit;
    if (limit != null) _limit.text = '$limit';
  }

  /// The rules as they stand. A rule with no value yet is left out.
  SmartRules _collect() {
    _Rule? rule(_Field f) {
      for (final r in _rules) {
        if (r.field == f) return r;
      }
      return null;
    }

    String? text(_Field f) {
      final v = rule(f)?.controller.text.trim() ?? '';
      return v.isEmpty ? null : v;
    }

    int? number(_Field f) =>
        int.tryParse(rule(f)?.controller.text.trim() ?? '');

    return SmartRules(
      artist: text(_Field.artist),
      album: text(_Field.album),
      genre: text(_Field.genre),
      year: number(_Field.year),
      yearMin: number(_Field.yearMin),
      yearMax: number(_Field.yearMax),
      decade: rule(_Field.decade)?.decade,
      playedWithinDays: number(_Field.playedWithinDays),
      addedWithinDays: number(_Field.addedWithinDays),
      minPlays: number(_Field.minPlays),
      maxPlays: number(_Field.maxPlays),
      liked: rule(_Field.liked)?.on ?? false,
      order: _order,
      limit: int.tryParse(_limit.text.trim()),
    );
  }

  /// Something changed: count again once the changes pause.
  void _changed() {
    _pause?.cancel();
    _pause = Timer(widget.previewDelay, _recount);
    setState(() {});
  }

  /// Counts the tracks the rules keep. Only the answer to the latest question
  /// is shown, however the answers arrive.
  Future<void> _recount() async {
    final rules = _collect();
    final key = jsonEncode(rules.toJson());
    if (key == _lastAsked) {
      if (_counting) setState(() => _counting = false);
      return;
    }
    _lastAsked = key;
    final id = ++_asked;
    if (mounted) setState(() => _counting = true);
    try {
      final n = await ref.read(playlistRepositoryProvider).previewSmart(rules);
      if (!mounted || id != _asked) return;
      setState(() {
        _count = n;
        _countError = null;
        _counting = false;
      });
    } catch (e) {
      if (!mounted || id != _asked) return;
      setState(() {
        _countError = describeError(e);
        _counting = false;
      });
    }
  }

  bool get _canSave => _name.text.trim().isNotEmpty && !_saving;

  Future<void> _save() async {
    if (!_canSave) return;
    setState(() => _saving = true);
    final repository = ref.read(playlistRepositoryProvider);
    final name = _name.text.trim();
    final rules = _collect();
    final existing = widget.playlist;
    try {
      final saved = existing == null
          ? await repository.createSmart(name, rules)
          : await repository.updateSmart(existing.id, name, rules);
      if (saved == null) throw const BadResponseException();
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (mounted) showErrorSnackBar(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _addRule() async {
    final used = {for (final r in _rules) r.field};
    final field = await showModalBottomSheet<_Field>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => _Sheet(
        title: 'Add a rule',
        children: [
          for (final f in _Field.values)
            if (!used.contains(f))
              ListTile(
                key: Key('rule-option-${f.key}'),
                title: Text(f.label),
                onTap: () => Navigator.pop(ctx, f),
              ),
        ],
      ),
    );
    if (field == null || !mounted) return;
    setState(() => _rules.add(_Rule(field)));
    _changed();
  }

  void _removeRule(_Rule rule) {
    setState(() => _rules.remove(rule));
    // The controller may still be in use by the row that is leaving.
    WidgetsBinding.instance.addPostFrameCallback((_) => rule.dispose());
    _changed();
  }

  Future<void> _pickDecade(_Rule rule) async {
    final thisDecade = DateTime.now().year ~/ 10 * 10;
    final decades = {
      for (var d = thisDecade; d >= _firstDecade; d -= 10) d,
      ?rule.decade,
    }.toList()..sort((a, b) => b.compareTo(a));
    final picked = await showModalBottomSheet<int>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => _Sheet(
        title: 'Decade',
        children: [
          for (final d in decades)
            ListTile(
              title: Text('${d}s'),
              selected: d == rule.decade,
              onTap: () => Navigator.pop(ctx, d),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => rule.decade = picked);
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;
    final editing = widget.playlist != null;
    final unused = _Field.values.length > _rules.length;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            PageHeader(
              title: editing ? 'Edit smart playlist' : 'New smart playlist',
            ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(z.gutter, sp.md, z.gutter, sp.lg),
                children: [
                  TextField(
                    key: const Key('smart-name'),
                    controller: _name,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.next,
                    inputFormatters: [
                      LengthLimitingTextInputFormatter(_maxNameLength),
                    ],
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      hintText: 'Playlist name',
                    ),
                  ),
                  SizedBox(height: sp.lg),
                  _Section(
                    title: 'Rules',
                    note: _rules.isEmpty
                        ? 'With no rules every track is in. Add a rule to '
                              'narrow it down.'
                        : 'A track must match every rule.',
                  ),
                  for (final rule in _rules)
                    Padding(
                      key: ObjectKey(rule),
                      padding: EdgeInsets.only(bottom: sp.sm),
                      child: _RuleRow(
                        rule: rule,
                        onChanged: _changed,
                        onRemove: () => _removeRule(rule),
                        onPickDecade: () => _pickDecade(rule),
                        maxText: _maxTextLength,
                        maxDigits: _maxDigits,
                      ),
                    ),
                  if (unused)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: PillButton(
                        key: const Key('smart-add-rule'),
                        label: 'Add a rule',
                        icon: Icons.add_rounded,
                        primary: false,
                        onPressed: _addRule,
                      ),
                    ),
                  SizedBox(height: sp.lg),
                  const _Section(title: 'Limit'),
                  TextField(
                    key: const Key('smart-limit'),
                    controller: _limit,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(_maxDigits),
                    ],
                    onChanged: (_) => _changed(),
                    decoration: const InputDecoration(hintText: 'No limit'),
                  ),
                  SizedBox(height: sp.lg),
                  const _Section(title: 'Order'),
                  Wrap(
                    spacing: sp.xs,
                    runSpacing: sp.xs,
                    children: [
                      for (final (label, value) in const [
                        ('Default', null),
                        ('Recently added', SmartRules.orderRecentlyAdded),
                        ('Most played', SmartRules.orderMostPlayed),
                        ('Random', SmartRules.orderRandom),
                      ])
                        TempoChip(
                          label: label,
                          selected: _order == value,
                          onTap: () {
                            setState(() => _order = value);
                            _changed();
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: c.surface1,
                border: Border(top: BorderSide(color: c.hairline)),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: z.gutter,
                    vertical: sp.sm,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _previewText(),
                          key: const Key('smart-preview'),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: t.titleSmall.copyWith(
                            color: _countError != null
                                ? c.danger
                                : (_counting ? c.textSecondary : c.text),
                          ),
                        ),
                      ),
                      SizedBox(width: sp.sm),
                      FilledButton(
                        key: const Key('smart-save'),
                        onPressed: _canSave ? _save : null,
                        child: const Text('Save'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// How many tracks the rules keep, or why that is not known.
  String _previewText() {
    final error = _countError;
    if (error != null) return error;
    final n = _count;
    if (n == null) return 'Counting tracks…';
    if (n == 0) return 'No tracks match';
    return '${countLabel(n, 'track')} ${n == 1 ? 'matches' : 'match'}';
  }
}

/// A small heading over a part of the form, with an optional line of help.
class _Section extends StatelessWidget {
  const _Section({required this.title, this.note});

  final String title;
  final String? note;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final note = this.note;
    return Padding(
      padding: EdgeInsets.only(bottom: sp.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: t.titleMedium.copyWith(color: c.text)),
          ),
          if (note != null)
            Text(note, style: t.bodySmall.copyWith(color: c.textSecondary)),
        ],
      ),
    );
  }
}

/// A rule: what it is about, its value and a button to take it away.
class _RuleRow extends StatelessWidget {
  const _RuleRow({
    required this.rule,
    required this.onChanged,
    required this.onRemove,
    required this.onPickDecade,
    required this.maxText,
    required this.maxDigits,
  });

  final _Rule rule;
  final VoidCallback onChanged;
  final VoidCallback onRemove;
  final VoidCallback onPickDecade;
  final int maxText;
  final int maxDigits;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const r = TempoTokens.radius;
    const sp = TempoTokens.space;
    final c = context.colors;
    final field = rule.field;
    final key = field.key;

    final Widget value;
    switch (field.kind) {
      case _Kind.flag:
        value = Align(
          alignment: Alignment.centerLeft,
          child: Switch(
            key: Key('rule-$key-value'),
            value: rule.on,
            onChanged: (on) {
              rule.on = on;
              onChanged();
            },
          ),
        );
      case _Kind.decade:
        final decade = rule.decade;
        value = Material(
          color: c.surface3,
          borderRadius: r.thumbAll,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: Key('rule-$key-value'),
            onTap: onPickDecade,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: TempoTokens.size.fieldHeight,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: sp.md),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        decade == null ? 'Choose a decade' : '${decade}s',
                        style: t.body.copyWith(
                          color: decade == null ? c.textTertiary : c.text,
                        ),
                      ),
                    ),
                    Icon(Icons.expand_more_rounded, color: c.textSecondary),
                  ],
                ),
              ),
            ),
          ),
        );
      case _Kind.text:
      case _Kind.number:
        final number = field.kind == _Kind.number;
        value = TextField(
          key: Key('rule-$key-value'),
          controller: rule.controller,
          keyboardType: number ? TextInputType.number : TextInputType.text,
          textCapitalization: number
              ? TextCapitalization.none
              : TextCapitalization.words,
          inputFormatters: [
            if (number) FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(number ? maxDigits : maxText),
          ],
          onChanged: (_) => onChanged(),
          decoration: InputDecoration(
            hintText: field.hint ?? field.label,
            fillColor: c.surface3,
          ),
        );
    }

    return DecoratedBox(
      key: Key('rule-$key'),
      decoration: BoxDecoration(color: c.surface2, borderRadius: r.cardAll),
      child: Padding(
        padding: EdgeInsets.fromLTRB(sp.md, sp.sm, sp.xxs, sp.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: sp.xxs),
                    child: Text(
                      field.label,
                      style: t.label.copyWith(color: c.textSecondary),
                    ),
                  ),
                  value,
                  if (field.note != null)
                    Padding(
                      padding: EdgeInsets.only(top: sp.xxs),
                      child: Text(
                        field.note!,
                        style: t.bodySmall.copyWith(color: c.textSecondary),
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              key: Key('rule-$key-remove'),
              tooltip: 'Remove ${field.label} rule',
              onPressed: onRemove,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

/// A bottom sheet with a handle, a title and a list under it.
class _Sheet extends StatelessWidget {
  const _Sheet({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SheetHandle(),
          SizedBox(height: sp.md),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: z.gutter),
            child: Semantics(
              header: true,
              child: Text(title, style: t.titleMedium.copyWith(color: c.text)),
            ),
          ),
          SizedBox(height: sp.xs),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.only(bottom: sp.md),
              children: children,
            ),
          ),
        ],
      ),
    );
  }
}
