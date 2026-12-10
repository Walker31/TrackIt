part of '../sync_service.dart';

/// Transactions and recurring rules.
extension MoneySync on SyncService {
  /// Sync recurring transaction rules, then add the transactions that fell
  /// due. Adding happens only here, after a successful pull, so this device
  /// sees the `next_date` another device already advanced; the entries'
  /// derived client ids cover two devices adding at the same moment.
  Future<void> _syncRecurringRules() async {
    final db = await _dbService.getDatabase();
    await _pushRecurringRules(db);

    try {
      final started = DateTime.now();
      final remote = await _fetchAll(
        ApiService.recurringRulesPath,
        'recurring_rules',
      );
      await db.transaction((txn) async {
        await mergeRemoteRecurringRules(txn, remote);
        await _saveCursor(txn, 'recurring_rules', started);
      });
    } on _PullSkipped {
      return;
    } catch (e) {
      debugPrint('Failed to fetch recurring rules from remote: $e');
      return;
    }

    try {
      // Push the moved-on rules straight away, so other devices see them.
      if (await RecurringService().addDue() > 0) await _pushRecurringRules(db);
    } catch (e) {
      debugPrint('Adding due recurring transactions failed: $e');
    }
  }

  Future<void> _pushRecurringRules(Database db) async {
    for (final row in await db.query(
      'recurring_rules',
      where: 'is_synced = 0',
    )) {
      final id = row['id'] as String;
      try {
        final payload = {
          'client_id': id,
          'amount': (row['amount'] as num).toStringAsFixed(2),
          'type': row['type'],
          'category': row['category'],
          'category_id': row['category_id'],
          'subcategory_id': row['subcategory_id'],
          'payment_method': row['payment_method'],
          'description': row['description'],
          'frequency': row['frequency'],
          'anchor_day': row['anchor_day'],
          'next_date': row['next_date'],
          'end_date': row['end_date'],
          'active': row['active'] == 1,
        };
        final existingRemoteId = row['remote_id'];
        final response = existingRemoteId == null
            ? await _apiService.post(
                ApiService.recurringRulesPath,
                data: payload,
              )
            : await _apiService.put(
                '${ApiService.recurringRulesPath}$existingRemoteId/',
                data: payload,
              );
        await markPushed(
          db,
          'recurring_rules',
          row,
          remoteId: response.data['id'] ?? existingRemoteId,
          path: ApiService.recurringRulesPath,
        );
      } catch (e) {
        debugPrint('Failed to sync recurring rule $id: $e');
      }
    }
  }

