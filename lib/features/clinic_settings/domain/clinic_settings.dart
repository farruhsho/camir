import 'package:cloud_firestore/cloud_firestore.dart';
import '../../audit/domain/audit_diff.dart';

/// Настройки клиники — документ `clinic_settings/{clinicId}` (docs/ibn_sina/
/// PLAN.md §2.3, контракт C5 фазы 1).
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ ДОКУМЕНТ, А НЕ ПОЛЯ `clinics/{id}`. Документ клиники
/// слушается живой подпиской каждым рабочим местом и читается правилами на
/// КАЖДОМ запросе (модули, оплата, приостановка). Логотип в 200 КБ там —
/// это 200 КБ на каждое открытие вкладки и лишняя нагрузка на самый горячий
/// путь правил. И пишет его только владелец платформы, а реквизиты своей
/// клиники ведёт её супер-админ. Поэтому в `clinics/{id}` остаётся
/// коммерческое и то, что нужно правилам, а реквизиты, логотип и параметры
/// бланков — здесь.
///
/// Id документа — id клиники, поле `clinic_id` равно ему (правила это
/// проверяют). Отсутствие поля — «не задано», а не пустая строка: бланк
/// тогда берёт значение из `clinics/{id}` той же клиники или не печатает
/// строку вовсе (см. `pdfBrandFor`).
class ClinicSettings {
  const ClinicSettings({
    required this.clinicId,
    this.legalName,
    this.inn,
    this.licenseNo,
    this.address,
    this.phones = const <String>[],
    this.email,
    this.logoPng,
    this.headName,
    this.directorName,
    this.labName,
    this.shortCode,
    this.fourEyes,
    this.receiptFooter,
    this.createdBy,
    this.createdAt,
    this.updatedBy,
    this.updatedAt,
    this.platformMedicalReadUntil,
  });

  /// Клиника — id документа.
  final String clinicId;

  /// Юридическое лицо («ОсОО «…»»).
  final String? legalName;

  /// ИНН — только цифры.
  final String? inn;

  /// Номер лицензии на медицинскую деятельность.
  final String? licenseNo;
  final String? address;

  /// Телефоны клиники (до [kClinicPhonesMax]).
  final List<String> phones;
  final String? email;

  /// Логотип — PNG/JPG в base64 (до [kClinicLogoMaxBase64] символов).
  final String? logoPng;

  /// Руководитель клиники и директор — для подвала бланков (фаза 3).
  final String? headName;
  final String? directorName;

  /// Строка «Лаборатория: …» на бланках анализов (фаза 3).
  final String? labName;

  /// Короткий код клиники для QR и кода пробирки (`^[A-Z0-9]{2,6}$`).
  final String? shortCode;

  /// «Четыре глаза»: результат утверждает не тот, кто вносил. Хранится с
  /// фазы 1, действует с фазы 3. `null` — ещё не сохраняли.
  final bool? fourEyes;

  /// Строка внизу чека.
  final String? receiptFooter;

  final String? createdBy;
  final DateTime? createdAt;
  final String? updatedBy;
  final DateTime? updatedAt;

  /// Разрешение владельцу платформы читать медданные клиники до этого
  /// момента (фаза 5ж, `platform_medical_read_until`); `null` — закрыто
  /// (нет поля, `null` или не Timestamp — как в правилах: отказ).
  ///
  /// В [fields] НЕ входит: форма настроек его не пишет (общие ветки правил
  /// этот ключ запрещают), пишет только `setPlatformMedGrant` супер-админа
  /// клиники. И сверка «настройки изменились, пока форма была открыта» его
  /// не видит: выданное в это время разрешение не делает правку реквизитов
  /// устаревшей.
  final DateTime? platformMedicalReadUntil;

  /// Документ из Firestore. [id] — id документа (он же клиника).
  ///
  /// Пустые строки — «не задано» (`null`): так их и печатает бланк. Телефон
  /// не строкой (мусор ручной правки в консоли) отбрасывается, а не
  /// печатается как «5».
  factory ClinicSettings.fromMap(String id, Map<String, dynamic> m) {
    String? str(dynamic v) {
      if (v is! String) return null;
      final s = v.trim();
      return s.isEmpty ? null : s;
    }

    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    final rawPhones = m['phones'];
    return ClinicSettings(
      clinicId: id,
      legalName: str(m['legal_name']),
      inn: str(m['inn']),
      licenseNo: str(m['license_no']),
      address: str(m['address']),
      phones: rawPhones is List
          ? List<String>.unmodifiable(<String>[
              for (final p in rawPhones)
                if (p is String && p.trim().isNotEmpty) p.trim(),
            ])
          : const <String>[],
      email: str(m['email']),
      logoPng: str(m['logo_png']),
      headName: str(m['head_name']),
      directorName: str(m['director_name']),
      labName: str(m['lab_name']),
      shortCode: str(m['short_code']),
      fourEyes: m['four_eyes'] is bool ? m['four_eyes'] as bool : null,
      receiptFooter: str(m['receipt_footer']),
      createdBy: str(m['created_by']),
      createdAt: ts(m['created_at']),
      updatedBy: str(m['updated_by']),
      updatedAt: ts(m['updated_at']),
      platformMedicalReadUntil: ts(m['platform_medical_read_until']),
    );
  }

