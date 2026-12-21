import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/exercise_media.dart';
import '../../core/format.dart';
import '../../core/muscle_group.dart';
import '../../data/database.dart';
import '../../data/repositories.dart';
import '../../planner/planner.dart';
import '../../providers.dart';
import '../exercises/exercise_list.dart';
import 'active_workout_screen.dart';

/// Inicia (ou retoma) o treino no local atual e abre a tela de Treino Ativo. Um
/// treino novo abre no "Prepare-se", com o aviso de fim agendado.
Future<void> startWorkout(
  BuildContext context,
  WidgetRef ref,
  List<int> exerciseIds,
) async {
  final notifications = ref.read(notificationsProvider);
  final repo = ref.read(workoutRepoProvider);
  final id = await repo.start(
    gymId: ref.read(locationProvider).gymId,
    exerciseIds: exerciseIds,
  );
  await notifications.requestPermissions();
  await notifications.showWorkoutRunning(DateTime.now());
  if ((await repo.byId(id))?.restEndsAt case final endsAt?) {
    await notifications.scheduleRestEnd(endsAt);
  }
  if (context.mounted) _openActive(context);
}

void _openActive(BuildContext context) => Navigator.of(context)
    .push(MaterialPageRoute<void>(builder: (_) => const ActiveWorkoutScreen()));

/// Uma linha da lista: do treino em andamento ([entry]) ou do plano.
typedef _Item = ({
  Exercise exercise,
  String target,
  bool done,
  WorkoutEntry? entry,
});

/// Visão geral antes da execução: tempo estimado, quantidade de exercícios e a
/// rotina, que pode ser editada (reordenar, trocar, remover). Mostra o treino em
/// andamento, se houver ("Reiniciar" / "Continuar"); senão, o plano em
/// [exerciseIds], ainda não iniciado ("Iniciar").
class WorkoutOverviewScreen extends ConsumerStatefulWidget {
  const WorkoutOverviewScreen({
    super.key,
    this.exerciseIds = const [],
    this.title,
    this.kicker = 'TREINO',
  });

  final List<int> exerciseIds;

  /// Nome do plano; sem ele (e no treino em andamento), os grupos dos exercícios.
  final String? title;

  /// Rótulo acima do título, como "TREINO DO DIA".
  final String kicker;

  @override
  ConsumerState<WorkoutOverviewScreen> createState() =>
      _WorkoutOverviewScreenState();
}

class _WorkoutOverviewScreenState extends ConsumerState<WorkoutOverviewScreen> {
  /// O plano ainda não iniciado, editável aqui mesmo.
  late final List<int> _plan = [...widget.exerciseIds];
  bool _editing = false;

