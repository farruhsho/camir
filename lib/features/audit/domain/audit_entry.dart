import 'package:cloud_firestore/cloud_firestore.dart';

/// Человеко-читаемые подписи действий аудита (значения поля `action`).
/// Ключи совпадают с контрактом [logAudit]:
/// create|update|delete|void|refund|status_change|role_change|disable|archive.
const Map<String, String> kAuditActionLabels = <String, String>{
  'create': 'Создание',
  'update': 'Изменение',
  'delete': 'Удаление',
  'void': 'Аннулирование',
  'refund': 'Возврат',
  'status_change': 'Смена статуса',
  // Пишутся из VisitRepository.markPaid/markDone. Без этих ключей журнал
  // показывал сырые латинские коды вместо русских подписей.
  'mark_paid': 'Оплата приёма',
  'mark_done': 'Завершение приёма',
  'role_change': 'Смена роли',
  // Доступ сотрудника (фаза 5б): вид отключения и разблокировка — отдельными
  // кодами, с причиной в записи. До 5б было одно «Отключение» (`disable`)
  // без причины.
  'block': 'Блокировка',
  'deactivate': 'Деактивация',
  'unblock': 'Разблокировка',
  // Фаза 5в: письмо-приглашение ушло (`invite_sent_at` сотрудника).
  'invite_sent': 'Отправлено приглашение',
  // Фаза 5г: «Завершить все сеансы» у администратора и «Выйти на всех
  // устройствах» у самого сотрудника — метка `sessions_valid_after`.
  'sessions_end': 'Завершение всех сеансов',
  // Фаза 5е: выдача, продление и отзыв временных прав (`temp_until`) —
  // одной записью с парой «было/стало» карты.
  'temp_rights': 'Временные права',
  // Фаза 5ж: супер-админ клиники открывает или закрывает владельцу
  // платформы доступ к медданным клиники (`clinic_settings`,
  // `platform_medical_read_until`).
  'med_access_open': 'Доступ владельца к медданным: открыт',
  'med_access_close': 'Доступ владельца к медданным: закрыт',
  // Устаревший код (kAuditLegacyActionCodes): так до 5б писались И
  // отключение, И включение. Новые записи его не несут, но старые строки
  // журнала остаются — без подписи директор видел бы `disable`, а поиск по
  // «Отключение» их бы не находил (ревью 5б).
  'disable': 'Отключение / включение (до 5б)',
  'archive': 'Архивирование',
  // Эти пять писались в журнал БЕЗ подписи, и директор видел в графе
  // «Действие» латинские коды: `call`, `cancel`, `contact_opened`,
  // `fiscalize`, `hide`. Разбирая, кто что сделал, он не мог понять половину
  // строк — а журнал изменений существует именно для этого разбора.
  // Расхождение теперь ловит test/audit_labels_guard_test.dart.
  'call': 'Вызов в кабинет',
  'cancel': 'Отмена',
  'contact_opened': 'Открыт телефон пациента',
  'fiscalize': 'Привязан чек ККМ',
  'hide': 'Скрытие',
  // Касса по замку (docs/finance/PLAN.md §2): открытие и закрытие смены с
  // итогами, внесение, корректировка, сторно, операция по исключению «без
  // смены» и выплата процента — отдельными кодами, чтобы журнал можно было
  // отфильтровать именно по ним при разборе недостачи.
  'shift_open': 'Открытие смены',
  'shift_close': 'Закрытие смены',
  'deposit': 'Внесение в кассу',
  'adjust': 'Корректировка кассы',
  'storno': 'Сторно',
  'override': 'Операция без смены (исключение)',
  'payout': 'Выплата процента',
  // Выгрузка бухгалтерского отчёта «Финансов» (Excel, PDF, печать): файл с
  // деньгами клиники уходит из системы, и без записи нельзя ответить, кто и
  // когда его сформировал.
  'export': 'Выгрузка отчёта',
  // Денежная запись, ушедшая в очередь без связи, ПОЗЖЕ отклонена сервером
  // (смену тем временем закрыли): счёт, изъятие или расход не записаны, а
  // деньги могли уже уйти. Без подписи директор видел бы код `rejected`.
  'rejected': 'Отклонено сервером',
  // Фаза 5д: роли клиники и права сотрудников.
  'unarchive': 'Возврат из архива',
  // Правка роли клиники разнесена носителю (запись несёт role_change_id —
  // ссылку на запись правки самой роли).
  'role_propagate': 'Права по новой версии роли',
  // «Привести к роли»: индивидуальные отличия от ролей сняты (с причиной).
  'rights_reset': 'Права приведены к ролям',
};

