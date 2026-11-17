import 'package:flutter_test/flutter_test.dart';

import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/audit/presentation/audit_log_screen.dart';

/// Поиск «Журнала изменений».
///
/// ЗАЧЕМ. Поле подписано «Поиск: пациент, сумма, сотрудник», но суммы от
/// тысячи не находились: `formatMoney` разделяет разряды неразрывным пробелом,
/// а сравнение шло через `toLowerCase().contains`. Так же мимо проходили
/// «Өмүрбеков» и «Алёшин», набранные русской раскладкой. Экран отвечал
/// «записей нет», и директор заключал, что операции не было.
AuditEntry _e({
  String? summary,
  String? by,
  String module = 'payments',
  String action = 'create',
}) => AuditEntry(
  id: 'a1',
  module: module,
  entity: 'payment',
  entityId: 'Pay123',
  action: action,
  summary: summary,
  createdByName: by,
);

void main() {
  // Описание платежа пишется ровно так, как его пишет касса: через
  // formatMoney, то есть с настоящим неразрывным пробелом между разрядами.
  final paid = _e(
    summary: 'Проведён платёж: Иванов И. · ${formatMoney('1500')}',
    by: 'Кассир Сыдыкова',
  );

  group('суммы', () {
    test('«1500» находит «1 500 сом» с неразрывным пробелом', () {
      expect(auditEntryMatches(paid, '1500'), isTrue);
    });

    test('«1 500» с обычным пробелом тоже находит', () {
      expect(auditEntryMatches(paid, '1 500'), isTrue);
      expect(auditEntryMatches(paid, '1 500 сом'), isTrue);
    });

    test('крупная сумма с двумя разделителями разрядов', () {
      final big = _e(summary: 'Возврат · ${formatMoney('1250000')}');
      expect(auditEntryMatches(big, '1250000'), isTrue);
      expect(auditEntryMatches(big, '1 250 000'), isTrue);
    });

    test('другая сумма не находится', () {
      expect(auditEntryMatches(paid, '2500'), isFalse);
    });
  });

  group('буквы', () {
    test('«Омурбеков» находит «Өмүрбеков»', () {
      final e = _e(summary: 'Создана карта: Өмүрбеков Нурлан');
      expect(auditEntryMatches(e, 'Омурбеков'), isTrue);
      expect(auditEntryMatches(e, 'Өмүрбеков'), isTrue);
    });

    test('«Алешин» находит «Алёшин» и наоборот', () {
      expect(auditEntryMatches(_e(by: 'Алёшин П.'), 'Алешин'), isTrue);
      expect(auditEntryMatches(_e(by: 'Алешин П.'), 'алёшин'), isTrue);
    });
  });

  group('слова запроса', () {
    test('слова ищутся порознь: «Иванов 1500» находит платёж', () {
      expect(auditEntryMatches(paid, 'Иванов 1500'), isTrue);
    });

    test('слова могут стоять в разных полях: пациент + сотрудник', () {
      expect(auditEntryMatches(paid, 'Иванов Сыдыкова'), isTrue);
    });

    test('все слова обязательны', () {
      expect(auditEntryMatches(paid, 'Иванов Петров'), isFalse);
    });

    test('поиск по подписи раздела и действия', () {
      expect(auditEntryMatches(paid, 'касса'), isTrue);
      expect(auditEntryMatches(paid, 'создание'), isTrue);
    });

    test('пустой запрос и одни разделители не фильтруют', () {
      expect(auditEntryMatches(paid, ''), isTrue);
      expect(auditEntryMatches(paid, '  · '), isTrue);
    });
  });
}
