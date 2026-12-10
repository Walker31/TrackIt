part of '../sync_service.dart';

/// Categories, subcategories and budgets.
extension CatalogSync on SyncService {
  /// Sync categories and events (blueprint reference data). Failures are
  /// logged and never block the transaction sync that follows.
  Future<void> _syncCatalog() async {
    final db = await _dbService.getDatabase();

    // Push locally-created events (client UUID is kept as the server id).
    for (final row in await db.query('events', where: 'is_synced = 0')) {
      try {
        await _apiService.post(
          ApiService.eventsPath,
          data: {
            'id': row['id'],
            'title': row['title'],
            'event_date': row['event_date'],
            'end_date': row['end_date'],
            'description': row['description'],
          },
        );
        await db.update(
          'events',
          {'is_synced': 1},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      } catch (e) {
        debugPrint('Failed to sync event ${row['id']}: $e');
      }
    }

    // Push custom categories ('local' owner marks them as unsynced).
    for (final row in await db.query(
      'categories',
      where: 'user_id = ?',
      whereArgs: ['local'],
    )) {
      try {
        final response = await _apiService.post(
          ApiService.categoriesPath,
          data: {
            'id': row['id'],
            'name': row['name'],
            'icon': row['icon'],
            'color': row['color'],
            'type': row['type'],
          },
        );
        await db.update(
          'categories',
          {'user_id': (response.data['user'] ?? 'synced').toString()},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      } catch (e) {
        debugPrint('Failed to sync category ${row['id']}: $e');
      }
    }

    // Pull categories.
    try {
      final started = DateTime.now();
      final remoteCategories = await _fetchAll(
        ApiService.categoriesPath,
        'categories',
      );
      await db.transaction((txn) async {
        await mergeRemoteCategories(txn, remoteCategories);
        await _saveCursor(txn, 'categories', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch categories from remote: $e');
    }

    // Pull events.
    try {
      final started = DateTime.now();
      final remoteEvents = await _fetchAll(ApiService.eventsPath, 'events');
      await db.transaction((txn) async {
        for (final data in remoteEvents) {
          if (data['id'] == null || data['title'] == null) continue;
          final row = {
            'id': data['id'].toString(),
            'title': data['title'],
            'event_date': data['event_date'],
            'end_date': data['end_date'],
            'description': data['description'],
            'is_synced': 1,
          };
          // Take server edits unless this device has an unpushed version.
          final updated = await txn.update(
            'events',
            row,
            where: 'id = ? AND is_synced = 1',
            whereArgs: [row['id']],
          );
          if (updated == 0) {
            await txn.insert(
              'events',
              row,
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
        }
        await _saveCursor(txn, 'events', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch events from remote: $e');
    }

    // Pull subcategories (read-only on the server).
    try {
      final started = DateTime.now();
      final remoteSubs = await _fetchAll(
        ApiService.subcategoriesPath,
        'subcategories',
      );
      await db.transaction((txn) async {
        await mergeRemoteSubcategories(txn, remoteSubs);
        await _saveCursor(txn, 'subcategories', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch subcategories from remote: $e');
    }
  }

  /// Apply pulled categories. Server edits win, except over custom
  /// categories this device hasn't pushed yet (owner 'local').
  @visibleForTesting
  Future<void> mergeRemoteCategories(
    DatabaseExecutor db,
    List<dynamic> remoteCategories,
  ) async {
    for (final data in remoteCategories) {
      if (data['id'] == null || data['name'] == null) continue;
      final row = {
        'id': data['id'].toString(),
        'user_id': data['user']?.toString() ?? data['user_id']?.toString(),
        'name': data['name'],
        'icon': data['icon'],
        'color': data['color'],
        'type': data['type'] ?? 'expense',
        'is_default': (data['is_default'] == true) ? 1 : 0,
      };
      // A rename that clashes with another category's name is skipped
      // rather than failing the whole pull.
      final updated = await db.update(
        'categories',
        row,
        where: "id = ? AND (user_id IS NULL OR user_id != 'local')",
        whereArgs: [row['id']],
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      if (updated == 0) {
        await db.insert(
          'categories',
          row,
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
    }
  }

  /// Apply pulled subcategories, skipping any whose category isn't known
  /// locally (the foreign key would reject them).
  @visibleForTesting
  Future<void> mergeRemoteSubcategories(
    DatabaseExecutor db,
    List<dynamic> remoteSubs,
  ) async {
    for (final data in remoteSubs) {
      final id = data['id']?.toString();
      final categoryId = (data['category'] ?? data['category_id'])?.toString();
      if (id == null || categoryId == null || data['name'] == null) continue;
      final known = await db.query(
        'categories',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [categoryId],
      );
      if (known.isEmpty) continue;
      final row = {'id': id, 'category_id': categoryId, 'name': data['name']};
      final updated = await db.update(
        'subcategories',
        row,
        where: 'id = ?',
        whereArgs: [id],
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      if (updated == 0) {
        await db.insert(
          'subcategories',
          row,
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
    }
  }

  /// Sync per-category monthly budgets. Ids are generated on the device;
  /// the server upserts by id or by category and month, and may answer
  /// with the id another device already used for that slot.
  Future<void> _syncBudgets() async {
    final db = await _dbService.getDatabase();

    for (final row in await db.query('budgets', where: 'is_synced = 0')) {
      final localId = row['id'] as String;
      try {
        final response = await _apiService.post(
          ApiService.budgetsPath,
          data: {
            'id': localId,
            'category': row['category_id'],
            'month': row['month'],
            'limit_amount': row['limit_amount'],
          },
        );
        final serverId = response.data['id']?.toString() ?? localId;
        await db.transaction((txn) async {
          if (serverId != localId) {
            // Adopt the server's id for this category and month.
            await txn.delete('budgets', where: 'id = ?', whereArgs: [serverId]);
            await txn.update(
              'budgets',
              {'id': serverId},
              where: 'id = ?',
              whereArgs: [localId],
            );
          }
          // Only if unchanged since the push; an edit made meanwhile
          // stays dirty for the next sync.
          await txn.update(
            'budgets',
            {'is_synced': 1},
            where: 'id = ? AND limit_amount = ?',
            whereArgs: [serverId, row['limit_amount']],
          );
        });
      } catch (e) {
        debugPrint('Failed to sync budget $localId: $e');
      }
    }

    try {
      final started = DateTime.now();
      final remote = await _fetchAll(ApiService.budgetsPath, 'budgets');
      await db.transaction((txn) async {
        await mergeRemoteBudgets(txn, remote);
        await _saveCursor(txn, 'budgets', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch budgets from remote: $e');
    }
  }

  /// Merge pulled budgets. Unpushed local budgets win: their push will
  /// update the server (or adopt its row for the same category and month).
  @visibleForTesting
  Future<void> mergeRemoteBudgets(
    DatabaseExecutor db,
    List<dynamic> remote,
  ) async {
    for (final data in remote) {
      final id = data['id']?.toString();
      final categoryId = (data['category'] ?? data['category_id'])?.toString();
      final month = data['month']?.toString();
      if (id == null || categoryId == null || month == null) continue;

      if (_isTombstone(data)) {
        await db.delete(
          'budgets',
          where: 'id = ? AND is_synced = 1',
          whereArgs: [id],
        );
        continue;
      }

      final dirty = await db.query(
        'budgets',
        columns: ['id'],
        where: 'is_synced = 0 AND (id = ? OR (category_id = ? AND month = ?))',
        whereArgs: [id, categoryId, month],
      );
      if (dirty.isNotEmpty) continue;

      final category = await db.query(
        'categories',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [categoryId],
      );
      if (category.isEmpty) continue;

      // Replacing also drops a synced row holding the same category and
      // month under another id.
      await db.insert('budgets', {
        'id': id,
        'category_id': categoryId,
        'month': month,
        'limit_amount': double.tryParse(data['limit_amount'].toString()) ?? 0,
        'is_synced': 1,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }
}
