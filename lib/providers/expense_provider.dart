import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import '../models/expenses.dart';
import '../services/app_mode_service.dart';
import '../services/catalog_service.dart';
import '../services/expense_service.dart';
import '../services/budget_alert_service.dart';
import '../services/sync_service.dart';
import '../services/recurring_service.dart';
import '../services/reminder_service.dart';

class ExpenseProvider extends ChangeNotifier {
  final ExpenseService _service = ExpenseService();
  final CatalogService _catalog = CatalogService();
  final BudgetAlertService _budgetAlerts = BudgetAlertService();

  List<Expense> _expenses = [];
  DailyExpenseSummary? _todaySummary;
  double _monthlySpent = 0;
  double _monthlyBudget = 50000;
  bool _isLoading = false;

  /// The month the Wallet is showing (first day), and its transactions.
  DateTime _selectedMonth = _firstOfMonth(DateTime.now());
  List<Expense> _monthExpenses = [];
  Map<String, Category> _categories = {};

  List<Expense> get expenses => _expenses;
  DailyExpenseSummary? get todaySummary => _todaySummary;
  double get monthlySpent => _monthlySpent;
  double get monthlyBudget => _monthlyBudget;
  bool get isLoading => _isLoading;
  DateTime get selectedMonth => _selectedMonth;
  List<Expense> get monthExpenses => _monthExpenses;

  /// Every category in use: the user's own plus the defaults.
  List<Category> get categories {
    final byId = {for (final c in defaultCategories) c.id: c, ..._categories};
    return byId.values.toList();
  }

  /// Every transaction on the device, newest first.
  Future<List<Expense>> allExpenses() => _service.getAllExpenses();

  static DateTime _firstOfMonth(DateTime d) => DateTime(d.year, d.month);

  /// The category the user picked for [e]. Rows from before categories
  /// existed only have the legacy bucket; they map to its default.
  Category categoryOf(Expense e) =>
      _categories[e.categoryId] ??
      defaultCategories.firstWhere(
        (c) => c.legacy == e.category && c.type == e.type,
        orElse: () =>
            defaultCategories.firstWhere((c) => c.name == 'Miscellaneous'),
      );

  /// Spending (not income) per category, largest first.
  List<MapEntry<Category, double>> spendByCategory(Iterable<Expense> list) {
    final totals = <String, double>{};
    final byId = <String, Category>{};
    for (final e in list.where((e) => !e.isIncome)) {
      final c = categoryOf(e);
      byId[c.id] = c;
      totals[c.id] = (totals[c.id] ?? 0) + e.amount;
    }
    return [for (final id in totals.keys) MapEntry(byId[id]!, totals[id]!)]
      ..sort((a, b) => b.value.compareTo(a.value));
  }

  /// Show [month] in the Wallet.
  Future<void> selectMonth(DateTime month) async {
    _selectedMonth = _firstOfMonth(month);
    _monthExpenses = await _service.getExpensesByMonth(
      _selectedMonth.year,
      _selectedMonth.month,
    );
    notifyListeners();
  }

  StreamSubscription<void>? _syncSub;

  ExpenseProvider() {
    // Background syncs (started by writes) land after the screen has read
    // the database; reload whenever one completes.
    _syncSub = SyncService().onSyncComplete.listen((_) => _reload());
    refreshData();
  }

  @override
  void dispose() {
    _syncSub?.cancel();
    super.dispose();
  }

  /// Show what's on the device straight away, then sync. Completes after
  /// the sync (for pull-to-refresh); [onSyncComplete] reloads the result.
  Future<void> refreshData() async {
    _isLoading = true;
    notifyListeners();

    try {
      await _reload(notify: false);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
    await SyncService().performSync(forcePull: true);
  }

  /// Re-read today's and this month's figures from the local database.
  Future<void> _reload({bool notify = true}) async {
    try {
      await _addDueRecurring();
      final now = DateTime.now();
      // Independent reads: issue them together rather than one by one.
      final (expenses, summary, spent, budget, month, categories) = await (
        _service.getExpensesByDate(now),
        _service.getDailySummary(now),
        _service.getMonthlyTotal(now.year, now.month),
        _service.getMonthlyBudget(),
        _service.getExpensesByMonth(_selectedMonth.year, _selectedMonth.month),
        _catalog.getCategories(),
      ).wait;
      _expenses = expenses;
      _todaySummary = summary;
      _monthlySpent = spent;
      _monthlyBudget = budget;
      _monthExpenses = month;
      _categories = {for (final c in categories) c.id: c};
    } catch (e) {
      debugPrint('Error refreshing expenses: $e');
    }
    if (notify) notifyListeners();
  }

  // One run at a time, so overlapping reloads can't add an entry twice.
  static Future<int>? _dueRun;

  Future<void> _addDueRecurring() async {
    // Signed in, the sync adds them right after pulling the rules, so a
    // second device can't add a period this one already did.
    if (AppModeService.isServer) return;
    try {
      _dueRun ??= RecurringService().addDue().whenComplete(
        () => _dueRun = null,
      );
      await _dueRun;
    } catch (e) {
      debugPrint('Recurring transactions failed: $e');
    }
  }

  /// Saves [expense] and repeats it every [frequency] from then on.
  Future<void> addRecurring(Expense expense, Frequency frequency) async {
    await RecurringService().save(RecurringRule.from(expense, frequency));
    notifyListeners();
  }

  Future<void> addExpense(Expense expense) async {
    // The service starts a background sync; don't make the UI wait for it.
    await _service.addExpense(expense);
    await _reload();
    HapticFeedback.lightImpact();
    // Today is logged: drop tonight's check-in reminder.
    unawaited(ReminderService().reschedule());
    await _checkBudgets();
  }

  Future<void> updateExpense(Expense expense) async {
    await _service.updateExpense(expense);
    await _reload();
    // It may have moved to or away from today.
    unawaited(ReminderService().reschedule());
    await _checkBudgets();
  }

  Future<void> deleteExpense(int id) async {
    await _service.deleteExpense(id);
    await _reload();
    // Today may be empty again: bring its reminders back.
    unawaited(ReminderService().reschedule());
    // Spending went down: lets a line crossed again warn again.
    await _checkBudgets();
  }

  Future<void> updateBudget(double amount) async {
    await _service.setMonthlyBudget(amount);
    await _reload();
    await _checkBudgets();
  }

  /// A few local reads; awaited so it can't outlive the database (as in
  /// tests). An alert failing must never fail the save itself.
  Future<void> _checkBudgets() async {
    try {
      await _budgetAlerts.check();
    } catch (e) {
      debugPrint('Budget alert check failed: $e');
    }
  }

  Future<List<Expense>> getExpensesForDate(DateTime date) async {
    return await _service.getExpensesByDate(date);
  }

  Future<DailyExpenseSummary?> getSummaryForDate(DateTime date) async {
    return await _service.getDailySummary(date);
  }
}
