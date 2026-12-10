part of '../sync_service.dart';

/// Workouts with their exercises and sets, routines, and body weight.
extension FitnessSync on SyncService {
  /// Sync workout routines, sent whole (with their exercises) like workouts.
  Future<void> _syncRoutines() async {
    final db = await _dbService.getDatabase();

    Future<List<Map<String, Object?>>> exercisesOf(
      DatabaseExecutor db,
      int routineId,
    ) async => [
      for (final e in await db.query(
        'routine_exercises',
        where: 'routine_id = ?',
        whereArgs: [routineId],
        orderBy: 'id ASC',
      ))
        {
          'name': e['name'],
          'muscle_group': e['muscle_group'],
          'sets_count': e['sets_count'],
        },
    ];

    for (final map in await db.query('routines', where: 'is_synced = 0')) {
      final routineId = map['id'] as int;
      try {
        final exercises = await exercisesOf(db, routineId);
        final payload = {
          'name': map['name'],
          'type': map['type'],
          'client_id': map['uuid'],
          'routine_exercises': exercises,
        };
        final existingRemoteId = map['remote_id'];
        final response = existingRemoteId == null
            ? await _apiService.post(ApiService.routinesPath, data: payload)
            : await _apiService.put(
                '${ApiService.routinesPath}$existingRemoteId/',
                data: payload,
              );
        await markPushed(
          db,
          'routines',
          map,
          remoteId: response.data['id'] ?? existingRemoteId,
          path: ApiService.routinesPath,
          children: (txn) async =>
              jsonEncode(await exercisesOf(txn, routineId)),
          sentChildren: jsonEncode(exercises),
        );
      } catch (e) {
        debugPrint('Failed to sync routine $routineId: $e');
      }
    }

    try {
      final started = DateTime.now();
      final remote = await _fetchAll(ApiService.routinesPath, 'routines');
      await db.transaction((txn) async {
        await mergeRemoteRoutines(txn, remote);
        await _saveCursor(txn, 'routines', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch routines from remote: $e');
    }
  }

  /// Merge pulled routines: tombstones delete, synced local copies take the
  /// server's version (exercises included), routines we pushed ourselves
  /// are linked by client id, and the rest are inserted.
  @visibleForTesting
  Future<void> mergeRemoteRoutines(
    DatabaseExecutor db,
    List<dynamic> remote,
  ) async {
    for (final data in remote) {
      final remoteId = data['id'];
      if (remoteId == null) continue;

      if (_isTombstone(data)) {
        await db.delete(
          'routines',
          where: 'remote_id = ?',
          whereArgs: [remoteId],
        );
        continue;
      }

      final existing = await db.query(
        'routines',
        columns: ['id', 'is_synced'],
        where: 'remote_id = ?',
        whereArgs: [remoteId],
      );
      if (existing.isEmpty && await _linkByClientId(db, 'routines', data)) {
        continue;
      }
      if (existing.isNotEmpty && existing.first['is_synced'] != 1) continue;

      final row = {'name': data['name'], 'type': data['type'], 'is_synced': 1};
      final int localId;
      if (existing.isNotEmpty) {
        localId = existing.first['id'] as int;
        await db.update('routines', row, where: 'id = ?', whereArgs: [localId]);
        await db.delete(
          'routine_exercises',
          where: 'routine_id = ?',
          whereArgs: [localId],
        );
      } else {
        localId = await db.insert('routines', {
          ...row,
          'uuid': IdGenerator.orNew(data['client_id']),
          'remote_id': remoteId,
        });
      }

      final exercises = data['routine_exercises'];
      if (exercises is List) {
        for (final e in exercises) {
          if (e is! Map<String, dynamic>) continue;
          await db.insert('routine_exercises', {
            'routine_id': localId,
            'name': e['name'],
            'muscle_group': e['muscle_group'],
            'sets_count': e['sets_count'],
          });
        }
      }
    }
  }

  /// Sync body weight. The server keeps one entry per day and answers a
  /// push for a day another device already logged with that entry, whose
  /// id this device adopts.
  Future<void> _syncBodyMetrics() async {
    final db = await _dbService.getDatabase();

    for (var row in await db.query('body_metrics', where: 'is_synced = 0')) {
      try {
        if (row['uuid'] == null) {
          // Restored from a backup made before body weight synced.
          await db.update(
            'body_metrics',
            {'uuid': IdGenerator.uuid()},
            where: 'id = ?',
            whereArgs: [row['id']],
          );
          row = (await db.query(
            'body_metrics',
            where: 'id = ?',
            whereArgs: [row['id']],
          )).single;
        }
        final response = await _apiService.post(
          ApiService.bodyMetricsPath,
          data: {
            'client_id': row['uuid'],
            'date': row['date'],
            'weight': (row['weight'] as num).toStringAsFixed(2),
          },
        );
        await markPushed(
          db,
          'body_metrics',
          row,
          remoteId: response.data['id'] ?? row['remote_id'],
          path: ApiService.bodyMetricsPath,
        );
      } catch (e) {
        debugPrint('Failed to sync body weight ${row['date']}: $e');
      }
    }

    try {
      final started = DateTime.now();
      final remote = await _fetchAll(
        ApiService.bodyMetricsPath,
        'body_metrics',
      );
      await db.transaction((txn) async {
        await mergeRemoteBodyMetrics(txn, remote);
        await _saveCursor(txn, 'body_metrics', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch body weight from remote: $e');
    }
  }

  /// Merge pulled body weight entries, one per day. An unpushed local entry
  /// for the same day (or the same server row) wins: its push updates the
  /// server.
  @visibleForTesting
  Future<void> mergeRemoteBodyMetrics(
    DatabaseExecutor db,
    List<dynamic> remote,
  ) async {
    for (final data in remote) {
      final remoteId = data['id'];
      final date = data['date']?.toString();
      if (remoteId == null || date == null) continue;

      if (_isTombstone(data)) {
        await db.delete(
          'body_metrics',
          where: 'remote_id = ? AND is_synced = 1',
          whereArgs: [remoteId],
        );
        continue;
      }

      final weight = double.tryParse(data['weight'].toString());
      if (weight == null || weight <= 0) continue;

      final dirty = await db.query(
        'body_metrics',
        columns: ['id'],
        where: 'is_synced = 0 AND (remote_id = ? OR date = ?)',
        whereArgs: [remoteId, date],
      );
      if (dirty.isNotEmpty) continue;

      // A synced entry for the day under another server id was replaced.
      await db.delete(
        'body_metrics',
        where: 'date = ? AND (remote_id IS NULL OR remote_id != ?)',
        whereArgs: [date, remoteId],
      );
      final updated = await db.update(
        'body_metrics',
        {'date': date, 'weight': weight, 'is_synced': 1},
        where: 'remote_id = ?',
        whereArgs: [remoteId],
      );
      if (updated == 0) {
        await db.insert('body_metrics', {
          'uuid': IdGenerator.orNew(data['client_id']),
          'remote_id': remoteId,
          'date': date,
          'weight': weight,
          'is_synced': 1,
        });
      }
    }
  }

  /// Sync Workouts
  Future<void> _syncWorkouts() async {
    final db = await _dbService.getDatabase();

    // 1. Push unsynced local workouts
    final unsynced = await db.query('workouts', where: 'is_synced = 0');
    for (var map in unsynced) {
      final workoutId = map['id'];

      // Load exercises and sets for this workout
      final exercises = await _loadFullWorkoutData(workoutId as int);
      final workout = Workout.fromMap(map).copyWith(exercises: exercises);

      try {
        // The server keeps exercises and sets nested in the workout, so the
        // whole session is sent: POST the first time, PUT once it has an id.
        final existingRemoteId = map['remote_id'];
        final payload = {...workout.toApi(), 'client_id': map['uuid']};
        final response = existingRemoteId == null
            ? await _apiService.post('fitness/workouts/', data: payload)
            : await _apiService.put(
                'fitness/workouts/$existingRemoteId/',
                data: payload,
              );
        final remoteId = response.data['id'] ?? existingRemoteId;

        // A set logged while the request was in flight must not be marked
        // synced; leave it dirty so the next sync pushes it.
        final after = await _loadFullWorkoutData(workoutId);
        final unchanged =
            jsonEncode(payload['exercises']) ==
            jsonEncode(after.map((e) => e.toApi()).toList());

        await db.update(
          'workouts',
          {'remote_id': remoteId, 'is_synced': unchanged ? 1 : 0},
          where: 'id = ?',
          whereArgs: [workoutId],
        );
      } catch (e) {
        debugPrint('Failed to sync workout $workoutId: $e');
      }
    }

    // 2. Fetch remote workouts
    try {
      final started = DateTime.now();
      final remoteData = await _fetchAll('fitness/workouts/', 'workouts');

      await db.transaction((txn) async {
        for (var data in remoteData) {
          final remoteId = data['id'];
          if (remoteId == null) continue;

          if (_isTombstone(data)) {
            await txn.delete(
              'workouts',
              where: 'remote_id = ?',
              whereArgs: [remoteId],
            );
            continue;
          }

          final existing = await txn.query(
            'workouts',
            where: 'remote_id = ?',
            whereArgs: [remoteId],
          );

          if (existing.isNotEmpty) {
            // Take edits made on another device, unless this one has
            // unpushed changes of its own (last write wins on push).
            if (existing.first['is_synced'] == 1) {
              await _updateRemoteWorkoutLocally(
                txn,
                existing.first['id'] as int,
                data,
              );
            }
            continue;
          }

          if (!await _linkByClientId(txn, 'workouts', data)) {
            // Save remote workout and its children locally
            await _saveRemoteWorkoutLocally(txn, data);
          }
        }
        await _saveCursor(txn, 'workouts', started);
      });
    } catch (e) {
      debugPrint('Failed to fetch workouts from remote: $e');
    }
  }

  /// Pass [executor] when called inside a transaction: going through the
  /// plain database there would wait on that transaction forever.
  Future<List<Exercise>> _loadFullWorkoutData(
    int workoutId, [
    DatabaseExecutor? executor,
  ]) async {
    final db = executor ?? await _dbService.getDatabase();
    final exerciseMaps = await db.query(
      'exercises',
      where: 'workout_id = ?',
      whereArgs: [workoutId],
      orderBy: 'id ASC',
    );

    final exercises = <Exercise>[];
    for (var exMap in exerciseMaps) {
      final setMaps = await db.query(
        'sets',
        where: 'exercise_id = ?',
        whereArgs: [exMap['id']],
        orderBy: 'set_number ASC',
      );
      final sets = setMaps.map((s) => SetData.fromMap(s)).toList();
      exercises.add(Exercise.fromMap(exMap).copyWith(sets: sets));
    }
    return exercises;
  }

  Future<void> _saveRemoteWorkoutLocally(
    DatabaseExecutor db,
    Map<String, dynamic> data,
  ) async {
    final workoutMap = {
      'type': data['type'],
      'timestamp': SyncService._localTimestamp(data['timestamp']),
      'notes': data['notes'],
      'uuid': IdGenerator.orNew(data['client_id']),
      'remote_id': data['id'],
      'is_synced': 1,
    };

    final localWorkoutId = await db.insert('workouts', workoutMap);
    await _insertRemoteExercises(db, localWorkoutId, data['exercises']);
  }

  /// Refresh a synced local workout from the server's copy. Children are
  /// replaced only when they actually differ, so our own push echoing back
  /// doesn't reshuffle local set ids mid-session.
  Future<void> _updateRemoteWorkoutLocally(
    DatabaseExecutor db,
    int localWorkoutId,
    Map<String, dynamic> data,
  ) async {
    await db.update(
      'workouts',
      {
        'type': data['type'],
        'timestamp': SyncService._localTimestamp(data['timestamp']),
        'notes': data['notes'],
      },
      where: 'id = ?',
      whereArgs: [localWorkoutId],
    );

    final remote = data['exercises'];
    if (remote is! List) return;
    final local = await _loadFullWorkoutData(localWorkoutId, db);
    final remoteContent = remote
        .whereType<Map<String, dynamic>>()
        .map(
          (e) => {
            'name': e['name'],
            'muscle_group': e['muscle_group'],
            'sets': [
              for (final s in (e['sets'] as List? ?? const []))
                if (s is Map<String, dynamic>)
                  {
                    'set_number': s['set_number'],
                    'weight': (double.tryParse(s['weight'].toString()) ?? 0.0)
                        .toString(),
                    'reps': s['reps'],
                    'is_completed': s['is_completed'] == true,
                  },
            ],
          },
        )
        .toList();
    final localContent = local.map((e) => e.toApi()).toList();
    if (jsonEncode(remoteContent) == jsonEncode(localContent)) return;

    // Sets cascade-delete with their exercises.
    await db.delete(
      'exercises',
      where: 'workout_id = ?',
      whereArgs: [localWorkoutId],
    );
    await _insertRemoteExercises(db, localWorkoutId, remote);
  }

  Future<void> _insertRemoteExercises(
    DatabaseExecutor db,
    int localWorkoutId,
    Object? exercises,
  ) async {
    if (exercises is List) {
      for (final exData in exercises) {
        if (exData is! Map<String, dynamic>) continue;

        final exMap = {
          'uuid': IdGenerator.uuid(),
          'workout_id': localWorkoutId,
          'name': exData['name'],
          'muscle_group': exData['muscle_group'],
          'remote_id': exData['id'],
          'is_synced': 1,
        };

        final localExId = await db.insert('exercises', exMap);

        final sets = exData['sets'];
        if (sets is List) {
          for (final setData in sets) {
            if (setData is! Map<String, dynamic>) continue;

            final sMap = {
              'uuid': IdGenerator.uuid(),
              'exercise_id': localExId,
              'set_number': setData['set_number'],
              'weight': double.tryParse(setData['weight'].toString()) ?? 0.0,
              'reps': setData['reps'],
              'is_completed': setData['is_completed'] == true ? 1 : 0,
              'remote_id': setData['id'],
              'is_synced': 1,
            };
            await db.insert('sets', sMap);
          }
        }
      }
    }
  }
}
