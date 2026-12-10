part of '../sync_service.dart';

/// Shared events: groups, members, their expenses and settlements.
extension GroupSync on SyncService {
  /// Sync Groups (push new/renamed groups, pull groups + memberships)
  Future<void> _syncGroups() async {
    final db = await _dbService.getDatabase();

    final unsynced = await db.query('groups', where: 'is_synced = 0');
    for (var map in unsynced) {
      try {
        // A group the server already has was renamed: update it in place.
        final existingRemoteId = map['remote_id'];
        final payload = {
          'name': map['name'],
          'icon': map['icon'],
          'client_id': map['uuid'],
        };
        final response = existingRemoteId != null
            ? await _apiService.put(
                'groups/groups/$existingRemoteId/',
                data: payload,
              )
            : await _apiService.post('groups/groups/', data: payload);
        await markPushed(
          db,
          'groups',
          map,
          remoteId: response.data['id'] ?? existingRemoteId,
          path: 'groups/groups/',
        );

        // The owner membership was auto-created server-side; reconcile it.
        final remoteMemberships = response.data['memberships'];
        if (remoteMemberships is List) {
          await _reconcileMemberships(db, map['id'] as int, remoteMemberships);
        }
      } catch (e) {
        debugPrint('Failed to sync group ${map['id']}: $e');
      }
    }

    try {
      final started = DateTime.now();
      final remoteGroups = await _fetchAll('groups/groups/', 'groups');
      await db.transaction((txn) async {
        await mergeRemoteGroups(txn, remoteGroups);
        await _saveCursor(txn, 'groups', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch groups from remote: $e');
    }
  }

  /// Merge pulled groups: tombstones remove the group (its members,
  /// expenses and settlements cascade), known groups take the server's
  /// name and icon, and new ones are inserted.
  @visibleForTesting
  Future<void> mergeRemoteGroups(
    DatabaseExecutor db,
    List<dynamic> remoteGroups,
  ) async {
    for (var data in remoteGroups) {
      final remoteId = data['id'];
      if (remoteId == null) continue;

      if (_isTombstone(data)) {
        await db.delete(
          'groups',
          where: 'remote_id = ?',
          whereArgs: [remoteId],
        );
        continue;
      }

      var existing = await db.query(
        'groups',
        where: 'remote_id = ?',
        whereArgs: [remoteId],
      );
      if (existing.isEmpty && await _linkByClientId(db, 'groups', data)) {
        existing = await db.query(
          'groups',
          where: 'remote_id = ?',
          whereArgs: [remoteId],
        );
      }
      int localGroupId;
      if (existing.isEmpty) {
        localGroupId = await db.insert('groups', {
          'uuid': IdGenerator.orNew(data['client_id']),
          'remote_id': remoteId,
          'name': data['name'],
          'icon': data['icon'],
          'created_at': data['created_at'],
          'is_synced': 1,
        });
      } else {
        localGroupId = existing.first['id'] as int;
        await db.update(
          'groups',
          {'name': data['name'], 'icon': data['icon']},
          where: 'id = ?',
          whereArgs: [localGroupId],
        );
      }

      final memberships = data['memberships'];
      if (memberships is List) {
        await _reconcileMemberships(db, localGroupId, memberships);
      }
    }
  }

  /// Reconcile a group's memberships against the server's list, inserting
  /// any member rows we don't have locally yet and stamping remote ids.
  Future<void> _reconcileMemberships(
    DatabaseExecutor db,
    int localGroupId,
    List remoteMemberships,
  ) async {
    for (final m in remoteMemberships) {
      if (m is! Map<String, dynamic>) continue;
      final remoteMemberId = m['id'];

      final existing = await db.query(
        'group_members',
        where: 'remote_id = ? AND group_id = ?',
        whereArgs: [remoteMemberId, localGroupId],
      );

      if (existing.isNotEmpty) {
        // A guest may since have been linked to an account (here or on
        // another device): take the server's name and account.
        await db.update(
          'group_members',
          {
            'user_id': m['user'],
            'username': m['username'],
            'is_guest': m['is_guest'] == true ? 1 : 0,
          },
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
        continue;
      }

      // A member with the same username may exist locally without a
      // remote_id yet (e.g. the owner's own membership row).
      var localMatch = await db.query(
        'group_members',
        where: 'group_id = ? AND username = ? AND remote_id IS NULL',
        whereArgs: [localGroupId, m['username']],
      );
      // A group made before signing in has a local owner named 'Me'; the
      // server's owner is the account that pushed it, i.e. the same person.
      if (localMatch.isEmpty && m['role'] == 'owner') {
        localMatch = await db.query(
          'group_members',
          where: "group_id = ? AND role = 'owner' AND remote_id IS NULL",
          whereArgs: [localGroupId],
        );
      }

      if (localMatch.isNotEmpty) {
        await db.update(
          'group_members',
          {
            'remote_id': remoteMemberId,
            'is_synced': 1,
            'user_id': m['user'],
            'username': m['username'],
            'is_guest': m['is_guest'] == true ? 1 : 0,
          },
          where: 'id = ?',
          whereArgs: [localMatch.first['id']],
        );
      } else {
        await db.insert('group_members', {
          'uuid': IdGenerator.uuid(),
          'remote_id': remoteMemberId,
          'group_id': localGroupId,
          'user_id': m['user'],
          'username': m['username'],
          'email': m['email'],
          'role': m['role'] ?? 'member',
          'is_guest': m['is_guest'] == true ? 1 : 0,
          'is_synced': 1,
        });
      }
    }
  }

  /// Push locally-added members (invites) that haven't reached the server.
  Future<void> _syncGroupMembers() async {
    final db = await _dbService.getDatabase();
    await _mergeOrphanOwners(db);

    // Members the server already rejected (no such user) are not retried.
    final unsynced = await db.rawQuery('''
      SELECT gm.*, g.remote_id AS group_remote_id
      FROM group_members gm
      JOIN groups g ON g.id = gm.group_id
      WHERE gm.is_synced = 0 AND g.remote_id IS NOT NULL
        AND gm.sync_error IS NULL
    ''');

    for (var map in unsynced) {
      final groupRemoteId = map['group_remote_id'];
      try {
        final response = await _apiService.post(
          'groups/groups/$groupRemoteId/add-member/',
          data: map['is_guest'] == 1
              ? {'guest_name': map['username']}
              : {'username': map['username']},
        );
        await db.update(
          'group_members',
          {
            'remote_id': response.data['id'],
            'user_id': response.data['user'],
            'is_synced': 1,
          },
          where: 'id = ?',
          whereArgs: [map['id']],
        );
      } on DioException catch (e) {
        // 400 = the server can't add them (e.g. no account with that
        // username). Record why and stop retrying; other errors retry.
        if (e.response?.statusCode == 400) {
          final data = e.response?.data;
          final reason = data is Map && data['username'] is List
              ? (data['username'] as List).join(' ')
              : 'Could not add this member.';
          await db.update(
            'group_members',
            {'sync_error': reason},
            where: 'id = ?',
            whereArgs: [map['id']],
          );
        }
        debugPrint('Failed to sync group member ${map['id']}: $e');
      } catch (e) {
        debugPrint('Failed to sync group member ${map['id']}: $e');
      }
    }
  }

  /// Groups pushed by older builds got a separate server-owner row while
  /// the local 'Me' owner kept no server id, which blocked every expense
  /// paid by or split with 'Me'. Fold such orphans into the linked owner.
  Future<void> _mergeOrphanOwners(DatabaseExecutor db) async {
    final pairs = await db.rawQuery('''
      SELECT orphan.id AS orphan_id, linked.id AS linked_id
      FROM group_members orphan
      JOIN group_members linked
        ON linked.group_id = orphan.group_id
       AND linked.role = 'owner' AND linked.remote_id IS NOT NULL
      WHERE orphan.role = 'owner' AND orphan.remote_id IS NULL
    ''');
    for (final pair in pairs) {
      final orphan = pair['orphan_id'];
      final linked = pair['linked_id'];
      if (db is Database) {
        await db.transaction((txn) => _repointMember(txn, orphan, linked));
      } else {
        await _repointMember(db, orphan, linked);
      }
    }
  }

  Future<void> _repointMember(
    DatabaseExecutor db,
    Object? from,
    Object? to,
  ) async {
    // Repoint references first: deleting the row cascades to them.
    for (final (table, column) in const [
      ('group_expenses', 'payer_member_id'),
      ('group_expense_splits', 'member_id'),
      ('settlements', 'from_member_id'),
      ('settlements', 'to_member_id'),
    ]) {
      await db.update(
        table,
        {column: to},
        where: '$column = ?',
        whereArgs: [from],
      );
    }
    await db.delete('group_members', where: 'id = ?', whereArgs: [from]);
  }

  /// Sync group expenses (with their splits), translating local ids to
  /// remote ids for group/payer/member references.
  Future<void> _syncGroupExpenses() async {
    final db = await _dbService.getDatabase();

    final unsynced = await db.query('group_expenses', where: 'is_synced = 0');
    for (var map in unsynced) {
      final localExpenseId = map['id'] as int;

      final groupRow = await db.query(
        'groups',
        where: 'id = ?',
        whereArgs: [map['group_id']],
      );
      final payerRow = await db.query(
        'group_members',
        where: 'id = ?',
        whereArgs: [map['payer_member_id']],
      );
      if (groupRow.isEmpty || payerRow.isEmpty) continue;

      final groupRemoteId = groupRow.first['remote_id'];
      final payerRemoteId = payerRow.first['remote_id'];
      if (groupRemoteId == null || payerRemoteId == null) continue;

      final splitRows = await db.query(
        'group_expense_splits',
        where: 'expense_id = ?',
        whereArgs: [localExpenseId],
      );
      final splitPayload = <Map<String, dynamic>>[];
      var allMembersSynced = true;

      for (final split in splitRows) {
        final memberRow = await db.query(
          'group_members',
          where: 'id = ?',
          whereArgs: [split['member_id']],
        );
        final memberRemoteId = memberRow.isNotEmpty
            ? memberRow.first['remote_id']
            : null;
        if (memberRemoteId == null) {
          allMembersSynced = false;
          break;
        }
        splitPayload.add({
          'member': memberRemoteId,
          'share_amount': split['share_amount'],
        });
      }

      if (!allMembersSynced) continue;
      final sentSplits = await _splitsSnapshot(db, localExpenseId);

      try {
        final payload = {
          'group': groupRemoteId,
          'payer': payerRemoteId,
          'amount': map['amount'],
          'category': map['category'],
          'description': map['description'],
          'timestamp': map['timestamp'],
          'receipt_url': map['receipt_url'],
          'split_type': map['split_type'],
          'client_id': map['uuid'],
          'splits': splitPayload,
        };
        // Edited after it was pushed: replace it (splits included).
        final existingRemoteId = map['remote_id'];
        final response = existingRemoteId != null
            ? await _apiService.put(
                'groups/group-expenses/$existingRemoteId/',
                data: payload,
              )
            : await _apiService.post('groups/group-expenses/', data: payload);

        await markPushed(
          db,
          'group_expenses',
          map,
          remoteId: response.data['id'] ?? existingRemoteId,
          path: 'groups/group-expenses/',
          children: (txn) => _splitsSnapshot(txn, localExpenseId),
          sentChildren: sentSplits,
        );

        final remoteSplits = response.data['splits'];
        if (remoteSplits is List) {
          for (final rs in remoteSplits) {
            if (rs is! Map<String, dynamic>) continue;
            await db.update(
              'group_expense_splits',
              {'remote_id': rs['id']},
              where:
                  'expense_id = ? AND member_id = (SELECT id FROM group_members WHERE remote_id = ?)',
              whereArgs: [localExpenseId, rs['member']],
            );
          }
        }
      } catch (e) {
        debugPrint('Failed to sync group expense $localExpenseId: $e');
      }
    }

    try {
      final started = DateTime.now();
      final remoteData = await _fetchAll(
        'groups/group-expenses/',
        'group_expenses',
      );

      await db.transaction((txn) async {
        await mergeRemoteGroupExpenses(txn, remoteData);
        await _saveCursor(txn, 'group_expenses', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch group expenses from remote: $e');
    }
  }

  /// Who owes what on a group expense, to tell whether it was edited.
  Future<String> _splitsSnapshot(DatabaseExecutor db, int expenseId) async =>
      jsonEncode([
        for (final s in await db.query(
          'group_expense_splits',
          columns: ['member_id', 'share_amount'],
          where: 'expense_id = ?',
          whereArgs: [expenseId],
          orderBy: 'member_id ASC',
        ))
          [s['member_id'], s['share_amount']],
      ]);

  /// Local id of the row in [table] with server id [remoteId], or null.
  Future<int?> _localIdFor(
    DatabaseExecutor db,
    String table,
    Object? remoteId,
  ) async {
    if (remoteId == null) return null;
    final rows = await db.query(
      table,
      columns: ['id'],
      where: 'remote_id = ?',
      whereArgs: [remoteId],
    );
    return rows.isEmpty ? null : rows.first['id'] as int;
  }

  /// Merge pulled group expenses: tombstones delete, synced local copies
  /// take server edits (splits included), unpushed local edits are kept,
  /// and unknown expenses are inserted.
  @visibleForTesting
  Future<void> mergeRemoteGroupExpenses(
    DatabaseExecutor db,
    List<dynamic> remoteData,
  ) async {
    for (var data in remoteData) {
      final remoteId = data['id'];
      if (remoteId == null) continue;

      if (_isTombstone(data)) {
        await db.delete(
          'group_expenses',
          where: 'remote_id = ?',
          whereArgs: [remoteId],
        );
        continue;
      }

      final existing = await db.query(
        'group_expenses',
        columns: ['id', 'is_synced'],
        where: 'remote_id = ?',
        whereArgs: [remoteId],
      );
      if (existing.isEmpty &&
          await _linkByClientId(db, 'group_expenses', data)) {
        continue;
      }
      if (existing.isNotEmpty && existing.first['is_synced'] != 1) continue;

      final groupId = await _localIdFor(db, 'groups', data['group']);
      final payerId = await _localIdFor(db, 'group_members', data['payer']);
      if (groupId == null || payerId == null) continue;

      final row = {
        'group_id': groupId,
        'payer_member_id': payerId,
        'amount': double.tryParse(data['amount'].toString()) ?? 0.0,
        'category': data['category'],
        'description': data['description'],
        'timestamp': data['timestamp'],
        'receipt_url': data['receipt_url'],
        'split_type': data['split_type'],
        'is_synced': 1,
      };

      final int localExpenseId;
      if (existing.isNotEmpty) {
        localExpenseId = existing.first['id'] as int;
        await db.update(
          'group_expenses',
          row,
          where: 'id = ?',
          whereArgs: [localExpenseId],
        );
        await db.delete(
          'group_expense_splits',
          where: 'expense_id = ?',
          whereArgs: [localExpenseId],
        );
      } else {
        localExpenseId = await db.insert('group_expenses', {
          ...row,
          'uuid': IdGenerator.orNew(data['client_id']),
          'remote_id': remoteId,
        });
      }

      final splits = data['splits'];
      if (splits is List) {
        for (final s in splits) {
          if (s is! Map<String, dynamic>) continue;
          final memberId = await _localIdFor(db, 'group_members', s['member']);
          if (memberId == null) continue;
          await db.insert('group_expense_splits', {
            'remote_id': s['id'],
            'expense_id': localExpenseId,
            'member_id': memberId,
            'share_amount':
                double.tryParse(s['share_amount'].toString()) ?? 0.0,
          });
        }
      }
    }
  }

  /// Merge pulled settlements, the same way as group expenses.
  @visibleForTesting
  Future<void> mergeRemoteSettlements(
    DatabaseExecutor db,
    List<dynamic> remoteData,
  ) async {
    for (var data in remoteData) {
      final remoteId = data['id'];
      if (remoteId == null) continue;

      if (_isTombstone(data)) {
        await db.delete(
          'settlements',
          where: 'remote_id = ?',
          whereArgs: [remoteId],
        );
        continue;
      }

      final existing = await db.query(
        'settlements',
        columns: ['id', 'is_synced'],
        where: 'remote_id = ?',
        whereArgs: [remoteId],
      );
      if (existing.isEmpty && await _linkByClientId(db, 'settlements', data)) {
        continue;
      }
      if (existing.isNotEmpty && existing.first['is_synced'] != 1) continue;

      final groupId = await _localIdFor(db, 'groups', data['group']);
      final fromId = await _localIdFor(
        db,
        'group_members',
        data['from_member'],
      );
      final toId = await _localIdFor(db, 'group_members', data['to_member']);
      if (groupId == null || fromId == null || toId == null) continue;

      final row = {
        'group_id': groupId,
        'from_member_id': fromId,
        'to_member_id': toId,
        'amount': double.tryParse(data['amount'].toString()) ?? 0.0,
        'timestamp': data['timestamp'],
        'is_synced': 1,
      };
      if (existing.isNotEmpty) {
        await db.update(
          'settlements',
          row,
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
      } else {
        await db.insert('settlements', {
          ...row,
          'uuid': IdGenerator.orNew(data['client_id']),
          'remote_id': remoteId,
        });
      }
    }
  }

  /// Sync settlements, translating local ids to remote ids.
  Future<void> _syncSettlements() async {
    final db = await _dbService.getDatabase();

    final unsynced = await db.query('settlements', where: 'is_synced = 0');
    for (var map in unsynced) {
      final groupRow = await db.query(
        'groups',
        where: 'id = ?',
        whereArgs: [map['group_id']],
      );
      final fromRow = await db.query(
        'group_members',
        where: 'id = ?',
        whereArgs: [map['from_member_id']],
      );
      final toRow = await db.query(
        'group_members',
        where: 'id = ?',
        whereArgs: [map['to_member_id']],
      );
      if (groupRow.isEmpty || fromRow.isEmpty || toRow.isEmpty) continue;

      final groupRemoteId = groupRow.first['remote_id'];
      final fromRemoteId = fromRow.first['remote_id'];
      final toRemoteId = toRow.first['remote_id'];
      if (groupRemoteId == null || fromRemoteId == null || toRemoteId == null) {
        continue;
      }

      try {
        final payload = {
          'group': groupRemoteId,
          'from_member': fromRemoteId,
          'to_member': toRemoteId,
          'amount': map['amount'],
          'timestamp': map['timestamp'],
          'client_id': map['uuid'],
        };
        final existingRemoteId = map['remote_id'];
        final response = existingRemoteId != null
            ? await _apiService.put(
                'groups/settlements/$existingRemoteId/',
                data: payload,
              )
            : await _apiService.post('groups/settlements/', data: payload);
        await markPushed(
          db,
          'settlements',
          map,
          remoteId: response.data['id'] ?? existingRemoteId,
          path: 'groups/settlements/',
        );
      } catch (e) {
        debugPrint('Failed to sync settlement ${map['id']}: $e');
      }
    }

    try {
      final started = DateTime.now();
      final remoteData = await _fetchAll('groups/settlements/', 'settlements');

      await db.transaction((txn) async {
        await mergeRemoteSettlements(txn, remoteData);
        await _saveCursor(txn, 'settlements', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch settlements from remote: $e');
    }
  }
}
