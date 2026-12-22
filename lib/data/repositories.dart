import 'package:drift/drift.dart';

import '../core/effort.dart';
import '../core/muscle_group.dart';
import '../core/tracking_mode.dart';
import 'database.dart';

class ExerciseInfo {
  ExerciseInfo(this.exercise, this.equipmentIds);

  final Exercise exercise;
  final Set<int> equipmentIds;
}

class GymInfo {
  GymInfo(this.gym, this.equipmentIds);

  final Gym gym;
  final Set<int> equipmentIds;
}

class WorkoutEntry {
  WorkoutEntry(this.link, this.exercise, this.sets);

  final WorkoutExercise link;
  final Exercise exercise;
  final List<WorkoutSet> sets;
}

class WorkoutDetail {
  WorkoutDetail(this.workout, this.entries);

  final Workout workout;
  final List<WorkoutEntry> entries;

  /// Exercício em execução: o escolhido ou, sem escolha, o primeiro não concluído.
  WorkoutEntry? get current =>
      entries
          .where((e) => e.link.id == workout.currentExerciseId)
          .firstOrNull ??
      entries.where((e) => !e.link.done).firstOrNull ??
      entries.firstOrNull;

  int get totalSets => entries.fold(0, (sum, e) => sum + e.sets.length);

  /// Séries previstas: a meta de cada exercício.
  int get targetSets => entries.fold(0, (sum, e) => sum + e.link.targetSets);

  /// Tempo de treino: até o fim, ou até agora se ainda está ativo.
  Duration get elapsed =>
      (workout.endedAt ?? DateTime.now()).difference(workout.startedAt);

  /// Duração prevista do que ainda falta: execução das séries mais os descansos.
  Duration get estimatedRemaining {
    var total = Duration.zero;
    for (final e in entries) {
      final link = e.link;
      total += estimateSets(
        sets: link.targetSets - e.sets.length,
        mode: link.mode,
        reps: link.targetReps,
        seconds: link.targetSeconds,
        weightKg: link.targetWeightKg,
        restCustomSec: workout.restCustomSec,
      );
    }
    return total;
  }

  /// Volume de carga: soma de carga × repetições (séries por tempo não contam).
  double get totalLoadKg => entries.fold(
    0,
    (sum, e) =>
        sum + e.sets.fold(0.0, (s, x) => s + x.weightKg * (x.reps ?? 0)),
  );

  Set<MuscleGroup> get groups => {
    for (final e in entries)
      if (e.sets.isNotEmpty) e.exercise.primaryMuscle,
  };
}

/// Exercícios e equipamentos.
class CatalogRepository {
  CatalogRepository(this.db);

  final AppDatabase db;

  Stream<List<Equipment>> watchEquipment() => (db.select(
    db.equipments,
  )..orderBy([(t) => OrderingTerm.asc(t.name)])).watch();

  /// Devolve o id do equipamento com esse nome, criando se não existir.
  Future<int> ensureEquipment(String name) async {
    final existing = await (db.select(
      db.equipments,
    )..where((t) => t.name.equals(name))).getSingleOrNull();
    return existing?.id ??
        await db
            .into(db.equipments)
            .insert(EquipmentsCompanion.insert(name: name));
  }

  Future<void> deleteEquipment(int id) =>
      (db.delete(db.equipments)..where((t) => t.id.equals(id))).go();

  /// Exercícios disponíveis; os arquivados (ver [deleteExercise]) ficam de fora.
  Stream<List<ExerciseInfo>> watchExercises() {
    final query =
        db.select(db.exercises).join([
            leftOuterJoin(
              db.exerciseEquipments,
              db.exerciseEquipments.exerciseId.equalsExp(db.exercises.id),
            ),
          ])
          ..where(db.exercises.archived.equals(false))
          ..orderBy([OrderingTerm.asc(db.exercises.name)]);
    return query.watch().map((rows) {
      final byId = <int, ExerciseInfo>{};
      for (final row in rows) {
        final exercise = row.readTable(db.exercises);
        final info = byId.putIfAbsent(
          exercise.id,
          () => ExerciseInfo(exercise, {}),
        );
        final link = row.readTableOrNull(db.exerciseEquipments);
        if (link != null) info.equipmentIds.add(link.equipmentId);
      }
      return byId.values.toList();
    });
  }

