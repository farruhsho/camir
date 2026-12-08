import 'dart:io';

import 'package:cadmir/features/clinic_settings/data/clinic_settings_repository.dart';
import 'package:cadmir/features/clinic_settings/domain/clinic_settings.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

/// Настройки клиники (C5, фаза 1 «Ибн Сина»): модель, пределы формы против
/// правил, что именно уходит в документ.
///
/// Пределы формы обязаны совпадать с правилами `clinicSettingsOk`: длиннее —
/// и сервер отвечает супер-админу «Недостаточно прав», короче — и форма
/// отказывает в том, что сервер принял бы. Сторож читает числа из
/// `firestore.rules`, а не держит их копию.

/// Тело функции правил [name] — до следующего `function` или `match`.
String _rulesFunction(String rules, String name) {
  final start = rules.indexOf('function $name(');
  if (start < 0) return '';
  final rest = rules.substring(start + 1);
  final next = RegExp(r'\n\s*(function|match) ').firstMatch(rest);
  return next == null ? rest : rest.substring(0, next.start);
}

/// Расхождения пределов формы с правилами; пусто — совпадают.
List<String> settingsCapsProblems(String rules) {
  final ok = _rulesFunction(rules, 'clinicSettingsOk');
  final keysFn = _rulesFunction(rules, 'clinicSettingsKeys');
  if (ok.isEmpty || keysFn.isEmpty) {
    return ['clinicSettingsOk / clinicSettingsKeys не найдены в правилах'];
  }
  final out = <String>[];
  final caps = <String, int>{
    for (final m in RegExp(
      r"settingsTextOk\(d, '([a-z_]+)', (\d+)\)",
    ).allMatches(ok))
      m.group(1)!: int.parse(m.group(2)!),
  };
  // Логотип в правилах — тот же текстовый предел, в Dart — своя константа.
  final logo = caps.remove('logo_png');
  if (logo != kClinicLogoMaxBase64) {
    out.add('логотип: правила $logo, форма $kClinicLogoMaxBase64');
  }
  for (final e in kClinicSettingsTextMax.entries) {
    if (caps[e.key] != e.value) {
      out.add('${e.key}: правила ${caps[e.key]}, форма ${e.value}');
    }
  }
  for (final k in caps.keys) {
    if (!kClinicSettingsTextMax.containsKey(k)) {
      out.add('$k: в правилах есть предел, в форме нет');
    }
  }
  if (!ok.contains('phones.size() <= $kClinicPhonesMax')) {
    out.add('телефонов в правилах не $kClinicPhonesMax');
  }
  final phoneFn = _rulesFunction(rules, 'settingsPhoneOk');
  if (!phoneFn.contains('.size() <= $kClinicPhoneMax')) {
    out.add('телефон в правилах не до $kClinicPhoneMax символов');
  }
  if (!ok.contains("'^[0-9]{0,$kClinicInnMax}\$'")) {
    out.add('ИНН в правилах не до $kClinicInnMax цифр');
  }
  if (!ok.contains("'${kClinicShortCodePattern.pattern}'")) {
    out.add('короткий код в правилах — другой шаблон');
  }
  final keys = <String>{
    for (final m in RegExp(r"'([a-z_]+)'").allMatches(keysFn)) m.group(1)!,
  };
  if (keys.length != kClinicSettingsKeys.length ||
      !keys.containsAll(kClinicSettingsKeys)) {
    out.add(
      'ключи: правила ${keys.toList()..sort()}, клиент '
      '${kClinicSettingsKeys.toList()..sort()}',
    );
  }
  return out;
}

