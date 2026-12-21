import 'package:flutter_test/flutter_test.dart';
import 'package:gym_bud/data/database.dart';
import 'package:gym_bud/services/health_connect_service.dart';

class _FakeGateway implements HealthGateway {
  _FakeGateway({
    this.available = true,
    this.granted = false,
    this.grantOnRequest = true,
    this.throwOnWrite = false,
  });

  bool available, granted, grantOnRequest, throwOnWrite;
  int requests = 0;
  final writes = <Map<String, Object>>[];

  @override
  Future<bool> isAvailable() async => available;
  @override
  Future<bool> hasWritePermission() async => granted;
  @override
  Future<bool> requestWritePermission() async {
    requests++;
    return granted = grantOnRequest;
  }

  @override
  Future<bool> writeSession({
    required String clientRecordId,
    required double clientRecordVersion,
    required DateTime start,
    required DateTime end,
    required String title,
  }) async {
    if (throwOnWrite) throw StateError('boom');
    writes.add({
      'id': clientRecordId,
      'version': clientRecordVersion,
      'start': start,
      'end': end,
      'title': title,
    });
    return true;
  }
}

Workout _workout({int id = 7, DateTime? endedAt}) => Workout(
  id: id,
  startedAt: DateTime(2026, 5, 1, 18),
  endedAt: endedAt ?? DateTime(2026, 5, 1, 19, 10),
);

void main() {
  Future<bool> yes() async => true;
  Future<bool> no() async => false;

  test(
    'mapeia o treino para a sessão: início, fim, título e id estável',
    () async {
      final gw = _FakeGateway(granted: true);
      final ok = await HealthConnectService(
        gateway: gw,
        isAndroid: true,
      ).recordWorkout(_workout(), explain: yes);
      expect(ok, isTrue);
      expect(gw.writes.single, {
        'id': 'gym-bud-workout-7',
        'version': DateTime(
          2026,
          5,
          1,
          19,
          10,
        ).millisecondsSinceEpoch.toDouble(),
        'start': DateTime(2026, 5, 1, 18),
        'end': DateTime(2026, 5, 1, 19, 10),
        'title': 'Treino gym-bud',
      });
    },
  );

  test(
    'refinalizar usa o mesmo id e uma versão maior (atualiza, não duplica)',
    () async {
      final gw = _FakeGateway(granted: true);
      final service = HealthConnectService(gateway: gw, isAndroid: true);
      await service.recordWorkout(_workout(), explain: yes);
      await service.recordWorkout(
        _workout(endedAt: DateTime(2026, 5, 1, 19, 30)),
        explain: yes,
      );
      expect(gw.writes.map((w) => w['id']).toSet(), {'gym-bud-workout-7'});
      expect(
        gw.writes[1]['version']! as double,
        greaterThan(gw.writes[0]['version']! as double),
      );
    },
  );

  test('fora do Android não faz nada', () async {
    final gw = _FakeGateway(granted: true);
    final ok = await HealthConnectService(
      gateway: gw,
      isAndroid: false,
    ).recordWorkout(_workout(), explain: yes);
    expect(ok, isFalse);
    expect(gw.writes, isEmpty);
  });

  test('Health Connect ausente: não grava nem pergunta', () async {
    final gw = _FakeGateway(available: false);
    var asked = false;
    final ok = await HealthConnectService(
      gateway: gw,
      isAndroid: true,
    ).recordWorkout(_workout(), explain: () async => asked = true);
    expect(ok, isFalse);
    expect(asked, isFalse);
    expect(gw.writes, isEmpty);
  });

  test('negado na justificativa: não grava e não insiste na sessão', () async {
    final gw = _FakeGateway();
    var asks = 0;
    final service = HealthConnectService(gateway: gw, isAndroid: true);
    Future<bool> decline() async {
      asks++;
      return false;
    }

    expect(await service.recordWorkout(_workout(), explain: decline), isFalse);
    expect(await service.recordWorkout(_workout(), explain: decline), isFalse);
    expect(asks, 1);
    expect(gw.requests, 0);
    expect(gw.writes, isEmpty);
  });

  test('negado no diálogo do sistema: não grava', () async {
    final gw = _FakeGateway(grantOnRequest: false);
    final ok = await HealthConnectService(
      gateway: gw,
      isAndroid: true,
    ).recordWorkout(_workout(), explain: yes);
    expect(ok, isFalse);
    expect(gw.requests, 1);
    expect(gw.writes, isEmpty);
  });

  test('permissão concedida depois da justificativa: grava', () async {
    final gw = _FakeGateway();
    final ok = await HealthConnectService(
      gateway: gw,
      isAndroid: true,
    ).recordWorkout(_workout(), explain: yes);
    expect(ok, isTrue);
    expect(gw.requests, 1);
  });

  test('erro do plugin é engolido', () async {
    final gw = _FakeGateway(granted: true, throwOnWrite: true);
    expect(
      await HealthConnectService(
        gateway: gw,
        isAndroid: true,
      ).recordWorkout(_workout(), explain: no),
      isFalse,
    );
  });

  test('treino sem fim não é gravado', () async {
    final gw = _FakeGateway(granted: true);
    final active = Workout(id: 1, startedAt: DateTime(2026, 5, 1));
    expect(
      await HealthConnectService(
        gateway: gw,
        isAndroid: true,
      ).recordWorkout(active, explain: yes),
      isFalse,
    );
  });
}
