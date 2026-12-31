import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../widgets/app_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../providers/app_providers.dart';
import '../providers/auth_provider.dart';
import '../services/app_mode_service.dart';
import '../services/backup_reminder.dart';
import '../services/backup_service.dart';
import '../services/export_service.dart';
import '../services/reminder_service.dart';
import '../services/recurring_service.dart';
import '../services/nudge_service.dart';
import '../services/prefs_service.dart';
import '../utils/payment_request.dart';
import '../services/sync_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import '../theme/responsive.dart';
import '../utils/format.dart';
import '../widgets/animated/fade_slide_in.dart';
import '../widgets/app_button.dart';
import '../widgets/app_card.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/backup_flow.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/glass_container.dart';
import '../widgets/label_value_row.dart';

/// Settings as a few grouped cards: account and sync, preferences,
/// reminders, backup and export, about.
/// Values that need typing open a sheet instead of sitting inline.
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  /// The CI run number, matching the release tag (v1.0.0-build.28). Empty in
  /// local builds. Android's own versionCode won't do: per-CPU APKs add an
  /// offset to it, so build 28 would read 2028.
  static const _buildNumber = String.fromEnvironment('BUILD_NUMBER');

  final Future<String> _version = _loadVersion();

  /// Never fails: the row is built only once scrolled to, so an error
  /// before then would go unhandled.
  static Future<String> _loadVersion() async {
    try {
      final version = (await PackageInfo.fromPlatform()).version;
      return _buildNumber.isEmpty ? version : '$version (build $_buildNumber)';
    } catch (_) {
      return 'Unknown';
    }
  }

  bool _syncing = false;
  bool _busyBackup = false;

  /// When the last backup file was saved, for the Backup tile.
  late Future<DateTime?> _lastBackup = BackupReminder().lastBackup();
  bool? _reminderOn;
  String? _upiId;
  (int, int) _billTime = (19, 0);
  bool _nudges = true;
  NudgeSettings _nudgeSettings = (
    startMinute: NudgeService.defaultStart,
    endMinute: NudgeService.defaultEnd,
    weekdaysOnly: false,
  );
  (int, int) _reminderTime = (20, 0);

  /// Last finished sync and changes still waiting to upload.
  late Future<(DateTime?, int)> _status = _loadStatus();
  StreamSubscription<void>? _syncSub;

  static Future<(DateTime?, int)> _loadStatus() =>
      (SyncService.lastSyncedAt(), SyncService.pendingChanges()).wait;

  Future<void> _loadReminder() async {
    final r = ReminderService();
    final (on, time, upi, billTime, nudges, nudgeSettings) = await (
      r.enabled(),
      r.time(),
      PrefsService().get('upi_id'),
      RecurringService().reminderTime(),
      NudgeService().enabled(),
      NudgeService().settings(),
    ).wait;
    if (mounted) {
      setState(() {
        _upiId = upi;
        _nudges = nudges;
        _nudgeSettings = nudgeSettings;
        _billTime = billTime;
        _reminderOn = on;
        _reminderTime = time;
      });
    }
  }

  Future<void> _editUpiId() async {
    final value = await showAppSheet<String>(
      context: context,
      builder: (_) => _ValueSheet(
        title: 'Your UPI ID',
        description:
            'Added to payment requests in shared events. Leave empty to '
            'remove it.',
        initial: _upiId ?? '',
        hint: 'name@bank',
        keyboardType: TextInputType.emailAddress,
        validate: (v) => v.isEmpty || looksLikeUpiId(v)
            ? null
            : "That doesn't look like a UPI ID.",
      ),
    );
    if (value == null) return;
    await PrefsService().set('upi_id', value);
    await _loadReminder();
  }

  Future<void> _pickBillTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _billTime.$1, minute: _billTime.$2),
      helpText: 'Remind the evening before at',
    );
    if (picked == null) return;
    await RecurringService().setReminderTime(picked.hour, picked.minute);
    if (mounted) setState(() => _billTime = (picked.hour, picked.minute));
  }

  String _minuteLabel(int m) =>
      TimeOfDay(hour: m ~/ 60, minute: m % 60).format(context);

  /// Pick when nudges may arrive: a start time, then an end time.
  Future<void> _pickNudgeWindow() async {
    final s = _nudgeSettings;
    final start = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: s.startMinute ~/ 60,
        minute: s.startMinute % 60,
      ),
      helpText: 'Nudges from',
    );
    if (start == null || !mounted) return;
    final end = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: s.endMinute ~/ 60, minute: s.endMinute % 60),
      helpText: 'Nudges until',
    );
    if (end == null || !mounted) return;
    final from = start.hour * 60 + start.minute;
    final to = end.hour * 60 + end.minute;
    try {
      await NudgeService().setWindow(from, to);
    } on ArgumentError {
      if (mounted) {
        AppSnackbar.error(
          context,
          'Pick an end time at least an hour after the start.',
        );
      }
      return;
    }
    await _loadReminder();
  }

  Future<void> _pickReminderTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _reminderTime.$1, minute: _reminderTime.$2),
    );
    if (picked == null) return;
    await ReminderService().setTime(picked.hour, picked.minute);
    await _loadReminder();
  }

  @override
  void initState() {
    super.initState();
    _loadReminder();
    _syncSub = SyncService().onSyncComplete.listen((_) {
      if (mounted) {
        setState(() {
          _status = _loadStatus();
        });
      }
    });
  }

  @override
  void dispose() {
    _syncSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authProvider).state;
    final isLocal = auth.status == AuthStatus.local;
    final budget = ref.watch(expenseProviderProvider).monthlyBudget;
    final hasUpi = _upiId?.isNotEmpty ?? false;
    final side = Responsive.centeringPadding(context);

    final sections = <Widget>[
      _section(null, [
        _profile(auth, isLocal),
        if (isLocal)
          _SettingsTile(
            icon: Icons.cloud_outlined,
            title: 'Connect to a server',
            subtitle: 'Back up, sync and split costs with friends',
            accent: true,
            onTap: () => context.push('/login'),
          )
        else ...[
          _syncStatusTile(),
          _SettingsTile(
            icon: Icons.phonelink_erase_rounded,
            title: 'Use on this device only',
            subtitle: 'Stop syncing; your data stays here',
            onTap: _switchToLocal,
          ),
        ],
      ]),
      _section('Preferences', [
        _themeRow(),
        _SettingsTile(
          icon: Icons.savings_outlined,
          title: 'Monthly budget',
          trailing: _value(
            budget > 0 ? formatRupees(budget) : 'Not set',
            isSet: budget > 0,
          ),
          onTap: () => _editBudget(budget),
        ),
        _SettingsTile(
          icon: Icons.qr_code_2_rounded,
          title: 'UPI ID',
          subtitle: 'For payment requests',
          trailing: _value(hasUpi ? _upiId! : 'Not set', isSet: hasUpi),
          onTap: _editUpiId,
        ),
      ]),
      _section('Reminders', [
        _SettingsTile(
          icon: Icons.notifications_active_outlined,
          title: 'Daily check-in',
          subtitle: "Only on days you haven't logged anything",
          trailing: Switch(
            value: _reminderOn ?? true,
            onChanged: _reminderOn == null
                ? null
                : (v) async {
                    setState(() => _reminderOn = v);
                    await ReminderService().setEnabled(v);
                  },
          ),
        ),
        if (_reminderOn ?? true)
          _SettingsTile(
            title: 'Time',
            trailing: _value(_timeLabel(_reminderTime)),
            onTap: _pickReminderTime,
          ),
        _SettingsTile(
          icon: Icons.tips_and_updates_outlined,
          title: 'Daytime nudges',
          subtitle: "At a random time, until you've added a spend",
          trailing: Switch(
            value: _nudges,
            onChanged: (v) async {
              setState(() => _nudges = v);
              await NudgeService().setEnabled(v);
            },
          ),
        ),
        if (_nudges) ...[
          _SettingsTile(
            title: 'Between',
            trailing: _value(
              '${_minuteLabel(_nudgeSettings.startMinute)} – '
              '${_minuteLabel(_nudgeSettings.endMinute)}',
            ),
            onTap: _pickNudgeWindow,
          ),
          _SettingsTile(
            title: 'Weekdays only',
            trailing: Switch(
              value: _nudgeSettings.weekdaysOnly,
              onChanged: (v) async {
                setState(
                  () => _nudgeSettings = (
                    startMinute: _nudgeSettings.startMinute,
                    endMinute: _nudgeSettings.endMinute,
                    weekdaysOnly: v,
                  ),
                );
                await NudgeService().setWeekdaysOnly(v);
              },
            ),
          ),
        ],
        _SettingsTile(
          icon: Icons.event_repeat_rounded,
          title: 'Upcoming bills',
          subtitle: 'The day before a recurring entry',
          trailing: _value(_timeLabel(_billTime)),
          onTap: _pickBillTime,
        ),
      ]),
      _section('Backup & export', [
        FutureBuilder<DateTime?>(
          future: _lastBackup,
          builder: (context, snap) {
            final last = snap.data;
            return _SettingsTile(
              icon: Icons.download_rounded,
              title: 'Download backup',
              subtitle: snap.connectionState != ConnectionState.done
                  ? 'Save all your data to a file'
                  : last == null
                  ? 'Never backed up'
                  : 'Last backup ${backupAge(last)}',
              onTap: _busyBackup ? null : _exportBackup,
            );
          },
        ),
        _SettingsTile(
          icon: Icons.restore_rounded,
          title: 'Restore from backup',
          subtitle: "Replaces this phone's data",
          onTap: _busyBackup ? null : _restoreBackup,
        ),
        _SettingsTile(
          icon: Icons.table_chart_outlined,
          title: 'Export spreadsheet',
          subtitle: 'Transactions or workouts, as CSV',
          onTap: _busyBackup ? null : _chooseExport,
        ),
      ]),
      _section('About', [
        FutureBuilder<String>(
          future: _version,
          builder: (context, snap) => _SettingsTile(
            icon: Icons.info_outline_rounded,
            title: 'Version',
            trailing: _value(snap.data ?? '–'),
          ),
        ),
      ]),
      if (auth.status == AuthStatus.authenticated)
        _section(null, [
          _SettingsTile(
            icon: Icons.logout_rounded,
            title: 'Log out',
            destructive: true,
            showChevron: false,
            onTap: _handleLogout,
          ),
        ]),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(side, 8, side, 40),
        children: [
          for (var i = 0; i < sections.length; i++)
            FadeSlideIn(index: i, child: sections[i]),
        ],
      ),
    );
  }

  Widget _profile(AuthState auth, bool isLocal) {
    final username = isLocal ? 'You' : auth.user?['username'] ?? 'User';
    final detail = isLocal
        ? 'Stored only on this device'
        : auth.user?['email'] ?? '';

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              gradient: AppColors.brandGradient,
              shape: BoxShape.circle,
            ),
            child: isLocal
                ? const Icon(Icons.person_rounded, color: Colors.white)
                : Text(
                    username.isEmpty ? '?' : username[0].toUpperCase(),
                    style: AppTextStyles.h2.copyWith(color: Colors.white),
                  ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  username,
                  style: AppTextStyles.h3,
                  overflow: TextOverflow.ellipsis,
                ),
                if (detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyMd.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A row's current value; greyed when nothing is set.
  Widget _value(String text, {bool isSet = true}) => Text(
    text,
    style: AppTextStyles.bodyMd.copyWith(
      color: isSet ? AppColors.textSecondary : AppColors.textTertiary,
    ),
  );

  String _timeLabel((int, int) t) =>
      TimeOfDay(hour: t.$1, minute: t.$2).format(context);

  /// A titled card of rows separated by inset dividers.
  Widget _section(String? title, List<Widget> rows) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 8),
              child: Text(title.toUpperCase(), style: AppTextStyles.overline),
            ),
          AppCard(
            padding: EdgeInsets.zero,
            // So taps ripple on top of the card's colour.
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0) const Divider(height: 1, indent: 64),
                    rows[i],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _themeRow() {
    final themeMode = ref.watch(themeModeProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _TileIcon(icon: Icons.palette_outlined),
              const SizedBox(width: 14),
              Text('Theme', style: _SettingsTile.titleStyle),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<ThemeMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: ThemeMode.light,
                  icon: Icon(Icons.light_mode_outlined, size: 18),
                  label: Text('Light'),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  icon: Icon(Icons.dark_mode_outlined, size: 18),
                  label: Text('Dark'),
                ),
                ButtonSegment(
                  value: ThemeMode.system,
                  icon: Icon(Icons.brightness_auto_outlined, size: 18),
                  label: Text('Auto'),
                ),
              ],
              selected: {themeMode},
              onSelectionChanged: (selection) {
                HapticFeedback.selectionClick();
                ref.read(themeModeProvider.notifier).state = selection.first;
                AppModeService().setThemeMode(selection.first);
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editBudget(double current) async {
    final text = await showAppSheet<String>(
      context: context,
      builder: (_) => _ValueSheet(
        title: 'Monthly budget',
        description: 'How much you plan to spend in a month.',
        initial: current > 0 ? current.toStringAsFixed(0) : '',
        hint: 'e.g. 30000',
        prefix: '₹ ',
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        validate: (v) => (double.tryParse(v) ?? 0) > 0
            ? null
            : 'Enter an amount above zero.',
      ),
    );
    if (text == null) return;
    final saved = double.parse(text);
    await ref.read(expenseProviderProvider).updateBudget(saved);
    if (mounted) {
      AppSnackbar.success(
        context,
        'Monthly budget set to ${formatRupees(saved)}.',
      );
    }
  }

  /// "All synced" or "3 changes to upload", with when
  /// the last sync finished.
  Widget _syncStatusTile() {
    return FutureBuilder<(DateTime?, int)>(
      future: _status,
      builder: (context, snapshot) {
        final (last, pending) = snapshot.data ?? (null, 0);
        final waiting = pending > 0;
        final when = last == null
            ? 'Not synced yet'
            : 'Last synced ${_ago(last)}';
        return _SettingsTile(
          icon: waiting
              ? Icons.cloud_upload_outlined
              : Icons.cloud_done_outlined,
          iconColor: waiting ? AppColors.accent : AppColors.income,
          title: !snapshot.hasData
              ? 'Sync'
              : waiting
              ? '${_count(pending, 'change')} to upload'
              : 'All synced',
          subtitle: snapshot.hasData ? when : 'Checking…',
          trailing: _syncing
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : TextButton(onPressed: _syncNow, child: const Text('Sync now')),
        );
      },
    );
  }

  static String _ago(DateTime time) {
    final diff = DateTime.now().difference(time);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    return 'on ${DateFormat('d MMM, h:mm a').format(time)}';
  }

  static String _count(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';

  Future<void> _syncNow() async {
    setState(() => _syncing = true);
    // Providers reload themselves when the sync completes.
    await SyncService().performSync(forcePull: true);
    final pending = await SyncService.pendingChanges();
    if (!mounted) return;
    setState(() => _syncing = false);
    if (pending == 0) {
      AppSnackbar.success(context, 'Everything is synced.');
    } else {
      AppSnackbar.warning(
        context,
        "${_count(pending, 'change')} couldn't upload. "
        'Check your connection and try again.',
      );
    }
  }

  /// The signed-in username. Backups record it so a restore can tell
  /// whether the data belongs to this account.
  String? get _account {
    final auth = ref.read(authProvider).state;
    if (auth.status != AuthStatus.authenticated) return null;
    return auth.user?['username']?.toString();
  }

  Future<void> _exportBackup() async {
    setState(() => _busyBackup = true);
    await saveBackupFile(context, account: _account);
    if (!mounted) return;
    setState(() {
      _busyBackup = false;
      _lastBackup = BackupReminder().lastBackup();
    });
  }

  Future<void> _chooseExport() async {
    final transactions = await showAppSheet<bool>(
      context: context,
      builder: (context) => GlassContainer(
        sheet: true,
        borderRadius: 24,
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text('Export spreadsheet', style: AppTextStyles.h2),
                ),
                _SettingsTile(
                  icon: Icons.receipt_long_outlined,
                  title: 'Transactions',
                  subtitle: 'Every expense and income',
                  onTap: () => Navigator.pop(context, true),
                ),
                _SettingsTile(
                  icon: Icons.fitness_center_rounded,
                  title: 'Workouts',
                  subtitle: 'Every set you logged',
                  onTap: () => Navigator.pop(context, false),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (transactions == null || !mounted) return;
    await _exportCsv(transactions: transactions);
  }

  Future<void> _exportCsv({required bool transactions}) async {
    setState(() => _busyBackup = true);
    try {
      final service = ExportService();
      final csv = transactions
          ? await service.transactionsCsv()
          : await service.workoutsCsv();
      final date = DateFormat('yyyy-MM-dd').format(DateTime.now());
      final name =
          'trackit-${transactions ? 'transactions' : 'workouts'}-$date.csv';
      // A byte-order mark so Excel reads ₹ and names correctly.
      final saved = await FilePicker.saveFile(
        fileName: name,
        bytes: utf8.encode('﻿$csv'),
        mimeType: 'text/csv',
        dialogTitle: 'Save spreadsheet',
      );
      if (saved != null && mounted) {
        AppSnackbar.success(context, 'Saved $name.');
      }
    } catch (e) {
      if (mounted) AppSnackbar.error(context, "Couldn't save the file: $e");
    } finally {
      if (mounted) setState(() => _busyBackup = false);
    }
  }

  Future<void> _restoreBackup() async {
    final service = BackupService();
    final String json;
    final BackupSummary summary;
    try {
      // Any file type: downloaded JSON often arrives without its MIME type.
      final file = await FilePicker.pickFile(dialogTitle: 'Choose a backup');
      if (file == null) return;
      json = await file.xFile.readAsString();
      summary = service.inspect(json);
    } on BackupException catch (e) {
      if (mounted) AppSnackbar.error(context, e.message);
      return;
    } catch (e) {
      if (mounted) AppSnackbar.error(context, "Couldn't read that file: $e");
      return;
    }
    if (!mounted) return;

    final made = summary.createdAt == null
        ? ''
        : ' from ${DateFormat('d MMM yyyy').format(summary.createdAt!.toLocal())}';
    final contents =
        '${_count(summary.transactions, 'transaction')} and '
        '${_count(summary.workouts, 'workout')}';
    final confirmed = await confirmDestructive(
      context,
      title: 'Restore this backup?',
      message:
          'It has $contents$made. Everything on this phone will be '
          "replaced. This can't be undone.",
      action: 'Restore',
    );
    if (!confirmed || !mounted) return;

    setState(() => _busyBackup = true);
    try {
      await service.restore(json, account: _account);
      // Theme and budget came back with the data; reload what's cached.
      await AppModeService().load();
      ref.read(themeModeProvider.notifier).state = AppModeService.themeMode;
      ref.invalidate(expenseProviderProvider);
      ref.invalidate(workoutProviderProvider);
      ref.invalidate(groupProviderProvider);
      unawaited(SyncService().performSync(forcePull: true));
      if (mounted) {
        setState(() {
          _status = _loadStatus();
        });
        AppSnackbar.success(context, 'Restored $contents.');
      }
    } on BackupException catch (e) {
      if (mounted) AppSnackbar.error(context, e.message);
    } catch (e) {
      if (mounted) {
        AppSnackbar.error(
          context,
          "Couldn't restore the backup; nothing was changed. ($e)",
        );
      }
    } finally {
      if (mounted) setState(() => _busyBackup = false);
    }
  }

  /// Before leaving server mode: if changes haven't reached the server,
  /// say so and offer to sync first. True means go ahead.
  Future<bool> _confirmLeavingServer({
    required String title,
    required String message,
    required String action,
  }) async {
    final pending = await SyncService.pendingChanges();
    if (!mounted) return false;
    if (pending == 0) {
      return confirmDestructive(
        context,
        title: title,
        message: message,
        action: action,
      );
    }

    final choice = await showDialog<_UnsyncedChoice>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(
          "${_count(pending, 'change')} haven't reached the server yet. "
          "They stay on this phone, but other devices won't see them "
          'until you sync.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _UnsyncedChoice.cancel),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, _UnsyncedChoice.leave),
            child: Text(
              '$action anyway',
              style: const TextStyle(color: AppColors.expense),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, _UnsyncedChoice.syncFirst),
            child: const Text('Sync first'),
          ),
        ],
      ),
    );

    switch (choice) {
      case _UnsyncedChoice.leave:
        return true;
      case _UnsyncedChoice.syncFirst:
        setState(() => _syncing = true);
        await SyncService().performSync();
        final left = await SyncService.pendingChanges();
        if (!mounted) return false;
        setState(() => _syncing = false);
        if (left == 0) return true;
        AppSnackbar.warning(
          context,
          "${_count(left, 'change')} still couldn't upload. "
          'Check your connection and try again.',
        );
        return false;
      case _UnsyncedChoice.cancel:
      case null:
        return false;
    }
  }

  Future<void> _switchToLocal() async {
    final go = await _confirmLeavingServer(
      title: 'Use on this device only?',
      message: 'Your data stays here; syncing stops until you sign in again.',
      action: 'Switch',
    );
    if (!go || !mounted) return;
    await ref.read(authProvider).useLocalMode();
    if (mounted) AppSnackbar.info(context, 'Now using this device only.');
  }

  Future<void> _handleLogout() async {
    final go = await _confirmLeavingServer(
      title: 'Log out?',
      message:
          'Your data stays on this device. Sign in again to sync; '
          'signing in to a different account clears it.',
      action: 'Log out',
    );
    if (go && mounted) {
      AppSnackbar.info(context, 'You have been logged out.');
      await ref.read(authProvider).logout();
    }
  }
}

