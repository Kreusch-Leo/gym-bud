import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gym_bud/data/database.dart';
import 'package:gym_bud/features/today/today_screen.dart';
import 'package:gym_bud/providers.dart';
import 'package:gym_bud/services/notification_service.dart';

/// Local fixo: o teste não tem GPS para detectar.
class _NoGps extends LocationController {
  @override
  LocationState build() => const LocationState(LocationSource.manual);
}

void main() {
  testWidgets('início: treino do dia e rotinas por grupo, em tela pequena', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final db = AppDatabase(
      executor: NativeDatabase.memory(),
      loadSeed: () => File('assets/seed/exercises.json').readAsString(),
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dbProvider.overrideWithValue(db),
          notificationsProvider.overrideWithValue(NotificationService()),
          locationProvider.overrideWith(_NoGps.new),
        ],
        child: MaterialApp(theme: ThemeData.dark(), home: const TodayScreen()),
      ),
    );
    await settle();

    expect(find.text('TREINO DO DIA'), findsOneWidget);
    expect(find.text('Sem equipamentos · peso corporal'), findsOneWidget);
    final list = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    );
    Future<void> pick(String group) async {
      final chip = find.widgetWithText(ChoiceChip, group);
      await tester.ensureVisible(chip);
      await tester.pump();
      await tester.tap(chip);
      await settle();
    }

    // Só peso corporal: 2 exercícios de costas → só o Iniciante, incompleto.
    await pick('Costas');
    await tester.scrollUntilVisible(
      find.text('Costas · Iniciante'),
      200,
      scrollable: list,
    );
    expect(find.text('Costas · Intermediário'), findsNothing);
    expect(find.textContaining('só 2 de 4 viáveis aqui'), findsOneWidget);

    // Pernas junta quadríceps, posteriores, glúteos e panturrilhas: os 3 níveis.
    await pick('Pernas');
    await tester.scrollUntilVisible(
      find.text('Pernas · Avançado'),
      200,
      scrollable: list,
    );
    expect(find.textContaining('8 exercícios'), findsOneWidget);
    expect(find.text('Equilíbrio de volume'), findsOneWidget);

    await tester.tap(find.text('Pernas · Avançado'));
    await settle();
    expect(find.text('FOCO POR GRUPO'), findsOneWidget);
    expect(find.text('Iniciar'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(db.close);
  });
}