  /// Cria (id nulo) ou atualiza um exercício e substitui sua lista de equipamentos.
  /// Criar com o nome de um arquivado o traz de volta, com o histórico dele.
  Future<int> saveExercise({
    int? id,
    required String name,
    required MuscleGroup primary,
    required List<MuscleGroup> secondary,
    required Set<int> equipmentIds,
    String? mediaPath,
    TrackingMode trackingMode = TrackingMode.reps,
  }) => db.transaction(() async {
    final row = ExercisesCompanion(
      name: Value(name),
      primaryMuscle: Value(primary),
      secondaryMuscles: Value(secondary),
      mediaPath: Value(mediaPath),
      trackingMode: Value(trackingMode),
      archived: const Value(false),
    );
    final existingId =
        id ??
        (await (db.select(db.exercises)
                  ..where((t) => t.name.equals(name) & t.archived.equals(true)))
                .getSingleOrNull())
            ?.id;
    final exerciseId = existingId ?? await db.into(db.exercises).insert(row);
    if (existingId != null) {
      await (db.update(
        db.exercises,
      )..where((t) => t.id.equals(existingId))).write(row);
      await (db.delete(
        db.exerciseEquipments,
      )..where((t) => t.exerciseId.equals(existingId))).go();
    }
    await db.batch((b) {
      b.insertAll(db.exerciseEquipments, [
        for (final e in equipmentIds)
          ExerciseEquipmentsCompanion.insert(
            exerciseId: exerciseId,
            equipmentId: e,
          ),
      ]);
    });
    return exerciseId;
  });

  /// Apaga o exercício ou, se algum treino o usa, só o arquiva: apagá-lo levaria
  /// junto as séries do histórico.
  Future<void> deleteExercise(int id) => db.transaction(() async {
    final used =
        await (db.select(db.workoutExercises)
              ..where((t) => t.exerciseId.equals(id))
              ..limit(1))
            .getSingleOrNull();
    if (used == null) {
      await (db.delete(db.exercises)..where((t) => t.id.equals(id))).go();
    } else {
      await (db.update(db.exercises)..where((t) => t.id.equals(id))).write(
        const ExercisesCompanion(archived: Value(true)),
      );
    }
  });
}

class GymRepository {
  GymRepository(this.db);

  final AppDatabase db;

  Stream<List<GymInfo>> watchGyms() {
    final query = db.select(db.gyms).join([
      leftOuterJoin(
        db.gymEquipments,
        db.gymEquipments.gymId.equalsExp(db.gyms.id),
      ),
    ])..orderBy([OrderingTerm.asc(db.gyms.name)]);
    return query.watch().map((rows) {
      final byId = <int, GymInfo>{};
      for (final row in rows) {
        final gym = row.readTable(db.gyms);
        final info = byId.putIfAbsent(gym.id, () => GymInfo(gym, {}));
        final link = row.readTableOrNull(db.gymEquipments);
        if (link != null) info.equipmentIds.add(link.equipmentId);
      }
      return byId.values.toList();
    });
  }

  Future<int> saveGym({
    int? id,
    required String name,
    required double? latitude,
    required double? longitude,
    required double radiusM,
    required Set<int> equipmentIds,
  }) => db.transaction(() async {
    final row = GymsCompanion(
      name: Value(name),
      latitude: Value(latitude),
      longitude: Value(longitude),
      radiusM: Value(radiusM),
    );
    final gymId = id ?? await db.into(db.gyms).insert(row);
    if (id != null) {
      await (db.update(db.gyms)..where((t) => t.id.equals(id))).write(row);
      await (db.delete(
        db.gymEquipments,
      )..where((t) => t.gymId.equals(id))).go();
    }
    await db.batch((b) {
      b.insertAll(db.gymEquipments, [
        for (final e in equipmentIds)
          GymEquipmentsCompanion.insert(gymId: gymId, equipmentId: e),
      ]);
    });
    return gymId;
  });

