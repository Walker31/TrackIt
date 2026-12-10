import 'dart:async';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart';
import 'database_service.dart';
import 'api_service.dart';
import 'app_mode_service.dart';
import 'coalescing_runner.dart';
import 'sync_outbox.dart';
import '../models/expenses.dart';
import '../models/workouts.dart';
import 'id_generator.dart';
import 'recurring_service.dart';

import 'package:sqflite/sqflite.dart'
    show ConflictAlgorithm, Database, DatabaseExecutor;

part 'sync/catalog_sync.dart';
part 'sync/fitness_sync.dart';
part 'sync/group_sync.dart';
part 'sync/money_sync.dart';

/// How a sync pass that ran (the device had a connection) went.
enum SyncOutcome {
  /// Every request got an answer from the server, success or not.
  reached,

  /// At least one request got no answer: the server is down, or the
  /// network only looks connected (captive portal, dead Wi-Fi).
  unreachable,
}

class SyncService {
  static final SyncService _instance = SyncService._internal();
  factory SyncService() => _instance;
  SyncService._internal();

  final DatabaseService _dbService = DatabaseService();
  final ApiService _apiService = ApiService();

  late final _runner = CoalescingRunner(_syncPass);

  static const _cursorPrefix = 'last_sync_';

  /// Forget all pull cursors so the next sync does a full pull. Call when the
  /// account or server changes.
  static Future<void> resetCursors() async {
    final db = await DatabaseService().getDatabase();
    await db.delete(
      'settings',
      where: 'key LIKE ?',
      whereArgs: ['$_cursorPrefix%'],
    );
  }

