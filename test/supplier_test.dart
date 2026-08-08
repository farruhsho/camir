import 'package:cadmir/features/inventory/domain/supplier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Канонизация названия', () {
    const existing = <String>['ОсОО МедТех', 'Фарм Групп'];

    test('регистр не создаёт второй записи', () {
      // Иначе «ОсОО медтех» лёг бы рядом с «ОсОО МедТех» навсегда.
      expect(canonicalName(existing, 'ОсОО медтех'), 'ОсОО МедТех');
      expect(canonicalName(existing, 'ОСОО МЕДТЕХ'), 'ОсОО МедТех');
    });

    test('лишние пробелы схлопываются', () {
      expect(canonicalName(existing, '  ОсОО   МедТех '), 'ОсОО МедТех');
    });

    test('возвращается СУЩЕСТВУЮЩЕЕ написание, а не введённое', () {
      // Смысл канонизации: в базе остаётся одно написание, а не то, как в этот
      // раз набрал пользователь.
      expect(canonicalName(existing, 'осоо медтех'), isNot('осоо медтех'));
    });

    test('нового названия среди существующих нет', () {
      expect(canonicalName(existing, 'Новый поставщик'), isNull);
      expect(nameExists(existing, 'Новый поставщик'), isFalse);
      expect(nameExists(existing, 'фарм групп'), isTrue);
    });

    test('пустой ввод — это не «новое название»', () {
      // Вызывающий обязан отличать «надо завести» от «нечего сохранять».
      expect(canonicalName(existing, '   '), isNull);
      expect(canonicalName(const <String>[], ''), isNull);
    });

    test('пустой справочник ничего не находит', () {
      expect(canonicalName(const <String>[], 'Любой'), isNull);
    });
  });

  group('Проверка поставщика', () {
    test('название обязательно', () {
      expect(validateSupplier('  '), contains('название'));
    });

    test('слишком длинное отклоняется', () {
      expect(validateSupplier('А' * 100), contains('длинное'));
    });

    test('нормальное проходит', () {
      expect(validateSupplier('ОсОО МедТех'), isNull);
    });
  });

  group('Разбор документа', () {
    test('пустые строки читаются как отсутствие значения', () {
      final s = Supplier.fromMap(<String, dynamic>{
        'id': 's1',
        'name': 'ОсОО МедТех',
        'phone': '   ',
      });
      expect(s.phone, isNull);
      expect(s.archived, isFalse, reason: 'старый документ считаем активным');
    });

    test('телефон и контакт сохраняются', () {
      final s = Supplier.fromMap(<String, dynamic>{
        'id': 's1',
        'name': 'ОсОО МедТех',
        'phone': '+996700123456',
        'contact': 'Асан',
      });
      expect(s.phone, '+996700123456');
      expect(s.contact, 'Асан');
    });
  });
}