  Future<void> deleteGym(int id) =>
      (db.delete(db.gyms)..where((t) => t.id.equals(id))).go();
}

/// Treino ativo e histórico.
class WorkoutRepository {
  WorkoutRepository(this.db);

  final AppDatabase db;

  JoinedSelectStatement<HasResultSet, dynamic> _detailQuery() =>
      db.select(db.workouts).join([
        leftOuterJoin(
          db.workoutExercises,
          db.workoutExercises.workoutId.equalsExp(db.workouts.id),
        ),
        leftOuterJoin(
          db.exercises,
          db.exercises.id.equalsExp(db.workoutExercises.exerciseId),
        ),
        leftOuterJoin(
          db.workoutSets,
          db.workoutSets.workoutExerciseId.equalsExp(db.workoutExercises.id),
        ),
      ])..orderBy([
        OrderingTerm.desc(db.workouts.startedAt),
        OrderingTerm.asc(db.workoutExercises.position),
        OrderingTerm.asc(db.workoutSets.id),
      ]);

  List<WorkoutDetail> _group(List<TypedResult> rows) {
    final workouts = <int, WorkoutDetail>{};
    final entries = <int, WorkoutEntry>{};
    for (final row in rows) {
      final workout = row.readTable(db.workouts);
      final detail = workouts.putIfAbsent(
        workout.id,
        () => WorkoutDetail(workout, []),
      );
      final link = row.readTableOrNull(db.workoutExercises);
      if (link == null) continue;
      final entry = entries.putIfAbsent(link.id, () {
        final e = WorkoutEntry(link, row.readTable(db.exercises), []);
        detail.entries.add(e);
        return e;
      });
      final set = row.readTableOrNull(db.workoutSets);
      if (set != null) entry.sets.add(set);
    }
    return workouts.values.toList();
  }

  Stream<WorkoutDetail?> watchActive() =>
      (_detailQuery()..where(db.workouts.endedAt.isNull())).watch().map(
        (rows) => _group(rows).firstOrNull,
      );

  /// Treinos concluídos, do mais recente ao mais antigo.
  Stream<List<WorkoutDetail>> watchHistory() =>
      (_detailQuery()..where(db.workouts.endedAt.isNotNull())).watch().map(
        _group,
      );

  /// Tudo que teve início a partir de [since], incluindo o treino ativo — é o
  /// "treino real" que alimenta o planejador.
  Stream<List<WorkoutDetail>> watchSince(DateTime since) =>
      (_detailQuery()..where(db.workouts.startedAt.isBiggerOrEqualValue(since)))
          .watch()
          .map(_group);

  /// Inicia um treino; se já houver um ativo, devolve o id dele sem criar outro.
  /// Com exercícios, o treino abre no "Prepare-se": um descanso de
  /// [prepareDuration] antes da primeira série.
  Future<int> start({int? gymId, List<int> exerciseIds = const []}) =>
      db.transaction(() async {
        final active = await (db.select(
          db.workouts,
        )..where((t) => t.endedAt.isNull())).getSingleOrNull();
        if (active != null) return active.id;
        // Reaproveita a configuração de descanso do último treino.
        final last =
            await (db.select(db.workouts)
                  ..orderBy([(t) => OrderingTerm.desc(t.startedAt)])
                  ..limit(1))
                .getSingleOrNull();
        final now = DateTime.now();
        final id = await db
            .into(db.workouts)
            .insert(
              WorkoutsCompanion.insert(
                startedAt: now,
                gymId: Value(gymId),
                restCustomSec: Value(last?.restCustomSec),
                restEndsAt: Value(
                  exerciseIds.isEmpty ? null : now.add(prepareDuration),
                ),
              ),
            );
        for (final (i, exerciseId) in exerciseIds.indexed) {
          await _insertExercise(id, exerciseId, i);
        }
        return id;
      });