  WorkoutRepository get _repo => ref.read(workoutRepoProvider);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final active = ref.watch(activeWorkoutProvider).value;
    final List<_Item> items;
    final Duration estimate;
    if (active != null) {
      items = [
        for (final e in active.entries)
          (
            exercise: e.exercise,
            target:
                '${e.sets.length}/${e.link.targetSets} séries · '
                '${formatTarget(e.link.mode, reps: e.link.targetReps, seconds: e.link.targetSeconds)}'
                '${e.link.targetWeightKg > 0 ? ' · ${formatNumber(e.link.targetWeightKg)} kg' : ''}',
            done: e.link.done,
            entry: e,
          ),
      ];
      estimate = active.estimatedRemaining;
    } else {
      final byId = {
        for (final e
            in ref.watch(exercisesProvider).value ?? const <ExerciseInfo>[])
          e.exercise.id: e.exercise,
      };
      final plan = _plan.map((id) => byId[id]).nonNulls.toList();
      // Ainda sem metas: vale o padrão com que cada exercício entra no treino.
      items = [
        for (final e in plan)
          (
            exercise: e,
            target:
                '$defaultTargetSets séries · '
                '${formatTarget(e.trackingMode, reps: 12, seconds: 30)}',
            done: false,
            entry: null,
          ),
      ];
      estimate = estimatePlan(plan.map((e) => e.trackingMode));
    }
    final minutes = (estimate.inSeconds / 60).ceil();
    final count = items.length;
    final title = active == null && widget.title != null
        ? widget.title!
        : switch (groupsLabel(items.map((i) => i.exercise.primaryMuscle))) {
            '' => 'Treino livre',
            final groups => groups,
          };
    final onHeader = scheme.onPrimaryContainer;

    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: scheme.primaryContainer,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 20, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  BackButton(color: onHeader),
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 6,
                      children: [
                        Text(
                          active != null
                              ? 'TREINO EM ANDAMENTO'
                              : widget.kicker,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: onHeader.withValues(alpha: 0.85),
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.5,
                          ),
                        ),
                        Text(
                          title,
                          style: theme.textTheme.headlineMedium?.copyWith(
                            color: onHeader,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        DefaultTextStyle.merge(
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: onHeader,
                          ),
                          child: IconTheme.merge(
                            data: IconThemeData(color: onHeader, size: 18),
                            child: Wrap(
                              spacing: 18,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 6,
                                  children: [
                                    const Icon(Icons.schedule),
                                    Text(
                                      '≈ $minutes min'
                                      '${active != null ? ' restantes' : ''}',
                                    ),
                                  ],
                                ),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 6,
                                  children: [
                                    const Icon(Icons.fitness_center),
                                    Text(
                                      '$count ${count == 1 ? 'exercício' : 'exercícios'}',
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
          child: SizedBox(height: 56, child: _actions(active)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text('Exercícios', style: theme.textTheme.titleMedium),
              ),
              if (items.isNotEmpty)
                TextButton.icon(
                  icon: Icon(_editing ? Icons.check : Icons.edit, size: 18),
                  label: Text(_editing ? 'Concluir' : 'Editar'),
                  onPressed: () => setState(() => _editing = !_editing),
                ),
            ],
          ),
        ),
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Nenhum exercício ainda. Eles podem ser adicionados durante o treino.',
            ),
          ),
      ],
    );

    return Scaffold(
      body: ReorderableListView.builder(
        padding: const EdgeInsets.only(bottom: 16),
        header: header,
        buildDefaultDragHandles: false,
        itemCount: items.length,
        onReorderItem: (from, to) => _reorder(active, items, from, to),
        itemBuilder: (context, i) => _row(context, active, items, i),
      ),
    );
  }

  Widget _actions(WorkoutDetail? active) {
    if (active == null) {
      return FilledButton.icon(
        icon: const Icon(Icons.play_arrow),
        label: const Text('Iniciar'),
        onPressed: () => startWorkout(context, ref, _plan),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Expanded(
          child: FilledButton.tonal(
            onPressed: () => _restart(active),
            child: const Text('Reiniciar'),
          ),
        ),
        Expanded(
          child: FilledButton(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: () => _openActive(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Continuar'),
                Text(
                  '${_percent(active)}% concluído',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _row(
    BuildContext context,
    WorkoutDetail? active,
    List<_Item> items,
    int index,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final item = items[index];
    final entry = item.entry;
    final canSwap = entry == null || entry.sets.isEmpty;
    return Container(
      key: ValueKey(entry?.link.id ?? item.exercise.id),
      height: 68,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        spacing: 10,
        children: [
          if (_editing)
            ReorderableDragStartListener(
              index: index,
              child: SizedBox.square(
                dimension: 44,
                child: Icon(
                  Icons.drag_indicator,
                  color: scheme.onSurfaceVariant,
                  semanticLabel: 'Arrastar para reordenar',
                ),
              ),
            )
          else
            SizedBox(
              width: 28,
              child: Text(
                '${index + 1}',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox.square(
              dimension: 48,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: scheme.surfaceContainerHigh,
                    child: ExerciseMedia(
                      item.exercise.mediaPath,
                      fit: BoxFit.cover,
                    ),
                  ),
                  if (item.done)
                    ColoredBox(
                      color: scheme.primaryContainer.withValues(alpha: 0.8),
                      child: Icon(
                        Icons.check,
                        color: scheme.onPrimaryContainer,
                        semanticLabel: 'Concluído',
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 3,
              children: [
                Text(
                  item.exercise.name,
                  style: theme.textTheme.titleSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  item.target,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (_editing) ...[
            IconButton(
              icon: const Icon(Icons.swap_horiz),
              tooltip: canSwap
                  ? 'Trocar exercício'
                  : 'Trocar exercício (já tem séries)',
              onPressed: canSwap ? () => _swap(active, items, index) : null,
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Remover',
              onPressed: () => _remove(index, entry),
            ),
          ],
        ],
      ),
    );
  }

  // --- Edição -----------------------------------------------------------------

  Future<void> _reorder(
    WorkoutDetail? active,
    List<_Item> items,
    int from,
    int to,
  ) async {
    if (active == null) {
      setState(() => _plan.insert(to, _plan.removeAt(from)));
      return;
    }
    final ids = [for (final i in items) i.entry!.link.id];
    ids.insert(to, ids.removeAt(from));
    await _repo.reorderExercises(active.workout.id, ids);
  }

  /// Troca por outro exercício do mesmo grupo principal, viável no local atual e
  /// que ainda não está no treino.
  Future<void> _swap(
    WorkoutDetail? active,
    List<_Item> items,
    int index,
  ) async {
    final current = items[index];
    final inUse = {for (final i in items) i.exercise.id};
    final available = ref.read(availableEquipmentProvider);
    final picked = await pickExercise(
      context,
      title: 'Trocar ${current.exercise.name}',
      where: (info) =>
          info.exercise.primaryMuscle == current.exercise.primaryMuscle &&
          !inUse.contains(info.exercise.id) &&
          isFeasible(info.equipmentIds, available),
    );
    if (picked == null) return;
    if (current.entry case final entry?) {
      await _repo.replaceExercise(entry.link.id, picked.exercise.id);
    } else if (mounted) {
      setState(() => _plan[index] = picked.exercise.id);
    }
  }

  Future<void> _remove(int index, WorkoutEntry? entry) async {
    if (entry == null) {
      setState(() => _plan.removeAt(index));
      return;
    }
    if (entry.sets.isNotEmpty &&
        !await _confirm(
          'Remover ${entry.exercise.name}?',
          'As ${entry.sets.length} séries registradas serão apagadas.',
          'Remover',
        )) {
      return;
    }
    await _repo.removeExercise(entry.link.id);
  }

  int _percent(WorkoutDetail detail) => detail.targetSets == 0
      ? 0
      : (100 * detail.totalSets / detail.targetSets).round().clamp(0, 100);

  /// Volta o treino ao começo (e ao "Prepare-se"); só pede confirmação se há
  /// séries a perder.
  Future<void> _restart(WorkoutDetail detail) async {
    if (detail.totalSets > 0 &&
        !await _confirm(
          'Reiniciar treino?',
          'As ${detail.totalSets} séries registradas serão apagadas e o tempo volta a zero.',
          'Reiniciar',
        )) {
      return;
    }
    final notifications = ref.read(notificationsProvider);
    await _repo.restart(detail.workout.id);
    await notifications.cancelRestEnd();
    await notifications.showWorkoutRunning(DateTime.now());
    if ((await _repo.byId(detail.workout.id))?.restEndsAt case final endsAt?) {
      await notifications.scheduleRestEnd(endsAt);
    }
    if (mounted) _openActive(context);
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
}
