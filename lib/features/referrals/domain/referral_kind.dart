/// Направления пациента при регистрации — справочник КЛИНИКИ
/// (коллекция Firestore `referral_kinds`, поле `clinic_id`).
///
/// ЗАЧЕМ СПРАВОЧНИК. Раньше направления были тремя константами в коде
/// (`fibroscan`, `analyses`, `consultation`): клиника не могла ни убрать
/// «Анализы», ни добавить «Вакцинацию», а любое изменение списка шло через
/// выпуск новой версии программы. Теперь список ведёт сама клиника (право
/// `services.manage` — то же, что у прайса: услуга с фиксированной ценой
/// принадлежит направлению, и вести их разными ролями значило бы гарантировать
/// расхождение).
///
/// [key] — стабильный слаг, он пишется в `patients.referral` и
/// `visits.referral`. Его нельзя менять после создания: по нему старые карты
/// и приёмы находят свою подпись. Имя ([name]) переименовывается свободно, а
/// приём хранит снимок имени (`visits.referral_name`), поэтому
/// переименование не переписывает историю.
library;

import '../../../core/auth/clinic_types.dart';

/// Направление пациента — один документ `referral_kinds/{clinic}__{key}`.
class ReferralKind {
  const ReferralKind({
    required this.id,
    required this.key,
    required this.name,
    this.active = true,
    this.order = 0,
    this.targetModule,
  });

  /// Id документа. У сохранённых — `{clinic_id}__{key}`; у стандартного
  /// списка из кода ([kStandardReferralKinds]) равен [key].
  final String id;

  /// Стабильный слаг (`^[a-z0-9_-]{1,40}$`), то, что пишется в карту и приём.
  final String key;

  /// Название для экрана («Фиброскан», «Вакцинация»…).
  final String name;

  /// `false` — направление скрыто из выбора, но подпись в истории осталась.
  /// Удалять нельзя: ключ лежит в картах и приёмах.
  final bool active;

  /// Порядок в списке выбора (по возрастанию; равные — по названию).
  final int order;

  /// Раздел (ключ модуля `kMod*`), куда ведёт направление: после оплаты
  /// Регистратура предлагает перейти туда, а при выключенном модуле клиники
  /// направление не предлагается. `null` — у направления нет своего раздела.
  final String? targetModule;

  /// Это стандартный пункт из кода, ещё не сохранённый в базе клиники.
  bool get isUnsaved => !id.contains('__');

  /// Документ без `order` встаёт в конец списка, а не в начало: «нет данных о
  /// порядке» не значит «первый».
  static const int kOrderUnknown = 1 << 20;

  factory ReferralKind.fromMap(String id, Map<String, dynamic> m) {
    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    // Ключ — из поля; у битого документа без поля — из хвоста id
    // (`{clinic}__{key}`), чтобы подпись всё равно нашлась по истории.
    final sep = id.indexOf('__');
    final key = str(m['key']) ?? (sep >= 0 ? id.substring(sep + 2) : id).trim();
    final rawOrder = m['order'];
    return ReferralKind(
      id: id,
      key: key,
      // Без имени — не пустая строка в выпадашке, а подпись по ключу
      // (стандартное имя или «Направление «key»»), см. [referralLabel].
      name: str(m['name']) ?? referralLabel(key, const <ReferralKind>[]),
      active: m['active'] != false,
      order: rawOrder is num ? rawOrder.toInt() : kOrderUnknown,
      targetModule: str(m['target_module']),
    );
  }

  /// Поля документа без служебных (`clinic_id`, `created_*`, `updated_*` —
  /// их ставит репозиторий). `target_module` опускается, когда его нет.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'key': key,
    'name': name.trim(),
    'active': active,
    'order': order,
    if (targetModule != null && targetModule!.isNotEmpty)
      'target_module': targetModule,
  };

  ReferralKind copyWith({
    String? id,
    String? name,
    bool? active,
    int? order,
    String? targetModule,
    bool clearTargetModule = false,
  }) => ReferralKind(
    id: id ?? this.id,
    key: key,
    name: name ?? this.name,
    active: active ?? this.active,
    order: order ?? this.order,
    targetModule: clearTargetModule
        ? null
        : (targetModule ?? this.targetModule),
  );

  @override
  bool operator ==(Object other) =>
      other is ReferralKind &&
      other.id == id &&
      other.key == key &&
      other.name == name &&
      other.active == active &&
      other.order == order &&
      other.targetModule == targetModule;

  @override
  int get hashCode => Object.hash(id, key, name, active, order, targetModule);

  @override
  String toString() => 'ReferralKind($key, $name, active: $active)';
}

/// Стандартный набор направлений гепатологической клиники — с ним стартует
/// любая новая клиника (пока она не сохранила свой список) и его же
/// записывает кнопка «Заполнить стандартными».
///
/// «Анализы» сюда НЕ входят — решение владельца: направление снято. Старые
/// карты и приёмы с `analyses` подписываются по [kLegacyReferralLabels].
const List<ReferralKind> kStandardReferralKinds = <ReferralKind>[
  ReferralKind(
    id: 'fibroscan',
    key: 'fibroscan',
    name: 'Фиброскан',
    order: 0,
    targetModule: kModFibroscan,
  ),
  ReferralKind(
    id: 'vaccination',
    key: 'vaccination',
    name: 'Вакцинация',
    order: 1,
  ),
  ReferralKind(id: 'test', key: 'test', name: 'Тест', order: 2),
  ReferralKind(
    id: 'consultation',
    key: 'consultation',
    name: 'Консультация',
    order: 3,
  ),
  ReferralKind(
    id: 'medication',
    key: 'medication',
    name: 'Лекарство',
    order: 4,
  ),
  ReferralKind(id: 'custom', key: 'custom', name: 'Свои услуги', order: 5),
];