  /// As metas partem da última série feita deste exercício; sem histórico, do modo
  /// padrão do exercício e dos padrões das colunas.
  Future<int> _insertExercise(
    int workoutId,
    int exerciseId,
    int position,
  ) async {
    final exercise = await (db.select(
      db.exercises,
    )..where((t) => t.id.equals(exerciseId))).getSingle();
    final last = await lastSetOf(exerciseId);
    return db
        .into(db.workoutExercises)
        .insert(
          WorkoutExercisesCompanion.insert(
            workoutId: workoutId,
            exerciseId: exerciseId,
            position: position,
            mode: Value(switch (last) {
              null => exercise.trackingMode,
              WorkoutSet(durationSec: _?) => TrackingMode.time,
              _ => TrackingMode.reps,
            }),
            targetReps: Value.absentIfNull(last?.reps),
            targetSeconds: Value.absentIfNull(last?.durationSec),
            targetWeightKg: Value.absentIfNull(last?.weightKg),
          ),
        );
  }

  Future<void> addExercise(int workoutId, int exerciseId) =>
      db.transaction(() async {
        final position = db.workoutExercises.position.max();
        final last =
            await (db.selectOnly(db.workoutExercises)
                  ..addColumns([position])
                  ..where(db.workoutExercises.workoutId.equals(workoutId)))
                .map((row) => row.read(position))
                .getSingle();
        await _insertExercise(workoutId, exerciseId, (last ?? -1) + 1);
      });

  /// Reordena os exercícios do treino: [workoutExerciseIds] na nova ordem.
  Future<void> reorderExercises(int workoutId, List<int> workoutExerciseIds) =>
      db.transaction(() async {
        for (final (i, id) in workoutExerciseIds.indexed) {
          await (db.update(db.workoutExercises)
                ..where((t) => t.id.equals(id) & t.workoutId.equals(workoutId)))
              .write(WorkoutExercisesCompanion(position: Value(i)));
        }
      });

  /// Troca o exercício de um item do treino, na mesma posição e com as metas do
  /// novo exercício. Só vale para item sem séries registradas.
  Future<void> replaceExercise(int workoutExerciseId, int exerciseId) =>
      db.transaction(() async {
        final link = await (db.select(
          db.workoutExercises,
        )..where((t) => t.id.equals(workoutExerciseId))).getSingle();
        final sets = await (db.select(
          db.workoutSets,
        )..where((t) => t.workoutExerciseId.equals(workoutExerciseId))).get();
        if (sets.isNotEmpty) {
          throw StateError('Exercício com séries registradas não é trocado.');
        }
        final wasCurrent =
            (await byId(link.workoutId))?.currentExerciseId == link.id;
        await removeExercise(workoutExerciseId);
        final id = await _insertExercise(
          link.workoutId,
          exerciseId,
          link.position,
        );
        if (wasCurrent) await selectExercise(link.workoutId, id);
      });

  /// Remove o item e, se era o exercício em execução, a contagem dele: ela não
  /// pode virar uma série do próximo.
  Future<void> removeExercise(int workoutExerciseId) =>
      db.transaction(() async {
        await (db.delete(
          db.workoutExercises,
        )..where((t) => t.id.equals(workoutExerciseId))).go();
        await (db.update(db.workouts)
              ..where((t) => t.currentExerciseId.equals(workoutExerciseId)))
            .write(_stopped);
      });

  /// Ajusta as metas do exercício no treino; o que não for passado fica como está.
  /// Mudar as séries reavalia se o exercício está concluído.
  Future<void> setTargets(
    int workoutExerciseId, {
    TrackingMode? mode,
    int? sets,
    int? reps,
    int? seconds,
    double? weightKg,
  }) => db.transaction(() async {
    await (db.update(
      db.workoutExercises,
    )..where((t) => t.id.equals(workoutExerciseId))).write(
      WorkoutExercisesCompanion(
        mode: Value.absentIfNull(mode),
        targetSets: Value.absentIfNull(sets),
        targetReps: Value.absentIfNull(reps),
        targetSeconds: Value.absentIfNull(seconds),
        targetWeightKg: Value.absentIfNull(weightKg),
        done: sets == null
            ? const Value.absent()
            : Value(await _setCount(workoutExerciseId) >= sets),
      ),
    );
  });

