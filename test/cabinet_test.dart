import 'package:cadmir/features/cabinets/domain/cabinet.dart';
import 'package:flutter_test/flutter_test.dart';

BoardCall _call(int number, {required DateTime at, String cab = 'Кабинет 3'}) =>
    BoardCall(queueNumber: number, cabinetName: cab, calledAt: at);

void main() {
  group('Порядок на табло', () {
    test('самый свежий вызов сверху', () {
      // Именно его ищет глазами тот, кого только что позвали.
      final out = boardOrder([
        _call(1, at: DateTime(2026, 8, 8, 10, 0)),
        _call(2, at: DateTime(2026, 8, 8, 10, 5)),
      ]);
      expect(out.first.queueNumber, 2);
    });

    test('длинная лента режется до потолка', () {
      // Больше не нужно: пациент смотрит на своё, а простыня нечитаема.
      final out = boardOrder([
        for (var i = 0; i < 20; i++) _call(i, at: DateTime(2026, 8, 8, 10, i)),
      ]);
      expect(out.length, kBoardCallsShown);
      expect(out.first.queueNumber, 19, reason: 'самый свежий уцелел');
    });

    test('короткая лента не режется', () {
      final out = boardOrder([_call(1, at: DateTime(2026, 8, 8, 10, 0))]);
      expect(out.length, 1);
    });

    test('пустая лента не падает', () {
      expect(boardOrder(const []), isEmpty);
    });

    test('исходный список не мутируется', () {
      // Табло перерисовывается на каждом снимке; порча входа дала бы
      // накопительный сдвиг порядка.
      final src = [
        _call(1, at: DateTime(2026, 8, 8, 10, 0)),
        _call(2, at: DateTime(2026, 8, 8, 10, 5)),
      ];
      boardOrder(src);
      expect(src.first.queueNumber, 1);
    });
  });

  group('Свежесть вызова', () {
    test('только что вызванный — свежий', () {
      final at = DateTime(2026, 8, 8, 10, 0);
      expect(
        _call(1, at: at).isFresh(at.add(const Duration(seconds: 5))),
        isTrue,
      );
    });

    test('вызванный давно — уже нет', () {
      final at = DateTime(2026, 8, 8, 10, 0);
      expect(
        _call(1, at: at).isFresh(at.add(const Duration(minutes: 2))),
        isFalse,
      );
    });
  });

  group('Кабинет', () {
    test('этаж добавляется к названию, когда указан', () {
      const c = Cabinet(id: 'c', name: 'Кабинет 3', floor: '2 этаж');
      expect(c.displayName, 'Кабинет 3 · 2 этаж');
    });

    test('без этажа — только название', () {
      const c = Cabinet(id: 'c', name: 'Процедурный');
      expect(c.displayName, 'Процедурный');
    });

    test('старый документ без поля active считается активным', () {
      final c = Cabinet.fromMap(<String, dynamic>{'id': 'c', 'name': 'К1'});
      expect(c.active, isTrue);
    });

    test('пустое название отклоняется', () {
      expect(validateCabinet('  '), contains('название'));
      expect(validateCabinet('Кабинет 3'), isNull);
    });
  });

  group('Врачебная тайна на табло', () {
    test('строка табло несёт только номер и кабинет', () {
      // Табло видит весь зал ожидания. Имени, номера карты и услуги в типе
      // BoardCall НЕТ вовсе — это не «мы их не показываем», а невозможность
      // их туда передать.
      final c = _call(7, at: DateTime(2026, 8, 8, 10, 0));
      expect(c.queueNumber, 7);
      expect(c.cabinetName, 'Кабинет 3');
      expect(c.specialistName, isNull);
    });
  });
}