/// Коды действий, которые код больше НЕ пишет, но которые лежат в журнале
/// клиник с прежних выкаток. Подпись у них обязана остаться (сторож
/// test/audit_labels_guard_test.dart): журнал читают за любой период.
const Set<String> kAuditLegacyActionCodes = <String>{'disable'};

/// Человеко-читаемые подписи модулей (значения поля `module`). Список
/// best-effort: если модуль не найден — показываем исходное значение как есть.
const Map<String, String> kAuditModuleLabels = <String, String>{
  'patients': 'Пациенты',
  'visits': 'Регистратура',
  'reception': 'Регистратура',
  'analyses': 'Анализы',
  'analysis_types': 'Виды анализов',
  'fibroscan': 'Фиброскан',
  'fibroscan_refs': 'Нормы фиброскана',
  'inventory': 'Склад',
  'payments': 'Касса',
  'services': 'Прайс-лист',
  // Справочник направлений клиники (lib/features/referrals): добавление,
  // переименование, скрытие и порядок.
  'referrals': 'Направления',
  'staff': 'Сотрудники',
  'catalog': 'Справочники',
  // Пишется из ClinicsRepository — без ключа в журнале выводилось «clinics».
  'clinics': 'Клиники',
  'orders': 'Назначения',
  'encounters': 'Приёмы врача',
  // Двенадцать модулей писали в журнал без подписи и выводились латиницей.
  // Фильтр по модулю без этого тоже был бесполезен: в списке стояло бы
  // `service_costing` вместо «Себестоимость».
  'attachments': 'Вложения',
  'cabinets': 'Кабинеты',
  'dashboard': 'Дашборд',
  'devices': 'Оборудование',
  'followup': 'Наблюдение (recall)',
  'messaging': 'Сообщения пациентам',
  'notices': 'Экстренные извещения',
  'payroll': 'Выработка и процент',
  'print': 'Печать и бланки',
  'reports': 'Отчёты',
  'service_costing': 'Себестоимость услуг',
  'therapy': 'Курсы терапии',
  // Пишется загрузчиком «Финансов» и экраном ККМ в журнал ошибок
  // (reportError) — тот же код модуля; без подписи фильтр показал бы
  // «finance».
  'finance': 'Финансы и аналитика',
  // Журнал доступа к медданным (фаза 3 «Ибн Сина»): его сбой записи уходит
  // в журнал ошибок (reportError) с этим кодом.
  'access_log': 'Журнал доступа к медданным',
  // Сбой записи самого журнала изменений (фаза 5б): отказ с `session_id` и
  // повтор без него, неудавшаяся запись — в журнал ошибок с этим кодом.
  'audit': 'Журнал изменений',
  // Фаза 5д: роли клиники (roles) и настройки клиники — с 5д своим модулем
  // и обязательной записью журнала. До 5д настройки писались модулем
  // «clinics» (сущность clinic_settings) — такие старые строки остаются.
  'roles': 'Роли клиники',
  'clinic_settings': 'Настройки клиники',
};

/// Подпись действия для экрана: человеческий текст либо сам код.
///
/// Код остаётся видимым намеренно, когда подписи нет: «Неизвестное действие»
/// скрыло бы, ЧТО именно произошло, а код хотя бы поддаётся расследованию.
/// Но появление кода на экране — дефект, и его ловит сторож.
String auditActionLabel(String action) => kAuditActionLabels[action] ?? action;

String auditModuleLabel(String module) => kAuditModuleLabels[module] ?? module;

