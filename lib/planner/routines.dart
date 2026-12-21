/// Rotinas prontas por grupo ("Foco por grupo"): Dart puro e determinístico.
library;

import '../core/muscle_group.dart';
import 'planner.dart';

/// Grupos da tela inicial; alguns juntam vários grupos musculares.
enum FocusGroup {
  peito('Peito', [MuscleGroup.peito]),
  costas('Costas', [MuscleGroup.costas]),
  pernas('Pernas', [
    MuscleGroup.quadriceps,
    MuscleGroup.posteriores,
    MuscleGroup.gluteos,
    MuscleGroup.panturrilhas,
  ]),
  ombros('Ombros', [MuscleGroup.ombros]),
  bracos('Braços', [MuscleGroup.biceps, MuscleGroup.triceps]),
  abdomen('Abdômen', [MuscleGroup.abdomen]);

  const FocusGroup(this.label, this.muscles);

  final String label;
  final List<MuscleGroup> muscles;
}

enum RoutineLevel {
  iniciante('Iniciante', 4),
  intermediario('Intermediário', 6),
  avancado('Avançado', 8);

  const RoutineLevel(this.label, this.size);

  final String label;

  /// Número de exercícios da rotina completa.
  final int size;
}

class Routine {
  const Routine(this.focus, this.level, this.exerciseIds);

  final FocusGroup focus;
  final RoutineLevel level;
  final List<int> exerciseIds;

  String get title => '${focus.label} · ${level.label}';

  /// `false` quando o local não tem exercícios suficientes para o nível.
  bool get complete => exerciseIds.length >= level.size;
}

/// Uma rotina por nível com os exercícios de [focus] viáveis em [availableEquipment].
///
/// Cada nível é um prefixo da mesma ordem: compostos (com músculos secundários)
/// primeiro, alternando os grupos do foco (ex.: quadríceps, posteriores, glúteos…) e
/// evitando repetir a mesma combinação de secundários e equipamento; empates pelo id.
/// Sem exercícios suficientes, só o primeiro nível incompleto aparece (com o que há);
/// sem nenhum, a lista é vazia.
List<Routine> buildRoutines(
  FocusGroup focus,
  List<PlannerExercise> exercises,
  Set<int> availableEquipment,
) {
  final byGroup = {
    for (final g in focus.muscles)
      g: [
        for (final e in exercises)
          if (e.primary == g && isFeasible(e.equipment, availableEquipment)) e,
      ],
  };
  final maxSize = RoutineLevel.values.last.size;
  final chosen = <PlannerExercise>[];
  // Quantas vezes cada "variante" (secundários + equipamento) já entrou.
  final seen = <String, int>{};
  String variant(PlannerExercise e) =>
      '${(e.secondary.map((g) => g.index).toList()..sort()).join(',')}'
      '|${(e.equipment.toList()..sort()).join(',')}';

  var progressed = true;
  while (chosen.length < maxSize && progressed) {
    progressed = false;
    for (final g in focus.muscles) {
      if (chosen.length >= maxSize) break;
      final pool = byGroup[g]!;
      if (pool.isEmpty) continue;
      int rank(PlannerExercise a, PlannerExercise b) {
        final byCompound = (a.secondary.isEmpty ? 1 : 0).compareTo(
          b.secondary.isEmpty ? 1 : 0,
        );
        if (byCompound != 0) return byCompound;
        final byRepeat = (seen[variant(a)] ?? 0).compareTo(
          seen[variant(b)] ?? 0,
        );
        return byRepeat != 0 ? byRepeat : a.id.compareTo(b.id);
      }

      final next = pool.reduce((a, b) => rank(a, b) <= 0 ? a : b);
      pool.remove(next);
      chosen.add(next);
      seen.update(variant(next), (n) => n + 1, ifAbsent: () => 1);
      progressed = true;
    }
  }

  final ids = [for (final e in chosen) e.id];
  return [
    for (final (i, level) in RoutineLevel.values.indexed)
      if (ids.isNotEmpty &&
          (i == 0 || ids.length > RoutineLevel.values[i - 1].size))
        Routine(focus, level, ids.take(level.size).toList()),
  ];
}
