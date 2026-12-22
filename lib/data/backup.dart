import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show listEquals, setEquals;

import '../core/effort.dart';
import '../core/exercise_media.dart';
import '../core/format.dart';
import '../core/muscle_group.dart';
import '../core/tracking_mode.dart';
import 'database.dart';

/// Formato JSON único para seed inicial, backup e adição de treinos/exercícios:
///
/// ```json
/// {
///   "equipment": ["Barra Olímpica 20kg"],
///   "exercises": [{"name": "...", "primary": "peito", "secondary": ["triceps"],
///                  "equipment": ["Barra Olímpica 20kg"], "media": null, "mode": "reps",
///                  "archived": false}],
///   (media: caminho de arquivo ou asset empacotado, "asset:assets/exercises/x.webp")
///   "gyms": [{"name": "...", "lat": 0, "lng": 0, "radius": 100, "equipment": []}],
///   "workouts": [{"startedAt": "ISO-8601", "endedAt": "ISO-8601", "gym": "...", "effort": "right",
///                 "exercises": [{"exercise": "...", "sets": [{"weight": 20, "reps": 10, "at": "ISO-8601"},
///                                                            {"weight": 0, "seconds": 30, "at": "ISO-8601"}]}]}],
///   "metrics": [{"date": "ISO-8601", "weightKg": 80, "heightCm": 180, ...}]
/// }
/// ```
/// Todas as chaves são opcionais. Exercícios, equipamentos e locais casam por
/// nome; treinos, pela data de início; medições, pela data e pelos valores. A
/// importação só adiciona, salvo com `updateExisting` (ver [importBackup]).
class ImportResult {
  int equipment = 0, exercises = 0, gyms = 0, workouts = 0, metrics = 0;

  /// Exercícios e locais que já existiam com dados diferentes dos do arquivo:
  /// atualizados com `updateExisting`, mantidos como estavam sem ele.
  int different = 0;

  @override
  String toString() =>
      '$exercises exercícios, $equipment equipamentos, $gyms locais, '
      '$workouts treinos e $metrics medições adicionados';
}

List<T> _list<T>(Object? value) =>
    value == null ? const [] : (value as List).cast<T>();

/// Menor valor aceito onde zero não faz sentido.
const _positive = double.minPositive;

/// Número opcional; fora da faixa, [FormatException] citando [what].
double? _num(
  Object? value,
  String what, {
  double min = double.negativeInfinity,
  double max = double.maxFinite,
}) {
  final n = (value as num?)?.toDouble();
  if (n != null && !(n >= min && n <= max)) {
    throw FormatException('$what com valor inválido: $n');
  }
  return n;
}

/// O banco guarda datas em segundos: sem descartar a fração aqui, reimportar o
/// mesmo arquivo não reconheceria o que já está gravado.
DateTime _date(Object? value) {
  final date = DateTime.parse(value as String).toLocal();
  return DateTime.fromMillisecondsSinceEpoch(
    date.millisecondsSinceEpoch ~/ 1000 * 1000,
  );
}