  /// Поля настроек в виде, в каком их пишет клиент: `null` — поля нет.
  Map<String, Object?> get fields => <String, Object?>{
    'legal_name': legalName,
    'inn': inn,
    'license_no': licenseNo,
    'address': address,
    'phones': phones.isEmpty ? null : phones,
    'email': email,
    'logo_png': logoPng,
    'head_name': headName,
    'director_name': directorName,
    'lab_name': labName,
    'short_code': shortCode,
    'four_eyes': fourEyes,
    'receipt_footer': receiptFooter,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// Пределы — те же, что проверяют правила (`clinic_settings`, C5)
// ─────────────────────────────────────────────────────────────────────────────
//
// ЗАЧЕМ ДУБЛЬ В КЛИЕНТЕ. Правила отклоняют слишком длинное значение тем же
// permission-denied, что и чужую клинику, — и супер-админ читал бы
// «Недостаточно прав» из-за лишней буквы в адресе. Форма проверяет те же
// пределы сама и говорит, что именно не так.

/// Текстовые поля и их предел длины (символов).
const Map<String, int> kClinicSettingsTextMax = <String, int>{
  'legal_name': 200,
  'license_no': 100,
  'address': 300,
  'email': 120,
  'head_name': 120,
  'director_name': 120,
  'lab_name': 200,
  'receipt_footer': 300,
};

/// Не больше стольких телефонов.
const int kClinicPhonesMax = 5;

/// Длина одного телефона.
const int kClinicPhoneMax = 40;

/// Длина ИНН (только цифры).
const int kClinicInnMax = 20;

/// Логотип в base64 — не длиннее (≈ 205 КБ картинки). Документ Firestore
/// ограничен 1 MiB, и настройки не должны становиться файловым хранилищем.
const int kClinicLogoMaxBase64 = 280000;

/// Короткий код клиники.
final RegExp kClinicShortCodePattern = RegExp(r'^[A-Z0-9]{2,6}$');

/// Ключи, которые клиент пишет в документ. Правила запрещают все прочие
/// (C5: «unknown keys denied»); `test/clinic_settings_test.dart` сверяет, что
/// клиент не пишет ничего сверх этого списка.
const Set<String> kClinicSettingsKeys = <String>{
  'clinic_id',
  'legal_name',
  'inn',
  'license_no',
  'address',
  'phones',
  'email',
  'logo_png',
  'head_name',
  'director_name',
  'lab_name',
  'short_code',
  'four_eyes',
  'receipt_footer',
  'created_by',
  'created_at',
  'updated_by',
  'updated_at',
  // Фаза 5д: запись настроек — парой с журналом (commitAuditedTransaction
  // ставит id записи журнала), правила (`settingsAudited`) её требуют.
  'change_id',
  // Фаза 5ж: разрешение владельцу платформы на медданные. Пишет ТОЛЬКО
  // `ClinicSettingsRepository.setPlatformMedGrant` (супер-админ клиники);
  // форма настроек его не пишет — его нет в `ClinicSettings.fields`.
  'platform_medical_read_until',
};

/// Подписи полей — для формы и журнала.
const Map<String, String> kClinicSettingsLabels = <String, String>{
  'legal_name': 'Юридическое лицо',
  'inn': 'ИНН',
  'license_no': 'Лицензия',
  'address': 'Адрес',
  'phones': 'Телефоны',
  'email': 'E-mail',
  'logo_png': 'Логотип',
  'head_name': 'Руководитель',
  'director_name': 'Директор',
  'lab_name': 'Лаборатория',
  'short_code': 'Короткий код',
  'four_eyes': 'Двойная проверка результатов',
  'receipt_footer': 'Строка внизу чека',
};

/// Ошибка текстового поля [key] или `null`.
String? validateClinicSettingsText(String key, String? raw) {
  final v = (raw ?? '').trim();
  final max = kClinicSettingsTextMax[key];
  if (max != null && v.length > max) return 'Не длиннее $max символов';
  if (key == 'email' && v.isNotEmpty && !_email.hasMatch(v)) {
    return 'Адрес вида name@mail.kg — без пробелов';
  }
  return null;
}

final RegExp _email = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

/// Ошибка ИНН или `null` (пусто — можно).
String? validateClinicInn(String? raw) {
  final v = (raw ?? '').trim();
  if (v.isEmpty) return null;
  if (!RegExp(r'^[0-9]+$').hasMatch(v)) return 'Только цифры';
  if (v.length > kClinicInnMax) return 'Не длиннее $kClinicInnMax цифр';
  return null;
}

/// Ошибка телефона или `null` (пусто — строка просто не сохранится).
String? validateClinicPhone(String? raw) {
  final v = (raw ?? '').trim();
  if (v.length > kClinicPhoneMax) return 'Не длиннее $kClinicPhoneMax символов';
  return null;
}

/// Ошибка короткого кода или `null` (пусто — можно).
String? validateClinicShortCode(String? raw) {
  final v = (raw ?? '').trim();
  if (v.isEmpty) return null;
  if (!kClinicShortCodePattern.hasMatch(v)) {
    return 'От 2 до 6 заглавных латинских букв и цифр, например ZMIR';
  }
  return null;
}

/// Ошибка логотипа или `null`.
String? validateClinicLogo(String? base64) {
  if (base64 == null) return null;
  if (base64.length > kClinicLogoMaxBase64) {
    return 'Логотип слишком большой: нужен файл до '
        '${kClinicLogoMaxBase64 * 3 ~/ 4 ~/ 1024} КБ';
  }
  return null;
}

/// Все ошибки черновика [s] (ключ поля → текст); пусто — можно сохранять.
Map<String, String> validateClinicSettings(ClinicSettings s) {
  final out = <String, String>{};
  void put(String key, String? error) {
    if (error != null) out[key] = error;
  }

  for (final key in kClinicSettingsTextMax.keys) {
    put(key, validateClinicSettingsText(key, s.fields[key] as String?));
  }
  put('inn', validateClinicInn(s.inn));
  put('short_code', validateClinicShortCode(s.shortCode));
  put('logo_png', validateClinicLogo(s.logoPng));
  if (s.phones.length > kClinicPhonesMax) {
    out['phones'] = 'Не больше $kClinicPhonesMax телефонов';
  } else {
    for (final p in s.phones) {
      final e = validateClinicPhone(p);
      if (e != null) {
        out['phones'] = e;
        break;
      }
    }
  }
  return out;
}

/// Что поменялось между сохранённым [before] (`null` — документа нет) и
/// черновиком [after]: ключ поля → новое значение (`null` — поле стёрто).
/// Пусто — писать нечего.
Map<String, Object?> clinicSettingsChanges(
  ClinicSettings? before,
  ClinicSettings after,
) {
  final was = before?.fields ?? const <String, Object?>{};
  final now = after.fields;
  final out = <String, Object?>{};
  for (final e in now.entries) {
    final a = was[e.key];
    final b = e.value;
    final same = (a is List && b is List) ? _sameList(a, b) : a == b;
    if (!same) out[e.key] = b;
  }
  return out;
}

/// Настройки на сервере ([server], `null` — документа нет) уже не те, с
/// которых форма начала правку ([base], `null` — открыта на пустых).
///
/// Сравнивается содержимое, а не время правки: своя только что записанная
/// версия приходит сначала без серверного времени.
bool clinicSettingsStale(ClinicSettings? base, ClinicSettings? server) {
  if (server == null) return false;
  return clinicSettingsChanges(base, server).isNotEmpty;
}

bool _sameList(List<Object?> a, List<Object?> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Строка журнала о правке настроек: подписи полей и новые значения.
/// Логотип в журнал не пишется (картинка в base64) — только «обновлён» или
/// «удалён».
String clinicSettingsAuditSummary(Map<String, Object?> changes) {
  String value(String key, Object? v) {
    if (key == 'logo_png') return v == null ? 'удалён' : 'обновлён';
    if (v == null) return 'очищено';
    if (v is bool) return v ? 'включена' : 'выключена';
    if (v is List) return v.join(', ');
    return '«$v»';
  }

  return 'Настройки клиники: ${[for (final e in changes.entries) '${kClinicSettingsLabels[e.key] ?? e.key} — ${value(e.key, e.value)}'].join('; ')}';
}

/// Изменения для журнала в единой форме «было/стало» ([auditDiff], фаза 5б)
/// — без картинки логотипа: вместо неё «есть» / «нет».
///
/// [changes] — новые значения изменённых полей ([clinicSettingsChanges]),
/// [before] — значения этих полей до записи (нет документа — пусто).
Map<String, Object?> clinicSettingsAuditChanges(
  Map<String, Object?> changes, {
  Map<String, Object?> before = const <String, Object?>{},
}) {
  Object? shown(String key, Object? v) =>
      key == 'logo_png' ? (v == null ? null : 'есть') : v;
  final diff = auditDiff(
    <String, Object?>{for (final k in changes.keys) k: shown(k, before[k])},
    <String, Object?>{
      for (final e in changes.entries) e.key: shown(e.key, e.value),
    },
  );
  // Логотип заменили другим: «есть → есть» сравнение бы съело, а правка
  // была — пишем словом.
  if (changes.containsKey('logo_png') && !diff.containsKey('logo_png')) {
    diff['logo_png'] = <String, Object?>{'from': 'есть', 'to': 'обновлён'};
  }
  return diff;
}
