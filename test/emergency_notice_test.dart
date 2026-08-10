import 'package:cadmir/features/notices/domain/emergency_notice.dart';
import 'package:flutter_test/flutter_test.dart';

final _detected = DateTime(2026, 8, 10, 9, 0);

EmergencyNotice _n({
  String id = 'n1',
  String status = kNoticeDraft,
  DateTime? detected,
  DateTime? sentAt,
}) => EmergencyNotice(
  id: id,
  patientId: 'p1',
  patientName: 'Иванов',
  icdCode: 'B18.2',
  diagnosis: 'Хронический гепатит C',
  detectedAt: detected ?? _detected,
  status: status,
  sentAt: sentAt,
);

void main() {
  group('Какие диагнозы извещают', () {
    test('вирусные гепатиты подпадают', () {
      expect(isNotifiable('B18.2'), isTrue);
      expect(isNotifiable('B16.9'), isTrue);
      expect(isNotifiable('B17.1'), isTrue);
    });

    test('уточнение диагноза не выводит из-под требования', () {
      // Префикс кода: «B16» покрывает весь B16.x.
      expect(isNotifiable('B16'), isTrue);
      expect(isNotifiable('b18.0'), isTrue, reason: 'регистр не важен');
    });

    test('непрофильный диагноз не извещают', () {
      expect(isNotifiable('K70.3'), isFalse);
      expect(isNotifiable('C22.0'), isFalse);
      expect(isNotifiable(null), isFalse);
      expect(isNotifiable('  '), isFalse);
    });
  });

  group('Срок подачи', () {
    test('крайний срок — через 12 часов после выявления', () {
      expect(_n().dueAt, DateTime(2026, 8, 10, 21, 0));
    });

    test('остаток считается от ВЫЯВЛЕНИЯ, а не от создания записи', () {
      // Врач мог оформить извещение спустя часы после постановки диагноза;
      // обнулять отсчёт при этом значило бы прятать просрочку.
      final n = _n();
      expect(n.remaining(DateTime(2026, 8, 10, 15, 0)).inHours, 6);
    });

    test('просрочка видна и названа', () {
      final n = _n();
      final now = DateTime(2026, 8, 11, 0, 0);
      expect(n.isOverdue(now), isTrue);
      expect(n.deadlineLabel(now), contains('ПРОСРОЧЕНО'));
    });

    test('поджимающий срок отличается от спокойного', () {
      final n = _n();
      expect(n.isUrgent(DateTime(2026, 8, 10, 18, 30)), isTrue);
      expect(n.isUrgent(DateTime(2026, 8, 10, 10, 0)), isFalse);
    });

    test('отправленное не считается просроченным', () {
      final n = _n(status: kNoticeSent, sentAt: DateTime(2026, 8, 10, 12, 0));
      expect(n.isOverdue(DateTime(2026, 8, 12)), isFalse);
      expect(n.isUrgent(DateTime(2026, 8, 10, 20, 0)), isFalse);
    });

    test('нарушение срока при отправке остаётся фактом навсегда', () {
      // Считается по моменту отправки, а не по «сейчас»: через месяц
      // нарушение не должно раствориться.
      final late = _n(status: kNoticeSent, sentAt: DateTime(2026, 8, 11, 3, 0));
      expect(late.sentLate, isTrue);
      expect(late.deadlineLabel(DateTime(2026, 9, 1)), contains('нарушением'));

      final ok = _n(status: kNoticeSent, sentAt: DateTime(2026, 8, 10, 12));
      expect(ok.sentLate, isFalse);
      expect(ok.deadlineLabel(DateTime(2026, 9, 1)), contains('в срок'));
    });
  });

  group('Порядок в журнале', () {
    test('неотправленные вперёд, самые горящие первыми', () {
      // Журнал открывают, чтобы успеть, а не чтобы полюбоваться историей.
      final now = DateTime(2026, 8, 10, 12, 0);
      final list = noticeOrder([
        _n(id: 'отправлено', status: kNoticeSent, sentAt: now),
        _n(id: 'запас', detected: DateTime(2026, 8, 10, 11, 0)),
        _n(id: 'горит', detected: DateTime(2026, 8, 10, 2, 0)),
      ], now);
      expect(list.map((n) => n.id), ['горит', 'запас', 'отправлено']);
    });

    test('просроченные считаются', () {
      final now = DateTime(2026, 8, 11, 0, 0);
      final n = noticeOrder([
        _n(id: 'a'),
        _n(id: 'b', status: kNoticeSent, sentAt: now),
      ], now);
      expect(overdueCount(n, now), 1);
    });

    test('пустой журнал не падает', () {
      expect(noticeOrder(const [], DateTime.now()), isEmpty);
      expect(overdueCount(const [], DateTime.now()), 0);
    });
  });

  group('Проверка извещения', () {
    test('пациент и диагноз обязательны', () {
      expect(
        validateNotice(icdCode: 'B18.2', patientId: ''),
        contains('картой'),
      );
      expect(validateNotice(icdCode: '', patientId: 'p1'), contains('МКБ-10'));
    });

    test('код вне перечня НЕ запрещён', () {
      // Перечень в системе профильный и заведомо неполный, а решение об
      // извещении принимает врач, а не справочник.
      expect(validateNotice(icdCode: 'A00.0', patientId: 'p1'), isNull);
    });
  });
}
