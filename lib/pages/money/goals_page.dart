part of '../money_pages.dart';

// ---------------------------------------------------------------------------
// Savings goals

class GoalsPage extends StatefulWidget {
  const GoalsPage({super.key});

  @override
  State<GoalsPage> createState() => _GoalsPageState();
}

class _GoalsPageState extends State<GoalsPage> {
  late Future<List<Goal>> _goals = GoalService().goals();

  /// Also called from Undo toasts, which outlive the page: once it is
  /// closed there is nothing left to refresh.
  void _reload() {
    if (!mounted) return;
    setState(() {
      _goals = GoalService().goals();
    });
  }

  Future<void> _edit([Goal? existing]) async {
    final saved = await showDialog<Goal>(
      context: context,
      builder: (_) => _GoalDialog(existing: existing),
    );
    if (saved == null) return;
    await GoalService().save(saved);
    _reload();
  }

  Future<void> _move(Goal goal, {required bool add}) async {
    final amount = await _askAmount(
      context,
      title: add ? 'Add to ${goal.name}' : 'Take out of ${goal.name}',
      max: add ? null : goal.saved,
    );
    if (amount == null) return;
    await GoalService().contribute(goal.id, add ? amount : -amount);
    _reload();
    if (!mounted) return;
    final reachedNow =
        add && goal.saved < goal.target && goal.saved + amount >= goal.target;
    AppSnackbar.success(
      context,
      reachedNow
          ? 'Goal reached: ${goal.name}!'
          : add
          ? '${formatRupees(amount)} put towards ${goal.name}.'
          : '${formatRupees(amount)} taken out of ${goal.name}.',
    );
  }

  Future<void> _delete(Goal goal) async {
    final contributions = await GoalService().contributions(goal.id);
    if (!mounted) return;
    final saved = contributions.fold<double>(
      0,
      (sum, c) => sum + (c['amount'] as num).toDouble(),
    );
    final confirmed = await confirmDestructive(
      context,
      title: 'Delete ${goal.name}?',
      message: contributions.isEmpty
          ? 'The goal will be removed.'
          : 'The goal and its ${contributions.length} saving '
                '${contributions.length == 1 ? 'entry' : 'entries'} '
                '(${formatRupees(saved)}) will be removed.',
    );
    if (!confirmed || !mounted) return;
    await GoalService().delete(goal.id);
    _reload();
    if (!mounted) return;
    AppSnackbar.info(
      context,
      '${goal.name} deleted.',
      actionLabel: 'Undo',
      onAction: () async {
        await GoalService().save(goal);
        for (final c in contributions) {
          await GoalService().restoreContribution(Map.of(c));
        }
        _reload();
      },
    );
  }

