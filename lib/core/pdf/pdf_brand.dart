import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/clinic_settings/data/clinic_settings_repository.dart';
import '../../features/clinic_settings/domain/clinic_settings.dart';
import '../../features/clinics/data/clinics_repository.dart';
import '../../features/clinics/domain/clinic.dart';
import '../auth/clinic_scope.dart';
import 'clinic_letterhead.dart';

/// Бренд печатных бланков — шапка и подвал, одинаковые для всех PDF.
///
/// Появился, чтобы убрать живой баг мультиарендности: во ВСЕХ шести PDF-модулях
/// (`analysis_pdf`, `analyses_journal_pdf`, `fibroscan_pdf`,
/// `fibroscan_journal_pdf`, `warehouse_pdf`, `cash_report_pdf`) название
/// «Медицинский центр «Цадмир»» и подпись «Гематологический центр» были
/// захардкожены. Клиника-арендатор с профилем ЛОР печатала бланк
/// гематологического центра «Цадмир» — с чужим названием на документе, который
/// пациент уносит с собой.
///
/// Данные — из НАСТРОЕК клиники (`clinic_settings/{id}`, фаза 1 «Ибн Сина»):
/// юрлицо, ИНН, лицензия, адрес, телефоны, e-mail, логотип. Чего в настройках
/// нет, берётся из документа ТОЙ ЖЕ клиники (`clinics/{id}`) — оттуда бланк
/// печатал до появления настроек. Нет нигде — строка не печатается. Никогда —
/// реквизиты другой клиники или зашитые в код (решение владельца по
/// умолчанию 1, docs/ibn_sina/PLAN.md). Сборка — [pdfBrandFor].
class PdfBrand {
  const PdfBrand({
    required this.title,
    required this.subtitle,
    this.address,
    this.phone,
    this.licenseNo,
    this.stampPng,
    this.logoPng,
    this.legalName,
    this.inn,
    this.email,
    this.headName,
    this.directorName,
    this.labName,
    this.receiptFooter,
  });

  /// Название клиники — крупной строкой в шапке.
  final String title;

  /// Специальность/подзаголовок под названием.
  final String subtitle;

  /// Адрес и телефон — второй строкой шапки (если заполнены). Телефонов в
  /// настройках может быть несколько — здесь они через запятую.
  final String? address;
  final String? phone;

  /// Номер лицензии — в подвале бланка (если заполнен).
  final String? licenseNo;

  /// Штамп клиники — PNG в base64 прямо в документе `clinics/{id}`.
  /// Firebase Storage для этого не нужен: печать помещается в лимит документа
  /// (1 MiB), а лишний сервис ради одной картинки — избыточная сложность.
  final String? stampPng;

  /// Логотип клиники (base64 PNG/JPG) из настроек — слева в шапке.
  final String? logoPng;

  /// Юрлицо и ИНН — строкой реквизитов в шапке (если заданы).
  final String? legalName;
  final String? inn;

  /// E-mail клиники — в контактной строке.
  final String? email;

  /// Руководитель и директор — для подвала бланков анализов (фаза 3);
  /// сейчас бланки их не печатают.
  final String? headName;
  final String? directorName;

  /// «Лаборатория: …» — для бланков анализов (фаза 3).
  final String? labName;

  /// Строка внизу чека.
  final String? receiptFooter;

  /// Фирменная шапка АНАЛИЗОВ — только у ОсОО «Зеленый Мир», у прочих клиник
  /// `null`. Выводится из названия, а не передаётся: бланк, собранный из
  /// старого снимка выдачи (в нём ещё «Ибн Сина»), получает ту же шапку.
  ClinicLetterhead? get letterhead => clinicLetterheadFor(title);

  /// Контактная строка «адрес · телефон · e-mail» (пустая, если реквизитов
  /// нет).
  String get contactLine =>
      <String>[?address, ?phone, ?email].where((s) => s.isNotEmpty).join(' · ');