  Future<int> _setCount(int workoutExerciseId) async => (await (db.select(
    db.workoutSets,
  )..where((t) => t.workoutExerciseId.equals(workoutExerciseId))).get()).length;

  /// Registra uma série com as metas atuais do exercício e inicia o descanso. O
  /// exercício fica concluído ao atingir `targetSets`, e o próximo pendente (em
  /// ordem circular) passa a ser o atual.
  ///
  /// Devolve o fim do descanso, ou `null` se não sobrou exercício pendente (o treino
  /// acabou). Durante um descanso não há série a concluir: a chamada é ignorada e
  /// devolve o descanso em andamento.
  Future<DateTime?> completeSet(
    int workoutExerciseId,
  ) => db.transaction(() async {
    final link = await (db.select(
      db.workoutExercises,
    )..where((t) => t.id.equals(workoutExerciseId))).getSingle();
    final workout = await (db.select(
      db.workouts,
    )..where((t) => t.id.equals(link.workoutId))).getSingle();
    if (workout.restEndsAt != null) return workout.restEndsAt;

    final now = DateTime.now();
    final timed = link.mode == TrackingMode.time;
    await db
        .into(db.workoutSets)
        .insert(
          WorkoutSetsCompanion.insert(
            workoutExerciseId: workoutExerciseId,
            weightKg: link.targetWeightKg,
            reps: Value(timed ? null : link.targetReps),
            durationSec: Value(timed ? link.targetSeconds : null),
            doneAt: now,
          ),
        );
    final exerciseDone = await _setCount(workoutExerciseId) >= link.targetSets;
    if (exerciseDone) {
      await (db.update(db.workoutExercises)
            ..where((t) => t.id.equals(workoutExerciseId)))
          .write(const WorkoutExercisesCompanion(done: Value(true)));
    }
    final pending =
        await (db.select(db.workoutExercises)
              ..where(
                (t) => t.workoutId.equals(workout.id) & t.done.equals(false),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.position)]))
            .get();
    final next = exerciseDone
        ? pending.where((e) => e.position > link.position).firstOrNull ??
              pending.firstOrNull
        : link;
    final restEndsAt = pending.isEmpty
        ? null
        : now.add(
            Duration(
              seconds:
                  workout.restCustomSec ??
                  smartRestSec(
                    mode: link.mode,
                    weightKg: link.targetWeightKg,
                    sameExercise: !exerciseDone,
                  ),
            ),
          );
    await (db.update(db.workouts)..where((t) => t.id.equals(workout.id))).write(
      WorkoutsCompanion(
        restEndsAt: Value(restEndsAt),
        timerEndsAt: const Value(null),
        timerPausedMs: const Value(null),
        currentExerciseId: Value(next?.id),
      ),
    );
    return restEndsAt;
  });

  Future<void> deleteSet(int setId) =>
      (db.delete(db.workoutSets)..where((t) => t.id.equals(setId))).go();

  /// Última série feita do exercício: é de onde saem as metas iniciais. Vale a data
  /// da série, não a ordem de gravação: um treino antigo pode ser importado depois.
  Future<WorkoutSet?> lastSetOf(int exerciseId) {
    final query =
        db.select(db.workoutSets).join([
            innerJoin(
              db.workoutExercises,
              db.workoutExercises.id.equalsExp(
                db.workoutSets.workoutExerciseId,
              ),
            ),
          ])
          ..where(db.workoutExercises.exerciseId.equals(exerciseId))
          ..orderBy([
            OrderingTerm.desc(db.workoutSets.doneAt),
            OrderingTerm.desc(db.workoutSets.id),
          ])
          ..limit(1);
    return query.map((row) => row.readTable(db.workoutSets)).getSingleOrNull();
  }

  Future<void> setRestEndsAt(int workoutId, DateTime? endsAt) =>
      (db.update(db.workouts)..where((t) => t.id.equals(workoutId))).write(
        WorkoutsCompanion(restEndsAt: Value(endsAt)),
      );

  /// Nenhum exercício escolhido e nenhuma contagem.
  static const _stopped = WorkoutsCompanion(
    timerEndsAt: Value(null),
    timerPausedMs: Value(null),
    currentExerciseId: Value(null),
  );

  /// Passa a executar [workoutExerciseId], zerando a contagem (em andamento ou
  /// pausada).
  Future<void> selectExercise(int workoutId, int workoutExerciseId) =>
      (db.update(db.workouts)..where((t) => t.id.equals(workoutId))).write(
        _stopped.copyWith(currentExerciseId: Value(workoutExerciseId)),
      );

  /// Inicia (ou retoma) a contagem do exercício por tempo, que passa a ser o atual:
  /// a série vai para ele mesmo que o app feche ou a ordem do treino mude.
  Future<void> startTimer(
    int workoutId,
    int workoutExerciseId,
    Duration duration,
  ) => (db.update(db.workouts)..where((t) => t.id.equals(workoutId))).write(
    WorkoutsCompanion(
      timerEndsAt: Value(DateTime.now().add(duration)),
      timerPausedMs: const Value(null),
      currentExerciseId: Value(workoutExerciseId),
    ),
  );

  /// Pausa a contagem em andamento, guardando o que falta.
  Future<void> pauseTimer(int workoutId) => db.transaction(() async {
    final endsAt = (await byId(workoutId))?.timerEndsAt;
    if (endsAt == null) return;
    final left = endsAt.difference(DateTime.now()).inMilliseconds;
    await (db.update(db.workouts)..where((t) => t.id.equals(workoutId))).write(
      WorkoutsCompanion(
        timerEndsAt: const Value(null),
        timerPausedMs: Value(left < 0 ? 0 : left),
      ),
    );
  });

  Future<void> setEffort(int workoutId, Effort? effort) =>
      (db.update(db.workouts)..where((t) => t.id.equals(workoutId))).write(
        WorkoutsCompanion(effort: Value(effort)),
      );

  /// Recomeça o treino ativo do zero: mesmos exercícios e metas, sem séries, com o
  /// relógio zerado e de volta ao "Prepare-se" (se houver exercícios).
  Future<void> restart(int workoutId) => db.transaction(() async {
    final links = db.selectOnly(db.workoutExercises)
      ..addColumns([db.workoutExercises.id])
      ..where(db.workoutExercises.workoutId.equals(workoutId));
    await (db.delete(
      db.workoutSets,
    )..where((t) => t.workoutExerciseId.isInQuery(links))).go();
    await (db.update(db.workoutExercises)
          ..where((t) => t.workoutId.equals(workoutId)))
        .write(const WorkoutExercisesCompanion(done: Value(false)));
    final entries = await (db.select(
      db.workoutExercises,
    )..where((t) => t.workoutId.equals(workoutId))).get();
    final now = DateTime.now();
    await (db.update(db.workouts)..where((t) => t.id.equals(workoutId))).write(
      _stopped.copyWith(
        startedAt: Value(now),
        restEndsAt: Value(entries.isEmpty ? null : now.add(prepareDuration)),
      ),
    );
  });

  /// `null` volta ao descanso inteligente.
  Future<void> setRestCustom(int workoutId, int? seconds) =>
      (db.update(db.workouts)..where((t) => t.id.equals(workoutId))).write(
        WorkoutsCompanion(restCustomSec: Value(seconds)),
      );

  /// Consolida o treino no histórico. Exercícios sem séries são removidos; um treino
  /// sem nenhuma série é descartado. Devolve `true` se o treino foi salvo.
  Future<bool> finish(int workoutId) => db.transaction(() async {
    final withSets = db.selectOnly(db.workoutSets)
      ..addColumns([db.workoutSets.workoutExerciseId]);
    await (db.delete(db.workoutExercises)..where(
          (t) => t.workoutId.equals(workoutId) & t.id.isNotInQuery(withSets),
        ))
        .go();
    final remaining = await (db.select(
      db.workoutExercises,
    )..where((t) => t.workoutId.equals(workoutId))).get();
    if (remaining.isEmpty) {
      await delete(workoutId);
      return false;
    }
    await (db.update(db.workouts)..where((t) => t.id.equals(workoutId))).write(
      _stopped.copyWith(
        endedAt: Value(DateTime.now()),
        restEndsAt: const Value(null),
      ),
    );
    return true;
  });

  Future<Workout?> byId(int workoutId) => (db.select(
    db.workouts,
  )..where((t) => t.id.equals(workoutId))).getSingleOrNull();

  Future<void> delete(int workoutId) =>
      (db.delete(db.workouts)..where((t) => t.id.equals(workoutId))).go();
}

