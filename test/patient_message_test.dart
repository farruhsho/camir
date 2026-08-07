import 'package:cadmir/features/messaging/domain/patient_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Номер для wa.me', () {
    test('из хранимого формата убирается плюс', () {
      expect(digitsForWhatsApp('+996700123456'), '996700123456');
    });

    test('разделители и пробелы отбрасываются', () {
      expect(digitsForWhatsApp('+996 (700) 12-34-56'), '996700123456');
    });

    test('локальный номер дополняется кодом страны', () {
      expect(digitsForWhatsApp('700123456'), '996700123456');
    });

    test('чужой код страны не «чинится» нашей догадкой', () {
      // Пациент из Казахстана — тоже валидный случай.
      expect(digitsForWhatsApp('+77012345678'), '77012345678');
    });

    test('пустой и мусорный номер писать не позволяют', () {
      expect(digitsForWhatsApp(null), isNull);
      expect(digitsForWhatsApp(''), isNull);
      expect(digitsForWhatsApp('нет телефона'), isNull);
      expect(canMessage('нет телефона'), isFalse);
      expect(canMessage('+996700123456'), isTrue);
    });
  });

  group('Врачебная тайна в тексте', () {
    const clinic = 'Медцентр «Цадмир»';

    test('в тексте нет ни диагноза, ни названия исследования', () {
      // Сигнатура buildMessageText вообще не принимает название исследования —
      // подставить его «на всякий случай» неоткуда.
      final text = buildMessageText(
        template: MessageTemplate.resultReady,
        clinicName: clinic,
        clinicPhone: '+996312500500',
      );
      expect(text.toLowerCase(), isNot(contains('гепатит')));
      expect(text.toLowerCase(), isNot(contains('пцр')));
      expect(text.toLowerCase(), isNot(contains('анализ')));
      expect(text, contains('результат готов'));
    });

    test('подпись содержит клинику и телефон для обратной связи', () {
      // Без телефона сообщение выглядит как рассылка от неизвестного
      // отправителя, и пациент его проигнорирует.
      final text = buildMessageText(
        template: MessageTemplate.resultReady,
        clinicName: clinic,
        clinicPhone: '+996312500500',
      );
      expect(text, contains(clinic));
      expect(text, contains('+996312500500'));
    });

    test('без телефона клиники подпись не ломается', () {
      final text = buildMessageText(
        template: MessageTemplate.followupInvite,
        clinicName: clinic,
      );
      expect(text, contains(clinic));
      expect(text, isNot(contains('тел.')));
    });

    test('напоминание о визите показывает дату по-русски', () {
      final text = buildMessageText(
        template: MessageTemplate.visitReminder,
        clinicName: clinic,
        visitDate: '2026-08-14',
      );
      expect(text, contains('14.08.2026'));
    });

    test('напоминание без даты остаётся осмысленным', () {
      final text = buildMessageText(
        template: MessageTemplate.visitReminder,
        clinicName: clinic,
      );
      expect(text, contains('записи'));
      expect(text, isNot(contains('null')));
    });
  });

  group('Ссылка мессенджера', () {
    test('текст кодируется, номер идёт без плюса', () {
      const m = PatientMessage(
        phone: '+996700123456',
        text: 'Здравствуйте!\nВаш результат готов.',
        template: MessageTemplate.resultReady,
      );
      expect(m.url, startsWith('https://wa.me/996700123456?text='));
      // Перевод строки и кириллица обязаны быть закодированы, иначе ссылка
      // обрежется на первом спецсимволе.
      expect(m.url, isNot(contains('\n')));
      expect(m.url, contains('%0A'));
    });
  });

  group('Предупреждения перед отправкой', () {
    test('без телефона писать нечем', () {
      expect(messagingCaution(phone: null, consent: true), contains('телефон'));
    });

    test('отказ пациента и «не спрашивали» — разные состояния', () {
      // Одинаковое отношение к ним стёрло бы осознанное решение пациента.
      final refused = messagingCaution(phone: '+996700123456', consent: false);
      final unknown = messagingCaution(phone: '+996700123456', consent: null);
      expect(refused, contains('отказался'));
      expect(unknown, contains('не отмечено'));
      expect(refused, isNot(equals(unknown)));
    });

    test('при явном согласии предупреждений нет', () {
      expect(messagingCaution(phone: '+996700123456', consent: true), isNull);
      expect(hasMessagingConsent(true), isTrue);
      expect(hasMessagingConsent(null), isFalse);
    });
  });
}
