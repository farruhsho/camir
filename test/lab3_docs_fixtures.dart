// Фикстуры тестов бланка лаборатории (фаза 3 «Ибн Сина», группа D):
// шаблон с разделами, результат по утверждённой версии, карта пациента,
// бренд клиники. Не тест — общий набор для `lab3_docs_*_test.dart`.

import 'dart:convert';
import 'dart:io';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/lab_values.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/lab_refs/domain/analysis_type_version.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

/// Норма «как на бумаге» у строк шаблона: её не должно быть НИГДЕ на бланке.
const String kPaperSentinel = 'БУМАГА-НОРМА 99–100';

/// Шаблон «Анализ мочи» с двумя разделами и строкой без раздела — в
/// черновике с бумажными нормами (их снимок версии не содержит; тесты
/// подают и сам черновик, чтобы поймать утечку при любой подаче).
AnalysisType urineDraft() => const AnalysisType(
  id: 'urine',
  name: 'Анализ мочи',
  resultType: kResultPanel,
  code: 'URINE',
  material: 'моча',
  paperTitle: 'Анализ мочи (как на бумаге)',
  sections: <String>['Физические свойства', 'Микроскопия'],
  components: <AnalysisComponent>[
    AnalysisComponent(
      code: 'COLOR',
      name: 'Цвет',
      valueType: kValueText,
      section: 'Физические свойства',
      paperLabel: kPaperSentinel,
    ),
    AnalysisComponent(
      code: 'PH',
      name: 'pH',
      refs: <RefRule>[RefRule(low: 5, high: 7)],
      printLabel: '5,0–7,0',
      section: 'Физические свойства',
      paperLabel: kPaperSentinel,
    ),
    AnalysisComponent(
      code: 'SG',
      name: 'Удельный вес',
      unit: 'г/мл',
      decimals: 3,
      refs: <RefRule>[RefRule(low: 1.010, high: 1.025)],
      printLabel: '1,010–1,025',
      section: 'Физические свойства',
    ),
    AnalysisComponent(
      code: 'PROT',
      name: 'Белок',
      unit: 'г/л',
      refs: <RefRule>[RefRule(high: 0.14)],
      printLabel: 'до 0,14',
      section: 'Микроскопия',
      paperLabel: kPaperSentinel,
    ),
    AnalysisComponent(
      code: 'LEU',
      name: 'Лейкоциты',
      unit: 'в п/з',
      refs: <RefRule>[
        RefRule(sex: kSexMale, high: 3),
        RefRule(sex: kSexFemale, high: 5),
      ],
      printLabel: 'М до 3 / Ж до 5',
      section: 'Микроскопия',
    ),
    AnalysisComponent(
      code: 'ERY',
      name: 'Эритроциты',
      unit: 'в п/з',
      section: 'Микроскопия',
    ),
    AnalysisComponent(
      code: 'BACT',
      name: 'Бактерии',
      valueType: kValuePosNeg,
      normalOptions: <String>['отрицательно'],
      section: 'Микроскопия',
    ),
    AnalysisComponent(
      code: 'CAST',
      name: 'Цилиндры',
      unit: 'в п/з',
      section: 'Микроскопия',
    ),
    AnalysisComponent(
      code: 'GLU',
      name: 'Глюкоза',
      unit: 'ммоль/л',
      refs: <RefRule>[RefRule(high: 0.8, criticalHigh: 10)],
      printLabel: 'до 0,8',
    ),
  ],
);

/// Утверждённая версия 3 шаблона — так, как её читает приложение
/// (`analysis_type_versions/urine__v3`, снимок без `paper_label`).
AnalysisTypeVersion urineVersion({int version = 3, String typeId = 'urine'}) =>
    AnalysisTypeVersion.fromMap(<String, dynamic>{
      'clinic_id': 'ibn',
      'analysis_type_id': typeId,
      'version': version,
      'snapshot': draftSnapshotMap(urineDraft()),
      'ref_source': 'Вкладыш набора, лот 7',
      'ref_source_kind': 'reagent_insert',
      'change_note': '',
      'approved_by': 'u_head',
      'approved_by_name': 'Заведующая З. З.',
      'approved_at': DateTime.utc(2026, 12, 1),
    }, id: '${typeId}__v$version');

/// Ввод лаборанта: число вне нормы, норма, предел прибора, «+/−» вне
/// нормы, строка без нормы, критическое значение; «Цилиндры» не внесены.
const Map<String, LabInput> kUrineInputs = <String, LabInput>{
  'COLOR': LabInput(text: 'соломенно-жёлтый'),
  'PH': LabInput(number: 8),
  'SG': LabInput(number: 1.015),
  'PROT': LabInput(number: 0.1, qualifier: '<'),
  'LEU': LabInput(number: 7),
  'ERY': LabInput(number: 2),
  'BACT': LabInput(text: 'положительно'),
  'GLU': LabInput(number: 12),
};

