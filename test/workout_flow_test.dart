import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gym_bud/core/effort.dart';
import 'package:gym_bud/core/muscle_group.dart';
import 'package:gym_bud/data/database.dart';
import 'package:gym_bud/data/repositories.dart';
import 'package:gym_bud/features/workout/workout_overview_screen.dart';
import 'package:gym_bud/providers.dart';
import 'package:gym_bud/services/notification_service.dart';

/// Local fixo: o teste não tem GPS para detectar.
class _NoGps extends LocationController {
  @override
  LocationState build() => const LocationState(LocationSource.manual);
}

void main() {
  testWidgets('visão geral → execução → conclusão → histórico → início', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final db = AppDatabase(executor: NativeDatabase.memory());
    final repo = WorkoutRepository(db);
    // O banco responde fora do relógio falso do teste; as animações, dentro dele.
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    late List<int> plan;
    await tester.runAsync(() async {
      final catalog = CatalogRepository(db);
      Future<int> add(String name, MuscleGroup group) => catalog.saveExercise(
        name: name,
        primary: group,
        secondary: [],
        equipmentIds: {},
      );
      plan = [
        await add('Supino', MuscleGroup.peito),
        await add('Flexão', MuscleGroup.peito),
      ];
      await add('Crucifixo', MuscleGroup.peito);
      await add('Remada', MuscleGroup.costas);
      await MetricsRepository(db).add(
        BodyMetricsCompanion.insert(
          date: DateTime(2026, 1, 1),
          weightKg: const Value(80),
          heightCm: const Value(200),
        ),
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dbProvider.overrideWithValue(db),
          notificationsProvider.overrideWithValue(NotificationService()),
          locationProvider.overrideWith(_NoGps.new),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => WorkoutOverviewScreen(
                      exerciseIds: plan,
                      title: 'Treino do teste',
                    ),
                  ),
                ),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await settle();

    // Plano não iniciado: 2 × 3 séries × (12 reps × 3 s + 45 s de descanso).
    expect(find.text('Treino do teste'), findsOneWidget);
    expect(find.text('≈ 9 min'), findsOneWidget);
    expect(find.text('2 exercícios'), findsOneWidget);
    expect(find.text('3 séries · ×12'), findsNWidgets(2));
    expect(find.text('Reiniciar'), findsNothing);

    // Editar o plano antes de iniciar: trocar o Supino e remover o outro.
    await tester.tap(find.text('Editar'));
    await settle();
    await tester.tap(find.byTooltip('Trocar exercício').first);
    await settle();
    expect(find.text('Trocar Supino'), findsOneWidget);
    expect(
      find.text('Remada'),
      findsNothing,
      reason: 'só exercícios do mesmo grupo principal',
    );
    await tester.tap(find.text('Crucifixo'));
    await settle();
    await tester.tap(find.byTooltip('Remover').last);
    await tester.tap(find.text('Concluir'));
    await settle();
    expect(find.text('Crucifixo'), findsOneWidget);
    expect(find.text('Supino'), findsNothing);
    expect(find.text('1 exercício'), findsOneWidget);

    // Iniciar abre no "Prepare-se"; "Começar agora" vai para a primeira série.
    await tester.tap(find.text('Iniciar'));
    await settle();
    expect(find.text('PREPARE-SE!'), findsOneWidget);
    expect(find.text('Crucifixo'), findsOneWidget);
    await tester.tap(find.byTooltip('Começar agora'));
    await settle();
    expect(find.text('Série 1 de 3'), findsOneWidget);

    // Voltar à visão geral depois de uma série: reiniciar ou continuar.
    await tester.tap(find.byIcon(Icons.check));
    await settle();
    await tester.pageBack();
    await settle();
    expect(find.text('Reiniciar'), findsOneWidget);
    expect(find.text('33% concluído'), findsOneWidget);
    expect(find.text('1/3 séries · ×12'), findsOneWidget);

    // Reiniciar volta ao "Prepare-se".
    await tester.tap(find.text('Reiniciar'));
    await settle();
    await tester.tap(find.widgetWithText(FilledButton, 'Reiniciar').last);
    await settle();
    expect(find.text('PREPARE-SE!'), findsOneWidget);
    await tester.tap(find.byTooltip('Começar agora'));
    await settle();
    expect(find.text('Série 1 de 3'), findsOneWidget);

    // Última série do treino: vai para a conclusão.
    await tester.runAsync(() async {
      final link = (await repo.watchActive().first)!.entries.single.link;
      await repo.setTargets(link.id, sets: 1);
    });
    await settle();
    await tester.tap(find.byIcon(Icons.check));
    await settle();
    expect(find.text('Boa! Treino concluído!'), findsOneWidget);
    expect(find.text('Calorias (est.)'), findsOneWidget);
    // Em tela pequena o peso e a régua ficam abaixo da dobra.
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await settle();
    expect(find.text('IMC 20.0 · peso normal'), findsOneWidget);

    await tester.tap(find.text('Na medida'));
    await tester.enterText(find.widgetWithText(TextField, 'Peso (kg)'), '104');
    await settle();
    expect(find.text('IMC 26.0 · sobrepeso'), findsOneWidget);

    await tester.ensureVisible(find.text('Próximo'));
    await tester.tap(find.text('Próximo'));
    await settle();
    expect(find.text('Treino salvo'), findsOneWidget);
    expect(find.text('Resumo semanal'), findsOneWidget);
    await tester.runAsync(() async {
      final saved = (await repo.watchHistory().first).single;
      expect(saved.workout.effort, Effort.right);
      final metrics = await MetricsRepository(db).watchAll().first;
      expect(metrics.map((m) => m.weightKg), [80, 104]);
    });

    await tester.tap(find.text('Concluir'));
    await settle();
    expect(find.text('abrir'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
