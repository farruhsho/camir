import 'package:cadmir/core/storage/workstation_prefs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Исполнитель P, волна 7: настройки печати чеков — на рабочем месте.
//
// Хранилище браузера может отказать (приватный режим, запрет сайта): окно
// оплаты от этого падать не должно — берутся умолчания, и экран говорит,
// что настройки не прочитались.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('умолчания: лента 80 мм, без автопечати, одна копия', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final r = await WorkstationPrefs().readReceiptSettings();
    expect(r.failed, isFalse);
    expect(r.settings, ReceiptPrintSettings.defaults);
    expect(r.settings.paper, ReceiptPaper.roll80);
    expect(r.settings.autoPrint, isFalse);
    expect(r.settings.copies, 1);
  });

  test(
    'сбой хранилища при чтении — умолчания и признак сбоя, без исключения',
    () async {
      final prefs = WorkstationPrefs(
        open: () async => throw Exception('localStorage запрещён'),
      );
      final r = await prefs.readReceiptSettings();
      expect(r.failed, isTrue);
      expect(r.settings, ReceiptPrintSettings.defaults);
    },
  );

  test('запись и чтение', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = WorkstationPrefs();
    const s = ReceiptPrintSettings(
      paper: ReceiptPaper.a4,
      autoPrint: true,
      copies: 2,
    );
    await prefs.writeReceiptSettings(s);
    final r = await WorkstationPrefs().readReceiptSettings();
    expect(r.failed, isFalse);
    expect(r.settings, s);
  });

  test('испорченное значение — умолчание ЭТОГО поля, остальные целы', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ws_receipt_paper': 'roll112',
      'ws_receipt_auto_print': true,
      'ws_receipt_copies': 7,
    });
    final r = await WorkstationPrefs().readReceiptSettings();
    expect(r.failed, isFalse);
    expect(r.settings.paper, ReceiptPaper.roll80);
    expect(r.settings.autoPrint, isTrue);
    expect(r.settings.copies, 1);
  });

  test(
    'значение другого типа под ключом — тоже умолчание, а не падение',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'ws_receipt_paper': 58,
        'ws_receipt_auto_print': 'да',
        'ws_receipt_copies': '2',
      });
      final r = await WorkstationPrefs().readReceiptSettings();
      expect(r.failed, isFalse);
      expect(r.settings, ReceiptPrintSettings.defaults);
    },
  );

  test('сбой записи — исключение со словами, но выбор действует до '
      'перезагрузки страницы', () async {
    final prefs = WorkstationPrefs(
      open: () async => throw Exception('квота исчерпана'),
    );
    const s = ReceiptPrintSettings(paper: ReceiptPaper.roll58);
    await expectLater(
      prefs.writeReceiptSettings(s),
      throwsA(isA<WorkstationPrefsException>()),
    );
    expect(
      const WorkstationPrefsException().toString(),
      contains('до перезагрузки страницы'),
    );
    final r = await prefs.readReceiptSettings();
    expect(r.failed, isTrue);
    expect(r.settings, s);
  });
}