/// Lança [FormatException] se o JSON não seguir o formato; nesse caso nada é gravado.
///
/// Com [updateExisting], exercícios e locais que já existem passam a ter os dados do
/// arquivo (o que o arquivo não informa fica como está). Sem ele, ficam como estão e
/// são só contados em [ImportResult.different].
Future<ImportResult> importBackup(
  AppDatabase db,
  String source, {
  bool updateExisting = false,
}) async {
  final result = ImportResult();
  try {
    final json = jsonDecode(source) as Map<String, dynamic>;
    await db.transaction(() async {
      final equipmentIds = {
        for (final e in await db.select(db.equipments).get()) e.name: e.id,
      };
      Future<int> equipmentId(String name) async =>
          equipmentIds[name] ??= await () async {
            result.equipment++;
            return db
                .into(db.equipments)
                .insert(EquipmentsCompanion.insert(name: name));
          }();

      for (final name in _list<String>(json['equipment'])) {
        await equipmentId(name);
      }

      Future<Set<int>> equipmentSet(Object? names) async => {
        for (final name in _list<String>(names)) await equipmentId(name),
      };

      final existingExercises = {
        for (final e in await db.select(db.exercises).get()) e.name: e,
      };
      final exerciseEquipment = <int, Set<int>>{};
      for (final l in await db.select(db.exerciseEquipments).get()) {
        exerciseEquipment
            .putIfAbsent(l.exerciseId, () => {})
            .add(l.equipmentId);
      }
      final exerciseIds = {
        for (final e in existingExercises.values) e.name: e.id,
      };
      Future<void> linkExercise(int id, Object? names) async {
        for (final e in await equipmentSet(names)) {
          await db
              .into(db.exerciseEquipments)
              .insert(
                ExerciseEquipmentsCompanion.insert(
                  exerciseId: id,
                  equipmentId: e,
                ),
              );
        }
      }

      for (final e in _list<Map<String, dynamic>>(json['exercises'])) {
        final name = e['name'] as String;
        final primary = MuscleGroup.tryParse(e['primary'] as String);
        if (primary == null) {
          throw FormatException('Grupo muscular inválido em "$name"');
        }
        final secondary = [
          for (final g in _list<String>(e['secondary']))
            ?MuscleGroup.tryParse(g),
        ];
        final media = usableMedia(e['media'] as String?);
        final mode = TrackingMode.tryParse(e['mode'] as String?);
        final archived = e['archived'] as bool? ?? false;

        if (exerciseIds[name] case final id?) {
          final old = existingExercises[name];
          if (old == null) continue; // repetido no próprio arquivo
          final updated = old.copyWith(
            primaryMuscle: primary,
            secondaryMuscles: e.containsKey('secondary') ? secondary : null,
            // Arquivo de mídia de outro aparelho não existe aqui: fica a atual.
            mediaPath: Value(media ?? old.mediaPath),
            trackingMode: mode,
            archived: archived,
          );
          final names = _list<String>(e['equipment']).toSet();
          final sameEquipment =
              !e.containsKey('equipment') ||
              setEquals(
                names.map((n) => equipmentIds[n]).toSet(),
                exerciseEquipment[id] ?? const <int>{},
              );
          if (sameEquipment &&
              listEquals(updated.secondaryMuscles, old.secondaryMuscles) &&
              updated.copyWith(secondaryMuscles: old.secondaryMuscles) == old) {
            continue;
          }
          result.different++;
          if (!updateExisting) continue;
          await db.update(db.exercises).replace(updated);
          if (sameEquipment) continue;
          await (db.delete(
            db.exerciseEquipments,
          )..where((t) => t.exerciseId.equals(id))).go();
          await linkExercise(id, e['equipment']);
          continue;
        }

        final id = await db
            .into(db.exercises)
            .insert(
              ExercisesCompanion.insert(
                name: name,
                primaryMuscle: primary,
                secondaryMuscles: Value(secondary),
                mediaPath: Value(media),
                trackingMode: Value.absentIfNull(mode),
                archived: Value(archived),
              ),
            );
        exerciseIds[name] = id;
        result.exercises++;
        await linkExercise(id, e['equipment']);
      }

      final existingGyms = {
        for (final g in await db.select(db.gyms).get()) g.name: g,
      };
      final gymEquipment = <int, Set<int>>{};
      for (final l in await db.select(db.gymEquipments).get()) {
        gymEquipment.putIfAbsent(l.gymId, () => {}).add(l.equipmentId);
      }
      final gymIds = {for (final g in existingGyms.values) g.name: g.id};
      Future<void> linkGym(int id, Object? names) async {
        for (final e in await equipmentSet(names)) {
          await db
              .into(db.gymEquipments)
              .insert(GymEquipmentsCompanion.insert(gymId: id, equipmentId: e));
        }
      }

      for (final g in _list<Map<String, dynamic>>(json['gyms'])) {
        final name = g['name'] as String;
        final lat = _num(g['lat'], 'Latitude de "$name"', min: -90, max: 90);
        final lng = _num(g['lng'], 'Longitude de "$name"', min: -180, max: 180);
        final radius = _num(g['radius'], 'Raio de "$name"', min: _positive);

        if (gymIds[name] case final id?) {
          final old = existingGyms[name];
          if (old == null) continue; // repetido no próprio arquivo
          final updated = old.copyWith(
            latitude: g.containsKey('lat') ? Value(lat) : const Value.absent(),
            longitude: g.containsKey('lng') ? Value(lng) : const Value.absent(),
            radiusM: radius,
          );
          final names = _list<String>(g['equipment']).toSet();
          final sameEquipment =
              !g.containsKey('equipment') ||
              setEquals(
                names.map((n) => equipmentIds[n]).toSet(),
                gymEquipment[id] ?? const <int>{},
              );
          if (sameEquipment && updated == old) continue;
          result.different++;
          if (!updateExisting) continue;
          await db.update(db.gyms).replace(updated);
          if (sameEquipment) continue;
          await (db.delete(
            db.gymEquipments,
          )..where((t) => t.gymId.equals(id))).go();
          await linkGym(id, g['equipment']);
          continue;
        }

        final id = await db
            .into(db.gyms)
            .insert(
              GymsCompanion.insert(
                name: name,
                latitude: Value(lat),
                longitude: Value(lng),
                radiusM: Value.absentIfNull(radius),
              ),
            );
        gymIds[name] = id;
        result.gyms++;
        await linkGym(id, g['equipment']);
      }

      final workoutStarts = {
        for (final w in await db.select(db.workouts).get()) w.startedAt,
      };
      for (final w in _list<Map<String, dynamic>>(json['workouts'])) {
        final startedAt = _date(w['startedAt']);
        if (!workoutStarts.add(startedAt)) continue;
        final endedAt = _date(w['endedAt'] ?? w['startedAt']);
        final workoutId = await db
            .into(db.workouts)
            .insert(
              WorkoutsCompanion.insert(
                startedAt: startedAt,
                // Treino importado é sempre histórico, nunca "ativo".
                // Fim antes do início (relógio do aparelho atrasado no meio do
                // treino) não invalida o backup: o treino fica sem duração.
                endedAt: Value(
                  endedAt.isBefore(startedAt) ? startedAt : endedAt,
                ),
                gymId: Value(gymIds[w['gym']]),
                effort: Value(Effort.tryParse(w['effort'] as String?)),
              ),
            );
        result.workouts++;
        var position = 0;
        for (final e in _list<Map<String, dynamic>>(w['exercises'])) {
          final exerciseId = exerciseIds[e['exercise']];
          if (exerciseId == null) {
            throw FormatException(
              'Treino referencia exercício desconhecido: "${e['exercise']}"',
            );
          }
          final linkId = await db
              .into(db.workoutExercises)
              .insert(
                WorkoutExercisesCompanion.insert(
                  workoutId: workoutId,
                  exerciseId: exerciseId,
                  position: position++,
                  done: const Value(true),
                ),
              );
          for (final s in _list<Map<String, dynamic>>(e['sets'])) {
            final what = 'Série de "${e['exercise']}"';
            final reps = _num(s['reps'], what, min: 1)?.toInt();
            final seconds = _num(s['seconds'], what, min: 1)?.toInt();
            if (reps == null && seconds == null) {
              throw FormatException('$what sem repetições nem tempo');
            }
            await db
                .into(db.workoutSets)
                .insert(
                  WorkoutSetsCompanion.insert(
                    workoutExerciseId: linkId,
                    weightKg: _num(s['weight'], what, min: 0)!,
                    reps: Value(reps),
                    durationSec: Value(seconds),
                    doneAt: s['at'] == null ? startedAt : _date(s['at']),
                  ),
                );
          }
        }
      }

      // Data e valores: duas medições no mesmo dia são duas medições.
      final metrics = {
        for (final m in await db.select(db.bodyMetrics).get())
          m.copyWith(id: 0),
      };
      for (final m in _list<Map<String, dynamic>>(json['metrics'])) {
        final date = _date(m['date']);
        double? value(String key) =>
            _num(m[key], 'Medição de ${formatDate(date)}', min: _positive);
        final metric = BodyMetric(
          id: 0,
          date: date,
          weightKg: value('weightKg'),
          heightCm: value('heightCm'),
          bodyFatPct: value('bodyFatPct'),
          chestCm: value('chestCm'),
          waistCm: value('waistCm'),
          hipCm: value('hipCm'),
          armCm: value('armCm'),
          thighCm: value('thighCm'),
        );
        if (!metrics.add(metric)) continue;
        await db
            .into(db.bodyMetrics)
            .insert(
              metric.toCompanion(true).copyWith(id: const Value.absent()),
            );
        result.metrics++;
      }
    });
  } on TypeError catch (e) {
    throw FormatException('Arquivo fora do formato esperado ($e)');
  }
  return result;
}

