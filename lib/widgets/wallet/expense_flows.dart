import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import '../../models/expenses.dart';
import '../../providers/expense_provider.dart';
import '../../utils/format.dart';
import '../app_sheet.dart';
import '../app_snackbar.dart';
import '../confirm_dialog.dart';
import 'add_expense_sheet.dart';
import '../../utils/sms_parser.dart';

/// Opens the add-expense sheet and confirms the saved expense, warning when
/// it takes the month over budget. Shared by the Wallet button, the Home
/// header and the `N` shortcut, so they all behave the same.
Future<void> openAddExpense(
  BuildContext context,
  ExpenseProvider provider, {
  ParsedSms? prefill,
}) {
  // Set by the sheet just before onAdd when the entry repeats, so one
  // message confirms both.
  String? repeats;
  return showAppSheet<void>(
    context: context,
    builder: (_) => AddExpenseSheet(
      prefill: prefill,
      onRepeat: (expense, frequency) {
        repeats = frequency.label.toLowerCase();
        provider.addRecurring(expense, frequency);
      },
      onAdd: (expense) async {
        await provider.addExpense(expense);
        if (!context.mounted) return;
        final label =
            '${formatRupees(expense.amount)} added to '
            '${provider.categoryOf(expense).name}.'
            '${repeats == null ? '' : ' Repeats $repeats (see Wallet › Recurring).'}';
        if (provider.monthlySpent > provider.monthlyBudget) {
          AppSnackbar.warning(
            context,
            '$label You are over your monthly budget.',
          );
        } else {
          AppSnackbar.success(context, label);
        }
      },
    ),
  );
}

/// Opens [expense] for editing, with a Delete button in the sheet. Shared
/// by the Wallet list and search so both edit the same way.
Future<void> openEditExpense(
  BuildContext context,
  ExpenseProvider provider,
  Expense expense,
) {
  return showAppSheet<void>(
    context: context,
    builder: (_) => AddExpenseSheet(
      initial: expense,
      onAdd: (updated) async {
        await provider.updateExpense(updated);
        if (!context.mounted) return;
        AppSnackbar.success(
          context,
          '${updated.isIncome ? 'Income' : 'Expense'} updated.',
        );
      },
      onDelete: () async {
        if (!await confirmDeleteExpense(context, provider, expense)) {
          return false;
        }
        if (context.mounted) {
          await deleteExpenseWithUndo(context, provider, expense);
        }
        return true;
      },
    ),
  );
}

/// Asks before deleting [expense]. Every way of deleting a transaction
/// (swipe, long-press, the row button, the edit sheet) goes through this.
Future<bool> confirmDeleteExpense(
  BuildContext context,
  ExpenseProvider provider,
  Expense expense,
) {
  final kind = expense.isIncome ? 'income' : 'expense';
  final name = expense.description ?? provider.categoryOf(expense).name;
  return confirmDestructive(
    context,
    title: 'Delete this $kind?',
    message:
        '${formatRupees(expense.amount)} · $name on '
        '${DateFormat('d MMM').format(expense.timestamp)} will be removed. '
        'You can undo right after.',
  );
}

/// Deletes [expense] and offers Undo, which puts it back as it was.
Future<void> deleteExpenseWithUndo(
  BuildContext context,
  ExpenseProvider provider,
  Expense expense,
) async {
  await provider.deleteExpense(expense.id!);
  if (!context.mounted) return;
  AppSnackbar.info(
    context,
    '${formatRupees(expense.amount)} '
    '${expense.isIncome ? 'income' : 'expense'} deleted.',
    actionLabel: 'Undo',
    onAction: () => provider.addExpense(
      Expense(
        amount: expense.amount,
        category: expense.category,
        timestamp: expense.timestamp,
        description: expense.description,
        type: expense.type,
        categoryId: expense.categoryId,
        subcategoryId: expense.subcategoryId,
        eventId: expense.eventId,
        paymentMethod: expense.paymentMethod,
        attachmentUrl: expense.attachmentUrl,
        currency: expense.currency,
        originalAmount: expense.originalAmount,
        accountId: expense.accountId,
        recurringId: expense.recurringId,
      ),
    ),
  );
}
