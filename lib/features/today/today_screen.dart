import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/confirm.dart';
import '../../core/format.dart';
import '../../core/muscle_group.dart';
import '../../data/backup.dart';
import '../../data/repositories.dart';
import '../../planner/planner.dart';
import '../../planner/routines.dart';
import '../../providers.dart';
import '../workout/workout_overview_screen.dart';

class TodayScreen extends ConsumerWidget {
  const TodayScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeWorkoutProvider).value;
    final suggestion = ref.watch(suggestionProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Hoje'),
        actions: [
          PopupMenuButton<bool>(
            tooltip: 'Backup',
            onSelected: (export) =>
                export ? _export(context, ref) : _import(context, ref),
            itemBuilder: (_) => const [
              PopupMenuItem(value: true, child: Text('Exportar backup (JSON)')),
              PopupMenuItem(value: false, child: Text('Importar JSON')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          const Align(
            alignment: AlignmentDirectional.centerStart,
            child: _LocationChip(),
          ),
          const SizedBox(height: 8),
          if (active != null)
            Card(
              color: Theme.of(context).colorScheme.primaryContainer,
              child: ListTile(
                leading: const Icon(Icons.timer),
                title: const Text('Treino em andamento'),
                subtitle: Text(
                  'Iniciado às ${formatDateTime(active.workout.startedAt)} · '
                  '${active.totalSets} séries',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openOverview(context),
              ),
            ),
          suggestion.when(
            loading: () => const _Loading('Calculando o treino sugerido…'),
            error: (e, _) => Card(
              child: ListTile(
                title: Text('Não foi possível calcular a sugestão: $e'),
              ),
            ),
            data: (s) => s == null
                ? const _Loading('Detectando onde você está…')
                : _SuggestionCard(suggestion: s, canStart: active == null),
          ),
          if (active == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: OutlinedButton.icon(
                icon: const Icon(Icons.add),
                label: const Text('Treino livre'),
                onPressed: () => startWorkout(context, ref, const []),
              ),
            ),
          _FocusSection(canStart: active == null),
          if (suggestion.value case final s?) _BalanceCard(suggestion: s),
        ],
      ),
    );
  }

  Future<void> _export(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final json = await exportBackup(ref.read(dbProvider));
      final saved = await FilePicker.saveFile(
        fileName: 'gym-bud-backup.json',
        bytes: utf8.encode(json),
      );
      if (saved != null) {
        messenger.showSnackBar(const SnackBar(content: Text('Backup salvo.')));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Falha ao exportar: $e')));
    }
  }

  Future<void> _import(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      final path = picked.firstOrNull?.path;
      if (path == null) return;
      final db = ref.read(dbProvider);
      final source = await File(path).readAsString();
      final result = await importBackup(db, source);
      messenger.showSnackBar(SnackBar(content: Text('Importado: $result.')));
      if (result.different == 0 || !context.mounted) return;
      if (await confirm(
        context,
        title: 'Usar os dados do arquivo?',
        message:
            'Exercícios e locais que já existem no app, mas estão diferentes no '
            'arquivo: ${result.different}. Usar o arquivo substitui os dados '
            'deles no app.',
        action: 'Usar o arquivo',
        cancel: 'Manter os meus',
      )) {
        final updated = await importBackup(db, source, updateExisting: true);
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Exercícios e locais atualizados: ${updated.different}.',
            ),
          ),
        );
      }
    } on FormatException catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Arquivo inválido: ${e.message}')),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Falha ao importar: $e')));
    }
  }
}

/// Visão geral do treino em andamento ou, sem um, do plano em [exerciseIds].
void _openOverview(
  BuildContext context, [
  List<int> exerciseIds = const [],
  String? title,
  String kicker = 'TREINO',
]) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => WorkoutOverviewScreen(
      exerciseIds: exerciseIds,
      title: title,
      kicker: kicker,
    ),
  ),
);