/// Подписи направлений, которые были в коде до справочника. Нужны истории:
/// карта или приём с `analyses` должны показывать «Анализы», а не английский
/// слаг, даже когда в справочнике клиники такого направления нет вовсе.
const Map<String, String> kLegacyReferralLabels = <String, String>{
  'analyses': 'Анализы',
  'fibroscan': 'Фиброскан',
  'consultation': 'Консультация',
};

/// Разделы, в которые может вести направление, и их маршруты.
///
/// Направление ведёт только туда, где есть экран, принимающий пациента
/// (`*PrefillProvider`). Тот же список стоит в firestore.rules
/// (`referral_kinds`: `target_module in [...]`) — сверяет
/// test/r8_referral_kinds_test.dart.
const Map<String, String> kReferralTargetRoutes = <String, String>{
  kModFibroscan: '/fibroscan',
  kModAnalyses: '/analyses',
};

/// Подпись направления [key] для экрана.
///
/// Порядок поиска: справочник клиники [all] (ВКЛЮЧАЯ неактивные — скрытое
/// направление остаётся в истории) → подписи прежних версий
/// [kLegacyReferralLabels] → стандартный набор → для неизвестного ключа
/// «Направление «key»» (никогда не голый английский слаг: раньше карта с
/// неизвестным значением показывала регистратору `analyses`). Пустой ключ —
/// пустая строка.
String referralLabel(String? key, Iterable<ReferralKind> all) {
  final k = key?.trim() ?? '';
  if (k.isEmpty) return '';
  for (final r in all) {
    if (r.key == k && r.name.trim().isNotEmpty) return r.name.trim();
  }
  final legacy = kLegacyReferralLabels[k];
  if (legacy != null) return legacy;
  for (final r in kStandardReferralKinds) {
    if (r.key == k) return r.name;
  }
  return 'Направление «$k»';
}

/// Сортировка для экрана: по [ReferralKind.order], равные — по названию.
List<ReferralKind> sortReferralKinds(Iterable<ReferralKind> kinds) {
  final list = kinds.toList()
    ..sort((a, b) {
      final byOrder = a.order.compareTo(b.order);
      if (byOrder != 0) return byOrder;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  return list;
}

/// Ключ направления: латиница, цифры, `_` и `-`, 1..40 символов. Тот же
/// шаблон проверяют правила.
final RegExp kReferralKeyPattern = RegExp(r'^[a-z0-9_-]{1,40}$');

/// Предел длины названия (то же в правилах).
const int kReferralNameMax = 80;

/// Ошибка названия направления или `null`.
String? validateReferralName(String? name) {
  final n = name?.trim() ?? '';
  if (n.isEmpty) return 'Введите название';
  if (n.length > kReferralNameMax) {
    return 'Не длиннее $kReferralNameMax символов';
  }
  return null;
}

/// Id документа направления: `{clinic_id}__{key}` (так же сверяют правила).
String referralDocId(String clinicId, String key) => '${clinicId}__$key';

/// Стандартные направления, которых у клиники [clinicId] ещё нет среди
/// сохранённых документов [existingDocIds], — что запишет «Заполнить
/// стандартными». Уже сохранённые (в том числе переименованные или скрытые)
/// не трогаются.
List<ReferralKind> missingStandardKinds(
  String clinicId,
  Set<String> existingDocIds,
) => [
  for (final k in kStandardReferralKinds)
    if (!existingDocIds.contains(referralDocId(clinicId, k.key))) k,
];

/// Новый порядок направлений: [idsInOrder] получают 0, 1, 2…, остальные из
/// [existing] встают следом в прежнем порядке; неизвестные id пропускаются.
/// Возвращает только ИЗМЕНИВШИЕСЯ позиции (id → order) — пакет записи не
/// трогает документы, которые и так на месте.
Map<String, int> referralReorder(
  List<ReferralKind> existing,
  List<String> idsInOrder,
) {
  final sorted = sortReferralKinds(existing);
  final known = {for (final k in sorted) k.id: k};
  final seen = <String>{};
  final ordered = <String>[
    for (final id in idsInOrder)
      if (known.containsKey(id) && seen.add(id)) id,
    for (final k in sorted)
      if (seen.add(k.id)) k.id,
  ];
  return {
    for (var i = 0; i < ordered.length; i++)
      if (known[ordered[i]]!.order != i) ordered[i]: i,
  };
}

/// Результат загрузки справочника направлений клиники.
class ReferralKindsLoad {
  const ReferralKindsLoad({
    required this.kinds,
    required this.standardFallback,
    this.fromCache = false,
  });

  /// Направления (все, включая неактивные), отсортированные.
  final List<ReferralKind> kinds;

  /// `true` — у клиники ещё НЕТ сохранённого списка, и [kinds] взяты из
  /// [kStandardReferralKinds]. Экран управления обязан это сказать
  /// («стандартный список — ещё не сохранён для клиники»): иначе пустой
  /// справочник выглядит настроенным.
  final bool standardFallback;

  /// Ответ пришёл из локального кэша без связи с сервером. Вместе с
  /// [standardFallback] это «список клиники неизвестен», а не «не настроен».
  final bool fromCache;

  /// Только активные, в порядке выбора.
  List<ReferralKind> get active => kinds.where((k) => k.active).toList();
}