  /// Merge pulled recurring rules: tombstones delete, synced local copies
  /// take the server's version (its `next_date` included), rules we pushed
  /// ourselves are linked by client id (their local id), and the rest are
  /// inserted. Unpushed local edits win; when they arrive the server keeps
  /// the later `next_date`.
  @visibleForTesting
  Future<void> mergeRemoteRecurringRules(
    DatabaseExecutor db,
    List<dynamic> remote,
  ) async {
    for (final data in remote) {
      final remoteId = data['id'];
      if (remoteId == null) continue;
      final clientId = data['client_id']?.toString();

      if (_isTombstone(data)) {
        await db.delete(
          'recurring_rules',
          where: 'remote_id = ? OR (remote_id IS NULL AND id = ?)',
          whereArgs: [remoteId, clientId],
        );
        continue;
      }

      final amount = double.tryParse(data['amount'].toString());
      if (amount == null || amount <= 0 || data['next_date'] == null) continue;

      var existing = await db.query(
        'recurring_rules',
        columns: ['id', 'is_synced'],
        where: 'remote_id = ?',
        whereArgs: [remoteId],
      );
      if (existing.isEmpty && clientId != null) {
        final mine = await db.query(
          'recurring_rules',
          columns: ['id', 'is_synced'],
          where: 'id = ? AND remote_id IS NULL',
          whereArgs: [clientId],
        );
        if (mine.isNotEmpty) {
          // Our own push whose response was lost.
          await db.update(
            'recurring_rules',
            {'remote_id': remoteId},
            where: 'id = ?',
            whereArgs: [clientId],
          );
          existing = mine;
        }
      }
      if (existing.isNotEmpty && existing.first['is_synced'] != 1) continue;

      final row = {
        'amount': amount,
        'type': data['type'] ?? 'expense',
        'category': data['category'] ?? 'other',
        'category_id': data['category_id'],
        'subcategory_id': data['subcategory_id'],
        'payment_method': data['payment_method'],
        'description': data['description'],
        'frequency': data['frequency'],
        'anchor_day': data['anchor_day'],
        'next_date': data['next_date'].toString(),
        'end_date': data['end_date']?.toString(),
        'active': data['active'] == false ? 0 : 1,
        'remote_id': remoteId,
        'is_synced': 1,
      };
      if (existing.isNotEmpty) {
        await db.update(
          'recurring_rules',
          row,
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
      } else {
        await db.insert('recurring_rules', {
          ...row,
          'id': IdGenerator.orNew(clientId),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
  }

  /// Sync Expenses
  Future<void> _syncExpenses() async {
    final db = await _dbService.getDatabase();

    // 1. Push unsynced local expenses to server
    final unsynced = await db.query('expenses', where: 'is_synced = 0');
    for (var map in unsynced) {
      final expense = Expense.fromMap(map);
      try {
        // A row that already has a server id was edited locally: update it
        // instead of creating a duplicate.
        final existingRemoteId = map['remote_id'];
        final payload = {...expense.toApi(), 'client_id': map['uuid']};
        final response = existingRemoteId != null
            ? await _apiService.put(
                '${ApiService.transactionsPath}$existingRemoteId/',
                data: payload,
              )
            : await _apiService.post(
                ApiService.transactionsPath,
                data: payload,
              );
        if (existingRemoteId == null && response.data['is_deleted'] == true) {
          // The server already had this client id, deleted: a recurring
          // entry another device added and the user then removed.
          await db.delete('expenses', where: 'id = ?', whereArgs: [map['id']]);
          continue;
        }
        await markPushed(
          db,
          'expenses',
          map,
          remoteId: response.data['id'] ?? existingRemoteId,
          path: ApiService.transactionsPath,
        );
      } catch (e) {
        debugPrint('Failed to sync expense ${map['id']}: $e');
      }
    }

    // 2. Fetch remote expenses and update local cache
    try {
      final started = DateTime.now();
      final remoteData = await _fetchAll(
        ApiService.transactionsPath,
        'transactions',
      );

      // One transaction per pull: far fewer disk syncs (and, on web,
      // worker round trips) than committing every row on its own.
      await db.transaction((txn) async {
        await mergeRemoteExpenses(txn, remoteData);
        await _saveCursor(txn, 'transactions', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch expenses from remote: $e');
    }
  }

  /// Merge pulled transactions into the local table: apply tombstones,
  /// update rows known by server id (unless they have unpushed edits), link
  /// rows we pushed ourselves by client id, and insert the rest.
  @visibleForTesting
  Future<void> mergeRemoteExpenses(
    DatabaseExecutor db,
    List<dynamic> remoteData,
  ) async {
    for (var data in remoteData) {
      final remoteId = data['id'];
      if (remoteId == null) continue;

      if (_isTombstone(data)) {
        await db.delete(
          'expenses',
          where: 'remote_id = ?',
          whereArgs: [remoteId],
        );
        continue;
      }

      final existing = await db.query(
        'expenses',
        where: 'remote_id = ?',
        whereArgs: [remoteId],
      );

      if (existing.isNotEmpty) {
        // Take server-side edits, but never overwrite unsynced local ones.
        if (existing.first['is_synced'] == 1) {
          await db.update(
            'expenses',
            _expenseFromRemote(
              data,
              localTimestamp: existing.first['timestamp'] as String?,
            ),
            where: 'remote_id = ?',
            whereArgs: [remoteId],
          );
        }
        continue;
      }

      if (await _linkByClientId(db, 'expenses', data)) continue;

      // Not known locally (matched by remote_id / client_id above):
      // insert it. Never match on the local primary key, which is an
      // unrelated autoincrement id that can collide with the server's.
      final expenseMap = _expenseFromRemote(data);
      expenseMap['uuid'] = IdGenerator.orNew(data['client_id']);
      await db.insert('expenses', expenseMap);
    }
  }

  Map<String, dynamic> _expenseFromRemote(
    Map<String, dynamic> data, {
    String? localTimestamp,
  }) {
    final rawCategory = data['category'] ?? data['category_id'];
    final categoryId = data['category_id'] ?? data['category'];
    final legacyName = rawCategory is String && !rawCategory.contains('-')
        ? rawCategory
        : null;
    final matched = defaultCategories.where((c) => c.id == categoryId);
    final bucket =
        legacyName ??
        (matched.isNotEmpty
            ? matched.first.legacy.name
            : ExpenseCategory.other.name);

    return {
      'amount': double.tryParse(data['amount'].toString()) ?? 0.0,
      'category': bucket,
      'timestamp': SyncService.timestampFromRemote(data, localTimestamp),
      'description': data['note'] ?? data['description'],
      'type': data['type'] ?? 'expense',
      'category_id': legacyName == null ? categoryId?.toString() : null,
      'subcategory_id': (data['subcategory_id'] ?? data['subcategory'])
          ?.toString(),
      'event_id': (data['event_id'] ?? data['event'])?.toString(),
      'payment_method': data['payment_method'],
      'attachment_url': data['attachment_url'],
      'remote_id': data['id'],
      'is_synced': 1,
    };
  }
}