enum _UnsyncedChoice { cancel, syncFirst, leave }

/// One settings row: tinted icon, title, optional subtitle and trailing.
/// Without an icon it reads as a detail of the row above.
class _SettingsTile extends StatelessWidget {
  final IconData? icon;
  final Color? iconColor;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool showChevron;

  /// Teal title, for the row that is the section's main action.
  final bool accent;
  final bool destructive;

  const _SettingsTile({
    this.icon,
    required this.title,
    this.iconColor,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.showChevron = true,
    this.accent = false,
    this.destructive = false,
  });

  static TextStyle get titleStyle => AppTextStyles.bodyLg.copyWith(
    fontWeight: FontWeight.w600,
    color: AppColors.textPrimary,
  );

  static TextStyle get subtitleStyle =>
      AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary);

  @override
  Widget build(BuildContext context) {
    final color = destructive
        ? AppColors.expense
        : accent
        ? AppColors.primary
        : null;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: icon == null
              ? AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary)
              : titleStyle.copyWith(color: color),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(subtitle!, style: subtitleStyle),
        ],
      ],
    );

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 16,
          vertical: trailing is Switch ? 8 : 14,
        ),
        child: Row(
          children: [
            if (icon != null)
              _TileIcon(icon: icon!, color: color ?? iconColor)
            else
              const SizedBox(width: 34),
            const SizedBox(width: 14),
            Expanded(
              // A value that leaves the title too little room (a large
              // font, a narrow phone) goes underneath. Switches stay beside.
              child: trailing == null || trailing is Switch
                  ? text
                  : FitOrStack(start: text, end: trailing!),
            ),
            if (trailing is Switch) ...[const SizedBox(width: 12), trailing!],
            if (showChevron && onTap != null) ...[
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, color: AppColors.textTertiary),
            ],
          ],
        ),
      ),
    );
  }
}

