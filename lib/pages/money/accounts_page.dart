part of '../money_pages.dart';

// ---------------------------------------------------------------------------
// Accounts

class AccountsPage extends ConsumerStatefulWidget {
  const AccountsPage({super.key});

  @override
  ConsumerState<AccountsPage> createState() => _AccountsPageState();
}

/// Transfers with the names of the accounts they touch (hidden ones too).
typedef _TransferLog = ({
  List<Map<String, Object?>> rows,
  Map<String, String> names,
});

Future<_TransferLog> _loadTransfers() async {
  final s = AccountService();
  final rows = await s.allTransfers();
  final accounts = await s.accounts(includeArchived: true);
  return (rows: rows, names: {for (final a in accounts) a.id: a.name});
}

class _AccountsPageState extends ConsumerState<AccountsPage> {
  late Future<List<AccountBalance>> _balances = AccountService().balances();
  late Future<_TransferLog> _transfers = _loadTransfers();

  /// Also called from Undo toasts, which outlive the page: once it is
  /// closed there is nothing left to refresh.
  void _reload() {
    if (!mounted) return;
    setState(() {
      _balances = AccountService().balances();
      _transfers = _loadTransfers();
    });
  }

  /// A transfer saved by mistake: removing it puts both balances back.
  Future<void> _deleteTransfer(
    Map<String, Object?> t,
    Map<String, String> names,
  ) async {
    final amount = (t['amount'] as num).toDouble();
    final from = names[t['from_account']] ?? 'an account';
    final to = names[t['to_account']] ?? 'an account';
    final date = DateFormat(
      'd MMM yyyy',
    ).format(DateTime.parse(t['date'] as String));
    final confirmed = await confirmDestructive(
      context,
      title: 'Delete this transfer?',
      message:
          '${formatRupees(amount)} from $from to $to on $date will be '
          'removed, and both balances go back to what they were without it.',
    );
    if (!confirmed || !mounted) return;
    final row = Map<String, Object?>.of(t);
    await AccountService().deleteTransfer(t['id'] as String);
    _reload();
    if (!mounted) return;
    AppSnackbar.info(
      context,
      'Transfer deleted.',
      actionLabel: 'Undo',
      onAction: () async {
        await AccountService().restoreTransfer(row);
        _reload();
      },
    );
  }

  Future<void> _editAccount([Account? existing]) async {
    final saved = await showDialog<Account>(
      context: context,
      builder: (_) => _AccountDialog(existing: existing),
    );
    if (saved == null) return;
    await AccountService().save(saved);
    _reload();
    if (!mounted) return;
    AppSnackbar.success(
      context,
      existing == null ? '${saved.name} added.' : '${saved.name} updated.',
    );
  }

  Future<void> _archive(Account a) async {
    final confirmed = await confirmDestructive(
      context,
      title: 'Hide ${a.name}?',
      message:
          'It leaves this list and your total, and new entries can\'t use it. '
          'Its transactions are kept. You can undo right after, but not later.',
      action: 'Hide',
    );
    if (!confirmed || !mounted) return;
    await AccountService().save(a.copyWith(archived: true));
    _reload();
    if (!mounted) return;
    AppSnackbar.info(
      context,
      '${a.name} hidden. Its transactions are kept.',
      actionLabel: 'Undo',
      onAction: () async {
        await AccountService().save(a);
        _reload();
      },
    );
  }

  /// Set the balance to what the bank shows; the gap goes into the opening
  /// balance so reports stay as they are.
  Future<void> _correct(AccountBalance b) async {
    final a = b.account;
    final actual = await showDialog<double>(
      context: context,
      builder: (_) => _CorrectBalanceDialog(balance: b),
    );
    if (actual == null) return;
    final diff = await AccountService().correctBalance(a.id, actual);
    _reload();
    if (!mounted) return;
    if (diff == 0) {
      AppSnackbar.info(context, '${a.name} already matches.');
      return;
    }
    final sign = diff > 0 ? '+' : '−';
    AppSnackbar.success(
      context,
      '${a.name} now ${signedRupees(actual)} '
      '(adjusted $sign${formatRupees(diff.abs())}).',
      actionLabel: 'Undo',
      onAction: () async {
        await AccountService().shiftOpening(a.id, -diff);
        _reload();
      },
    );
  }

