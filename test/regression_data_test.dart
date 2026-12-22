import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gym_bud/core/muscle_group.dart';
import 'package:gym_bud/core/tracking_mode.dart';
import 'package:gym_bud/data/backup.dart';
import 'package:gym_bud/data/database.dart';
import 'package:gym_bud/data/repositories.dart';

void main() {
  late AppDatabase db;
  late CatalogRepository catalog;
  late WorkoutRepository repo;

  setUp(() {
    db = AppDatabase(executor: NativeDatabase.memory());
    catalog = CatalogRepository(db);
    repo = WorkoutRepository(db);
  });
  tearDown(() => db.close());

  AppDatabase other() {
    final other = AppDatabase(executor: NativeDatabase.memory());
    addTearDown(other.close);
    return other;
  }

  Future<int> exercise(
    String name, {
    int? id,
    MuscleGroup primary = MuscleGroup.peito,
    Set<int> equipment = const {},
  }) => catalog.saveExercise(
    id: id,
    name: name,
    primary: primary,
    secondary: const [],
    equipmentIds: equipment,
  );
  Future<List<String>> names() async => [
    for (final e in await catalog.watchExercises().first) e.exercise.name,
  ];
  Future<WorkoutDetail> active() async => (await repo.watchActive().first)!;
  Future<int> start(List<int> ids) async {
    final id = await repo.start(exerciseIds: ids);
    await repo.setRestEndsAt(id, null); // pula o "Prepare-se"
    return id;
  }

  Future<DateTime?> complete(int workout, int link) async {
    await repo.setRestEndsAt(workout, null);
    return repo.completeSet(link);
  }

  group('exercício em execução', () {
    test('a contagem fica presa ao exercício, mesmo reordenando', () async {
      final id = await start([await exercise('A'), await exercise('B')]);
      final [a, b] = (await active()).entries.map((e) => e.link.id).toList();
      expect((await active()).current!.link.id, a);

      await repo.startTimer(id, a, const Duration(seconds: 30));
      await repo.reorderExercises(id, [b, a]);
      expect((await active()).current!.link.id, a);
    });

    test('pausa guarda o que falta; trocar de exercício zera', () async {
      final id = await start([await exercise('A'), await exercise('B')]);
      final [a, b] = (await active()).entries.map((e) => e.link.id).toList();

      await repo.startTimer(id, a, const Duration(seconds: 30));
      await repo.pauseTimer(id);
      final paused = (await active()).workout;
      expect(paused.timerEndsAt, isNull);
      expect(paused.timerPausedMs, inInclusiveRange(27000, 30000));

      await repo.selectExercise(id, b);
      expect((await active()).workout.timerPausedMs, isNull);
      expect((await active()).current!.link.id, b);
    });

    test('remover ou trocar o exercício que conta para a contagem', () async {
      final [x, y, z] = [
        await exercise('A'),
        await exercise('B'),
        await exercise('C'),
      ];
      final id = await start([x, y]);
      var [a, b] = (await active()).entries.map((e) => e.link.id).toList();

      await repo.startTimer(id, b, const Duration(seconds: 30));
      await repo.replaceExercise(b, z);
      var now = await active();
      expect(now.workout.timerEndsAt, isNull);
      expect(now.current!.exercise.name, 'C');

      b = now.current!.link.id;
      await repo.startTimer(id, b, const Duration(seconds: 30));
      // Remover outro exercício não mexe na contagem.
      await repo.removeExercise(a);
      expect((await active()).workout.timerEndsAt, isNotNull);
      await repo.removeExercise(b);
      now = await active();
      expect(now.workout.timerEndsAt, isNull);
      expect(now.workout.currentExerciseId, isNull);
    });

    test('ao concluir, passa ao próximo pendente em ordem circular', () async {
      final id = await start([
        for (final n in ['A', 'B', 'C']) await exercise(n),
      ]);
      final [a, b, c] = (await active()).entries.map((e) => e.link.id).toList();
      for (final link in [a, b, c]) {
        await repo.setTargets(link, sets: 1);
      }
      await complete(id, b);
      expect((await active()).current!.link.id, c);
      await complete(id, c);
      expect((await active()).current!.link.id, a);
    });
  });

  test('aumentar as séries de um exercício concluído o reabre', () async {
    final id = await start([await exercise('A'), await exercise('B')]);
    final [a, b] = (await active()).entries.map((e) => e.link.id).toList();
    await repo.setTargets(a, sets: 1);
    await repo.setTargets(b, sets: 1);
    await complete(id, a);
    expect((await active()).entries.first.link.done, isTrue);

    await repo.setTargets(a, sets: 2);
    expect((await active()).entries.first.link.done, isFalse);
    expect(await complete(id, b), isNotNull, reason: 'ainda falta A');
    expect((await active()).current!.link.id, a);
    expect(await complete(id, a), isNull);
  });

  group('exclusão de exercício', () {
    test('sem treinos, apaga', () async {
      await catalog.deleteExercise(await exercise('A'));
      expect(await db.select(db.exercises).get(), isEmpty);
    });

    test(
      'com treinos, arquiva; recriar com o mesmo nome traz de volta',
      () async {
        final a = await exercise('A');
        final id = await start([a]);
        await complete(id, (await active()).entries.single.link.id);
        await repo.finish(id);

        await catalog.deleteExercise(a);
        expect(await names(), isEmpty);
        final saved = (await repo.watchHistory().first).single;
        expect(saved.totalSets, 1);
        expect(saved.entries.single.exercise.name, 'A');

        expect(await exercise('A', primary: MuscleGroup.costas), a);
        expect(await names(), ['A']);
      },
    );

    test(
      'arquivado continua arquivado no backup e após o catálogo novo',
      () async {
        final a = await exercise('A');
        await start([a]);
        await catalog.deleteExercise(a);

        final json = await exportBackup(db);
        final target = other();
        await importBackup(target, json);
        expect(await CatalogRepository(target).watchExercises().first, isEmpty);
        expect((await target.select(target.exercises).get()).single.name, 'A');

        await applySeed(
          db,
          '{"exercises": [{"name": "A", "primary": "peito"}]}',
        );
        expect(await names(), isEmpty);
      },
    );
  });

  group('backup', () {
    test(
      'edições de exercícios e locais voltam só com updateExisting',
      () async {
        final bar = await catalog.ensureEquipment('Barra');
        final bench = await catalog.ensureEquipment('Banco');
        await exercise('A', primary: MuscleGroup.costas, equipment: {bar});
        await GymRepository(db).saveGym(
          name: 'Casa',
          latitude: 1,
          longitude: 2,
          radiusM: 50,
          equipmentIds: {bar, bench},
        );
        final json = await exportBackup(db);

        final target = other();
        await importBackup(
          target,
          jsonEncode({
            'equipment': ['Banco'],
            'exercises': [
              {
                'name': 'A',
                'primary': 'peito',
                'equipment': ['Banco'],
              },
            ],
            'gyms': [
              {'name': 'Casa', 'radius': 100},
            ],
          }),
        );
        final before = await exportBackup(target);

        final kept = await importBackup(target, json);
        expect(kept.different, 2);
        expect(
          jsonDecode(await exportBackup(target))['exercises'],
          jsonDecode(before)['exercises'],
        );

        final updated = await importBackup(target, json, updateExisting: true);
        expect(updated.different, 2);
        final a = (await CatalogRepository(
          target,
        ).watchExercises().first).single;
        expect(a.exercise.primaryMuscle, MuscleGroup.costas);
        final equipment = {
          for (final e in await target.select(target.equipments).get())
            e.id: e.name,
        };
        expect(a.equipmentIds.map((e) => equipment[e]), ['Barra']);
        final gym = (await GymRepository(target).watchGyms().first).single;
        expect((gym.gym.latitude, gym.gym.radiusM), (1, 50));
        expect(gym.equipmentIds, hasLength(2));

        final again = await importBackup(target, json);
        expect(again.different, 0, reason: 'já está igual ao arquivo');
      },
    );

    test('duas medições na mesma data são preservadas, sem duplicar', () async {
      for (final kg in [80.0, 81.0]) {
        await MetricsRepository(db).add(
          BodyMetricsCompanion.insert(
            date: DateTime(2026, 1, 1),
            weightKg: Value(kg),
          ),
        );
      }
      final json = await exportBackup(db);
      final target = other();
      expect((await importBackup(target, json)).metrics, 2);
      expect((await importBackup(target, json)).metrics, 0);
    });

    test('importar treino antigo não muda as metas atuais', () async {
      final a = await exercise('A');
      final id = await start([a]);
      final link = (await active()).entries.single.link.id;
      await repo.setTargets(link, weightKg: 100);
      await complete(id, link);
      await repo.finish(id);
      await importBackup(
        db,
        jsonEncode({
          'workouts': [
            {
              'startedAt': '2020-01-01T10:00:00Z',
              'exercises': [
                {
                  'exercise': 'A',
                  'sets': [
                    {'weight': 20, 'reps': 5},
                  ],
                },
              ],
            },
          ],
        }),
      );
      expect((await repo.lastSetOf(a))!.weightKg, 100);
    });

    Map<String, Object?> workout(Map<String, Object?> set, {String? end}) => {
      'exercises': [
        {'name': 'A', 'primary': 'peito'},
      ],
      'workouts': [
        {
          'startedAt': '2026-01-01T10:00:00.123Z',
          'endedAt': ?end,
          'exercises': [
            {
              'exercise': 'A',
              'sets': [set],
            },
          ],
        },
      ],
    };

    test('valores impossíveis são recusados e nada é gravado', () async {
      for (final bad in <Map<String, Object?>>[
        workout({'weight': -20, 'reps': 10}),
        workout({'weight': 20, 'reps': 0}),
        workout({'weight': 20, 'seconds': -5}),
        workout({'weight': 20}),
        {
          'gyms': [
            {'name': 'Casa', 'lat': 91, 'lng': 0},
          ],
        },
        {
          'gyms': [
            {'name': 'Casa', 'radius': 0},
          ],
        },
        {
          'metrics': [
            {'date': '2026-01-01', 'weightKg': -80},
          ],
        },
      ]) {
        await expectLater(
          importBackup(db, jsonEncode(bad)),
          throwsFormatException,
          reason: '$bad',
        );
      }
      expect(await names(), isEmpty);
      expect(await db.select(db.workouts).get(), isEmpty);
    });

    test(
      'fim antes do início vira treino sem duração; reimportar não duplica',
      () async {
        final json = jsonEncode(
          workout({'weight': 20, 'reps': 10}, end: '2025-01-01T10:00:00Z'),
        );
        expect((await importBackup(db, json)).workouts, 1);
        expect((await importBackup(db, json)).workouts, 0);
        expect((await repo.watchHistory().first).single.elapsed, Duration.zero);
      },
    );
  });

  test(
    'migração da v5 preserva catálogo, histórico e treino em andamento',
    () async {
      final dir = await Directory.systemTemp.createTemp('gym_bud_v5');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/db.sqlite');
      final v5 = AppDatabase(executor: NativeDatabase(file));
      // Esquema da v5, como a versão anterior do app o criava.
      await v5.customStatement('PRAGMA foreign_keys = OFF');
      for (final sql in [
        'DROP TABLE workouts',
        'DROP TABLE exercises',
        '''CREATE TABLE "exercises" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "name" TEXT NOT NULL UNIQUE,
        "primary_muscle" TEXT NOT NULL, "secondary_muscles" TEXT NOT NULL DEFAULT '[]', "media_path" TEXT NULL,
        "tracking_mode" TEXT NOT NULL DEFAULT 'reps')''',
        '''CREATE TABLE "workouts" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "started_at" INTEGER NOT NULL,
        "ended_at" INTEGER NULL, "gym_id" INTEGER NULL REFERENCES gyms (id) ON DELETE SET NULL,
        "rest_custom_sec" INTEGER NULL, "rest_ends_at" INTEGER NULL, "timer_ends_at" INTEGER NULL,
        "effort" TEXT NULL)''',
        "INSERT INTO exercises (name, primary_muscle, tracking_mode) VALUES ('Prancha', 'abdomen', 'time')",
        "INSERT INTO workouts (started_at, ended_at, effort) VALUES (1000, 2000, 'hard')",
        'INSERT INTO workouts (started_at, timer_ends_at) VALUES (3000, 3030)',
        "INSERT INTO workout_exercises (workout_id, exercise_id, position, mode) VALUES (1, 1, 0, 'time'), (2, 1, 0, 'time')",
        'INSERT INTO workout_sets (workout_exercise_id, weight_kg, duration_sec, done_at) VALUES (1, 0, 40, 1500)',
        'PRAGMA user_version = 5',
      ]) {
        await v5.customStatement(sql);
      }
      await v5.close();

      final migrated = AppDatabase(executor: NativeDatabase(file));
      addTearDown(migrated.close);
      final repo = WorkoutRepository(migrated);
      final saved = (await repo.watchHistory().first).single;
      expect(saved.workout.effort?.name, 'hard');
      expect(saved.entries.single.sets.single.durationSec, 40);
      final info = (await CatalogRepository(migrated).watchExercises().first);
      expect(info.single.exercise.name, 'Prancha');
      expect(info.single.exercise.archived, isFalse);
      expect(info.single.exercise.trackingMode, TrackingMode.time);
      final active = (await repo.watchActive().first)!;
      expect(active.workout.timerEndsAt, isNotNull);
      expect(active.workout.timerPausedMs, isNull);
      expect(active.current!.exercise.name, 'Prancha');
      expect(
        await migrated.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );
}