  /// Строка реквизитов «ОсОО «…» · ИНН 0123…» (пустая, если их нет).
  String get requisitesLine => <String>[
    ?legalName,
    if (inn != null && inn!.isNotEmpty) 'ИНН $inn',
  ].where((s) => s.isNotEmpty).join(' · ');

  /// Фолбэк, когда документ клиники ещё не загружен или недоступен: печатаем
  /// нейтральную шапку, а не чужое название.
  static const PdfBrand fallback = PdfBrand(
    title: 'Медицинский центр',
    subtitle: '',
  );
}

/// Бренд клиники [clinic] с её настройками [settings].
///
/// Правила сборки (C5, решение владельца 1):
///  * поле настроек задано — печатается оно;
///  * не задано — то же поле документа клиники, как печаталось до настроек
///    (адрес, телефон, лицензия; название, специальность и штамп — только
///    оттуда, в настройках их нет);
///  * нет нигде — строки нет.
///
/// Чужое не печатается никогда:
///  * [settings] другой клиники (id не совпадает с [clinic]) отбрасываются;
///  * [clinic], не совпадающая с клиникой сессии [sessionClinicId], — это
///    прежняя клиника, которую подписка отдаёт, пока перечитывает новую
///    после переключения (`valueOrNull` при перезагрузке): тогда
///    [PdfBrand.fallback], а не шапка чужой клиники на чеке этой.
///
/// Клиника без настроек получает РОВНО тот бренд, что печатался до них.
PdfBrand pdfBrandFor({
  required Clinic? clinic,
  ClinicSettings? settings,
  String? sessionClinicId,
}) {
  if (clinic == null) return PdfBrand.fallback;
  if (sessionClinicId != null && clinic.id != sessionClinicId) {
    return PdfBrand.fallback;
  }
  final s = (settings != null && settings.clinicId == clinic.id)
      ? settings
      : null;
  final phones = s?.phones ?? const <String>[];
  final title = correctClinicName(clinic.name);
  // У клиники с фирменной шапкой адрес и почта — из шапки: снимок выдачи и
  // чек должны нести те же реквизиты, что напечатаны на анализе.
  final letterhead = clinicLetterheadFor(title);
  String? fixed(String? v) => v == null ? null : correctClinicName(v);
  return PdfBrand(
    title: title.trim().isEmpty ? PdfBrand.fallback.title : title,
    subtitle: clinic.subtitle,
    address: letterhead?.address ?? s?.address ?? clinic.address,
    // Телефона у «Зеленый Мир» пока нет: место в шапке занимает только номер
    // из «Настроек клиники», а не старый из карточки клиники.
    phone: phones.isNotEmpty
        ? phones.join(', ')
        : (letterhead == null ? clinic.phone : null),
    licenseNo: s?.licenseNo ?? clinic.licenseNo,
    stampPng: clinic.stampPng,
    logoPng: s?.logoPng,
    legalName: fixed(s?.legalName),
    inn: s?.inn,
    email: letterhead?.email ?? s?.email,
    headName: s?.headName,
    directorName: s?.directorName,
    labName: fixed(s?.labName),
    receiptFooter: fixed(s?.receiptFooter),
  );
}

/// Бренд бланков активной клиники. Синхронный (не Async): пока документ
/// клиники грузится или недоступен, отдаётся [PdfBrand.fallback], а печать не
/// должна блокироваться загрузкой. Настройки, которые ещё грузятся или не
/// прочитались, — то же, что их отсутствие: печатается то, что заведено в
/// реестре клиник для ЭТОЙ клиники (экран «Настройки клиники» о сбое
/// скажет сам).
final pdfBrandProvider = Provider<PdfBrand>((ref) {
  final clinic = ref.watch(currentClinicProvider).valueOrNull;
  final settings = ref.watch(clinicSettingsProvider).valueOrNull;
  return pdfBrandFor(
    clinic: clinic,
    settings: settings,
    sessionClinicId: ClinicScope.current,
  );
});
