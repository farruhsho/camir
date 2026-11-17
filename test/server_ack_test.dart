import 'dart:async';

import 'package:cadmir/core/utils/server_ack.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Подтверждение записи сервером', () {
    test('принятая запись — успех', () async {
      await awaitWriteConfirmed(
        Future<void>.value(),
        'платёж',
        const Duration(seconds: 1),
        null,
      );
    });

    test('ОТВЕРГНУТАЯ запись — настоящая ошибка, а не успех', () async {
      // Прежняя версия слушала признак «ожидает отправки», который снимается
      // и при подтверждении, и при ОТКАТЕ отвергнутой записи. Отказ сервера
      // выглядел как успех: смена «открывалась», а документа не было.
      final rejected = Future<void>.error(StateError('permission-denied'));
      await expectLater(
        awaitWriteConfirmed(
          rejected,
          'открытие смены',
          const Duration(seconds: 1),
          null,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('нет ответа — WriteNotConfirmed с запретом повтора', () async {
      final never = Completer<void>().future;
      await expectLater(
        awaitWriteConfirmed(
          never,
          'платёж',
          const Duration(milliseconds: 50),
          null,
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
      // Текст для кассира говорит главное: повторять нельзя.
      expect(
        const WriteNotConfirmed('платёж').toString(),
        contains('НЕ проводите повторно'),
      );
    });

    test('отказ, пришедший ПОСЛЕ таймаута, не теряется', () async {
      // Связь появилась позже, сервер запись отверг. Без перехвата ошибка ушла
      // бы в никуда, а документ исчез бы молча.
      final late = Completer<void>();
      Object? captured;
      await expectLater(
        awaitWriteConfirmed(
          late.future,
          'платёж',
          const Duration(milliseconds: 30),
          (e) => captured = e,
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
      late.completeError(StateError('permission-denied'));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(captured, isA<StateError>());
    });
  });
}
