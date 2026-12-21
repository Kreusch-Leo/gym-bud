import 'package:flutter_test/flutter_test.dart';
import 'package:gym_bud/core/muscle_group.dart';
import 'package:gym_bud/planner/planner.dart';
import 'package:gym_bud/planner/routines.dart';

const barbell = 1;
const machine = 2;

/// Por grupo: 4 compostos com barra, 3 isolados com máquina e 2 de peso corporal.
final catalog = [
  for (final g in MuscleGroup.values)
    for (var i = 0; i < 9; i++)
      PlannerExercise(
        id: g.index * 100 + i,
        primary: g,
        secondary: i < 4
            ? [MuscleGroup.values[(g.index + 1 + i % 2) % 10]]
            : const [],
        equipment: i < 4
            ? const {barbell}
            : i < 7
            ? const {machine}
            : const {},
      ),
];

void main() {
  test('três níveis com 4, 6 e 8 exercícios do grupo, compostos primeiro', () {
    final routines = buildRoutines(FocusGroup.peito, catalog, {
      barbell,
      machine,
    });
    expect(routines.map((r) => r.level), RoutineLevel.values);
    expect(routines.map((r) => r.exerciseIds.length), [4, 6, 8]);
    expect(routines.map((r) => r.title).first, 'Peito · Iniciante');
    expect(routines.every((r) => r.complete), isTrue);
    final byId = {for (final e in catalog) e.id: e};
    final advanced = routines.last.exerciseIds.map((id) => byId[id]!);
    expect(advanced.every((e) => e.primary == MuscleGroup.peito), isTrue);
    expect(
      advanced.take(4).every((e) => e.secondary.isNotEmpty),
      isTrue,
      reason: 'compostos antes dos isolados',
    );
    // Cada nível é a mesma rotina, mais longa.
    expect(routines[1].exerciseIds.take(4), routines[0].exerciseIds);
  });

  test('grupos compostos alternam os subgrupos', () {
    final pernas = buildRoutines(FocusGroup.pernas, catalog, {barbell})
        .first
        .exerciseIds
        .map((id) => catalog.firstWhere((e) => e.id == id).primary);
    expect(pernas, [
      MuscleGroup.quadriceps,
      MuscleGroup.posteriores,
      MuscleGroup.gluteos,
      MuscleGroup.panturrilhas,
    ]);
    final bracos = buildRoutines(FocusGroup.bracos, catalog, {barbell})[1];
    expect(
      bracos.exerciseIds.map(
        (id) => catalog.firstWhere((e) => e.id == id).primary,
      ),
      [
        MuscleGroup.biceps,
        MuscleGroup.triceps,
        MuscleGroup.biceps,
        MuscleGroup.triceps,
        MuscleGroup.biceps,
        MuscleGroup.triceps,
      ],
    );
  });

  test('só exercícios viáveis no local; nível sem exercícios suficientes', () {
    // Peso corporal: 2 de peito → só o Iniciante, incompleto.
    final bodyweight = buildRoutines(FocusGroup.peito, catalog, const {});
    expect(bodyweight, hasLength(1));
    expect(bodyweight.single.level, RoutineLevel.iniciante);
    expect(bodyweight.single.exerciseIds, [7, 8]);
    expect(bodyweight.single.complete, isFalse);

    // Com máquina: 5 → Iniciante completo e Intermediário com 5; Avançado some.
    final withMachine = buildRoutines(FocusGroup.peito, catalog, {machine});
    expect(withMachine.map((r) => r.exerciseIds.length), [4, 5]);
    expect(withMachine.last.complete, isFalse);
    expect(
      withMachine.last.exerciseIds,
      everyElement(isNot(anyOf(0, 1, 2, 3))),
      reason: 'compostos com barra não são viáveis',
    );

    expect(buildRoutines(FocusGroup.peito, const [], {barbell}), isEmpty);
  });

  test('determinístico: mesma entrada, mesma rotina, em qualquer ordem', () {
    final a = buildRoutines(FocusGroup.costas, catalog, {barbell, machine});
    final b = buildRoutines(FocusGroup.costas, catalog.reversed.toList(), {
      barbell,
      machine,
    });
    expect(
      [for (final r in b) r.exerciseIds],
      [for (final r in a) r.exerciseIds],
    );
  });
}
