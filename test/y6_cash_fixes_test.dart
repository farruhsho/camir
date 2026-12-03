import 'dart:io';
import 'dart:math';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/domain/fiscal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель Y, волна 6: хвосты кассы после волны 5.
//
// 1. Платёж с приёмом И счётом правила отвергают (RV-1), а клиент слал
//    пакет и показывал «Недостаточно прав».
// 2. Смена открывалась МЕСТНЫМ днём устройства, а правило shiftOpenDayOk
//    принимает только бишкекские сегодня/вчера: компьютер с поясом
//    восточнее UTC+6 поздно вечером получал отказ.
// 3. «Нет связи — нажмите «Позже»» показывался и снэком Кассы, где кнопки
//    «Позже» нет.
// 4. Оплата долга суммой мельче тыйына давала платёж без строк, а три знака
//    после запятой молча округлялись.
// 5. Отказ оплаты старого приёма без номера писал «Оплата приёма № 0».

/// Любое обращение к базе — UnimplementedError: отказ, пришедший
/// PaymentException-ом, значит, что до базы дело не дошло.
class _NoDb extends Fake implements FirebaseFirestore {}

const _items = <PaymentItem>[PaymentItem(service: 'Приём', price: 1500)];

// ── Зеркала правил (firestore.rules) ────────────────────────────────────────
// Сторож ниже сверяет константы с текстом правил: если правило поменяют, тест
// покраснеет, а не будет молча проверять старое окно.

DateTime _stamp(String d) => DateTime.utc(
  int.parse(d.substring(0, 4)),
  int.parse(d.substring(5, 7)),
  int.parse(d.substring(8, 10)),
);

/// shiftOpenDayOk: dayStamp(d) > now − 42 ч и ≤ now + 6 ч.
bool _shiftOpenDayOk(String d, DateTime serverNow) {
  final t = _stamp(d);
  return t.isAfter(serverNow.subtract(const Duration(hours: 42))) &&
      !t.isAfter(serverNow.add(const Duration(hours: 6)));
}

/// dayFromShift: day ≥ sday или dayStamp(day) + 1 сут ≥ dayStamp(sday).
bool _dayFromShift(String day, String sday) =>
    day.compareTo(sday) >= 0 ||
    !_stamp(day).add(const Duration(days: 1)).isBefore(_stamp(sday));

/// Местный день устройства с поясом [offset] в момент [utc].
String _deviceDay(DateTime utc, Duration offset) =>
    localTodayIso(utc.add(offset));

String _body(String path, String start) {
  // LF при любой выписке: с core.autocrlf=true файл бывает в CRLF, и поиск
  // `'\n  /// '` промахивался при верном коде.
  final src = File(path).readAsStringSync().replaceAll('\r\n', '\n');
  final at = src.indexOf(start);
  expect(at, isNonNegative, reason: '$start в $path');
  final next = src.indexOf('\n  /// ', at + start.length);
  return src.substring(at, next < 0 ? src.length : next);
}

num _sum(List<PaymentItem> items) =>
    items.fold<num>(0, (s, i) => s + i.subtotal);

int _cents(num v) => (v * 100).round();

Invoice _invoice(List<PaymentItem> items) => Invoice(
  id: 'inv1',
  patientName: 'Иванов',
  items: items,
  total: _sum(items),
  status: kInvoiceOpen,
  day: '2026-12-01',
);

const _label = 'Оплата по счёту от 01.12.2026';

