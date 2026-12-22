import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gym_bud/core/muscle_group.dart';
import 'package:gym_bud/core/tracking_mode.dart';
import 'package:gym_bud/data/database.dart';
import 'package:gym_bud/data/repositories.dart';
import 'package:gym_bud/features/gyms/gyms_screen.dart';
import 'package:gym_bud/features/metrics/metrics_screen.dart';
import 'package:gym_bud/features/workout/active_workout_screen.dart';
import 'package:gym_bud/features/workout/workout_complete_screen.dart';
import 'package:gym_bud/providers.dart';
import 'package:gym_bud/services/notification_service.dart';

class _NoGps extends LocationController {
  @override
  LocationState build() => const LocationState(LocationSource.manual);
}

void main() {
  late AppDatabase db;
  late WorkoutRepository repo;
  late int workout;

  /// O banco responde fora do relógio falso do teste; as animações, dentro dele.
  Future<void> settle(WidgetTester t, [int times = 8]) async {
    for (var i = 0; i < times; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await t.pump(const Duration(milliseconds: 250));
    }
  }

  void useDb(WidgetTester t) {
    t.view.physicalSize = const Size(500, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    db = AppDatabase(executor: NativeDatabase.memory());
    repo = WorkoutRepository(db);
  }

  /// Treino em andamento, depois do "Prepare-se": Supino (repetições, salvo se
  /// [onlyPlank]) e Prancha (tempo).
  Future<void> startWorkout(
    WidgetTester t, {
    int sets = 3,
    bool onlyPlank = false,
  }) async {
    useDb(t);
    await t.runAsync(() async {
      Future<int> add(String name, TrackingMode mode) =>
          CatalogRepository(db).saveExercise(
            name: name,
            primary: MuscleGroup.peito,
            secondary: [],
            equipmentIds: {},
            trackingMode: mode,
          );
      workout = await repo.start(
        exerciseIds: [
          if (!onlyPlank) await add('Supino', TrackingMode.reps),
          await add('Prancha', TrackingMode.time),
        ],
      );
      await repo.setRestEndsAt(workout, null);
      for (final e in (await repo.watchActive().first)!.entries) {
        await repo.setTargets(e.link.id, sets: sets);
      }
    });
  }

  Future<void> open(WidgetTester t, Widget screen) async {
    await t.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          dbProvider.overrideWithValue(db),
          notificationsProvider.overrideWithValue(NotificationService()),
          locationProvider.overrideWith(_NoGps.new),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => screen)),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('abrir'));
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  }

  /// Vence a contagem em andamento sem mudar de quem ela é.
  Future<void> expireTimer(WidgetTester t) async {
    await t.runAsync(
      () => (db.update(db.workouts)..where((w) => w.id.equals(workout))).write(
        WorkoutsCompanion(
          timerEndsAt: Value(
            DateTime.now().subtract(const Duration(seconds: 2)),
          ),
        ),
      ),
    );
    await settle(t, 14);
  }

  Future<Map<String, int>> setsByExercise(WidgetTester t) async =>
      (await t.runAsync(() async {
        final detail = (await repo.watchActive().first)!;
        return {for (final e in detail.entries) e.exercise.name: e.sets.length};
      }))!;

  Future<void> countPlank(WidgetTester t) async {
    await open(t, const ActiveWorkoutScreen());
    await t.tap(find.byTooltip('Exercícios'));
    await settle(t);
    await t.tap(find.text('Prancha').last);
    await settle(t);
    await t.tap(find.byIcon(Icons.play_arrow));
    await settle(t);
    expect(find.byIcon(Icons.pause), findsOneWidget);
  }

  testWidgets(
    'reabrir durante a contagem registra a série no exercício certo',
    (t) async {
      await startWorkout(t);
      await countPlank(t);
      await close(t);
      await open(t, const ActiveWorkoutScreen());
      expect(find.text('Prancha'), findsOneWidget);
      await expireTimer(t);
      expect(await setsByExercise(t), {'Supino': 0, 'Prancha': 1});
      await close(t);
    },
  );

  testWidgets('remover o exercício que está contando não gera série em outro', (
    t,
  ) async {
    await startWorkout(t);
    await countPlank(t);
    await t.tap(find.byTooltip('Exercícios'));
    await settle(t);
    await t.tap(find.byTooltip('Remover').last);
    await settle(t);
    final timer = await t.runAsync(
      () async => (await repo.byId(workout))!.timerEndsAt,
    );
    expect(timer, isNull);
    expect(await setsByExercise(t), {'Supino': 0});
    await close(t);
  });

  testWidgets('pausa sobrevive a fechar e reabrir o treino', (t) async {
    await startWorkout(t, onlyPlank: true);
    await t.runAsync(() async {
      final link = (await repo.watchActive().first)!.current!.link.id;
      await repo.startTimer(workout, link, const Duration(seconds: 12));
      await repo.pauseTimer(workout);
    });
    await open(t, const ActiveWorkoutScreen());
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(find.textContaining(RegExp(r'^00:1[0-2]$')), findsOneWidget);
    await close(t);
  });

  for (final overlay in [
    'Exercícios',
    'Finalizar treino',
    'Descartar treino',
  ]) {
    testWidgets('fim do treino com "$overlay" aberto vai para a conclusão', (
      t,
    ) async {
      await startWorkout(t, sets: 1, onlyPlank: true);
      await open(t, const ActiveWorkoutScreen());
      await t.tap(find.byIcon(Icons.play_arrow));
      await settle(t);
      if (overlay == 'Exercícios') {
        await t.tap(find.byTooltip(overlay));
      } else {
        await t.tap(find.byType(PopupMenuButton<VoidCallback>));
        await settle(t);
        await t.tap(find.text(overlay));
      }
      await settle(t);
      await expireTimer(t);

      expect(find.byType(WorkoutCompleteScreen), findsOneWidget);
      expect(
        find.byType(ActiveWorkoutScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(AlertDialog), findsNothing);
      final saved = await t.runAsync(() => repo.watchHistory().first);
      expect(saved!.single.totalSets, 1);
      await close(t);
    });
  }

  testWidgets('excluir medição pede confirmação', (t) async {
    useDb(t);
    final metrics = MetricsRepository(db);
    await t.runAsync(
      () => metrics.add(
        BodyMetricsCompanion.insert(
          date: DateTime(2026, 1, 1),
          weightKg: const Value(80),
        ),
      ),
    );
    Future<int> count() async =>
        (await t.runAsync(() => metrics.watchAll().first))!.length;

    await open(t, const MetricsScreen());
    await t.tap(find.byTooltip('Excluir medição'));
    await settle(t);
    await t.tap(find.text('Cancelar'));
    await settle(t);
    expect(await count(), 1);
    await t.tap(find.byTooltip('Excluir medição'));
    await settle(t);
    await t.tap(find.text('Excluir'));
    await settle(t);
    expect(await count(), 0);
    await close(t);
  });

  testWidgets('excluir local pede confirmação', (t) async {
    useDb(t);
    final gyms = GymRepository(db);
    await t.runAsync(
      () => gyms.saveGym(
        name: 'Casa',
        latitude: null,
        longitude: null,
        radiusM: 100,
        equipmentIds: {},
      ),
    );
    Future<List<GymInfo>> all() async =>
        (await t.runAsync(() => gyms.watchGyms().first))!;

    await open(t, GymEditScreen(existing: (await all()).single));
    await t.tap(find.byTooltip('Excluir'));
    await settle(t);
    expect(find.text('Excluir Casa?'), findsOneWidget);
    await t.tap(find.text('Cancelar'));
    await settle(t);
    expect(await all(), hasLength(1));
    await t.tap(find.byTooltip('Excluir'));
    await settle(t);
    await t.tap(find.text('Excluir'));
    await settle(t);
    expect(await all(), isEmpty);
    await close(t);
  });
}