class _TileIcon extends StatelessWidget {
  final IconData icon;
  final Color? color;

  const _TileIcon({required this.icon, this.color});

  @override
  Widget build(BuildContext context) {
    final tint = color ?? AppColors.primary;
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, size: 19, color: tint),
    );
  }
}

/// Bottom sheet for typing one value; pops with the trimmed text once
/// [validate] accepts it, and shows its message under the field until then.
class _ValueSheet extends StatefulWidget {
  final String title;
  final String description;
  final String initial;
  final String hint;
  final String? prefix;
  final TextInputType keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final String? Function(String value) validate;

  const _ValueSheet({
    required this.title,
    required this.description,
    required this.initial,
    required this.hint,
    required this.keyboardType,
    required this.validate,
    this.prefix,
    this.inputFormatters,
  });

  @override
  State<_ValueSheet> createState() => _ValueSheetState();
}

class _ValueSheetState extends State<_ValueSheet> {
  late final _controller = TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final value = _controller.text.trim();
    final error = widget.validate(value);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    return GlassContainer(
      sheet: true,
      borderRadius: 24,
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 24,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: Text(widget.title, style: AppTextStyles.h2)),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
                tooltip: 'Close',
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            widget.description,
            style: AppTextStyles.bodyMd.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: widget.keyboardType,
            inputFormatters: widget.inputFormatters,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            style: AppTextStyles.h2,
            decoration: InputDecoration(
              prefixText: widget.prefix,
              hintText: widget.hint,
              errorText: _error,
            ),
          ),
          const SizedBox(height: 24),
          AppButton(text: 'Save', onPressed: _save),
        ],
      ),
    );
  }
}