void main() {
  group('1. платёж — либо к приёму, либо к счёту', () {
    setUp(() => ClinicScope.current = 'c1');
    tearDown(ClinicScope.clear);

    test('сценарий: приём и счёт вместе — отказ словами, до базы', () async {
      final repo = PaymentsRepository(_NoDb());
      await expectLater(
        repo.create(
          patientName: 'Иванов',
          visitId: 'v1',
          invoiceId: 'inv1',
          items: _items,
          method: kPayCash,
          paymentId: 'attempt-1',
        ),
        throwsA(
          isA<PaymentException>().having(
            (e) => e.message,
            'message',
            kPaymentVisitAndInvoiceMessage,
          ),
        ),
      );
      expect(
        kPaymentVisitAndInvoiceMessage,
        'Платёж относится либо к приёму, либо к счёту — не к обоим сразу.',
      );
    });

    test('отказ раньше проверки строк: пустой чек — тоже о приёме/счёте', () {
      expect(
        () => PaymentsRepository(_NoDb()).create(
          patientName: 'Иванов',
          visitId: 'v1',
          invoiceId: 'inv1',
          items: const <PaymentItem>[],
          method: kPayCash,
        ),
        throwsA(
          isA<PaymentException>().having(
            (e) => e.message,
            'message',
            kPaymentVisitAndInvoiceMessage,
          ),
        ),
      );
    });

    Future<Object?> errorOf(Future<Object?> Function() run) async {
      try {
        await run();
        return null;
      } catch (e) {
        return e;
      }
    }

    for (final c in <({String name, String? visit, String? invoice})>[
      (name: 'только приём', visit: 'v1', invoice: null),
      (name: 'только счёт', visit: null, invoice: 'inv1'),
      (name: 'приём и пустой счёт', visit: 'v1', invoice: '  '),
    ]) {
      test('зеркало: ${c.name} — проверка пропускает дальше', () async {
        final e = await errorOf(
          () => PaymentsRepository(_NoDb()).create(
            patientName: 'Иванов',
            visitId: c.visit,
            invoiceId: c.invoice,
            items: _items,
            method: kPayCash,
          ),
        );
        // Без Firebase дальше всё равно упадёт — но уже не на нашей
        // проверке: законный платёж она не трогает.
        expect(
          e is PaymentException && e.message == kPaymentVisitAndInvoiceMessage,
          isFalse,
          reason: '$e',
        );
      });
    }

    test('сторож: проверка — первая в create, до чтений', () {
      final b = _body(
        'lib/features/payments/data/payments_repository.dart',
        'Future<Payment> create({',
      );
      final check = b.indexOf('kPaymentVisitAndInvoiceMessage');
      expect(check, isNonNegative);
      for (final later in <String>[
        "'В чеке нет ни одной услуги.'",
        '_clinic()',
        '_existing(',
        '_checkVisitPayable(',
        '_invoiceBalance(',
        'lockForMoney(',
      ]) {
        expect(b.indexOf(later), greaterThan(check), reason: later);
      }
    });
  });

  group('2. день открытия смены — бишкекский', () {
    test('сценарий: UTC+8 в 00:30 своих суток (22:30 по Бишкеку)', () {
      // 03.12 16:30 UTC = 03.12 22:30 Бишкек = 04.12 00:30 у устройства UTC+8.
      final server = DateTime.utc(2026, 12, 3, 16, 30);
      final oldDay = _deviceDay(server, const Duration(hours: 8));
      expect(oldDay, '2026-12-04');
      // Так было: местный день устройства — «завтра» по Бишкеку, отказ.
      expect(_shiftOpenDayOk(oldDay, server), isFalse);
      // Теперь: бишкекский день по тем же (верным) часам — принят.
      expect(shiftOpenDayIso(server), '2026-12-03');
      expect(_shiftOpenDayOk(shiftOpenDayIso(server), server), isTrue);
    });

    test('свойство: при верных часах день смены принят в любом поясе и в '
        'любую минуту, а дни документов смены — в допуске dayFromShift', () {
      final start = DateTime.utc(2026, 11, 29);
      for (var m = 0; m < 4 * 24 * 60; m += 20) {
        final now = start.add(Duration(minutes: m));
        final day = shiftOpenDayIso(now);
        expect(_shiftOpenDayOk(day, now), isTrue, reason: '$now → $day');
        // Документы смены — местным днём ЛЮБОГО устройства, в течение
        // двух суток после открытия (смена живёт и через полночь).
        for (var h = -12; h <= 14; h++) {
          final offset = Duration(hours: h);
          for (var later = 0; later <= 48; later += 7) {
            final docDay = _deviceDay(now.add(Duration(hours: later)), offset);
            expect(
              _dayFromShift(docDay, day),
              isTrue,
              reason: 'смена $day, документ $docDay (UTC$h, +$later ч)',
            );
          }
        }
      }
    });

    test('зеркало: устройство в поясе Бишкека — тот же день, что и раньше', () {
      final start = DateTime.utc(2026, 12, 1);
      for (var m = 0; m < 2 * 24 * 60; m += 15) {
        final now = start.add(Duration(minutes: m));
        expect(
          shiftOpenDayIso(now),
          _deviceDay(now, const Duration(hours: 6)),
          reason: '$now',
        );
      }
    });

    test('местное время устройства переводится в бишкекское', () {
      // DateTime.now() — местное время; функция обязана считать от UTC.
      final local = DateTime(2026, 12, 3, 12);
      final utc = local.toUtc();
      expect(shiftOpenDayIso(local), shiftOpenDayIso(utc));
    });

    test('отказ при свободной кассе — дата и «проверьте пояс»', () {
      final differ = shiftOpenDeniedMessage(
        shiftDay: '2026-12-03',
        deviceDay: '2026-12-04',
      );
      expect(differ, contains('Проверьте дату и часовой пояс компьютера'));
      expect(differ, contains('03.12.2026'));
      expect(differ, contains('компьютер показывает 04.12.2026'));
      expect(differ, isNot(contains('Недостаточно прав')));

      final same = shiftOpenDeniedMessage(
        shiftDay: '2026-12-03',
        deviceDay: '2026-12-03',
      );
      expect(same, contains('Проверьте дату и часовой пояс компьютера'));
      expect(same, contains('03.12.2026'));
      expect(same, isNot(contains('компьютер показывает')));
      // Причину не утверждаем: при верной дате — к администратору.
      expect(same, contains('Если дата и время верны'));
    });

    test('сторож: openShift пишет бишкекский день и объясняет отказ', () {
      final b = _body(
        'lib/features/payments/data/cash_register_repository.dart',
        'Future<CashShift> openShift(',
      );
      expect(b, contains('final day = shiftOpenDayIso();'));
      final doc = b.substring(
        b.indexOf('buildShiftOpenDoc('),
        b.indexOf('buildRegisterOpenUpdate('),
      );
      expect(doc, contains('day: day,'));
      expect(doc, isNot(contains('localTodayIso')));
      // Отказ при свободной кассе: режим клиники — своим текстом, иначе дата.
      final denied = b.substring(b.indexOf("e.code != 'permission-denied'"));
      expect(
        denied.indexOf('_clinicWriteLocked()'),
        lessThan(denied.indexOf('shiftOpenDeniedMessage(')),
      );
      expect(denied, contains('deviceDay: localTodayIso()'));
    });

    test('сторож: зеркала совпадают с текстом правил', () {
      final rules = File('firestore.rules').readAsStringSync();
      // Тело функции — до закрывающей скобки на её отступе (внутри есть
      // `{4}` из регулярного выражения).
      String fn(String name) {
        final at = rules.indexOf('function $name(');
        expect(at, isNonNegative, reason: name);
        return rules.substring(at, rules.indexOf('\n    }', at));
      }

      final open = fn('shiftOpenDayOk');
      expect(
        open,
        contains("dayStamp(d) > request.time - duration.value(42, 'h')"),
      );
      expect(
        open,
        contains("dayStamp(d) <= request.time + duration.value(6, 'h')"),
      );
      final from = fn('dayFromShift');
      expect(from, contains('day >= sday'));
      expect(
        from,
        contains("dayStamp(day) + duration.value(1, 'd') >= dayStamp(sday)"),
      );
    });

    test('комментарий localTodayIso больше не обещает окно для смены', () {
      final src = File(
        'lib/features/payments/data/cash_docs.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final at = src.indexOf('String localTodayIso(');
      expect(at, isNonNegative);
      // Doc-комментарий прямо над функцией.
      final doc = src.substring(src.lastIndexOf('\n\n', at), at);
      expect(doc, contains('shiftOpenDayOk'));
      expect(doc, contains('ДЕНЕЖНОГО ДОКУМЕНТА'));
    });
  });

  group('3. «нет связи» при привязке чека — по месту показа', () {
    test('текст репозитория не называет кнопок', () {
      expect(kFiscalOfflineMessage, isNot(contains('Позже')));
      expect(kFiscalOfflineMessage, isNot(contains('Нажмите')));
    });

    test('Касса: окно уже закрыто — «Чек ККМ», а не «Позже»', () {
      final s = fiscalAttachErrorText(
        kFiscalOfflineMessage,
        FiscalAttachPlace.cashList,
      );
      expect(s, kFiscalOfflineCashMessage);
      expect(s, isNot(contains('Позже')));
      expect(s, contains('«Чек ККМ»'));
    });

    test('зеркало: окно «Чек» — «Позже» на месте', () {
      expect(
        fiscalAttachErrorText(
          kFiscalOfflineMessage,
          FiscalAttachPlace.receiptWindow,
        ),
        allOf(kFiscalOfflineReceiptMessage, contains('Нажмите «Позже»')),
      );
    });

    test('другие ошибки проходят как есть', () {
      for (final place in FiscalAttachPlace.values) {
        expect(
          fiscalAttachErrorText('У платежа уже есть чек № 7.', place),
          'У платежа уже есть чек № 7.',
        );
      }
    });
  });

  group('4. оплата долга — до тыйына', () {
    final inv = _invoice(const <PaymentItem>[
      PaymentItem(service: 'Фиброскан', price: 3000, performerId: 'a'),
      PaymentItem(service: 'Приём', price: 2000, performerId: 'b'),
    ]);

    test('сценарий: сумма мельче тыйына — список НЕ пуст', () {
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 0.001,
        label: _label,
      );
      // Раньше — пустой список и «В чеке нет ни одной услуги.».
      expect(part, isNotEmpty);
      expect(_sum(part), 0);
      // Проведение тогда отказывает словами о сумме.
      expect(
        validateInvoicePayment(
          balance: InvoiceBalance(invoice: inv, paid: 0),
          amount: _sum(part),
        ),
        'Сумма оплаты должна быть больше нуля.',
      );
    });

    test('сценарий: три знака — сумма строк равна сумме до тыйына', () {
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 100.556,
        label: _label,
      );
      expect(_cents(_sum(part)), 10056);
      expect((_sum(part) - 100.56).abs() < 1e-9, isTrue);
    });

    test('у счёта без исполнителя — тоже округлено, одной строкой', () {
      final plain = _invoice(const <PaymentItem>[
        PaymentItem(service: 'Анализ', price: 1000),
      ]);
      final part = invoicePaymentItems(
        invoice: plain,
        amount: 99.999,
        label: _label,
      );
      expect(part, hasLength(1));
      expect(part.single.subtotal, 100);
      expect(part.single.service, _label);
    });

    test('свойство: любая сумма с тыйынами — непусто, точно, без нулей', () {
      final rnd = Random(7);
      for (var n = 0; n < 2000; n++) {
        final lines = <PaymentItem>[
          for (var k = 0; k < 1 + rnd.nextInt(5); k++)
            PaymentItem(
              service: 'У$k',
              price: 50 + rnd.nextInt(20000) + rnd.nextInt(100) / 100,
              performerId: rnd.nextInt(4) == 0 ? null : 'd${rnd.nextInt(3)}',
            ),
        ];
        final invoice = _invoice(lines);
        final cents = 1 + rnd.nextInt(_cents(invoice.total));
        final amount = cents / 100;
        final part = invoicePaymentItems(
          invoice: invoice,
          amount: amount,
          label: _label,
        );
        expect(part, isNotEmpty);
        expect(_cents(_sum(part)), cents, reason: '$amount → ${_sum(part)}');
        expect((_sum(part) - amount).abs() < 1e-9, isTrue);
        expect(part.every((i) => i.subtotal > 0), isTrue);
        for (final i in part) {
          expect((i.subtotal * 100 - _cents(i.subtotal)).abs() < 1e-6, isTrue);
        }
      }
    });

    test('зеркало: целая сумма — как раньше, целыми сомами', () {
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 2500,
        label: _label,
      );
      expect(part.map((i) => i.subtotal), <num>[1500, 1000]);
      expect(_sum(part) == 2500, isTrue);
    });

    test('окно оплаты: больше двух знаков — понятный отказ', () {
      for (final bad in <String>['100,555', '0,001', '1 250,505', '1e-3']) {
        expect(moneyDecimalsError(bad), kMoneyDecimalsMessage, reason: bad);
      }
      expect(kMoneyDecimalsMessage, contains('двух знаков после запятой'));
    });

    test('зеркало: обычные суммы окно пропускает', () {
      for (final ok in <String>[
        '100',
        '100,5',
        '100,55',
        '100,550',
        '1 250,50',
        '2500.00',
        '',
        'abc',
      ]) {
        expect(moneyDecimalsError(ok), isNull, reason: ok);
      }
    });
  });

  group('5. отказ оплаты приёма — номер только настоящий', () {
    test('сценарий: старый приём без номера (0) — без «№ 0»', () {
      final s = receptionPaymentRejectedText(
        queueNumber: 0,
        patientName: 'Иванов',
        amount: 2500,
      );
      expect(s, isNot(contains('№')));
      expect(s, startsWith('Оплата приёма (Иванов) на'));
      expect(s, contains('УЖЕ взяты'));
    });

    test('без номера вовсе и отрицательный — тоже без «№»', () {
      for (final q in <int?>[null, -1]) {
        expect(
          receptionPaymentRejectedText(
            queueNumber: q,
            patientName: 'Иванов',
            amount: 2500,
          ),
          isNot(contains('№')),
        );
      }
    });

    test('зеркало: настоящий номер на месте', () {
      expect(
        receptionPaymentRejectedText(
          queueNumber: 12,
          patientName: 'Иванов',
          amount: 2500,
        ),
        startsWith('Оплата приёма № 12 (Иванов) на'),
      );
    });
  });
}
