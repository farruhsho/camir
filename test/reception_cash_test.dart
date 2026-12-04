import 'dart:io';

import 'package:cadmir/features/payments/application/cash_availability.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cadmir/features/reception/presentation/reception_cash_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Регистратура и касса: платный приём и его оплата — только при открытой
// смене (или исключением по праву cash.override с причиной); бесплатный
// приём, клиника без кассы и «состояние неизвестно» — не запрещаются
// клиентом по догадке (решают правила). Плюс сторож: оплата приёма —
// ОДНИМ пакетом слоя данных, отдельной отметки «оплачен» больше нет.

const _open = CashAvailability(status: CashStatus.open);
const _closed = CashAvailability(status: CashStatus.closed);
const _override = CashAvailability(
  status: CashStatus.closedWithOverride,
  canOverride: true,
);
const _offline = CashAvailability(
  status: CashStatus.unknown,
  unknownReason: CashUnknownReason.offline,
);
const _noAccess = CashAvailability(
  status: CashStatus.unknown,
  unknownReason: CashUnknownReason.noAccess,
);
const _loading = CashAvailability(
  status: CashStatus.unknown,
  unknownReason: CashUnknownReason.loading,
);
const _notUsed = CashAvailability.notUsed();

void main() {
  group('Запись платного приёма', () {
    test('открытая касса — можно', () {
      expect(
        registrationGate(paymentsOn: true, servicePrice: 1500, cash: _open),
        ReceptionCashGate.allowed,
      );
    });

    test('закрытая касса — нельзя', () {
      expect(
        registrationGate(paymentsOn: true, servicePrice: 1500, cash: _closed),
        ReceptionCashGate.blocked,
      );
    });

    test('закрытая касса и право исключения — только с причиной', () {
      expect(
        registrationGate(paymentsOn: true, servicePrice: 1500, cash: _override),
        ReceptionCashGate.needsOverride,
      );
    });

    test('бесплатный приём от кассы не зависит никогда', () {
      for (final price in <num?>[null, 0, -5]) {
        expect(
          registrationGate(
            paymentsOn: true,
            servicePrice: price,
            cash: _closed,
          ),
          ReceptionCashGate.allowed,
          reason: 'цена $price',
        );
      }
    });

    test('клиника без «Кассы» — записывает платный приём как раньше', () {
      expect(
        registrationGate(paymentsOn: false, servicePrice: 1500, cash: _closed),
        ReceptionCashGate.allowed,
      );
      expect(
        registrationGate(paymentsOn: true, servicePrice: 1500, cash: _notUsed),
        ReceptionCashGate.allowed,
      );
    });

    test('состояние неизвестно — не запрещаем по догадке (решат правила)', () {
      // Регистратор не видит кассу (нет права) — это не «закрыто». Нет
      // связи — тоже не «закрыто». Запретить здесь значило бы остановить
      // стойку из-за того, чего экран просто не знает.
      for (final c in <CashAvailability>[_offline, _noAccess, _loading]) {
        expect(
          registrationGate(paymentsOn: true, servicePrice: 1500, cash: c),
          ReceptionCashGate.allowed,
          reason: '${c.unknownReason}',
        );
      }
    });
  });

  group('Оплата приёма', () {
    test('по состоянию кассы', () {
      expect(paymentGate(_open), ReceptionCashGate.allowed);
      expect(paymentGate(_closed), ReceptionCashGate.blocked);
      expect(paymentGate(_override), ReceptionCashGate.needsOverride);
      expect(paymentGate(_offline), ReceptionCashGate.allowed);
    });
  });

  group('Причина исключения', () {
    test('пустая и короткая — нельзя; от 10 символов по trim — можно', () {
      expect(validateCashOverrideReason(null), isNotNull);
      expect(validateCashOverrideReason('   '), isNotNull);
      expect(validateCashOverrideReason('срочно'), isNotNull);
      // 9 символов и пробелы по краям — всё ещё коротко (как в правилах).
      expect(validateCashOverrideReason('  123456789  '), isNotNull);
      expect(validateCashOverrideReason('Срочный пациент'), isNull);
    });
  });

  group('Плашка кассы — слова', () {
    test('закрыто: в форме и над очередью — свой текст', () {
      expect(
        ReceptionCashNotice.textFor(_closed, ReceptionCashPlace.registration),
        kReceptionRegistrationClosed,
      );
      expect(
        ReceptionCashNotice.textFor(_closed, ReceptionCashPlace.queue),
        kReceptionPaymentClosed,
      );
      expect(kReceptionRegistrationClosed, contains('откройте смену в Кассе'));
      // Медицина от кассы не зависит — это сказано прямо, чтобы регистратор
      // не отправлял пациента домой.
      expect(kReceptionRegistrationClosed, contains('Медицинская работа'));
      expect(kReceptionPaymentClosed, contains('ждут в очереди'));
    });

    test('исключение: текст про причину', () {
      expect(
        ReceptionCashNotice.textFor(_override, ReceptionCashPlace.queue),
        kReceptionPaymentOverride,
      );
    });

    test('нет связи — говорим «неизвестно»; нет права и загрузка — молчим', () {
      expect(
        ReceptionCashNotice.textFor(_offline, ReceptionCashPlace.registration),
        _offline.explanation,
      );
      expect(
        ReceptionCashNotice.textFor(_noAccess, ReceptionCashPlace.registration),
        isNull,
      );
      expect(
        ReceptionCashNotice.textFor(_loading, ReceptionCashPlace.queue),
        isNull,
      );
      expect(
        ReceptionCashNotice.textFor(_open, ReceptionCashPlace.queue),
        isNull,
      );
      expect(
        ReceptionCashNotice.textFor(_notUsed, ReceptionCashPlace.queue),
        isNull,
      );
    });

    Future<void> pump(
      WidgetTester tester,
      CashAvailability cash, {
      VoidCallback? onOpenCash,
      double width = 375,
    }) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: ReceptionCashNotice(
                cash: cash,
                place: ReceptionCashPlace.registration,
                onOpenCash: onOpenCash,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('переход в кассу — только тому, кому она доступна', (
      tester,
    ) async {
      var opened = 0;
      await pump(tester, _closed, onOpenCash: () => opened++);
      expect(find.text(kReceptionRegistrationClosed), findsOneWidget);
      await tester.tap(find.text('Перейти в кассу'));
      expect(opened, 1);

      await pump(tester, _closed);
      expect(find.text(kReceptionRegistrationClosed), findsOneWidget);
      expect(find.text('Перейти в кассу'), findsNothing);
      expect(
        tester.takeException(),
        isNull,
        reason:
            'на телефоне без '
            'переполнения',
      );
    });

    testWidgets('открытая касса — плашки нет', (tester) async {
      await pump(tester, _open, onOpenCash: () {});
      expect(find.byIcon(Icons.lock_outline), findsNothing);
      expect(find.byIcon(Icons.info_outline), findsNothing);
      expect(find.text('Перейти в кассу'), findsNothing);
    });

    testWidgets('широкий экран — тот же текст и кнопка', (tester) async {
      await pump(tester, _override, onOpenCash: () {}, width: 1400);
      expect(find.text(kReceptionRegistrationOverride), findsOneWidget);
      expect(find.text('Перейти в кассу'), findsOneWidget);
    });
  });

  group('Сторожа: кто проводит деньги', () {
    String read(String path) => File(path).readAsStringSync();

    test('регистратура не ставит отметку «оплачен» отдельно от платежа', () {
      // Раньше: платёж, затем visits.markPaid. Сбой между ними давал «деньги
      // взяты, приём ждёт оплаты», и кассир брал деньги второй раз. Теперь
      // отметка уходит тем же пакетом (PaymentsRepository.create с visitId),
      // а правила без неё платёж не пропускают.
      final src = read(
        'lib/features/reception/presentation/reception_screen.dart',
      );
      expect(src.contains('.markPaid('), isFalse);
      // С фазы 4б (K3) платёж проводит общий контроллер оплаты посещения.
      expect(src.contains('_payController.charge('), isTrue);
      final ctl = read(
        'lib/features/payments/application/visit_payment_controller.dart',
      );
      expect(ctl.contains('.markPaid('), isFalse);
      expect(RegExp(r'payments\.create\(').hasMatch(ctl), isTrue);
      expect(ctl.contains('visitId: v.id'), isTrue);
      expect(ctl.contains('overrideReason: choice.overrideReason'), isTrue);
    });

    test('markPaid в lib больше не вызывает никто', () {
      // Метод оставлен совместимым входом (ничего не пишет), но вызов из
      // экрана вернул бы двухзаписную оплату.
      final offenders = <String>[];
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final path = f.path.replaceAll(r'\', '/');
        if (path.endsWith('visits/data/visit_repository.dart')) continue;
        if (f.readAsStringSync().contains('.markPaid(')) offenders.add(path);
      }
      expect(offenders, isEmpty);
    });

    test('выработка — право payroll.manage, а не dashboard.view', () {
      final src = read('lib/features/payroll/presentation/payroll_screen.dart');
      expect(src.contains("'dashboard.view'"), isFalse);
      expect(src.contains("'payroll.manage'"), isTrue);
    });
  });

  // D3: касса ещё не заведена (выкатка без миграции). Сотруднику кассы
  // репозиторий заведёт её перед записью — молчим; тому, кто завести не
  // может, говорим заранее, а не после отказа сервера.
  group('Касса не заведена', () {
    const missing = CashAvailability(
      status: CashStatus.open,
      registerMissing: true,
    );

    test('без права кассы — предупреждение у кнопки записи', () {
      expect(
        ReceptionCashNotice.textFor(
          missing,
          ReceptionCashPlace.registration,
          canSetUpRegister: false,
        ),
        kReceptionRegistrationNoRegister,
      );
    });

    test('сотруднику кассы и над очередью — молчим', () {
      expect(
        ReceptionCashNotice.textFor(missing, ReceptionCashPlace.registration),
        isNull,
      );
      expect(
        ReceptionCashNotice.textFor(
          missing,
          ReceptionCashPlace.queue,
          canSetUpRegister: false,
        ),
        isNull,
      );
    });

    test('запись по догадке не запрещается — решает сервер', () {
      expect(
        registrationGate(paymentsOn: true, servicePrice: 1500, cash: missing),
        ReceptionCashGate.allowed,
      );
    });
  });
}
