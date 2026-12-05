import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/data/cash_register_repository.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'cash_stale_view_fakes.dart';

// ПРОИСШЕСТВИЕ 05.12.2026, ~09:27 по Бишкеку. У «Ибн Сина» ещё не было кассы.
// Новый супер-админ нажал «Открыть смену» (остаток 0) и получил «Кассу
// завести не удалось.». На сервере касса при этом БЫЛА заведена его же
// транзакцией (03:26:56Z, open_shift_id null), а смена — не открыта.
//
// Причина — в том, как Firebase JS SDK (web) читает документ «с сервера»:
// при живой подписке на тот же документ (экран кассы держит её всегда,
// `watchRegister`) чтение отдаёт ВИД ПОДПИСКИ, а транзакция этот вид не
// обновляет — он узнаёт о записи, только когда сервер пришлёт изменение.
// `ensureRegister` после своей транзакции перечитывал кассу «с сервера»,
// получал «документа нет» и принимал его за правду. Подробно — в
// `cash_stale_view_fakes.dart`.
//
// Держим тестами: первое открытие смены при живой подписке; гонка с другим
// местом (касса уже есть — своя транзакция не пишет, журнал «Заведена» не
// пишется); усыновление открытой сегодня смены старой схемы; отказ правил
// в усыновлении → пустая касса; нет связи → прежний текст; деньги
// (`lockForMoney`) после заведения кассы — замок ЭТОЙ смены, а не «без
// смены»; касса сразу после первого открытия, пока подписка экрана ещё
// говорит «кассы нет» (пакет «смена + замок» её вид не трогает).

const _clinic = 'c1';
const _regPath = 'cash_registers/c1__main';

/// Журнал изменений в памяти.
class _Audit {
  final entries =
      <({String entity, String action, String? entityId, String? summary})>[];

  Future<void> call({
    required String module,
    required String entity,
    String? entityId,
    required String action,
    String? summary,
    Map<String, dynamic>? changes,
    String? clinicId,
  }) async {
    entries.add((
      entity: entity,
      action: action,
      entityId: entityId,
      summary: summary,
    ));
  }

  List<({String entity, String action, String? entityId, String? summary})> of(
    String entity,
  ) => entries.where((e) => e.entity == entity).toList();
}