  Future<void> _history(Goal goal) async {
    await showAppSheet<void>(
      context: context,
      builder: (_) => _GoalHistorySheet(goal: goal, onChanged: _reload),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Savings goals')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _edit,
        icon: const Icon(Icons.add),
        label: const Text('New goal'),
      ),
      body: FutureBuilder<List<Goal>>(
        future: _goals,
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: LoadError(
                  what: 'your goals',
                  onRetry: _reload,
                  error: snap.error,
                ),
              ),
            );
          }
          final goals = snap.data;
          if (goals == null) {
            return const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 96),
            children: [
              _constrained(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (goals.isEmpty)
                      const EmptyState(
                        card: true,
                        icon: Icons.flag_outlined,
                        title: 'No goals yet',
                        message:
                            'Saving for a trip, a phone or a rainy day? Set an '
                            'amount and a date and see how much to put aside '
                            'each month.',
                      ),
                    for (final g in goals)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: GoalTile(
                          goal: g,
                          onAdd: () => _move(g, add: true),
                          onTakeOut: g.saved > 0
                              ? () => _move(g, add: false)
                              : null,
                          onHistory: () => _history(g),
                          onEdit: () => _edit(g),
                          onDelete: () => _delete(g),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Money put into and taken out of [goal], each removable when added by
/// mistake. [onChanged] refreshes the page behind the sheet.
class _GoalHistorySheet extends StatefulWidget {
  final Goal goal;
  final VoidCallback onChanged;

  const _GoalHistorySheet({required this.goal, required this.onChanged});

  @override
  State<_GoalHistorySheet> createState() => _GoalHistorySheetState();
}

class _GoalHistorySheetState extends State<_GoalHistorySheet> {
  late Future<List<Map<String, Object?>>> _rows = GoalService().contributions(
    widget.goal.id,
  );

  void _reload() {
    if (mounted) {
      setState(() {
        _rows = GoalService().contributions(widget.goal.id);
      });
    }
    widget.onChanged();
  }

  Future<void> _delete(Map<String, Object?> c) async {
    final amount = (c['amount'] as num).toDouble();
    final date = DateFormat(
      'd MMM yyyy',
    ).format(DateTime.parse(c['date'] as String));
    final what = amount < 0
        ? '${formatRupees(-amount)} taken out on $date'
        : '${formatRupees(amount)} put in on $date';
    final confirmed = await confirmDestructive(
      context,
      title: amount < 0 ? 'Delete this withdrawal?' : 'Delete this deposit?',
      message: '$what will be removed from ${widget.goal.name}.',
    );
    if (!confirmed || !mounted) return;
    final row = Map<String, Object?>.of(c);
    await GoalService().deleteContribution(c['id'] as String);
    _reload();
    if (!mounted) return;
    AppSnackbar.info(
      context,
      'Entry deleted.',
      actionLabel: 'Undo',
      onAction: () async {
        await GoalService().restoreContribution(row);
        _reload();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return GlassContainer(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
      borderRadius: 24,
      sheet: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(widget.goal.name, style: AppTextStyles.h2)),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
                tooltip: 'Close',
              ),
            ],
          ),
          const SizedBox(height: 8),
          Flexible(
            child: FutureBuilder<List<Map<String, Object?>>>(
              future: _rows,
              builder: (context, snap) {
                if (snap.hasError) {
                  return LoadError(
                    what: 'the history',
                    onRetry: _reload,
                    error: snap.error,
                  );
                }
                final rows = snap.data;
                if (rows == null) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  );
                }
                if (rows.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Nothing put in yet.',
                      style: AppTextStyles.bodyMd.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  );
                }
                return ListView(
                  shrinkWrap: true,
                  children: [for (final c in rows) _contributionTile(c)],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _contributionTile(Map<String, Object?> c) {
    final amount = (c['amount'] as num).toDouble();
    final out = amount < 0;
    final note = c['note'] as String?;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        out ? Icons.remove_circle_outline : Icons.add_circle_outline,
        color: out ? AppColors.outflow : AppColors.income,
      ),
      title: Text(
        out ? 'Taken out' : 'Put in',
        style: AppTextStyles.bodyMd.copyWith(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        [
          DateFormat('d MMM yyyy').format(DateTime.parse(c['date'] as String)),
          if (note != null && note.isNotEmpty) note,
        ].join(' · '),
        style: AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            signedRupees(amount),
            style: AppTextStyles.bodyMd.copyWith(
              fontWeight: FontWeight.w600,
              color: out ? AppColors.outflow : AppColors.textPrimary,
            ),
          ),
          IconButton(
            tooltip: out ? 'Delete withdrawal' : 'Delete deposit',
            onPressed: () => _delete(c),
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 20,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

Future<double?> _askAmount(
  BuildContext context, {
  required String title,
  double? max,
}) async {
  final controller = TextEditingController();
  final value = await showDialog<double>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [_moneyFormatter],
        decoration: InputDecoration(
          prefixText: '₹ ',
          helperText: max == null ? null : 'Up to ${formatRupees(max)}',
        ),
        onSubmitted: (v) => Navigator.pop(context, double.tryParse(v)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, double.tryParse(controller.text)),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (value == null || value <= 0) return null;
  if (max != null && value > max + 0.001) {
    if (context.mounted) {
      AppSnackbar.error(
        context,
        'Only ${formatRupees(max)} is saved in this goal.',
      );
    }
    return null;
  }
  return value;
}

class GoalTile extends StatelessWidget {
  final Goal goal;
  final VoidCallback? onAdd;
  final VoidCallback? onTakeOut;
  final VoidCallback? onHistory;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final bool compact;

  const GoalTile({
    super.key,
    required this.goal,
    this.onAdd,
    this.onTakeOut,
    this.onHistory,
    this.onEdit,
    this.onDelete,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final g = goal;
    final needed = monthlyNeeded(g);
    final color = g.reached ? AppColors.income : AppColors.primary;
    final date = g.targetDate;
    final overdue = date != null && !g.reached && date.isBefore(DateTime.now());
    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 4, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                g.reached ? Icons.emoji_events_rounded : Icons.flag_rounded,
                color: g.reached ? AppColors.accent : color,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  g.name,
                  style: AppTextStyles.bodyLg.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (onEdit != null ||
                  onDelete != null ||
                  onTakeOut != null ||
                  onHistory != null)
                PopupMenuButton<String>(
                  tooltip: 'Options for ${g.name}',
                  onSelected: (v) => switch (v) {
                    'out' => onTakeOut?.call(),
                    'history' => onHistory?.call(),
                    'edit' => onEdit?.call(),
                    _ => onDelete?.call(),
                  },
                  itemBuilder: (_) => [
                    if (onTakeOut != null)
                      const PopupMenuItem(
                        value: 'out',
                        child: Text('Take money out'),
                      ),
                    if (onHistory != null)
                      const PopupMenuItem(
                        value: 'history',
                        child: Text('History'),
                      ),
                    if (onEdit != null)
                      const PopupMenuItem(value: 'edit', child: Text('Edit')),
                    if (onDelete != null)
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete'),
                      ),
                  ],
                )
              else
                const SizedBox(width: 12),
            ],
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Semantics(
              label:
                  '${g.name}: ${formatRupees(g.saved)} of '
                  '${formatRupees(g.target)} saved',
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: g.progress,
                      minHeight: 8,
                      backgroundColor: AppColors.surfaceVariant,
                      valueColor: AlwaysStoppedAnimation(color),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${formatRupees(g.saved)} of '
                          '${formatRupees(g.target)}',
                          style: AppTextStyles.bodyMd.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        '${(g.progress * 100).floor()}%',
                        style: AppTextStyles.bodySm.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (!compact) ...[
            const SizedBox(height: 4),
            Text(
              g.reached
                  ? 'Reached. Well done!'
                  : overdue
                  ? 'Target date passed · ${formatRupees(g.remaining)} to go'
                  : needed != null
                  ? '${formatRupees(needed)} a month to reach it by '
                        '${DateFormat('MMM yyyy').format(date!)}'
                  : '${formatRupees(g.remaining)} to go',
              style: AppTextStyles.bodySm.copyWith(
                color: overdue ? AppColors.outflow : AppColors.textSecondary,
              ),
            ),
          ],
          if (onAdd != null && !g.reached)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: onAdd,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add money'),
              ),
            ),
        ],
      ),
    );
  }
}

class _GoalDialog extends StatefulWidget {
  final Goal? existing;
  const _GoalDialog({this.existing});

  @override
  State<_GoalDialog> createState() => _GoalDialogState();
}

class _GoalDialogState extends State<_GoalDialog> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _target = TextEditingController(
    text: widget.existing == null
        ? ''
        : widget.existing!.target.toStringAsFixed(0),
  );
  late DateTime? _date = widget.existing?.targetDate;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 30),
      initialDate: _date ?? DateTime(now.year, now.month + 6, now.day),
    );
    if (picked != null) setState(() => _date = picked);
  }

  void _save() {
    final name = _name.text.trim();
    final target = double.tryParse(_target.text);
    if (name.isEmpty) {
      setState(() => _error = 'Name the goal.');
      return;
    }
    if (target == null || target <= 0) {
      setState(() => _error = 'Enter the amount you want to save.');
      return;
    }
    final e = widget.existing;
    Navigator.pop(
      context,
      Goal(
        id: e?.id ?? IdGenerator.uuid(),
        name: name,
        target: target,
        targetDate: _date,
        saved: e?.saved ?? 0,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'New goal' : 'Edit goal'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: widget.existing == null,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'What for?',
                hintText: 'e.g. Goa trip, new phone',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _target,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [_moneyFormatter],
              decoration: const InputDecoration(
                labelText: 'Amount to save',
                prefixText: '₹ ',
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.event_rounded, size: 18),
                    label: Text(
                      _date == null
                          ? 'By a date (optional)'
                          : 'By ${DateFormat('d MMM yyyy').format(_date!)}',
                    ),
                  ),
                ),
                if (_date != null)
                  IconButton(
                    tooltip: 'No date',
                    onPressed: () => setState(() => _date = null),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: AppTextStyles.bodySm.copyWith(color: AppColors.expense),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

/// Today card: the goals in progress, or a nudge to start one.
class GoalsCard extends StatefulWidget {
  const GoalsCard({super.key});

  @override
  State<GoalsCard> createState() => _GoalsCardState();
}

class _GoalsCardState extends State<GoalsCard> {
  late Future<List<Goal>> _goals = GoalService().goals();

  Future<void> _open() async {
    await context.push('/goals');
    if (mounted) {
      setState(() {
        _goals = GoalService().goals();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Goal>>(
      future: _goals,
      builder: (context, snap) {
        if (snap.hasError) {
          return AppCard(
            child: LoadError(
              what: 'your savings goals',
              error: snap.error,
              onRetry: () => setState(() {
                _goals = GoalService().goals();
              }),
            ),
          );
        }
        final goals = (snap.data ?? const <Goal>[])
            .where((g) => !g.reached)
            .toList();
        if (goals.isEmpty) {
          return AppCard(
            padding: EdgeInsets.zero,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: _open,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                child: Row(
                  children: [
                    Icon(Icons.flag_outlined, color: AppColors.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Savings goals',
                            style: AppTextStyles.bodyLg.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            'Save towards a trip, a phone or a rainy day',
                            style: AppTextStyles.bodySm.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _open,
          child: Column(
            children: [
              for (final g in goals.take(2))
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: GoalTile(goal: g, compact: true),
                ),
            ],
          ),
        );
      },
    );
  }
}