void main() {
  final rules = File('firestore.rules').readAsStringSync();

  group('пределы формы = пределы правил clinic_settings', () {
    test('совпадают', () {
      expect(settingsCapsProblems(rules), isEmpty);
    });

    test('сторож видит расхождение (проверка поломкой)', () {
      String spoil(String from, String to) {
        expect(rules.contains(from), isTrue, reason: from);
        return rules.replaceFirst(from, to);
      }

      expect(
        settingsCapsProblems(
          spoil(
            "settingsTextOk(d, 'address', 300)",
            "settingsTextOk(d, 'address', 400)",
          ),
        ),
        isNotEmpty,
      );
      expect(
        settingsCapsProblems(
          spoil(
            "settingsTextOk(d, 'logo_png', 280000)",
            "settingsTextOk(d, 'logo_png', 300000)",
          ),
        ),
        isNotEmpty,
      );
      expect(
        settingsCapsProblems(
          spoil("'receipt_footer',\n", "'receipt_footerx',\n"),
        ),
        isNotEmpty,
      );
      expect(
        settingsCapsProblems(spoil('phones.size() <= 5', 'phones.size() <= 6')),
        isNotEmpty,
      );
    });

    test('валидаторы формы: граница предела — ровно как у правил', () {
      for (final e in kClinicSettingsTextMax.entries) {
        if (e.key == 'email') continue;
        expect(validateClinicSettingsText(e.key, 'Я' * e.value), isNull);
        expect(
          validateClinicSettingsText(e.key, 'Я' * (e.value + 1)),
          isNotNull,
          reason: e.key,
        );
      }
      expect(validateClinicSettingsText('email', 'a@b.kg'), isNull);
      expect(validateClinicSettingsText('email', 'не почта'), isNotNull);
      expect(validateClinicInn('0' * kClinicInnMax), isNull);
      expect(validateClinicInn('0' * (kClinicInnMax + 1)), isNotNull);
      expect(validateClinicInn('12a'), isNotNull);
      expect(validateClinicInn(''), isNull);
      expect(validateClinicShortCode('IBS'), isNull);
      expect(validateClinicShortCode('ibs'), isNotNull);
      expect(validateClinicShortCode('A'), isNotNull);
      expect(validateClinicShortCode('ABCDEFG'), isNotNull);
      expect(validateClinicPhone('+996 ${'5' * 35}'), isNull);
      expect(validateClinicPhone('5' * (kClinicPhoneMax + 1)), isNotNull);
      expect(validateClinicLogo('a' * kClinicLogoMaxBase64), isNull);
      expect(validateClinicLogo('a' * (kClinicLogoMaxBase64 + 1)), isNotNull);
    });

    test('черновик: шестой телефон и длинный логотип — отказ словами', () {
      final s = ClinicSettings(
        clinicId: 'c1',
        phones: List<String>.filled(kClinicPhonesMax + 1, '+996 555'),
        logoPng: 'a' * (kClinicLogoMaxBase64 + 1),
      );
      final errors = validateClinicSettings(s);
      expect(errors.keys, containsAll(<String>['phones', 'logo_png']));
    });
  });

  group('модель', () {
    test('пустое — «не задано», мусор телефонов и флага отброшен', () {
      final s = ClinicSettings.fromMap('c1', <String, dynamic>{
        'clinic_id': 'c1',
        'legal_name': '  ',
        'inn': '0123',
        'phones': <Object?>['+996 555 1', 5, null, '  '],
        'four_eyes': 'да',
        'logo_png': '',
      });
      expect(s.clinicId, 'c1');
      expect(s.legalName, isNull);
      expect(s.inn, '0123');
      expect(s.phones, <String>['+996 555 1']);
      expect(s.fourEyes, isNull);
      expect(s.logoPng, isNull);
    });

    test('изменения: нечего менять — пусто; стёртое — null; список по '
        'значению', () {
      const before = ClinicSettings(
        clinicId: 'c1',
        address: 'Бишкек',
        phones: <String>['1', '2'],
        fourEyes: true,
      );
      expect(
        clinicSettingsChanges(
          before,
          const ClinicSettings(
            clinicId: 'c1',
            address: 'Бишкек',
            phones: <String>['1', '2'],
            fourEyes: true,
          ),
        ),
        isEmpty,
      );
      final ch = clinicSettingsChanges(
        before,
        const ClinicSettings(
          clinicId: 'c1',
          phones: <String>['1', '3'],
          fourEyes: true,
        ),
      );
      expect(ch.keys.toSet(), <String>{'address', 'phones'});
      expect(ch['address'], isNull);
      expect(ch['phones'], <String>['1', '3']);
      // Первого сохранения нет документа: всё заданное — изменение.
      expect(clinicSettingsChanges(null, before).keys.toSet(), <String>{
        'address',
        'phones',
        'four_eyes',
      });
    });
  });

  group('что уходит в документ', () {
    test('создание: только известные ключи, clinic_id = id, метки автора', () {
      final data = clinicSettingsCreateData(
        const ClinicSettings(
          clinicId: 'ibs',
          legalName: 'ОсОО «Ибн Сина»',
          phones: <String>['+996 555 000 000'],
          fourEyes: true,
        ),
        uid: 'u1',
      );
      expect(kClinicSettingsKeys.containsAll(data.keys), isTrue);
      expect(data['clinic_id'], 'ibs');
      expect(data['created_by'], 'u1');
      expect(data['updated_by'], 'u1');
      expect(data['created_at'], isA<FieldValue>());
      expect(data['updated_at'], isA<FieldValue>());
      // Незаданное не пишется пустым — его просто нет.
      expect(data.containsKey('inn'), isFalse);
      expect(data.containsKey('logo_png'), isFalse);
    });

    test('правка: стёртое удаляется, закреплённое не трогается', () {
      final data = clinicSettingsUpdateData(<String, Object?>{
        'address': null,
        'inn': '1',
      }, uid: 'u2');
      expect(data['address'], isA<FieldValue>());
      expect(data['inn'], '1');
      expect(data['updated_by'], 'u2');
      expect(data['updated_at'], isA<FieldValue>());
      for (final k in <String>['clinic_id', 'created_by', 'created_at']) {
        expect(data.containsKey(k), isFalse, reason: k);
      }
    });

    test('журнал: логотип — словом, не картинкой', () {
      final ch = <String, Object?>{'logo_png': 'iVBORw0KGgo' * 100, 'inn': '7'};
      final summary = clinicSettingsAuditSummary(ch);
      expect(summary, contains('Логотип — обновлён'));
      expect(summary, contains('ИНН — «7»'));
      expect(summary.contains('iVBOR'), isFalse);
      // Форма журнала с 5б — «было/стало»; логотип словом.
      expect(clinicSettingsAuditChanges(ch)['logo_png'], <String, Object?>{
        'from': null,
        'to': 'есть',
      });
      expect(clinicSettingsAuditChanges(ch)['inn'], <String, Object?>{
        'from': null,
        'to': '7',
      });
      // Логотип заменили другим — правка видна, хотя «есть → есть».
      expect(
        clinicSettingsAuditChanges(
          <String, Object?>{'logo_png': 'B'},
          before: <String, Object?>{'logo_png': 'A'},
        )['logo_png'],
        <String, Object?>{'from': 'есть', 'to': 'обновлён'},
      );
    });
  });

  group('сверка с сервером перед записью', () {
    const a = ClinicSettings(clinicId: 'ibs', legalName: 'А', inn: '1');
    test('документа нет — не устарело', () {
      expect(clinicSettingsStale(null, null), isFalse);
      expect(clinicSettingsStale(a, null), isFalse);
    });
    test('форма открыта на пустых, а на сервере реквизиты — устарело', () {
      expect(clinicSettingsStale(null, a), isTrue);
    });
    test('на сервере пустой документ — не устарело', () {
      expect(
        clinicSettingsStale(null, const ClinicSettings(clinicId: 'ibs')),
        isFalse,
      );
    });
    test('то же содержимое (время правки не сравнивается) — не устарело', () {
      expect(
        clinicSettingsStale(
          a,
          ClinicSettings(
            clinicId: 'ibs',
            legalName: 'А',
            inn: '1',
            updatedAt: DateTime(2026, 12, 4),
          ),
        ),
        isFalse,
      );
    });
    test('кто-то поменял поле — устарело', () {
      expect(
        clinicSettingsStale(
          a,
          const ClinicSettings(clinicId: 'ibs', legalName: 'Б', inn: '1'),
        ),
        isTrue,
      );
    });
    test('отказ — словами, что ничего не записано', () {
      expect(
        const ClinicSettingsStaleException().message,
        contains('Ничего не записано'),
      );
    });
  });
}
