import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import '../../theme/app_colors.dart';
import '../../providers/expense_provider.dart';
import '../../models/expenses.dart';
import '../../models/finance/currency.dart';
import 'expense_flows.dart';
import '../empty_state.dart';
import '../animated/fade_slide_in.dart';
import '../ledger_row.dart';

class TransactionList extends StatelessWidget {
  final ExpenseProvider provider;

  /// Opens [expense] for editing.
  final void Function(Expense expense)? onEdit;

  /// Rows to show; the selected month's when null.
  final List<Expense>? items;

  /// Shown instead of the default "nothing this month" message.
  final Widget? empty;

  const TransactionList({
    super.key,
    required this.provider,
    this.onEdit,
    this.items,
    this.empty,
  });

  List<Expense> get _rows => items ?? provider.monthExpenses;

  Future<void> _confirmDelete(BuildContext context, Expense expense) async {
    if (expense.id == null) return;
    if (await confirmDeleteExpense(context, provider, expense) &&
        context.mounted) {
      await deleteExpenseWithUndo(context, provider, expense);
    }
  }

  @override
  Widget build(BuildContext context) {
    final expenses = _rows;
    if (expenses.isEmpty && empty != null) return empty!;
    if (expenses.isEmpty) {
      final month = DateFormat('MMMM').format(provider.selectedMonth);
      return EmptyState(
        card: true,
        icon: Icons.receipt_long_outlined,
        title: 'No transactions in $month',
        message: 'Tap + to add an expense or income.',
      );
    }

    // The list item's own context is gone once it is dismissed, so snackbars
    // must be raised from this (still-mounted) list-level context.
    final rootContext = context;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: ledgerSections<Expense>(
        expenses,
        (e) => e.timestamp,
        (e, index) => FadeSlideIn(
          index: index,
          child: Dismissible(
            key: Key(e.id.toString()),
            direction: DismissDirection.endToStart,
            // Cancelling slides the row back into place.
            confirmDismiss: (_) =>
                confirmDeleteExpense(rootContext, provider, e),
            onDismissed: (_) => deleteExpenseWithUndo(rootContext, provider, e),
            background: Container(
              alignment: Alignment.centerRight,
              padding: const EdgeInsets.only(right: 20),
              color: AppColors.expense.withValues(alpha: 0.12),
              child: const Icon(Icons.delete_outline, color: AppColors.expense),
            ),
            child: LedgerRow(
              date: e.timestamp,
              icon: provider.categoryOf(e).iconData,
              iconColor: provider.categoryOf(e).colorValue,
              title: e.description ?? provider.categoryOf(e).name,
              // Named entries keep their category visible.
              subtitle: [
                if (e.description != null) provider.categoryOf(e).name,
                DateFormat('hh:mm a').format(e.timestamp),
                if (e.paymentMethod != null) e.paymentMethod!.label,
                if (e.isForeign)
                  currencyFor(e.currency).format(e.originalAmount!),
                if (e.recurringId != null) '↻ Repeats',
              ].join(' · '),
              trailingLabel: e.isIncome ? 'you received' : 'you spent',
              trailingAmount: formatRupees(e.amount),
              trailingColor: e.isIncome ? AppColors.income : AppColors.outflow,
              onTap: onEdit == null ? null : () => onEdit!(e),
              onLongPress: () => _confirmDelete(rootContext, e),
              actionIcon: Icons.delete_outline_rounded,
              actionTooltip: 'Delete',
            ),
          ),
        ),
      ),
    );
  }
}
