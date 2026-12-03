import 'dart:io';

import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/payments/application/cash_availability.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cadmir/features/reception/presentation/reception_cash_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель U, волна 5, RV-CASHIER-1. Без связи подписка Firestore не
// падает ошибкой — она отдаёт кэш. Вчерашняя «закрытая» касса из кэша
// показывалась как «Касса закрыта · Откройте смену в кассе» без оговорки,
// хотя на другом компьютере смену уже открыли, — и регистратора отправляли
// открывать её второй раз. Деньги в этом состоянии НЕ разрешаем (слой
// данных всё равно читает замок из того же кэша и откажет), меняется
// только текст.

const _closedReg = CashRegister(id: 'c1__main', clinicId: 'c1');

CashAvailability _resolve({
  CashRegister? register = _closedReg,
  bool registerFromCache = false,
  bool shiftFromCache = false,
  bool canOverride = false,
  CashShift? shift,
}) => resolveCashAvailability(
  moduleOn: true,
  signedIn: true,
  canRead: true,
  canOverride: canOverride,
  registerLoaded: true,
  register: register,
  registerFromCache: registerFromCache,
  shiftLoaded: true,
  shift: shift,
  shiftFromCache: shiftFromCache,
);

void main() {
  group('закрыта по кэшу — сказано, что связи нет', () {
    test('сценарий находки: касса из кэша без замка', () {
      final a = _resolve(registerFromCache: true);
      expect(a.status, CashStatus.closed);
      expect(a.fromCache, isTrue);
      expect(a.explanation, startsWith(kCashClosedFromCache));
      // Деньги не разрешаем: репозиторий откажет из того же кэша.
      expect(a.blocksMoney, isTrue);
      expect(a.canTakeMoney, isFalse);
      expect(paymentGate(a), ReceptionCashGate.blocked);
    });

    test('кассы нет, смена старой схемы из кэша — тоже «нет связи»', () {
      final a = _resolve(register: null, shiftFromCache: true);
      expect(a.status, CashStatus.closed);
      expect(a.fromCache, isTrue);
      expect(a.explanation, contains('Нет связи с сервером'));
    });

    test('с правом исключения — та же оговорка', () {
      final a = _resolve(registerFromCache: true, canOverride: true);
      expect(a.status, CashStatus.closedWithOverride);
      expect(a.explanation, startsWith(kCashClosedFromCache));
      expect(a.requiresOverrideReason, isTrue);
    });

    test('шапка кассы: первой строкой — «нет связи»', () {
      final t = cashHeaderText(
        _resolve(registerFromCache: true),
        now: DateTime(2026, 12, 3, 9),
        reach: const CashOverrideReach(),
      );
      expect(t.title, 'Касса закрыта');
      expect(t.subtitle, contains('нет связи с сервером'));
      expect(t.lines.first, kCashClosedFromCache);
      expect(t.lines, contains(kCashClosedBlocked));
      expect(
        kCashClosedFromCache,
        contains(
          'если смену уже открыли, это станет видно, когда связь '
          'вернётся',
        ),
      );
    });

    test('шапка при праве исключения — оговорка и обещание исключения', () {
      final t = cashHeaderText(
        _resolve(registerFromCache: true, canOverride: true),
        now: DateTime(2026, 12, 3, 9),
        reach: const CashOverrideReach(money: true),
      );
      expect(t.lines.first, kCashClosedFromCache);
      expect(t.subtitle, contains('вам доступно исключение'));
      expect(t.subtitle, contains('нет связи'));
    });

    test('регистратура: плашка начинается с «нет связи» в обоих местах', () {
      final a = _resolve(registerFromCache: true);
      for (final place in ReceptionCashPlace.values) {
        final text = ReceptionCashNotice.textFor(a, place)!;
        expect(text, startsWith(kCashClosedFromCache));
      }
      expect(
        ReceptionCashNotice.textFor(a, ReceptionCashPlace.queue),
        endsWith(kReceptionPaymentClosed),
      );
    });
  });

  group('зеркало: данные с сервера — без оговорки', () {
    test('закрыта по серверу — прежний текст', () {
      final a = _resolve();
      expect(a.fromCache, isFalse);
      expect(a.explanation, isNot(contains('Нет связи')));
      final t = cashHeaderText(
        a,
        now: DateTime(2026, 12, 3, 9),
        reach: const CashOverrideReach(),
      );
      expect(t.subtitle, 'Смена не открыта');
      expect(t.lines, isNot(contains(kCashClosedFromCache)));
      expect(
        ReceptionCashNotice.textFor(a, ReceptionCashPlace.queue),
        kReceptionPaymentClosed,
      );
    });

    test('открыта по кэшу — прежняя оговорка открытой смены, деньги можно', () {
      final shift = CashShift(
        id: 's1',
        day: '2026-12-03',
        openingAmount: 0,
        status: kShiftOpen,
        openedAt: DateTime(2026, 12, 3, 9),
      );
      final a = _resolve(
        register: const CashRegister(
          id: 'c1__main',
          clinicId: 'c1',
          openShiftId: 's1',
        ),
        registerFromCache: true,
        shift: shift,
      );
      expect(a.status, CashStatus.open);
      expect(a.canTakeMoney, isTrue);
      final t = cashHeaderText(
        a,
        now: DateTime(2026, 12, 3, 10),
        reach: const CashOverrideReach(),
      );
      expect(t.lines, isNot(contains(kCashClosedFromCache)));
      expect(t.lines.last, contains('по данным устройства'));
      expect(ReceptionCashNotice.textFor(a, ReceptionCashPlace.queue), isNull);
    });
  });

  testWidgets('плашка «нет связи» помещается на телефоне 375 px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final a = _resolve(registerFromCache: true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ReceptionCashNotice(
              cash: a,
              place: ReceptionCashPlace.queue,
              onOpenCash: () {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Нет связи с сервером'), findsOneWidget);
    expect(find.text('Перейти в кассу'), findsOneWidget);
  });

  group('сторож: признак «из кэша» доходит до состояния кассы', () {
    // LF при любой выписке: с core.autocrlf=true файл бывает в CRLF, и
    // поиск многострочных фрагментов промахивался при верном коде.
    String src(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

    test('подписка старой схемы несёт isFromCache', () {
      final s = src('lib/features/payments/data/cash_register_repository.dart');
      final at = s.indexOf('Stream<OpenShiftSnapshot> watchLegacyOpenShift()');
      expect(at, isNonNegative);
      final body = s.substring(at, s.indexOf('\n  }\n', at));
      expect(body, contains('snapshots(includeMetadataChanges: true)'));
      expect(body, contains('fromCache: snap.metadata.isFromCache'));
    });

    test('провайдер состояния кассы передаёт shiftFromCache', () {
      final s = src('lib/features/payments/application/cash_providers.dart');
      expect(
        s,
        contains('shiftFromCache: shift.valueOrNull?.fromCache ?? false'),
      );
      expect(s, contains('registerFromCache: reg.valueOrNull?.fromCache'));
    });
  });
}