class MetricsRepository {
  MetricsRepository(this.db);

  final AppDatabase db;

  /// Em ordem cronológica.
  Stream<List<BodyMetric>> watchAll() => (db.select(
    db.bodyMetrics,
  )..orderBy([(t) => OrderingTerm.asc(t.date)])).watch();

  Future<void> add(BodyMetricsCompanion entry) =>
      db.into(db.bodyMetrics).insert(entry);

  Future<void> delete(int id) =>
      (db.delete(db.bodyMetrics)..where((t) => t.id.equals(id))).go();
}

/// IMC = peso (kg) / altura (m)².
double? bmi(double? weightKg, double? heightCm) {
  if (weightKg == null || heightCm == null || heightCm <= 0) return null;
  final m = heightCm / 100;
  return weightKg / (m * m);
}

String bmiCategory(double bmi) => switch (bmi) {
  < 18.5 => 'abaixo do peso',
  < 25 => 'peso normal',
  < 30 => 'sobrepeso',
  _ => 'obesidade',
};

/// Contagem do "Prepare-se" antes da primeira série (ao iniciar e ao reiniciar).
const prepareDuration = Duration(seconds: 15);

/// Ritmo assumido para estimar a duração de uma série por repetições.
const secondsPerRep = 3;

/// Séries por exercício quando ainda não há meta (padrão de `WorkoutExercises`).
const defaultTargetSets = 3;