  Future<void> _transfer(List<AccountBalance> balances) async {
    final done = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _TransferDialog(accounts: [for (final b in balances) b.account]),
    );
    if (done == true) {
      _reload();
      if (mounted) AppSnackbar.success(context, 'Transfer saved.');
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(expenseProviderProvider, (_, _) => _reload());
    return FutureBuilder<List<AccountBalance>>(
      future: _balances,
      builder: (context, snap) {
        if (snap.hasError) {
          return LoadErrorPage(
            title: 'Accounts',
            what: 'your accounts',
            onRetry: _reload,
            error: snap.error,
          );
        }
        final balances = snap.data;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Accounts'),
            actions: [
              if (balances != null && balances.length >= 2)
                TextButton.icon(
                  onPressed: () => _transfer(balances),
                  icon: const Icon(Icons.swap_horiz_rounded),
                  label: const Text('Transfer'),
                ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _editAccount,
            icon: const Icon(Icons.add),
            label: const Text('Add account'),
          ),
          body: balances == null
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 96),
                  children: [
                    _constrained(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (balances.isEmpty)
                            const EmptyState(
                              card: true,
                              icon: Icons.account_balance_rounded,
                              title: 'No accounts yet',
                              message:
                                  'Add your bank account, cash and cards with '
                                  'what is in them today. Pick one when you '
                                  'add a transaction and its balance follows.',
                            )
                          else ...[
                            _Total(balances: balances),
                            const SizedBox(height: 12),
                            for (final b in balances)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _AccountTile(
                                  balance: b,
                                  onOpen: () => context.push(
                                    '/transactions?account=${b.account.id}',
                                  ),
                                  onEdit: () => _editAccount(b.account),
                                  onCorrect: () => _correct(b),
                                  onArchive: () => _archive(b.account),
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                'Transactions without an account still count '
                                'in your spending, just not in a balance.',
                                style: AppTextStyles.bodySm.copyWith(
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                            FutureBuilder<_TransferLog>(
                              future: _transfers,
                              builder: (context, snap) {
                                final log = snap.data;
                                if (log == null || log.rows.isEmpty) {
                                  return const SizedBox.shrink();
                                }
                                return _TransferHistory(
                                  log: log,
                                  onDelete: (t) =>
                                      _deleteTransfer(t, log.names),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class _Total extends StatelessWidget {
  final List<AccountBalance> balances;
  const _Total({required this.balances});

  @override
  Widget build(BuildContext context) {
    final total = balances.fold<double>(0, (a, b) => a + b.balance);
    final owed = balances
        .where((b) => b.balance < 0)
        .fold<double>(0, (a, b) => a + b.balance);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('NET BALANCE', style: AppTextStyles.overline),
          const SizedBox(height: 6),
          Text(
            signedRupees(total),
            style: AppTextStyles.h1.copyWith(
              color: total < 0 ? AppColors.outflow : AppColors.textPrimary,
            ),
          ),
          if (owed < 0)
            Text(
              'Including ${formatRupees(owed.abs())} owed on cards',
              style: AppTextStyles.bodySm.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}

class _AccountTile extends StatelessWidget {
  final AccountBalance balance;
  final VoidCallback onOpen;
  final VoidCallback onEdit;
  final VoidCallback onCorrect;
  final VoidCallback onArchive;

  const _AccountTile({
    required this.balance,
    required this.onOpen,
    required this.onEdit,
    required this.onCorrect,
    required this.onArchive,
  });

  @override
  Widget build(BuildContext context) {
    final a = balance.account;
    final v = balance.balance;
    final amount = Text(
      signedRupees(v),
      style: AppTextStyles.bodyLg.copyWith(
        fontWeight: FontWeight.w700,
        color: v < 0 ? AppColors.outflow : AppColors.textPrimary,
      ),
    );
    return AppCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: AppColors.primary.withValues(alpha: 0.12),
                child: Icon(a.kind.icon, color: AppColors.primary, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FitOrStack(
                  end: amount,
                  start: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        a.name,
                        style: AppTextStyles.bodyMd.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        a.kind == AccountKind.card && v < 0
                            ? '${a.kind.label} · owed'
                            : a.kind.label,
                        style: AppTextStyles.bodySm.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Options for ${a.name}',
                onSelected: (v) => switch (v) {
                  'edit' => onEdit(),
                  'correct' => onCorrect(),
                  _ => onArchive(),
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'correct',
                    child: Text('Correct balance'),
                  ),
                  PopupMenuItem(value: 'edit', child: Text('Edit')),
                  PopupMenuItem(value: 'archive', child: Text('Hide account')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Past transfers, newest first, each with a delete button. Long lists
/// show the latest few until expanded.
class _TransferHistory extends StatefulWidget {
  final _TransferLog log;
  final void Function(Map<String, Object?> transfer) onDelete;

  const _TransferHistory({required this.log, required this.onDelete});

  @override
  State<_TransferHistory> createState() => _TransferHistoryState();
}

class _TransferHistoryState extends State<_TransferHistory> {
  static const _collapsed = 5;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final rows = widget.log.rows;
    final names = widget.log.names;
    final shown = _all ? rows : rows.take(_collapsed).toList();
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Transfers', style: AppTextStyles.h3),
          const SizedBox(height: 8),
          AppCard(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              children: [
                for (final t in shown)
                  ListTile(
                    contentPadding: const EdgeInsets.only(left: 16, right: 4),
                    leading: Icon(
                      Icons.swap_horiz_rounded,
                      color: AppColors.textSecondary,
                    ),
                    title: Text(
                      '${names[t['from_account']] ?? 'Removed account'} → '
                      '${names[t['to_account']] ?? 'Removed account'}',
                      style: AppTextStyles.bodyMd.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      [
                        DateFormat(
                          'd MMM yyyy',
                        ).format(DateTime.parse(t['date'] as String)),
                        if ((t['note'] as String?)?.isNotEmpty ?? false)
                          t['note'] as String,
                      ].join(' · '),
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          formatRupees((t['amount'] as num).toDouble()),
                          style: AppTextStyles.bodyMd.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Delete transfer',
                          onPressed: () => widget.onDelete(t),
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 20,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (rows.length > _collapsed)
                  TextButton(
                    onPressed: () => setState(() => _all = !_all),
                    child: Text(
                      _all ? 'Show fewer' : 'Show all ${rows.length}',
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks what an account really holds; pops the amount.
class _CorrectBalanceDialog extends StatefulWidget {
  final AccountBalance balance;
  const _CorrectBalanceDialog({required this.balance});

  @override
  State<_CorrectBalanceDialog> createState() => _CorrectBalanceDialogState();
}

class _CorrectBalanceDialogState extends State<_CorrectBalanceDialog> {
  late final _controller = TextEditingController(
    text: _plain(widget.balance.balance),
  );
  String? _error;

  static String _plain(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final v = double.tryParse(_controller.text.trim());
    if (v == null) {
      setState(() => _error = 'Enter an amount');
      return;
    }
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.balance.account;
    final card = a.kind == AccountKind.card;
    return AlertDialog(
      title: Text('Correct ${a.name}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'TrackIt shows ${signedRupees(widget.balance.balance)}. Enter '
            'what your ${card ? 'card statement' : 'bank or wallet'} shows '
            'now; the difference is added as an adjustment, not as spending.',
            style: AppTextStyles.bodySm.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            inputFormatters: [_signedMoneyFormatter],
            decoration: InputDecoration(
              labelText: 'Actual balance',
              prefixText: '₹ ',
              helperText: card ? 'What you owe is a negative number' : null,
              errorText: _error,
            ),
            onSubmitted: (_) => _save(),
          ),
        ],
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

class _AccountDialog extends StatefulWidget {
  final Account? existing;
  const _AccountDialog({this.existing});

  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _opening = TextEditingController(
    text: widget.existing == null
        ? ''
        : _plain(
            widget.existing!.kind == AccountKind.card
                ? -widget.existing!.openingBalance
                : widget.existing!.openingBalance,
          ),
  );
  late AccountKind _kind = widget.existing?.kind ?? AccountKind.bank;
  String? _error;

  static String _plain(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  @override
  void dispose() {
    _name.dispose();
    _opening.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final raw = _opening.text.trim();
    final value = raw.isEmpty ? 0.0 : double.tryParse(raw);
    if (name.isEmpty) {
      setState(() => _error = 'Give the account a name.');
      return;
    }
    if (value == null) {
      setState(() => _error = 'Enter the balance as a number.');
      return;
    }
    // For a card the user types what's owed; it's stored as negative.
    final opening = _kind == AccountKind.card ? -value.abs() : value;
    final existing = widget.existing;
    Navigator.pop(
      context,
      existing == null
          ? Account.create(name, _kind, opening)
          : existing.copyWith(name: name, kind: _kind, openingBalance: opening),
    );
  }

  @override
  Widget build(BuildContext context) {
    final card = _kind == AccountKind.card;
    return AlertDialog(
      title: Text(widget.existing == null ? 'Add account' : 'Edit account'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: widget.existing == null,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Name',
                hintText: 'e.g. HDFC savings',
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final k in AccountKind.values)
                  ChoiceChip(
                    avatar: Icon(k.icon, size: 16),
                    label: Text(k.label),
                    selected: _kind == k,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _kind = k),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _opening,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              inputFormatters: [card ? _moneyFormatter : _signedMoneyFormatter],
              decoration: InputDecoration(
                labelText: card ? 'Owed on it today' : 'Balance today',
                prefixText: '₹ ',
                helperText: widget.existing == null
                    ? 'Transactions you add from now on change it.'
                    : 'Changing this shifts the balance by the same amount.',
              ),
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

class _TransferDialog extends StatefulWidget {
  final List<Account> accounts;
  const _TransferDialog({required this.accounts});

  @override
  State<_TransferDialog> createState() => _TransferDialogState();
}

class _TransferDialogState extends State<_TransferDialog> {
  late String _from = widget.accounts.first.id;
  late String _to = widget.accounts[1].id;
  final _amount = TextEditingController();
  final _note = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final amount = double.tryParse(_amount.text);
    if (_from == _to) {
      setState(() => _error = 'Pick two different accounts.');
      return;
    }
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter an amount greater than 0.');
      return;
    }
    await AccountService().transfer(
      from: _from,
      to: _to,
      amount: amount,
      note: _note.text.trim().isEmpty ? null : _note.text.trim(),
    );
    if (mounted) Navigator.pop(context, true);
  }

  DropdownButtonFormField<String> _picker(
    String label,
    String value,
    ValueChanged<String> onChanged,
  ) => DropdownButtonFormField<String>(
    initialValue: value,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final a in widget.accounts)
        DropdownMenuItem(value: a.id, child: Text(a.name)),
    ],
    onChanged: (v) {
      if (v != null) setState(() => onChanged(v));
    },
  );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Transfer'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Moving money between your own accounts, like paying a card '
              'bill or withdrawing cash. It does not count as spending.',
              style: AppTextStyles.bodySm.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            _picker('From', _from, (v) => _from = v),
            const SizedBox(height: 12),
            _picker('To', _to, (v) => _to = v),
            const SizedBox(height: 12),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [_moneyFormatter],
              decoration: const InputDecoration(
                labelText: 'Amount',
                prefixText: '₹ ',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              decoration: const InputDecoration(labelText: 'Note (optional)'),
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
        FilledButton(onPressed: _save, child: const Text('Transfer')),
      ],
    );
  }
}

/// Wallet card: net balance and each account, linking to Accounts.
class AccountsCard extends ConsumerStatefulWidget {
  const AccountsCard({super.key});

  @override
  ConsumerState<AccountsCard> createState() => _AccountsCardState();
}

class _AccountsCardState extends ConsumerState<AccountsCard> {
  late Future<List<AccountBalance>> _balances = AccountService().balances();

  @override
  Widget build(BuildContext context) {
    ref.listen(
      expenseProviderProvider,
      (_, _) => setState(() {
        _balances = AccountService().balances();
      }),
    );
    return FutureBuilder<List<AccountBalance>>(
      future: _balances,
      builder: (context, snap) {
        if (snap.hasError) {
          return AppCard(
            child: LoadError(
              what: 'your accounts',
              error: snap.error,
              onRetry: () => setState(() {
                _balances = AccountService().balances();
              }),
            ),
          );
        }
        final balances = snap.data ?? const <AccountBalance>[];
        final total = balances.fold<double>(0, (a, b) => a + b.balance);
        return AppCard(
          padding: EdgeInsets.zero,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () async {
              await context.push('/accounts');
              if (mounted) {
                setState(() {
                  _balances = AccountService().balances();
                });
              }
            },
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.account_balance_rounded,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text('Accounts', style: AppTextStyles.h3),
                      ),
                      // With a large font the total sits on its own line.
                      if (balances.isNotEmpty && !isLargeText(context))
                        Text(
                          signedRupees(total),
                          style: AppTextStyles.bodyLg.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.textTertiary,
                      ),
                    ],
                  ),
                  if (balances.isNotEmpty && isLargeText(context))
                    Text(
                      signedRupees(total),
                      style: AppTextStyles.bodyLg.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  const SizedBox(height: 6),
                  if (balances.isEmpty)
                    Text(
                      'Add your bank, cash and cards to see what is in each.',
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    )
                  else
                    for (final b in balances.take(4))
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: LabelValueRow(
                          leading: Icon(
                            b.account.kind.icon,
                            size: 16,
                            color: AppColors.textSecondary,
                          ),
                          label: Text(
                            b.account.name,
                            style: AppTextStyles.bodyMd,
                          ),
                          value: Text(
                            signedRupees(b.balance),
                            style: AppTextStyles.bodyMd.copyWith(
                              fontWeight: FontWeight.w600,
                              color: b.balance < 0
                                  ? AppColors.outflow
                                  : AppColors.textPrimary,
                            ),
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