/// Aplica o catálogo empacotado de forma aditiva, numa transação: exercícios e
/// equipamentos novos entram via [importBackup]; os existentes (casados por nome)
/// só ganham a mídia do seed quando não têm nenhuma. Grupos e modo dos existentes
/// ficam como estão, pois não há como saber se o usuário os editou.
Future<ImportResult> applySeed(AppDatabase db, String source) =>
    db.transaction(() async {
      final result = await importBackup(db, source);
      final json = jsonDecode(source) as Map<String, dynamic>;
      for (final e in _list<Map<String, dynamic>>(json['exercises'])) {
        final media = usableMedia(e['media'] as String?);
        if (media == null) continue;
        await (db.update(db.exercises)..where(
              (t) => t.name.equals(e['name'] as String) & t.mediaPath.isNull(),
            ))
            .write(ExercisesCompanion(mediaPath: Value(media)));
      }
      return result;
    });

/// Backup completo (o treino ativo, se houver, fica de fora).
Future<String> exportBackup(AppDatabase db) async {
  final equipment = {
    for (final e in await db.select(db.equipments).get()) e.id: e.name,
  };
  final exercises = {
    for (final e in await db.select(db.exercises).get()) e.id: e,
  };
  final gyms = {for (final g in await db.select(db.gyms).get()) g.id: g};
  final exerciseLinks = await db.select(db.exerciseEquipments).get();
  final gymLinks = await db.select(db.gymEquipments).get();
  final workouts = await (db.select(
    db.workouts,
  )..where((t) => t.endedAt.isNotNull())).get();
  final workoutExercises = await (db.select(
    db.workoutExercises,
  )..orderBy([(t) => OrderingTerm.asc(t.position)])).get();
  final sets = await (db.select(
    db.workoutSets,
  )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
  final metrics = await db.select(db.bodyMetrics).get();

  String iso(DateTime d) => d.toUtc().toIso8601String();

  return const JsonEncoder.withIndent('  ').convert({
    'equipment': equipment.values.toList(),
    'exercises': [
      for (final e in exercises.values)
        {
          'name': e.name,
          'primary': e.primaryMuscle.name,
          'secondary': [for (final g in e.secondaryMuscles) g.name],
          'equipment': [
            for (final l in exerciseLinks)
              if (l.exerciseId == e.id) equipment[l.equipmentId],
          ],
          'media': e.mediaPath,
          'mode': e.trackingMode.name,
          'archived': ?(e.archived ? true : null),
        },
    ],
    'gyms': [
      for (final g in gyms.values)
        {
          'name': g.name,
          'lat': g.latitude,
          'lng': g.longitude,
          'radius': g.radiusM,
          'equipment': [
            for (final l in gymLinks)
              if (l.gymId == g.id) equipment[l.equipmentId],
          ],
        },
    ],
    'workouts': [
      for (final w in workouts)
        {
          'startedAt': iso(w.startedAt),
          'endedAt': iso(w.endedAt!),
          'gym': gyms[w.gymId]?.name,
          'effort': w.effort?.name,
          'exercises': [
            for (final we in workoutExercises)
              if (we.workoutId == w.id)
                {
                  'exercise': exercises[we.exerciseId]!.name,
                  'sets': [
                    for (final s in sets)
                      if (s.workoutExerciseId == we.id)
                        {
                          'weight': s.weightKg,
                          'reps': ?s.reps,
                          'seconds': ?s.durationSec,
                          'at': iso(s.doneAt),
                        },
                  ],
                },
          ],
        },
    ],
    'metrics': [
      for (final m in metrics)
        {
          'date': iso(m.date),
          'weightKg': m.weightKg,
          'heightCm': m.heightCm,
          'bodyFatPct': m.bodyFatPct,
          'chestCm': m.chestCm,
          'waistCm': m.waistCm,
          'hipCm': m.hipCm,
          'armCm': m.armCm,
          'thighCm': m.thighCm,
        },
    ],
  });
}