/// Документ результата `analyses/an1` — утверждён, со всеми полями P3.
Map<String, dynamic> approvedAnalysisDoc({
  String status = 'approved',
  Object? templateVersion = 3,
  bool withTemplateKey = true,
  bool voided = false,
  String? patientId = 'p1',
  String clinicId = 'ibn',
  String? approvedBy = 'u_head',
}) {
  final type = urineVersion().type;
  final values = measureLabValues(
    type.components,
    kUrineInputs,
    norms: LabNorms.approved(type, 3),
    patientSex: kSexMale,
    age: 46,
  );
  return <String, dynamic>{
    'clinic_id': clinicId,
    'patient_id': ?patientId,
    'full_name': 'Иванов Иван',
    'birth_year': 1980,
    'analysis_type': 'Анализ мочи',
    'analysis_type_id': 'urine',
    if (withTemplateKey) 'template_version': templateVersion,
    'results': [for (final v in values) v.toMap()],
    'date': '2026-12-04',
    if (voided) 'voided': true,
    if (voided) 'void_reason': 'ошибка ввода',
    'status': status,
    'order_id': 'o1',
    'visit_id': 'v1',
    'study_no': 123,
    'study_year': 2026,
    // 09:15, 11:00 и 14:30 по Бишкеку.
    'collected_at': DateTime.utc(2026, 12, 4, 3, 15),
    'performed_by': 'u_tech',
    'performed_by_name': 'Лаборантова Л. Л.',
    'performed_at': DateTime.utc(2026, 12, 4, 5),
    'approved_by': ?approvedBy,
    if (approvedBy != null) 'approved_by_name': 'Заведующая З. З.',
    if (approvedBy != null) 'approved_position': 'заведующая лабораторией',
    if (approvedBy != null) 'approved_at': DateTime.utc(2026, 12, 4, 8, 30),
    'lab_comment': 'Моча мутная',
    'conclusion': 'Признаки инфекции мочевых путей',
  };
}

AnalysisRecord approvedRecord({Map<String, dynamic>? doc}) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      ...(doc ?? approvedAnalysisDoc()),
      'id': 'an1',
    });

/// Карта пациента на момент выдачи.
Patient cardIvanov() => Patient.fromMap(const <String, dynamic>{
  'id': 'p1',
  'mrn': '00042',
  'last_name': 'Иванов',
  'first_name': 'Иван',
  'middle_name': 'Петрович',
  'sex': kSexMale,
  'birth_date': '1980-03-15',
  'birth_year': 1980,
});

/// Бренд «Ибн Сина» со всеми реквизитами.
const PdfBrand kIbnBrand = PdfBrand(
  title: 'Клиника Тест',
  subtitle: 'Лабораторная клиника',
  legalName: 'ОсОО «Клиника Тест»',
  inn: '01234567890123',
  address: 'Бишкек, ул. Тестовая, 1',
  phone: '+996 555 000 000',
  email: 'lab@ibn.kg',
  licenseNo: 'ЛЦ-000123',
  labName: 'Клинико-диагностическая лаборатория',
  logoPng: 'not-a-real-logo',
  stampPng: 'not-a-real-stamp',
);

/// Кириллический шрифт бланков — тот же файл, что грузит приложение.
pw.Font testFont() {
  final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
  return pw.Font.ttf(ByteData.view(bytes.buffer));
}

/// Текст страниц PDF — словами, как их видит человек (по таблице ToUnicode
/// шрифта). Каждая выведенная надпись — отдельный кусок через пробел.
///
/// ЗАЧЕМ. Проверка «содержания» (`LabBlankContent`) не видит вёрстки:
/// повтор шапки таблицы на каждой странице, номер страницы в колонтитуле,
/// водяной знак — это делает только сама вёрстка. Пакет pdf сжимает
/// потоки и нумерует глифы подмножества шрифта заново, поэтому текст
/// восстанавливается по его же карте глиф → Юникод.
List<String> pdfPagesText(List<int> bytes) {
  final text = latin1.decode(bytes);
  final streams = <String>[];
  for (final m in RegExp(r'stream\r?\n').allMatches(text)) {
    final end = text.indexOf('endstream', m.end);
    if (end < 0) continue;
    try {
      streams.add(
        latin1.decode(ZLibDecoder().convert(bytes.sublist(m.end, end))),
      );
    } catch (_) {
      // Не сжатый или не Flate (шрифт, картинка) — не текст страницы.
    }
  }
  final cmap = <String, String>{};
  for (final s in streams.where((s) => s.contains('beginbfchar'))) {
    for (final m in RegExp(
      r'<([0-9A-Fa-f]{4})>\s*<([0-9A-Fa-f]{4,})>',
    ).allMatches(s)) {
      final dst = m.group(2)!;
      cmap[m.group(1)!.toUpperCase()] = String.fromCharCodes([
        for (var i = 0; i + 4 <= dst.length; i += 4)
          int.parse(dst.substring(i, i + 4), radix: 16),
      ]);
    }
  }
  final pages = <String>[];
  for (final s in streams) {
    if (!s.contains(' Tf ') || !(s.contains('TJ') || s.contains('Tj'))) {
      continue;
    }
    final parts = <String>[];
    for (final m in RegExp(r'<([0-9A-Fa-f]+)>').allMatches(s)) {
      final hex = m.group(1)!.toUpperCase();
      final b = StringBuffer();
      for (var i = 0; i + 4 <= hex.length; i += 4) {
        b.write(cmap[hex.substring(i, i + 4)] ?? '?');
      }
      parts.add(b.toString());
    }
    pages.add(parts.join(' '));
  }
  return pages;
}