/// Одна запись «Журнала изменений» из коллекции Firestore `audit`.
///
/// Простой immutable-класс с [fromMap] (по образцу [Patient]) — без Dio/бэкенда.
/// Ключи документа хранятся в snake_case; журнал append-only (пишется через
/// top-level [logAudit], правка/удаление запрещены правилами Firestore).
class AuditEntry {
  const AuditEntry({
    required this.id,
    required this.module,
    required this.entity,
    this.entityId,
    required this.action,
    this.summary,
    this.changes = const <String, dynamic>{},
    this.createdBy,
    this.createdByName,
    this.createdAt,
    this.clinicId,
    this.reason,
    this.sessionId,
    this.section,
    this.userAgent,
    this.buildId,
  });

  /// В журнале какой клиники запись (`clinic_id`).
  final String? clinicId;

  /// Причина действия (фаза 5б): блокировка, разблокировка и т. п.
  final String? reason;

  /// Сеанс автора — `uid__auth_time` (фаза 5б; правила сверяют с токеном).
  final String? sessionId;

  /// Раздел приложения, из которого сделана запись (`/staff`).
  final String? section;

  /// Браузер или система — со слов приложения.
  final String? userAgent;

  /// Сборка приложения — со слов приложения.
  final String? buildId;

  final String id;

  /// Модуль-источник события (напр. `patients`, `payments`).
  final String module;

  /// Тип сущности внутри модуля (напр. `patient`, `payment`).
  final String entity;

  /// Идентификатор затронутого документа (может отсутствовать).
  final String? entityId;

  /// Действие: create|update|delete|void|refund|status_change|role_change|
  /// disable|archive (см. [kAuditActionLabels]).
  final String action;

  /// Короткое человеко-читаемое описание события.
  final String? summary;

  /// Что именно поменялось (произвольная карта «поле → значение / до→после»).
  final Map<String, dynamic> changes;

  /// UID автора события (`FirebaseAuth` uid).
  final String? createdBy;

  /// Имя автора на момент события (best-effort из staff/{uid}).
  final String? createdByName;

  /// Когда произошло (`created_at` из Firestore).
  final DateTime? createdAt;

  /// Русская подпись действия (или исходное значение, если код неизвестен).
  String get actionLabel => kAuditActionLabels[action] ?? action;

  /// Русская подпись модуля (или исходное значение, если модуль неизвестен).
  String get moduleLabel => kAuditModuleLabels[module] ?? module;

  /// Кто выполнил действие: имя, иначе uid, иначе «—».
  String get whoDisplay {
    final name = createdByName?.trim();
    if (name != null && name.isNotEmpty) return name;
    final by = createdBy?.trim();
    if (by != null && by.isNotEmpty) return by;
    return '—';
  }

  /// Есть ли детали изменений (для показа блока «Изменения» в карточке).
  bool get hasChanges => changes.isNotEmpty;

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// Дата-время в формате `ДД.ММ.ГГГГ ЧЧ:ММ` (или «—», если время неизвестно).
  String get whenDisplay {
    final d = createdAt;
    if (d == null) return '—';
    return '${_two(d.day)}.${_two(d.month)}.${d.year.toString().padLeft(4, '0')} '
        '${_two(d.hour)}:${_two(d.minute)}';
  }

  factory AuditEntry.fromMap(Map<String, dynamic> map) {
    DateTime? readTs(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      if (v is String) return DateTime.tryParse(v);
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    Map<String, dynamic> readChanges(dynamic v) {
      if (v is Map) {
        return v.map((k, value) => MapEntry(k.toString(), value));
      }
      return const <String, dynamic>{};
    }

    return AuditEntry(
      id: map['id']?.toString() ?? '',
      module: map['module']?.toString() ?? '',
      entity: map['entity']?.toString() ?? '',
      entityId: str(map['entity_id']),
      action: map['action']?.toString() ?? '',
      summary: str(map['summary']),
      changes: readChanges(map['changes']),
      createdBy: str(map['created_by']),
      createdByName: str(map['created_by_name']),
      createdAt: readTs(map['created_at']),
      clinicId: str(map['clinic_id']),
      reason: str(map['reason']),
      sessionId: str(map['session_id']),
      section: str(map['section']),
      userAgent: str(map['user_agent']),
      buildId: str(map['build_id']),
    );
  }
}