/// Duração prevista de [sets] séries: a execução mais o descanso depois de cada uma.
/// Os padrões são os das colunas de `WorkoutExercises` (exercício ainda sem metas).
Duration estimateSets({
  required int sets,
  required TrackingMode mode,
  int reps = 12,
  int seconds = 30,
  double weightKg = 0,
  int? restCustomSec,
}) {
  if (sets <= 0) return Duration.zero;
  final work = mode == TrackingMode.time ? seconds : reps * secondsPerRep;
  final rest =
      restCustomSec ??
      smartRestSec(mode: mode, weightKg: weightKg, sameExercise: true);
  return Duration(seconds: sets * (work + rest));
}

/// Duração prevista de um plano ainda não iniciado: [defaultTargetSets] séries de
/// cada exercício, no modo padrão dele.
Duration estimatePlan(Iterable<TrackingMode> modes) => modes.fold(
  Duration.zero,
  (total, mode) => total + estimateSets(sets: defaultTargetSets, mode: mode),
);

/// Peso assumido na estimativa de calorias enquanto não há medição.
const defaultBodyWeightKg = 70.0;

/// Estimativa de gasto calórico: MET × peso (kg) × horas, com MET 5 (treino de força
/// / calistenia em ritmo moderado). É uma aproximação, não uma medição.
double estimateKcal(Duration duration, double? bodyWeightKg) =>
    5 * (bodyWeightKg ?? defaultBodyWeightKg) * duration.inSeconds / 3600;

/// Descanso inteligente, em segundos: mais longo com carga e ao trocar de exercício.
int smartRestSec({
  required TrackingMode mode,
  required double weightKg,
  required bool sameExercise,
}) {
  final base = switch (mode) {
    TrackingMode.time => 30,
    TrackingMode.reps => weightKg > 0 ? 75 : 45,
  };
  return sameExercise ? base : base + 30;
}