/// `≈ 42 min · 6 exercícios` de um plano ainda não iniciado.
({int minutes, int count}) _planStats(
  Map<int, ExerciseInfo> byId,
  List<int> exerciseIds,
) {
  final modes = [
    for (final id in exerciseIds)
      if (byId[id] case final e?) e.exercise.trackingMode,
  ];
  return (
    minutes: (estimatePlan(modes).inSeconds / 60).ceil(),
    count: modes.length,
  );
}

String _exercises(int n) => '$n ${n == 1 ? 'exercício' : 'exercícios'}';

Map<int, ExerciseInfo> _catalog(WidgetRef ref) => {
  for (final e in ref.watch(exercisesProvider).value ?? const <ExerciseInfo>[])
    e.exercise.id: e,
};

class _Loading extends StatelessWidget {
  const _Loading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: const SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      title: Text(text),
    ),
  );
}

/// Local atual, compacto; tocar troca a academia (ou volta ao GPS).
class _LocationChip extends ConsumerWidget {
  const _LocationChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = ref.watch(locationProvider);
    final gyms = ref.watch(gymsProvider).value ?? const <GymInfo>[];
    final gymName = gyms
        .where((g) => g.gym.id == location.gymId)
        .firstOrNull
        ?.gym
        .name;
    final (icon, label) = switch (location.source) {
      LocationSource.locating => (Icons.gps_not_fixed, 'Localizando…'),
      LocationSource.gps => (Icons.gps_fixed, '${gymName ?? 'Local'} · GPS'),
      LocationSource.manual => (
        Icons.place,
        gymName ?? 'Sem equipamentos · peso corporal',
      ),
      LocationSource.unknown => (
        Icons.location_off,
        'Local desconhecido · peso corporal',
      ),
    };
    final scheme = Theme.of(context).colorScheme;
    return ActionChip(
      avatar: Icon(icon, size: 16, color: scheme.primary),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
          const Icon(Icons.expand_more, size: 16),
        ],
      ),
      tooltip: 'Trocar local',
      shape: const StadiumBorder(),
      onPressed: () => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheet) {
          final controller = ref.read(locationProvider.notifier);
          void choose(void Function() action) {
            action();
            Navigator.pop(sheet);
          }

          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final info in gyms)
                  ListTile(
                    leading: const Icon(Icons.place),
                    title: Text(info.gym.name),
                    subtitle: Text('${info.equipmentIds.length} equipamentos'),
                    onTap: () =>
                        choose(() => controller.selectManually(info.gym.id)),
                  ),
                ListTile(
                  leading: const Icon(Icons.accessibility_new),
                  title: const Text('Sem equipamentos'),
                  subtitle: const Text('Apenas exercícios de peso corporal'),
                  onTap: () => choose(() => controller.selectManually(null)),
                ),
                ListTile(
                  leading: const Icon(Icons.my_location),
                  title: const Text('Detectar por GPS'),
                  onTap: () => choose(controller.detect),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// "TREINO DO DIA": a sugestão do planejador, em destaque.
class _SuggestionCard extends ConsumerWidget {
  const _SuggestionCard({required this.suggestion, required this.canStart});

  final Suggestion suggestion;
  final bool canStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final on = scheme.onPrimaryContainer;
    final stats = _planStats(_catalog(ref), suggestion.exerciseIds);
    final explanation = switch (suggestion.strategy) {
      Strategy.ideal => 'Os grupos mais atrasados e descansados da semana.',
      Strategy.substituteExercises =>
        'Faltam equipamentos aqui para o plano ideal: os grupos do dia foram mantidos e os '
            'exercícios incompatíveis, substituídos.',
      Strategy.switchGroups =>
        'O ideal para hoje seria ${groupsLabel(suggestion.idealGroups)}, mas não há '
            'equipamento suficiente aqui. Trocar os grupos do dia preserva melhor o '
            'equilíbrio.',
      Strategy.none =>
        'Nenhum exercício viável agora: os grupos estão fatigados ou não há exercícios '
            'compatíveis com este local. Descanse ou escolha outro local.',
    };
    final title = groupsLabel(suggestion.groups);
    return Card(
      color: scheme.primaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 10,
          children: [
            Text(
              'TREINO DO DIA',
              style: theme.textTheme.labelMedium?.copyWith(
                color: on.withValues(alpha: 0.85),
                fontWeight: FontWeight.w700,
                letterSpacing: 1.5,
              ),
            ),
            if (title.isNotEmpty)
              Text(
                title,
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: on,
                  fontWeight: FontWeight.w700,
                ),
              ),
            if (stats.count > 0)
              Text(
                '≈ ${stats.minutes} min · ${_exercises(stats.count)} · '
                '${stats.count * defaultTargetSets} séries',
                style: theme.textTheme.bodyMedium?.copyWith(color: on),
              ),
            Text(
              explanation,
              style: theme.textTheme.bodySmall?.copyWith(
                color: on.withValues(alpha: 0.85),
              ),
            ),
            if (canStart && suggestion.exerciseIds.isNotEmpty)
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: on,
                    foregroundColor: scheme.primaryContainer,
                  ),
                  onPressed: () => _openOverview(
                    context,
                    suggestion.exerciseIds,
                    title,
                    'TREINO DO DIA',
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 6,
                    children: [Text('Ver treino'), Icon(Icons.chevron_right)],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// "Foco por grupo": um grupo por vez, com uma rotina por nível.
class _FocusSection extends ConsumerStatefulWidget {
  const _FocusSection({required this.canStart});

  final bool canStart;

  @override
  ConsumerState<_FocusSection> createState() => _FocusSectionState();
}

class _FocusSectionState extends ConsumerState<_FocusSection> {
  FocusGroup _focus = FocusGroup.peito;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final routines = ref.watch(focusRoutinesProvider(_focus));
    final byId = _catalog(ref);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text('Foco por grupo', style: theme.textTheme.titleMedium),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: 8,
              children: [
                for (final g in FocusGroup.values)
                  ChoiceChip(
                    label: Text(g.label),
                    selected: g == _focus,
                    showCheckmark: false,
                    shape: const StadiumBorder(),
                    onSelected: (_) => setState(() => _focus = g),
                  ),
              ],
            ),
          ),
          if (routines == null)
            const _Loading('Carregando exercícios…')
          else if (routines.isEmpty)
            Card(
              child: ListTile(
                title: Text(
                  'Nenhum exercício de ${_focus.label} viável neste local.',
                ),
              ),
            )
          else
            for (final r in routines)
              Card(
                margin: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  leading: Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(Icons.fitness_center, color: scheme.primary),
                  ),
                  title: Text(r.title),
                  subtitle: Text(_routineMeta(byId, r)),
                  trailing: const Icon(Icons.chevron_right),
                  enabled: widget.canStart,
                  onTap: () => _openOverview(
                    context,
                    r.exerciseIds,
                    r.title,
                    'FOCO POR GRUPO',
                  ),
                ),
              ),
        ],
      ),
    );
  }

  String _routineMeta(Map<int, ExerciseInfo> byId, Routine r) {
    final stats = _planStats(byId, r.exerciseIds);
    final meta = '≈ ${stats.minutes} min · ${_exercises(stats.count)}';
    return r.complete
        ? meta
        : '$meta (só ${r.exerciseIds.length} de ${r.level.size} viáveis aqui)';
  }
}

class _BalanceCard extends StatelessWidget {
  const _BalanceCard({required this.suggestion});

  final Suggestion suggestion;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Equilíbrio de volume', style: theme.textTheme.titleMedium),
            Text(
              'Meta semanal por grupo · 🔥 = ainda fatigado',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            for (final g in MuscleGroup.values)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    SizedBox(width: 104, child: Text(g.label)),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: 1 - (suggestion.deficit[g] ?? 1),
                        minHeight: 8,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    SizedBox(
                      width: 28,
                      child: Text(
                        (suggestion.fatigue[g] ?? 0) >= fatigueLimit
                            ? '🔥'
                            : '',
                        textAlign: TextAlign.end,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
