import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gym_bud/core/effort.dart';
import 'package:gym_bud/core/exercise_media.dart';
import 'package:gym_bud/core/muscle_group.dart';
import 'package:gym_bud/core/tracking_mode.dart';
import 'package:gym_bud/data/backup.dart';
import 'package:gym_bud/data/database.dart';
import 'package:gym_bud/data/repositories.dart';

AppDatabase open({bool seed = true}) => AppDatabase(
  executor: NativeDatabase.memory(),
  loadSeed: seed
      ? () => File('assets/seed/exercises.json').readAsString()
      : null,
);

/// Deixa o banco com o esquema da v3 à v5, que é o atual sem as colunas da v6.
Future<void> downgrade(AppDatabase db, int version) async {
  await db.customStatement('ALTER TABLE workouts DROP COLUMN timer_paused_ms');
  await db.customStatement(
    'ALTER TABLE workouts DROP COLUMN current_exercise_id',
  );
  await db.customStatement('ALTER TABLE exercises DROP COLUMN archived');
  await db.customStatement('PRAGMA user_version = $version');
}

void main() {
  test('seed inicial carrega o catálogo na criação do banco', () async {
    final db = open();
    addTearDown(db.close);
    final exercises = await CatalogRepository(db).watchExercises().first;
    final equipment = await CatalogRepository(db).watchEquipment().first;
    expect(exercises, hasLength(168));
    expect(equipment, hasLength(48));
    expect(
      exercises.map((e) => e.exercise.mediaPath),
      everyElement(startsWith(assetMediaPrefix)),
      reason: 'todo exercício do seed vem com animação empacotada',
    );
    // Equipamento granular e lista estrita por exercício.
    expect(
      equipment.map((e) => e.name),
      containsAll(['Halteres até 10kg', 'Leg Press 45']),
    );
    expect(exercises.where((e) => e.equipmentIds.isEmpty), isNotEmpty);
    expect(exercises.where((e) => e.equipmentIds.length > 1), isNotEmpty);
  });

  test(
    'treino: registrar séries, finalizar e consolidar no histórico',
    () async {
      final db = open();
      addTearDown(db.close);
      final repo = WorkoutRepository(db);
      final exercises = await CatalogRepository(db).watchExercises().first;
      final ids = [exercises[0].exercise.id, exercises[1].exercise.id];

      final id = await repo.start(exerciseIds: ids);
      expect(
        (await repo.byId(id))!.restEndsAt,
        isNotNull,
        reason: 'treino com exercícios abre no "Prepare-se"',
      );
      await repo.setRestEndsAt(id, null);
      expect(
        await repo.start(),
        id,
        reason: 'não abre um segundo treino ativo',
      );
      var active = (await repo.watchActive().first)!;
      expect(active.entries.map((e) => e.exercise.id), ids);

      final first = active.entries[0].link.id;
      await repo.setTargets(first, weightKg: 40, reps: 10);
      expect(
        await repo.completeSet(first),
        isNotNull,
        reason: 'série concluída inicia o descanso',
      );
      await repo.setRestEndsAt(id, null);
      await repo.setTargets(first, weightKg: 42.5, reps: 8);
      await repo.completeSet(first);
      expect((await repo.lastSetOf(ids[0]))!.weightKg, 42.5);

      expect(await repo.finish(id), isTrue);
      expect(await repo.watchActive().first, isNull);
      final history = await repo.watchHistory().first;
      expect(history, hasLength(1));
      expect(
        history.single.entries,
        hasLength(1),
        reason: 'exercício sem série não é salvo',
      );
      expect(history.single.totalSets, 2);
      expect(history.single.totalLoadKg, 40 * 10 + 42.5 * 8);
    },
  );

  test('execução: modos, descanso e conclusão do treino', () async {
    final db = open();
    addTearDown(db.close);
    final repo = WorkoutRepository(db);
    final exercises = await CatalogRepository(db).watchExercises().first;
    final plank = exercises
        .singleWhere((e) => e.exercise.name == 'Prancha')
        .exercise;
    final other = exercises
        .firstWhere((e) => e.exercise.id != plank.id)
        .exercise;

    final id = await repo.start(exerciseIds: [plank.id, other.id]);
    await repo.setRestEndsAt(id, null); // pula o "Prepare-se"
    var active = (await repo.watchActive().first)!;
    final [timed, byReps] = active.entries.map((e) => e.link).toList();
    expect(
      timed.mode,
      TrackingMode.time,
      reason: 'modo padrão vem do exercício',
    );
    expect(byReps.mode, TrackingMode.reps);
    await repo.setTargets(timed.id, sets: 2, seconds: 40);
    await repo.setTargets(byReps.id, sets: 1, reps: 16, weightKg: 20);

    // Série por tempo, com outra série do mesmo exercício a seguir: descanso curto.
    await repo.startTimer(id, timed.id, Duration.zero);
    var rest = (await repo.completeSet(timed.id))!;
    active = (await repo.watchActive().first)!;
    expect(active.workout.timerEndsAt, isNull);
    expect(rest.difference(active.workout.restEndsAt!).inSeconds, 0);
    rest = active.workout.restEndsAt!;
    expect(active.entries[0].sets.single.durationSec, 40);
    expect(active.entries[0].sets.single.reps, isNull);
    expect(active.entries[0].link.done, isFalse);
    expect(rest.difference(active.entries[0].sets.single.doneAt).inSeconds, 30);

    // Durante o descanso não há série a concluir.
    expect(await repo.completeSet(timed.id), rest);
    expect((await repo.watchActive().first)!.totalSets, 1);

    // Última série do exercício: conclui e o descanso é o de troca de exercício.
    await repo.setRestEndsAt(id, null);
    rest = (await repo.completeSet(timed.id))!;
    active = (await repo.watchActive().first)!;
    expect(active.entries[0].link.done, isTrue);
    expect(rest.difference(active.entries[0].sets.last.doneAt).inSeconds, 60);

    // Descanso personalizado vale para o próximo descanso; aqui o modo é trocado em tempo real.
    await repo.setRestEndsAt(id, null);
    await repo.setRestCustom(id, 20);
    await repo.setTargets(byReps.id, sets: 2);
    rest = (await repo.completeSet(byReps.id))!;
    active = (await repo.watchActive().first)!;
    expect(active.entries[1].sets.single.reps, 16);
    expect(rest.difference(active.entries[1].sets.single.doneAt).inSeconds, 20);
    await repo.setRestEndsAt(id, null);
    await repo.setTargets(byReps.id, mode: TrackingMode.time);

    // Última série do treino: não há descanso.
    expect(await repo.completeSet(byReps.id), isNull);
    active = (await repo.watchActive().first)!;
    expect(active.entries[1].sets.last.durationSec, 30);
    expect(active.entries.every((e) => e.link.done), isTrue);
    await repo.finish(id);

    // O próximo treino herda o descanso e parte da última série de cada exercício.
    await repo.start(exerciseIds: [other.id]);
    active = (await repo.watchActive().first)!;
    expect(active.workout.restCustomSec, 20);
    expect(active.entries.single.link.mode, TrackingMode.time);
    expect(active.entries.single.link.targetWeightKg, 20);
  });

  test('descanso inteligente', () {
    int rest(TrackingMode mode, double kg, bool same) =>
        smartRestSec(mode: mode, weightKg: kg, sameExercise: same);
    expect(rest(TrackingMode.time, 0, true), 30);
    expect(rest(TrackingMode.reps, 0, true), 45);
    expect(rest(TrackingMode.reps, 20, true), 75);
    expect(rest(TrackingMode.reps, 20, false), 105);
  });

  test('migração da v1 preserva treinos e séries', () async {
    final db = AppDatabase(
      executor: NativeDatabase.memory(
        setup: (raw) => raw.execute('''
          CREATE TABLE equipments (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE);
          CREATE TABLE exercises (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE,
            primary_muscle TEXT NOT NULL, secondary_muscles TEXT NOT NULL DEFAULT '[]', media_path TEXT NULL);
          CREATE TABLE gyms (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE,
            latitude REAL NULL, longitude REAL NULL, radius_m REAL NOT NULL DEFAULT 100.0);
          CREATE TABLE workouts (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, started_at INTEGER NOT NULL,
            ended_at INTEGER NULL, gym_id INTEGER NULL REFERENCES gyms (id) ON DELETE SET NULL,
            rest_set_sec INTEGER NOT NULL DEFAULT 60, rest_exercise_sec INTEGER NOT NULL DEFAULT 120,
            rest_ends_at INTEGER NULL);
          CREATE TABLE workout_exercises (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            workout_id INTEGER NOT NULL REFERENCES workouts (id) ON DELETE CASCADE,
            exercise_id INTEGER NOT NULL REFERENCES exercises (id) ON DELETE CASCADE,
            position INTEGER NOT NULL, target_sets INTEGER NOT NULL DEFAULT 3,
            done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0, 1)));
          CREATE TABLE workout_sets (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            workout_exercise_id INTEGER NOT NULL REFERENCES workout_exercises (id) ON DELETE CASCADE,
            weight_kg REAL NOT NULL, reps INTEGER NOT NULL, done_at INTEGER NOT NULL);
          INSERT INTO exercises (name, primary_muscle) VALUES ('Supino', 'peito');
          INSERT INTO workouts (started_at, ended_at) VALUES (1000, 2000);
          INSERT INTO workout_exercises (workout_id, exercise_id, position, done) VALUES (1, 1, 0, 1);
          INSERT INTO workout_sets (workout_exercise_id, weight_kg, reps, done_at) VALUES (1, 40, 10, 1500);
          PRAGMA user_version = 1;
        '''),
      ),
    );
    addTearDown(db.close);
    final repo = WorkoutRepository(db);
    final entry = (await repo.watchHistory().first).single.entries.single;
    expect(entry.exercise.trackingMode, TrackingMode.reps);
    expect(entry.link.mode, TrackingMode.reps);
    expect(
      (
        entry.sets.single.weightKg,
        entry.sets.single.reps,
        entry.sets.single.durationSec,
      ),
      (40, 10, null),
    );

    // As tabelas recriadas aceitam o que a v2 grava.
    final id = await repo.start(exerciseIds: [entry.exercise.id]);
    await repo.setRestEndsAt(id, null); // pula o "Prepare-se"
    final link = (await repo.watchActive().first)!.entries.single.link;
    expect((link.targetWeightKg, link.targetReps), (40, 10));
    await repo.setTargets(link.id, mode: TrackingMode.time);
    await repo.completeSet(link.id);
    await repo.setRestCustom(id, 25);
    expect(
      (await repo.watchActive().first)!.entries.single.sets.single.reps,
      isNull,
    );
  });

  test('treino sem nenhuma série é descartado ao finalizar', () async {
    final db = open();
    addTearDown(db.close);
    final repo = WorkoutRepository(db);
    final id = await repo.start();
    expect(
      (await repo.byId(id))!.restEndsAt,
      isNull,
      reason: 'treino livre, sem exercícios, não tem "Prepare-se"',
    );
    expect(await repo.finish(id), isFalse);
    expect(await repo.watchHistory().first, isEmpty);
    expect(await repo.watchActive().first, isNull);
  });

  test('backup: exportar e importar em um banco vazio preserva tudo; reimportar não duplica', () async {
    final source = open();
    addTearDown(source.close);
    final exercises = await CatalogRepository(source).watchExercises().first;
    final equipment = await CatalogRepository(source).watchEquipment().first;
    await GymRepository(source).saveGym(
      name: 'Academia Centro',
      latitude: -27.59,
      longitude: -48.55,
      radiusM: 100,
      equipmentIds: {equipment[0].id, equipment[1].id},
    );
    final workouts = WorkoutRepository(source);
    final id = await workouts.start(exerciseIds: [exercises.first.exercise.id]);
    await workouts.setRestEndsAt(id, null); // pula o "Prepare-se"
    final active = (await workouts.watchActive().first)!;
    final link = active.entries.single.link.id;
    await workouts.setTargets(link, weightKg: 60, reps: 5);
    await workouts.completeSet(link);
    await workouts.setRestEndsAt(id, null);
    await workouts.setTargets(
      link,
      mode: TrackingMode.time,
      weightKg: 0,
      seconds: 45,
    );
    await workouts.completeSet(link);
    await workouts.finish(id);
    await MetricsRepository(source).add(
      BodyMetricsCompanion.insert(
        date: DateTime(2026, 11, 1),
        weightKg: const Value(80),
        heightCm: const Value(180),
      ),
    );

    final json = await exportBackup(source);
    expect(jsonDecode(json), isA<Map<String, dynamic>>());

    final target = open(seed: false);
    addTearDown(target.close);
    final result = await importBackup(target, json);
    expect(result.exercises, 168);
    expect(result.equipment, 48);
    expect(result.gyms, 1);
    expect(result.workouts, 1);
    expect(result.metrics, 1);

    final gym = (await GymRepository(target).watchGyms().first).single;
    expect(gym.gym.name, 'Academia Centro');
    expect(gym.gym.latitude, -27.59);
    expect(gym.equipmentIds, hasLength(2));
    final restored = (await WorkoutRepository(
      target,
    ).watchHistory().first).single;
    expect(
      restored.entries.single.exercise.name,
      exercises.first.exercise.name,
    );
    final [byReps, byTime] = restored.entries.single.sets;
    expect((byReps.weightKg, byReps.reps, byReps.durationSec), (60, 5, null));
    expect((byTime.weightKg, byTime.reps, byTime.durationSec), (0, null, 45));
    expect(
      (await CatalogRepository(target).watchExercises().first)
          .singleWhere((e) => e.exercise.name == 'Prancha')
          .exercise
          .trackingMode,
      TrackingMode.time,
    );
    expect(
      (await CatalogRepository(target).watchExercises().first)
          .singleWhere((e) => e.exercise.name == 'Afundo')
          .exercise
          .mediaPath,
      'asset:assets/exercises/afundo.webp',
      reason: 'importação aceita mídia empacotada',
    );
    expect(await exportBackup(target), json, reason: 'ida e volta sem perdas');

    final again = await importBackup(target, json);
    expect([
      again.exercises,
      again.equipment,
      again.gyms,
      again.workouts,
      again.metrics,
    ], everyElement(0));
  });

  test('importação rejeita arquivo fora do formato', () async {
    final db = open(seed: false);
    addTearDown(db.close);
    expect(() => importBackup(db, 'não é json'), throwsFormatException);
    expect(() => importBackup(db, '[1, 2]'), throwsFormatException);
    expect(
      () => importBackup(
        db,
        '{"exercises": [{"name": "X", "primary": "inexistente"}]}',
      ),
      throwsFormatException,
    );
    expect(await CatalogRepository(db).watchExercises().first, isEmpty);
  });

  test('IMC', () {
    expect(bmi(80, 180), closeTo(24.69, 0.01));
    expect(bmi(null, 180), isNull);
    expect(bmi(80, null), isNull);
  });

  test('visão geral e conclusão: estimativa, reinício e esforço', () async {
    final db = open();
    addTearDown(db.close);
    final repo = WorkoutRepository(db);
    final exercises = await CatalogRepository(db).watchExercises().first;
    final plank = exercises
        .singleWhere((e) => e.exercise.name == 'Prancha')
        .exercise;
    final other = exercises
        .firstWhere((e) => e.exercise.id != plank.id)
        .exercise;

    final id = await repo.start(exerciseIds: [plank.id, other.id]);
    await repo.setRestEndsAt(id, null); // pula o "Prepare-se"
    var active = (await repo.watchActive().first)!;
    final [timed, byReps] = active.entries.map((e) => e.link).toList();
    await repo.setTargets(timed.id, sets: 2, seconds: 40);
    await repo.setTargets(byReps.id, sets: 1, reps: 10, weightKg: 20);
    active = (await repo.watchActive().first)!;
    expect(active.targetSets, 3);
    // 2 × (40 s + 30 s de descanso) + 1 × (10 × 3 s + 75 s de descanso).
    expect(active.estimatedRemaining, const Duration(seconds: 245));

    await repo.completeSet(timed.id);
    active = (await repo.watchActive().first)!;
    expect(active.totalSets, 1);
    expect(active.estimatedRemaining, const Duration(seconds: 175));

    final beforeRestart = DateTime.now();
    await repo.restart(id);
    active = (await repo.watchActive().first)!;
    expect(active.workout.id, id);
    expect(active.totalSets, 0);
    // Reiniciar volta ao "Prepare-se": 15 s antes da primeira série.
    expect(
      active.workout.restEndsAt!.difference(beforeRestart).inSeconds,
      inInclusiveRange(14, 15),
    );
    await repo.setRestEndsAt(id, null);
    expect(active.entries.map((e) => e.link.done), everyElement(isFalse));
    expect(active.entries.map((e) => e.link.targetSeconds).first, 40);

    await repo.completeSet(timed.id);
    await repo.finish(id);
    await repo.setEffort(id, Effort.right);
    final saved = (await repo.watchHistory().first).single;
    expect(saved.workout.effort, Effort.right);

    // O esforço vai e volta no backup.
    final restored = open(seed: false);
    addTearDown(restored.close);
    await importBackup(restored, await exportBackup(db));
    final copy = (await WorkoutRepository(
      restored,
    ).watchHistory().first).single;
    expect(copy.workout.effort, Effort.right);
  });

  test('editar o treino ativo: reordenar e trocar exercício', () async {
    final db = open();
    addTearDown(db.close);
    final repo = WorkoutRepository(db);
    final exercises = await CatalogRepository(db).watchExercises().first;
    final [a, b, c, d] = [for (final e in exercises.take(4)) e.exercise.id];

    final id = await repo.start(exerciseIds: [a, b, c]);
    await repo.setRestEndsAt(id, null);
    var active = (await repo.watchActive().first)!;
    final links = [for (final e in active.entries) e.link.id];

    await repo.reorderExercises(id, [links[2], links[0], links[1]]);
    active = (await repo.watchActive().first)!;
    expect(active.entries.map((e) => e.exercise.id), [c, a, b]);

    // Troca no meio: mesma posição, metas do novo exercício.
    await repo.setTargets(links[0], sets: 5);
    await repo.replaceExercise(links[0], d);
    active = (await repo.watchActive().first)!;
    expect(active.entries.map((e) => e.exercise.id), [c, d, b]);
    expect(active.entries[1].link.targetSets, defaultTargetSets);

    // Com séries registradas não troca, e nada muda.
    await repo.completeSet(active.entries[0].link.id);
    await expectLater(
      repo.replaceExercise(active.entries[0].link.id, a),
      throwsStateError,
    );
    active = (await repo.watchActive().first)!;
    expect(active.entries.map((e) => e.exercise.id), [c, d, b]);
    expect(active.entries[0].sets, hasLength(1));
  });

  test('estimativa de calorias: MET 5 × peso × horas', () {
    expect(estimateKcal(const Duration(minutes: 30), 80), 200);
    expect(estimateKcal(const Duration(hours: 1), null), 350);
  });

  test('migração da v2 acrescenta o esforço sem perder treinos', () async {
    final db = AppDatabase(
      executor: NativeDatabase.memory(
        setup: (raw) => raw.execute('''
          CREATE TABLE exercises (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE,
            primary_muscle TEXT NOT NULL, secondary_muscles TEXT NOT NULL DEFAULT '[]', media_path TEXT NULL,
            tracking_mode TEXT NOT NULL DEFAULT 'reps');
          CREATE TABLE gyms (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE,
            latitude REAL NULL, longitude REAL NULL, radius_m REAL NOT NULL DEFAULT 100.0);
          CREATE TABLE workouts (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, started_at INTEGER NOT NULL,
            ended_at INTEGER NULL, gym_id INTEGER NULL REFERENCES gyms (id) ON DELETE SET NULL,
            rest_custom_sec INTEGER NULL, rest_ends_at INTEGER NULL, timer_ends_at INTEGER NULL);
          INSERT INTO workouts (started_at, ended_at, rest_custom_sec) VALUES (1000, 2000, 45);
          PRAGMA user_version = 2;
        '''),
      ),
    );
    addTearDown(db.close);
    final before = await db.select(db.workouts).getSingle();
    expect((before.restCustomSec, before.effort), (45, null));
    await WorkoutRepository(db).setEffort(before.id, Effort.hard);
    expect((await db.select(db.workouts).getSingle()).effort, Effort.hard);
  });

  test(
    'todo exercício do seed tem o asset no disco e registrado no pubspec',
    () {
      final seed = jsonDecode(
        File('assets/seed/exercises.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final exercises = (seed['exercises'] as List)
          .cast<Map<String, dynamic>>();
      expect(exercises, hasLength(168));
      expect(exercises.map((e) => e['name']).toSet(), hasLength(168));
      for (final e in exercises) {
        final media = e['media'] as String;
        expect(media, startsWith('${assetMediaPrefix}assets/exercises/'));
        expect(
          File(media.substring(assetMediaPrefix.length)).existsSync(),
          isTrue,
          reason: media,
        );
      }
      expect(
        File('pubspec.yaml').readAsStringSync(),
        contains('- assets/exercises/'),
      );
    },
  );

  test(
    'importação aceita mídia empacotada e descarta arquivo inexistente',
    () async {
      final db = open(seed: false);
      addTearDown(db.close);
      await importBackup(
        db,
        jsonEncode({
          'exercises': [
            {
              'name': 'A',
              'primary': 'peito',
              'media': 'asset:assets/exercises/afundo.webp',
            },
            {'name': 'B', 'primary': 'peito', 'media': '/nao/existe.gif'},
          ],
        }),
      );
      final exported = (jsonDecode(await exportBackup(db))['exercises'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        {for (final e in exported) e['name']: e['media']},
        {'A': 'asset:assets/exercises/afundo.webp', 'B': null},
      );
    },
  );

  test(
    'migração da v3 acrescenta o catálogo novo sem perder dados do usuário',
    () async {
      final dir = await Directory.systemTemp.createTemp('gym_bud_v3');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/db.sqlite');

      // Banco v3: o esquema não mudou na v4 nem na v5, só o catálogo.
      final v3 = AppDatabase(executor: NativeDatabase(file));
      final catalog = CatalogRepository(v3);
      await catalog.saveExercise(
        name: 'Supino Reto com Barra',
        primary: MuscleGroup.peito,
        secondary: const [],
        equipmentIds: const {},
        mediaPath: null,
        trackingMode: TrackingMode.reps,
      );
      await catalog.saveExercise(
        name: 'Mergulho nas Paralelas',
        primary: MuscleGroup.triceps,
        secondary: const [],
        equipmentIds: const {},
        mediaPath: '/fotos/meu-mergulho.gif',
        trackingMode: TrackingMode.time,
      );
      await catalog.saveExercise(
        name: 'Exercício do Usuário',
        primary: MuscleGroup.biceps,
        secondary: const [],
        equipmentIds: const {},
        mediaPath: null,
        trackingMode: TrackingMode.reps,
      );
      final workouts = WorkoutRepository(v3);
      final ids = [
        for (final e in await catalog.watchExercises().first) e.exercise.id,
      ];
      final workout = await workouts.start(exerciseIds: ids);
      await workouts.setRestEndsAt(workout, null); // pula o "Prepare-se"
      final link = (await workouts.watchActive().first)!.entries.first.link.id;
      await workouts.setTargets(link, weightKg: 50, reps: 8);
      await workouts.completeSet(link);
      await workouts.finish(workout);
      await downgrade(v3, 3);
      await v3.close();

      final db = AppDatabase(
        executor: NativeDatabase(file),
        loadSeed: () => File('assets/seed/exercises.json').readAsString(),
      );
      addTearDown(db.close);
      final byName = {
        for (final e in await CatalogRepository(db).watchExercises().first)
          e.exercise.name: e.exercise,
      };
      expect(byName, hasLength(169), reason: '168 do catálogo + 1 do usuário');
      expect(
        byName['Supino Reto com Barra']!.mediaPath,
        'asset:assets/exercises/supino-reto-com-barra.webp',
        reason: 'sem mídia, ganha a do catálogo',
      );
      final dip = byName['Mergulho nas Paralelas']!;
      expect(
        (dip.mediaPath, dip.primaryMuscle, dip.trackingMode),
        ('/fotos/meu-mergulho.gif', MuscleGroup.triceps, TrackingMode.time),
        reason: 'o que o usuário definiu fica',
      );
      expect(dip.secondaryMuscles, isEmpty);
      expect(byName['Exercício do Usuário']!.mediaPath, isNull);
      expect(byName['Afundo']!.mediaPath, 'asset:assets/exercises/afundo.webp');
      final history = (await WorkoutRepository(db).watchHistory().first).single;
      expect(history.entries.single.sets.single.weightKg, 50);
    },
  );

  test('migração da v4 acrescenta os 72 exercícios novos sem perder dados do usuário', () async {
    final dir = await Directory.systemTemp.createTemp('gym_bud_v4');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/db.sqlite');
    final seed = jsonDecode(
      File('assets/seed/exercises.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    // Catálogo da v4: os 96 primeiros exercícios e 28 equipamentos do seed.
    final seedV4 = jsonEncode({
      'equipment': (seed['equipment'] as List).take(28).toList(),
      'exercises': (seed['exercises'] as List).take(96).toList(),
    });

    final v4 = AppDatabase(
      executor: NativeDatabase(file),
      loadSeed: () async => seedV4,
    );
    final catalog = CatalogRepository(v4);
    final before = await catalog.watchExercises().first;
    expect(before, hasLength(96));
    expect(before.map((e) => e.exercise.name), isNot(contains('Hack Squat')));
    final squat = before.firstWhere(
      (e) => e.exercise.name == 'Agachamento Livre',
    );
    await catalog.saveExercise(
      id: squat.exercise.id,
      name: 'Agachamento Livre',
      primary: MuscleGroup.gluteos,
      secondary: const [],
      equipmentIds: const {},
      mediaPath: '/fotos/meu-agachamento.gif',
      trackingMode: TrackingMode.time,
    );
    await catalog.saveExercise(
      name: 'Exercício do Usuário',
      primary: MuscleGroup.biceps,
      secondary: const [],
      equipmentIds: const {},
      mediaPath: null,
      trackingMode: TrackingMode.reps,
    );
    final workouts = WorkoutRepository(v4);
    final workout = await workouts.start(exerciseIds: [squat.exercise.id]);
    await workouts.setRestEndsAt(workout, null); // pula o "Prepare-se"
    final link = (await workouts.watchActive().first)!.entries.first.link.id;
    await workouts.setTargets(link, weightKg: 80, reps: 5);
    await workouts.completeSet(link);
    await workouts.finish(workout);
    // Banco v4: o esquema não mudou na v5, só o catálogo.
    await downgrade(v4, 4);
    await v4.close();

    final db = AppDatabase(
      executor: NativeDatabase(file),
      loadSeed: () => File('assets/seed/exercises.json').readAsString(),
    );
    addTearDown(db.close);
    final after = await CatalogRepository(db).watchExercises().first;
    final byName = {for (final e in after) e.exercise.name: e.exercise};
    expect(byName, hasLength(169), reason: '168 do catálogo + 1 do usuário');
    expect(await CatalogRepository(db).watchEquipment().first, hasLength(48));
    expect(
      byName['Hack Squat']!.mediaPath,
      'asset:assets/exercises/hack-squat.webp',
    );
    expect(byName['Elíptico']!.trackingMode, TrackingMode.time);
    final mine = byName['Agachamento Livre']!;
    expect(
      (mine.mediaPath, mine.primaryMuscle, mine.trackingMode),
      ('/fotos/meu-agachamento.gif', MuscleGroup.gluteos, TrackingMode.time),
      reason: 'o que o usuário editou fica',
    );
    expect(byName['Exercício do Usuário']!.mediaPath, isNull);
    final history = (await WorkoutRepository(db).watchHistory().first).single;
    expect(history.entries.single.exercise.name, 'Agachamento Livre');
    expect(history.entries.single.sets.single.weightKg, 80);
  });
}
