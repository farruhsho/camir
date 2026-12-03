import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/payments/application/cash_availability.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

/// Состояние кассы для экранов — одна точка для кассы, регистратуры, долгов
/// и выработки.
///
/// Главное здесь — «не знаю» не превращается в «закрыто»: загрузка, нет
/// связи и нет права видеть кассу — отдельные состояния с причиной словами.
void main() {
  const reg = CashRegister(id: 'c1__main', clinicId: 'c1', openShiftId: 's1');
  final open = CashShift(
    id: 's1',
    day: '2026-12-03',
    openingAmount: 0,
    status: kShiftOpen,
    openedAt: DateTime(2026, 12, 3, 9),
  );

  CashAvailability resolve({
    bool moduleOn = true,
    bool signedIn = true,
    bool canRead = true,
    bool canOverride = false,
    bool registerLoaded = true,
    CashRegister? register = reg,
    Object? registerError,
    bool shiftLoaded = true,
    CashShift? shift,
    Object? shiftError,
  }) => resolveCashAvailability(
    moduleOn: moduleOn,
    signedIn: signedIn,
    canRead: canRead,
    canOverride: canOverride,
    registerLoaded: registerLoaded,
    register: register,
    registerError: registerError,
    shiftLoaded: shiftLoaded,
    shift: shift,
    shiftError: shiftError,
  );

  test('открытая смена — касса открыта', () {
    final a = resolve(shift: open);
    expect(a.status, CashStatus.open);
    expect(a.shiftId, 's1');
    expect(a.canTakeMoney, isTrue);
    expect(a.requiresOverrideReason, isFalse);
  });

  test('смены нет — закрыта; деньги заблокированы', () {
    final a = resolve();
    expect(a.status, CashStatus.closed);
    expect(a.blocksMoney, isTrue);
    expect(a.canTakeMoney, isFalse);
    // Медицина от кассы не зависит — экран говорит это словами.
    expect(a.explanation, contains('Медицинская работа'));
  });

  test('смены нет, но есть cash.override — исключение с причиной', () {
    final a = resolve(canOverride: true);
    expect(a.status, CashStatus.closedWithOverride);
    expect(a.requiresOverrideReason, isTrue);
    expect(a.canTakeMoney, isTrue);
  });

  test('загрузка — неизвестно, а не «закрыто»', () {
    final a = resolve(shiftLoaded: false);
    expect(a.status, CashStatus.unknown);
    expect(a.unknownReason, CashUnknownReason.loading);
    expect(a.blocksMoney, isFalse);
  });

  test('нет связи — неизвестно (нет связи)', () {
    final a = resolve(
      registerError: FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
      ),
    );
    expect(a.status, CashStatus.unknown);
    expect(a.unknownReason, CashUnknownReason.offline);
  });

  test('нет права видеть кассу — неизвестно, решают правила', () {
    final a = resolve(canRead: false);
    expect(a.status, CashStatus.unknown);
    expect(a.unknownReason, CashUnknownReason.noAccess);
    expect(a.canTakeMoney, isTrue);
  });

  test('клиника без «Кассы» — касса не ведётся', () {
    final a = resolve(moduleOn: false, shift: open);
    expect(a.status, CashStatus.notUsed);
  });

  test('закрытая смена в замке — касса закрыта, а не открыта', () {
    final closed = CashShift(
      id: 's1',
      day: '2026-12-02',
      openingAmount: 0,
      status: kShiftClosed,
    );
    expect(resolve(shift: closed).status, CashStatus.closed);
  });

  // D3: выкатка без миграции — смена старой схемы открыта, а кассы нет.
  // Правила пускают деньги и платную запись только через замок кассы, и
  // «касса открыта» без оговорки обещало бы запись, которую сервер отклонит.
  test('кассы нет, смена старой схемы открыта — «касса не заведена»', () {
    final a = resolve(register: null, shift: open);
    expect(a.status, CashStatus.open);
    expect(a.registerMissing, isTrue);
    expect(a.label, contains('не заведена'));
    expect(a.explanation, kCashRegisterMissingExplanation);
  });

  test('касса есть — признака «не заведена» нет', () {
    final a = resolve(shift: open);
    expect(a.registerMissing, isFalse);
    expect(a.label, 'Касса открыта');
    expect(resolve(register: null).registerMissing, isFalse);
  });
}