void main() {
  late StaleViewFirestore fs;
  late _Audit audit;
  late CashRegisterRepository repo;
  StreamSubscription<RegisterSnapshot>? screen;

  setUp(() {
    ClinicScope.current = _clinic;
    fs = StaleViewFirestore();
    audit = _Audit();
    repo = CashRegisterRepository(fs, uid: () => 'u-admin', audit: audit.call);
  });

  tearDown(() async {
    await screen?.cancel();
    screen = null;
    ClinicScope.clear();
  });

  /// Экран «Касса» открыт: живая подписка на документ кассы — та же, что
  /// держит `cashRegisterProvider`.
  Future<void> openCashScreen() async {
    screen = repo.watchRegister().listen((_) {});
    await Future<void>.delayed(Duration.zero);
    expect(fs.hasView(_regPath), isTrue, reason: 'подписка экрана не встала');
  }

  /// Открытая смена старой схемы (без кассы) за сегодня.
  void legacyShift(String id) {
    fs.server['cash_shifts/$id'] = <String, dynamic>{
      'clinic_id': _clinic,
      'day': localTodayIso(),
      'opening_amount': 3000,
      'status': kShiftOpen,
      'opened_by': 'u-cashier',
      'opened_at': StaleViewFirestore.serverNow,
    };
  }

  Matcher paymentError(Object message) => throwsA(
    isA<PaymentException>().having((e) => e.message, 'message', message),
  );

  test('registerAsWritten: серверная метка не выдаётся за момент записи', () {
    // Любая метка — хоть настоящее время: момент записи знает только
    // сервер, и до его ответа он неизвестен (null), а не «сейчас».
    final st = Timestamp.fromDate(DateTime.utc(2026, 12, 5, 9, 27));
    final reg = registerAsWritten(
      'c1__main',
      buildRegisterCreateDoc(
        clinicId: _clinic,
        openShiftId: 's-old',
        by: 'u-admin',
        serverTime: st,
      ),
      serverTime: st,
    );
    expect(reg.id, 'c1__main');
    expect(reg.clinicId, _clinic);
    expect(reg.openShiftId, 's-old');
    expect(reg.updatedBy, 'u-admin');
    expect(reg.updatedAt, isNull);
    expect(reg.lastCounted, isNull);
  });

  group('посылка: подделка ведёт себя как JS SDK', () {
    test('после транзакции чтение «с сервера» при живой подписке отдаёт её '
        'вид («документа нет»), пока сервер не пришлёт изменение', () async {
      await openCashScreen();
      final ref = fs.collection('cash_registers').doc('c1__main');
      await fs.runTransaction<void>((tx) async {
        tx.set(ref, <String, dynamic>{'clinic_id': _clinic});
      });
      expect(fs.server[_regPath], isNotNull);
      const server = GetOptions(source: Source.server);
      expect((await ref.get(server)).exists, isFalse);
      fs.deliverWatch();
      expect((await ref.get(server)).exists, isTrue);
    });

    test('пакет ложится на вид, а не копирует сервер: update к документу, '
        'которого у подписки «нет», в вид не попадает до watch-потока; set '
        '— сразу', () async {
      // Настоящий SDK (проба на эмуляторе с задержанным watch, 05.12.2026):
      // после пакета «смена + замок» к кассе, заведённой транзакцией,
      // подписка на кассу не получила НИ ОДНОГО события до watch — update
      // с условием «документ существует» на вид «документа нет» не ложится.
      await openCashScreen();
      final reg = fs.collection('cash_registers').doc('c1__main');
      final shiftRef = fs.collection('cash_shifts').doc('s-new');
      final shiftScreen = shiftRef.snapshots().listen((_) {});
      await Future<void>.delayed(Duration.zero);
      await fs.runTransaction<void>((tx) async {
        tx.set(reg, <String, dynamic>{
          'clinic_id': _clinic,
          'name': kMainRegisterName,
          'open_shift_id': null,
        });
      });
      await (fs.batch()
            ..set(shiftRef, <String, dynamic>{
              'clinic_id': _clinic,
              'status': kShiftOpen,
            })
            ..update(reg, <String, dynamic>{'open_shift_id': 's-new'}))
          .commit();

      const server = GetOptions(source: Source.server);
      expect(fs.server[_regPath]!['open_shift_id'], 's-new');
      expect(
        (await reg.get(server)).exists,
        isFalse,
        reason: 'update не ложится на вид «документа нет»',
      );
      expect(
        (await shiftRef.get(server)).exists,
        isTrue,
        reason: 'set виден подписке сразу',
      );

      // Вид есть, но отстал: другое место переписало кассу транзакцией.
      // Пакет дописывает свои поля к ВИДУ — чужая правка в нём не
      // появляется, пока её не принесёт watch.
      fs.deliverWatch();
      await fs.runTransaction<void>((tx) async {
        tx.set(reg, <String, dynamic>{
          ...fs.server[_regPath]!,
          'name': 'Касса 2',
        });
      });
      await (fs.batch()..update(reg, <String, dynamic>{'open_shift_id': null}))
          .commit();
      final seen = (await reg.get(server)).data()!;
      expect(seen['open_shift_id'], isNull);
      expect(seen['name'], kMainRegisterName);
      fs.deliverWatch();
      expect((await reg.get(server)).data()!['name'], 'Касса 2');
      await shiftScreen.cancel();
    });
  });

  group('первое открытие смены (05.12.2026)', () {
    test('кассы нет, экран кассы открыт: «Открыть смену» с остатком 0 '
        'заводит кассу и открывает смену', () async {
      await openCashScreen();

      final shift = await repo.openShift(opening: 0);

      expect(shift.isOpen, isTrue);
      expect(shift.registerId, 'c1__main');
      expect(shift.openingAmount, 0);
      final reg = fs.server[_regPath]!;
      expect(reg['clinic_id'], _clinic);
      expect(reg['open_shift_id'], shift.id);
      expect(fs.server['cash_shifts/${shift.id}']!['status'], kShiftOpen);
      // Касса заведена ОДИН раз — этой операцией.
      expect(fs.txWrites, <String>[_regPath]);
      final created = audit.of('cash_register').single;
      expect(created.action, 'create');
      expect(created.summary, 'Заведена касса «$kMainRegisterName»');
      expect(audit.of('cash_shift').single.action, 'shift_open');
    });

    test('сразу после первого открытия, пока подписка экрана ещё говорит '
        '«кассы нет» (пакет «смена + замок» её вид не трогает): касса '
        'отдаётся с замком новой смены, повторно не пишется, журнал «Заведена '
        'касса» не повторяется', () async {
      await openCashScreen();
      final shift = await repo.openShift(opening: 0);
      // Посылка — как у настоящего SDK: вид подписки ещё не догнал сервер.
      expect(
        (await fs.collection('cash_registers').doc('c1__main').get()).exists,
        isFalse,
      );

      final reg = await repo.ensureRegister();

      expect(reg.openShiftId, shift.id);
      expect(fs.txWrites, <String>[_regPath]);
      expect(audit.of('cash_register'), hasLength(1));
      final seen = await repo.openCash(fromServer: true, known: reg);
      expect(seen.registerExists, isTrue);
      expect(seen.shift?.id, shift.id);
    });

    test(
      'ensureRegister отдаёт кассу такой, какой её записал: без '
      'серверной метки времени (её знает только сервер), с автором',
      () async {
        await openCashScreen();

        final reg = await repo.ensureRegister();

        expect(reg.id, 'c1__main');
        expect(reg.clinicId, _clinic);
        expect(reg.name, kMainRegisterName);
        expect(reg.openShiftId, isNull);
        expect(reg.lastCounted, isNull, reason: 'пересчёта ещё не было');
        expect(reg.updatedBy, 'u-admin');
        // Не время устройства и не «сейчас»: момент записи неизвестен.
        expect(reg.updatedAt, isNull);
        // Подписка экрана догонит сервер сама — касса там та же.
        fs.deliverWatch();
        expect(fs.server[_regPath]!['open_shift_id'], isNull);
      },
    );

    test('гонка: кассу в ту же секунду завело другое место — своя '
        'транзакция не пишет, «Заведена касса» в журнал не идёт, смена '
        'открывается', () async {
      await openCashScreen();
      fs.beforeTransaction = () {
        fs.server[_regPath] ??= <String, dynamic>{
          'clinic_id': _clinic,
          'name': kMainRegisterName,
          'open_shift_id': null,
          'updated_by': 'u-other',
          'updated_at': StaleViewFirestore.serverNow,
        };
      };

      final reg = await repo.ensureRegister();
      // Такой, какой её прочитала транзакция, — с чужим автором.
      expect(reg.updatedBy, 'u-other');
      expect(reg.updatedAt, StaleViewFirestore.serverNow.toDate());
      expect(fs.txWrites, isEmpty);
      expect(audit.of('cash_register'), isEmpty);

      final shift = await repo.openShift(opening: 0);
      expect(fs.server[_regPath]!['open_shift_id'], shift.id);
      expect(fs.txWrites, isEmpty);
      expect(audit.of('cash_register'), isEmpty);
    });
  });

  group('усыновление открытой сегодня смены старой схемы', () {
    test('касса заводится, держа эту смену; журнал так и говорит', () async {
      legacyShift('s-old');
      await openCashScreen();

      final reg = await repo.ensureRegister();

      expect(reg.openShiftId, 's-old');
      expect(reg.updatedAt, isNull);
      expect(fs.server[_regPath]!['open_shift_id'], 's-old');
      expect(
        audit.of('cash_register').single.summary,
        'Заведена касса «$kMainRegisterName» · открытая смена принята кассой',
      );
    });

    test('деньги: lockForMoney заводит кассу и отдаёт замок ЭТОЙ смены — '
        'не «Смена не открыта» и не исключение «без смены»', () async {
      legacyShift('s-old');
      await openCashScreen();

      final lock = await repo.lockForMoney();
      expect(lock.isOverride, isFalse);
      expect(lock.shiftId, 's-old');
      expect(lock.registerId, 'c1__main');

      // Вторая оплата — подписка экрана всё ещё не догнала сервер: касса
      // уже есть, вторая транзакция её не пишет, журнал — один раз.
      final again = await repo.lockForMoney(
        overrideReason: 'проверка: причина исключения не нужна',
      );
      expect(again.isOverride, isFalse);
      expect(again.shiftId, 's-old');
      expect(fs.txWrites, <String>[_regPath]);
      expect(audit.of('cash_register'), hasLength(1));
    });

    test('правила отказали в усыновлении (смену успели закрыть) — касса '
        'заводится пустой, журнал не говорит «принята»', () async {
      legacyShift('s-old');
      await openCashScreen();
      fs.onTxCommit = (writes) {
        final w = writes[_regPath];
        if (w != null && w['open_shift_id'] != null) {
          // Кассир закрыл смену на другом месте: registerAdopts — отказ.
          fs.server['cash_shifts/s-old']!['status'] = kShiftClosed;
          return StaleViewFirestore.permissionDenied();
        }
        return null;
      };

      final reg = await repo.ensureRegister();

      expect(reg.openShiftId, isNull);
      expect(fs.server[_regPath]!['open_shift_id'], isNull);
      expect(
        audit.of('cash_register').single.summary,
        'Заведена касса «$kMainRegisterName»',
      );
    });

    test('отказ в усыновлении на деньгах — честное «Смена не открыта», а не '
        'выдуманный замок', () async {
      legacyShift('s-old');
      await openCashScreen();
      fs.onTxCommit = (writes) {
        final w = writes[_regPath];
        if (w != null && w['open_shift_id'] != null) {
          fs.server['cash_shifts/s-old']!['status'] = kShiftClosed;
          return StaleViewFirestore.permissionDenied();
        }
        return null;
      };

      await expectLater(repo.lockForMoney(), paymentError(kNoShiftMessage));
      expect(fs.server[_regPath]!['open_shift_id'], isNull);
    });
  });

  group('отказ платной записи у стойки сразу после заведения кассы', () {
    test('касса, которую эта же запись только что завела, не «пропадает» в '
        'отставшей подписке: причина отказа — «Касса закрыта», а не «касса '
        'ещё не заведена»', () async {
      legacyShift('s-old');
      await openCashScreen();
      final reg = await repo.ensureRegister();
      expect(reg.openShiftId, 's-old');
      // Пока шла запись приёма, кассир закрыл смену — правила отказали.
      fs.server['cash_shifts/s-old']!['status'] = kShiftClosed;

      final seen = await repo.openCash(fromServer: true, known: reg);

      expect(seen.registerExists, isTrue);
      expect(seen.register!.openShiftId, 's-old');
      expect(seen.shift, isNull, reason: 'смена по замку закрыта');
      expect(visitCashRefusal(seen).failure, VisitFailure.cashClosed);
    });

    test('без кассы, заведённой этой операцией, «кассы нет» остаётся '
        'ответом — ничего не выдумываем', () async {
      await openCashScreen();
      final seen = await repo.openCash(fromServer: true);
      expect(seen.registerExists, isFalse);
      expect(visitCashRefusal(seen).failure, VisitFailure.cashNotSetUp);
    });

    test('сторож: запись приёма передаёт заведённую кассу в чтение причины '
        'отказа', () {
      final src = File(
        'lib/features/visits/data/visit_repository.dart',
      ).readAsStringSync();
      expect(src, contains('ensured = await _setUpRegister();'));
      expect(
        RegExp(r'_cashAfterRefusal\(ensured\)').allMatches(src).length,
        2,
        reason: 'оба отказа платной записи',
      );
      expect(src, isNot(contains('_cashAfterRefusal()')));
      expect(
        src,
        contains('_registers.openCash(fromServer: true, known: known)'),
      );
      expect(src, contains('return await _registers.ensureRegister();'));
    });
  });

  group('нет связи', () {
    const offlineText =
        'Касса ещё не заведена в системе, а связи с сервером нет. Первая '
        'операция с кассой требует связи — проверьте интернет и повторите.';

    test('чтение кассы — прежний текст «Касса ещё не заведена…»', () async {
      fs.offline = true;
      await expectLater(repo.ensureRegister(), paymentError(offlineText));
      expect(fs.txWrites, isEmpty);
      expect(audit.entries, isEmpty);
    });

    test(
      'связь оборвалась на транзакции — тот же текст, журнал не пишется',
      () async {
        fs.txUnavailable = true;
        await expectLater(repo.ensureRegister(), paymentError(offlineText));
        expect(fs.server[_regPath], isNull);
        expect(audit.entries, isEmpty);
      },
    );
  });
}