  Future<String?> _cursor(String entity) async {
    final db = await _dbService.getDatabase();
    final rows = await db.query(
      'settings',
      where: 'key = ?',
      whereArgs: ['$_cursorPrefix$entity'],
    );
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  /// Record that everything changed before [startedAt] has been pulled. A
  /// few minutes of overlap absorbs clock skew; re-pulled rows are idempotent.
  Future<void> _saveCursor(
    DatabaseExecutor db,
    String entity,
    DateTime startedAt,
  ) async {
    await db.insert('settings', {
      'key': '$_cursorPrefix$entity',
      'value': startedAt
          .toUtc()
          .subtract(const Duration(minutes: 5))
          .toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Pull every page of [path], asking only for rows changed since the last
  /// successful pull of [entity]. A server that ignores `updated_after` just
  /// returns everything, which the merge logic handles.
  Future<List<dynamic>> _fetchAll(String path, String entity) async {
    // Every pull sits in a try that saves its cursor only after merging, so
    // skipping here leaves the cursor where it was and nothing is missed.
    if (!_pullThisPass) throw const _PullSkipped();
    final since = await _cursor(entity);
    final items = <dynamic>[];
    String? url = path;
    Map<String, dynamic>? query = since == null
        ? null
        : {'updated_after': since};

    for (var page = 0; url != null && page < 200; page++) {
      final response = await _apiService.get(url, queryParameters: query);
      query = null; // `next` links already carry the filter
      items.addAll(_extractRemoteList(response.data));
      final data = response.data;
      url = data is Map<String, dynamic> ? data['next'] as String? : null;
    }
    return items;
  }

  bool _isTombstone(Map data) =>
      data['is_deleted'] == true || data['deleted'] == true;

  /// If the server echoes back the `client_id` we sent, attach its id to the
  /// matching local row instead of inserting a duplicate (e.g. when a push
  /// succeeded but the response was lost). Returns true when linked.
  Future<bool> _linkByClientId(
    DatabaseExecutor db,
    String table,
    Map data,
  ) async {
    final clientId = data['client_id']?.toString();
    if (clientId == null || clientId.isEmpty) return false;

    final rows = await db.query(
      table,
      columns: ['id'],
      where: 'uuid = ? AND remote_id IS NULL',
      whereArgs: [clientId],
    );
    if (rows.isEmpty) return false;

    await db.update(
      table,
      {'remote_id': data['id']},
      where: 'id = ?',
      whereArgs: [rows.first['id']],
    );
    return true;
  }

  /// Record that [sent] (the row as read before pushing it) reached the
  /// server as [remoteId]. A row edited while the request was in flight
  /// keeps its new server id but stays unsynced, so the next pass pushes
  /// the edit instead of a pull overwriting it. [children] snapshots rows
  /// sent nested in the payload (splits, exercises); pass the snapshot
  /// taken before pushing as [sentChildren].
  ///
  /// A row deleted while its first push was in flight had no server id to
  /// queue a delete for, so that delete is queued here (at [path]).
  @visibleForTesting
  Future<void> markPushed(
    Database db,
    String table,
    Map<String, Object?> sent, {
    required Object? remoteId,
    required String path,
    Future<String> Function(DatabaseExecutor txn)? children,
    String? sentChildren,
  }) async {
    await db.transaction((txn) async {
      final rows = await txn.query(
        table,
        where: 'id = ?',
        whereArgs: [sent['id']],
      );
      if (rows.isEmpty) {
        if (sent['remote_id'] == null && remoteId != null) {
          await SyncOutbox.enqueueDelete(txn, '$path$remoteId/');
        }
        return;
      }
      const bookkeeping = {'remote_id', 'is_synced', 'sync_error'};
      final now = rows.first;
      final unchanged =
          now.keys.every((k) => bookkeeping.contains(k) || now[k] == sent[k]) &&
          (children == null || await children(txn) == sentChildren);
      await txn.update(
        table,
        {'remote_id': remoteId, if (unchanged) 'is_synced': 1},
        where: 'id = ?',
        whereArgs: [sent['id']],
      );
    });
  }

  /// Check if device is online
  Future<bool> isOnline() async {
    var connectivityResult = await (Connectivity().checkConnectivity());
    return connectivityResult.any(
      (result) => result != ConnectivityResult.none,
    );
  }

  /// Fires after every completed sync run, so screens can reload from the
  /// local database once pulled data has landed.
  Stream<void> get onSyncComplete => _syncComplete.stream;

  /// Same events as [onSyncComplete], saying whether the server answered.
  Stream<SyncOutcome> get onSyncOutcome => _syncComplete.stream;
  final _syncComplete = StreamController<SyncOutcome>.broadcast();

  /// Perform full sync. Overlapping calls share one run (see
  /// [CoalescingRunner]): two concurrent runs would both push the same rows
  /// and both insert the same pulled rows (duplicates). A call made mid-run
  /// queues one more pass and completes only after it, so awaiting callers
  /// always see fresh data.
  ///
  /// [forcePull] fetches from the server even if it did so moments ago (app
  /// start, pull-to-refresh, "Sync now"); otherwise an edit only pushes,
  /// plus a pull when the last one is older than [_pullInterval].
  Future<void> performSync({bool forcePull = false}) {
    // Local mode never talks to a server.
    if (!AppModeService.isServer) return Future.value();
    if (forcePull) _forcePull = true;
    // Every local write ends up here, even offline: status displays use
    // this to recount what is waiting to upload.
    _activity.add(null);
    final run = _runner.run();
    run.whenComplete(() => _activity.add(null));
    return run;
  }

  /// A sync was requested or finished (see [performSync]).
  Stream<void> get onActivity => _activity.stream;
  final _activity = StreamController<void>.broadcast();

  /// True while a sync pass is running.
  bool get isSyncing => _runner.isRunning;

  /// Edits push straight away, but pulling every entity after each one
  /// costs ~10 requests; pulls run at most this often unless forced.
  static const _pullInterval = Duration(minutes: 2);
  DateTime? _lastPull;
  bool _forcePull = false;
  bool _pullThisPass = true;

  Future<void> _syncPass() async {
    if (!await isOnline()) return;
    final started = DateTime.now();
    final last = _lastPull;
    _pullThisPass =
        _forcePull || last == null || started.difference(last) >= _pullInterval;
    _forcePull = false;
    final failuresBefore = ApiService.connectionFailures;
    final ok = await _runSync();
    if (_pullThisPass) _lastPull = started;
    if (ok) await _recordSuccess();
    _syncComplete.add(
      ApiService.connectionFailures > failuresBefore
          ? SyncOutcome.unreachable
          : SyncOutcome.reached,
    );
  }

  /// Settings key for the last sync that ran to the end. Not under the
  /// `last_sync_` cursor prefix, so [resetCursors] leaves it alone.
  static const _lastSuccessKey = 'sync_last_success';

  Future<void> _recordSuccess() async {
    final db = await _dbService.getDatabase();
    await db.insert('settings', {
      'key': _lastSuccessKey,
      'value': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// When a sync last ran to the end on this device, or null if never.
  static Future<DateTime?> lastSyncedAt() async {
    final db = await DatabaseService().getDatabase();
    final rows = await db.query(
      'settings',
      where: 'key = ?',
      whereArgs: [_lastSuccessKey],
    );
    if (rows.isEmpty) return null;
    return DateTime.tryParse(rows.first['value'] as String? ?? '')?.toLocal();
  }

  /// Local changes the server doesn't have yet: unsynced rows of every
  /// entity the sync pushes, plus queued deletes. Exercises and sets ride
  /// along with their workout; members the server rejected never upload.
  static Future<int> pendingChanges() async {
    final byKind = await pendingByKind();
    return byKind.values.fold<int>(0, (a, b) => a + b);
  }

  /// Changes waiting to upload, by what they are ("Transactions": 3), for
  /// showing the user exactly what hasn't reached the server yet.
  static Future<Map<String, int>> pendingByKind() async {
    final db = await DatabaseService().getDatabase();
    const tables = {
      'expenses': 'Transactions',
      'workouts': 'Workouts',
      'routines': 'Routines',
      'budgets': 'Budgets',
      'recurring_rules': 'Recurring',
      'body_metrics': 'Body weight',
      'events': 'Trips',
      'groups': 'Events',
      'group_expenses': 'Shared expenses',
      'settlements': 'Settle-ups',
    };
    Future<int> count(String sql) async {
      final rows = await db.rawQuery(sql);
      return (rows.first['c'] as int?) ?? 0;
    }

    final out = <String, int>{};
    for (final MapEntry(key: table, value: label) in tables.entries) {
      final n = await count(
        'SELECT COUNT(*) AS c FROM $table WHERE is_synced = 0',
      );
      if (n > 0) out[label] = n;
    }
    final members = await count(
      'SELECT COUNT(*) AS c FROM group_members '
      'WHERE is_synced = 0 AND sync_error IS NULL',
    );
    if (members > 0) out['Members'] = members;
    final deletes = await SyncOutbox.pendingCount();
    if (deletes > 0) out['Deletions'] = deletes;
    return out;
  }

  /// True if the pass ran to the end (individual rows may still have
  /// failed and stay unsynced; [pendingChanges] counts those).
  Future<bool> _runSync() async {
    debugPrint('Starting Sync (pull: $_pullThisPass)...');
    try {
      // Replay queued deletes first so the pulls below can't resurrect them.
      await SyncOutbox.drain(_apiService);
      // Chains that don't depend on each other run side by side; within a
      // chain, order matters (transactions reference categories, members
      // reference groups, and so on).
      await Future.wait([
        () async {
          await _syncCatalog();
          await _syncBudgets();
          // Before transactions, so the ones a rule adds upload this pass.
          await _syncRecurringRules();
          await _syncExpenses();
        }(),
        _syncWorkouts(),
        _syncRoutines(),
        _syncBodyMetrics(),
        () async {
          await _syncGroups();
          await _syncGroupMembers();
          await _syncGroupExpenses();
          await _syncSettlements();
        }(),
      ]);
      debugPrint('Sync Completed successfully.');
      return true;
    } catch (e) {
      debugPrint('Sync Failed: $e');
      return false;
    }
  }

  /// The server returns UTC; local queries compare local ISO strings.
  static String? _localTimestamp(Object? raw) {
    final parsed = DateTime.tryParse(raw?.toString() ?? '');
    return parsed?.toLocal().toIso8601String() ?? raw?.toString();
  }

  List<dynamic> _extractRemoteList(dynamic data) {
    if (data is Map<String, dynamic>) {
      final results = data['results'];
      if (results is List) {
        return results;
      }
      return const [];
    }

    if (data is List) {
      return data;
    }

    return const [];
  }

  /// Accepts blueprint `transactions` JSON (txn_date/note/category uuid) and
  /// falls back to the legacy shape (timestamp/description/category name).
  /// The server only stores `txn_date` (a calendar day), but local queries
  /// compare full ISO timestamps, so never store the bare date. Keep the
  /// local time when the day is unchanged, else use the server's
  /// `created_at` time on that day, else local midnight.
  @visibleForTesting
  static String timestampFromRemote(
    Map<String, dynamic> data,
    String? localTimestamp,
  ) {
    final raw = (data['txn_date'] ?? data['timestamp'])?.toString();
    final remote = raw == null ? null : DateTime.tryParse(raw);
    if (remote == null) {
      return localTimestamp ?? DateTime.now().toIso8601String();
    }
    // A full timestamp from the server (legacy `timestamp`) is already fine.
    if (raw!.length > 10) return remote.toIso8601String();

    final day = DateTime(remote.year, remote.month, remote.day);
    bool sameDay(DateTime t) =>
        t.year == day.year && t.month == day.month && t.day == day.day;

    final local = localTimestamp == null
        ? null
        : DateTime.tryParse(localTimestamp);
    if (local != null && sameDay(local)) return local.toIso8601String();

    final created = DateTime.tryParse(
      data['created_at']?.toString() ?? '',
    )?.toLocal();
    if (created != null && sameDay(created)) {
      return DateTime(
        day.year,
        day.month,
        day.day,
        created.hour,
        created.minute,
        created.second,
      ).toIso8601String();
    }
    return day.toIso8601String();
  }
}

/// Thrown by [SyncService._fetchAll] when this pass only pushes.
class _PullSkipped implements Exception {
  const _PullSkipped();

  @override
  String toString() => 'pull skipped (pulled recently)';
}
