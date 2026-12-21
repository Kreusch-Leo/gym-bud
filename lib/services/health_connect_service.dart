import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:health/health.dart';

import '../data/database.dart';

/// Fronteira fina sobre o plugin `health`: existe para os testes poderem trocar o
/// Health Connect por um dublê.
abstract class HealthGateway {
  Future<bool> isAvailable();
  Future<bool> hasWritePermission();
  Future<bool> requestWritePermission();
  Future<bool> writeSession({
    required String clientRecordId,
    required double clientRecordVersion,
    required DateTime start,
    required DateTime end,
    required String title,
  });
}

class PluginHealthGateway implements HealthGateway {
  final _health = Health();
  static const _types = [HealthDataType.WORKOUT];
  static const _access = [HealthDataAccess.WRITE];

  @override
  Future<bool> isAvailable() async {
    await _health.configure();
    return _health.isHealthConnectAvailable();
  }

  @override
  Future<bool> hasWritePermission() async =>
      await _health.hasPermissions(_types, permissions: _access) ?? false;

  @override
  Future<bool> requestWritePermission() =>
      _health.requestAuthorization(_types, permissions: _access);

  @override
  Future<bool> writeSession({
    required String clientRecordId,
    required double clientRecordVersion,
    required DateTime start,
    required DateTime end,
    required String title,
  }) => _health.writeWorkoutData(
    activityType: HealthWorkoutActivityType.STRENGTH_TRAINING,
    start: start,
    end: end,
    title: title,
    clientRecordId: clientRecordId,
    clientRecordVersion: clientRecordVersion,
  );
}

/// Grava o treino finalizado no Health Connect (Android) como sessão de exercício,
/// para outros apps (o Manager) lerem. Toda falha é registrada e ignorada: finalizar
/// o treino nunca depende do Health Connect.
class HealthConnectService {
  HealthConnectService({HealthGateway? gateway, bool? isAndroid})
    : _gateway = gateway ?? PluginHealthGateway(),
      _isAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid);

  static const sessionTitle = 'Treino gym-bud';

  final HealthGateway _gateway;
  final bool _isAndroid;
  bool _declined = false;

  /// Id estável por treino: regravar o mesmo treino atualiza a sessão em vez de duplicar.
  static String clientRecordId(Workout w) => 'gym-bud-workout-${w.id}';

  /// A versão sobe quando o treino muda (o fim é o que muda ao refinalizar).
  static double clientRecordVersion(Workout w) =>
      w.endedAt!.millisecondsSinceEpoch.toDouble();

  /// [explain] mostra a justificativa em pt-BR e devolve se o usuário quer conceder;
  /// só é chamada quando a permissão ainda falta. Devolve `true` se a sessão foi gravada.
  Future<bool> recordWorkout(
    Workout workout, {
    required Future<bool> Function() explain,
  }) async {
    final end = workout.endedAt;
    if (!_isAndroid || end == null) return false;
    try {
      if (!await _gateway.isAvailable()) return false;
      if (!await _gateway.hasWritePermission()) {
        if (_declined) return false;
        if (!await explain() || !await _gateway.requestWritePermission()) {
          _declined = true;
          return false;
        }
      }
      return await _gateway.writeSession(
        clientRecordId: clientRecordId(workout),
        clientRecordVersion: clientRecordVersion(workout),
        start: workout.startedAt,
        end: end,
        title: sessionTitle,
      );
    } catch (e) {
      debugPrint('Health Connect indisponível: $e');
      return false;
    }
  }
}
