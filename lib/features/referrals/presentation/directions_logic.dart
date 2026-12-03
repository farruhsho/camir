/// Чистая логика экрана «Направления и услуги»: раскладка прайса по
/// направлениям, перестановка и стандартный набор услуг. Вынесено из виджета,
/// чтобы проверяться без Firebase (test/r8_directions_screen_test.dart).
library;

import '../../../core/auth/clinic_types.dart';
import '../../../core/search/patient_search_index.dart';
import '../../payments/domain/service_item.dart';
import '../domain/referral_kind.dart';

/// Направление и его услуги на экране.
class DirectionSection {
  const DirectionSection(this.kind, this.services);

  final ReferralKind kind;

  /// Услуги направления: действующие первыми, внутри — по названию.
  final List<ServiceItem> services;
}

/// Прайс, разложенный по направлениям.
class DirectionsLayout {
  const DirectionsLayout({required this.sections, required this.unassigned});

  /// Все направления клиники (включая скрытые) в их порядке.
  final List<DirectionSection> sections;

  /// Услуги «без направления»: заведены до направлений (`referral == null`)
  /// или ссылаются на ключ, которого в справочнике нет. Их не прячут — иначе
  /// услуга с ценой исчезла бы с экрана, на котором её можно перенести.
  final List<ServiceItem> unassigned;
}

int _byActiveThenName(ServiceItem a, ServiceItem b) {
  if (a.active != b.active) return a.active ? -1 : 1;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

/// Раскладывает [services] по [kinds] (порядок направлений сохраняется).
DirectionsLayout layoutDirections(
  List<ReferralKind> kinds,
  List<ServiceItem> services,
) {
  final byKey = <String, List<ServiceItem>>{
    for (final k in kinds) k.key: <ServiceItem>[],
  };
  final unassigned = <ServiceItem>[];
  for (final s in services) {
    final bucket = s.referral == null ? null : byKey[s.referral];
    (bucket ?? unassigned).add(s);
  }
  for (final list in byKey.values) {
    list.sort(_byActiveThenName);
  }
  unassigned.sort(_byActiveThenName);
  return DirectionsLayout(
    sections: [for (final k in kinds) DirectionSection(k, byKey[k.key]!)],
    unassigned: unassigned,
  );
}

/// [ids] с элементом [index], сдвинутым на [delta] (−1 вверх, +1 вниз).
/// Сдвиг за край — список без изменений (кнопка у края и так выключена).
List<String> moveInOrder(List<String> ids, int index, int delta) {
  final to = index + delta;
  if (index < 0 || index >= ids.length || to < 0 || to >= ids.length) {
    return List<String>.of(ids);
  }
  final out = List<String>.of(ids);
  final moved = out.removeAt(index);
  out.insert(to, moved);
  return out;
}

/// Разделы, в которые направление может вести, — для диалога «Новое
/// направление». Пока только «Фиброскан»: у остальных направлений своего
/// экрана, принимающего пациента, нет. Полный список, который допускают
/// правила, — [kReferralTargetRoutes]; этот — его подмножество, выбранное
/// владельцем.
const Map<String, String> kDirectionTargetChoices = <String, String>{
  kModFibroscan: 'Фиброскан',
};

/// Подпись раздела направления для экрана.
String directionTargetLabel(String module) =>
    kDirectionTargetChoices[module] ??
    moduleInfo(module)?.label ??
    'раздел «$module»';

// ── Стандартный набор услуг ───────────────────────────────────────────────

/// Услуга стандартного набора гепатологической клиники.
class StandardService {
  const StandardService(
    this.name,
    this.price,
    this.category,
    this.referral, {
    this.module,
    this.aliases = const <String>[],
  });

  final String name;

  /// Ориентировочная цена, сом; после вставки правится как обычно.
  final num price;
  final String category;

  /// Ключ направления, которому принадлежит услуга.
  final String referral;

  /// Модуль, без которого услугу не оказать (`null` — универсальная).
  /// Платформу продают клиникам разных профилей, и прежняя кнопка
  /// наполнения заливала глазной клинике «Фиброскан печени».
  final String? module;

  /// Прежние названия той же услуги из старого набора. Клиника, нажимавшая
  /// прежнюю кнопку, уже держит «Консультацию гематолога» без направления:
  /// без этого списка новая кнопка завела бы рядом вторую консультацию
  /// («гепатолога»), и в «Кассе» и в группе «Без направления» Регистратуры
  /// стояли бы две. Найденная по прежнему имени услуга получает направление
  /// и сохраняет своё название и цену — переименовать её клиника решит сама.
  final List<String> aliases;
}

/// Стандартный набор услуг для кнопки «Добавить стандартные услуги».
///
/// РАНЬШЕ набор начинался с «Консультации гематолога» — в клинике
/// гепатологии. И услуги ложились в прайс без направления: Регистратура,
/// где услугу теперь выбирают ВНУТРИ направления, показывает такие лишь
/// общей группой «Без направления» при любом направлении.
/// Лабораторные услуги — направление «Тест»: к «Лаборатории» они не
/// привязаны, кровь берут и для сторонней лаборатории.
const List<StandardService> kStandardServices = <StandardService>[
  StandardService(
    'Консультация гепатолога',
    800,
    'Консультации',
    'consultation',
    aliases: <String>['Консультация гематолога'],
  ),
  StandardService(
    'Фиброскан печени (эластометрия)',
    2500,
    'Диагностика',
    'fibroscan',
    module: kModFibroscan,
  ),
  StandardService('ОАК', 350, 'Лаборатория', 'test'),
  StandardService('Биохимия крови', 900, 'Лаборатория', 'test'),
  StandardService('ПЦР', 1200, 'Лаборатория', 'test'),
];

/// Что сделает «Добавить стандартные услуги».
class StandardServicesPlan {
  const StandardServicesPlan({
    required this.toAdd,
    required this.toAssign,
    required this.noPrice,
    required this.hiddenDirection,
  });

  /// Новые услуги (такого названия в прайсе нет).
  final List<StandardService> toAdd;

  /// Уже заведённые услуги с тем же названием, но без направления: им
  /// проставляется направление стандартного набора (цена и название — как
  /// есть). Так клиника, заполнявшая прайс прежней кнопкой, не получает
  /// дублей и не переносит каждую услугу руками.
  final List<(ServiceItem, StandardService)> toAssign;

  /// Те же названия без направления, но БЕЗ цены: перенос требует цены, а
  /// придумывать её нельзя — услуга остаётся «без направления», экран
  /// говорит об этом словами.
  final List<ServiceItem> noPrice;

  /// Стандартные услуги, чьё направление у клиники скрыто или отсутствует:
  /// добавленные туда, они не появились бы в Регистратуре.
  final List<StandardService> hiddenDirection;

  bool get nothingToDo => toAdd.isEmpty && toAssign.isEmpty;
}

/// План наполнения: [existing] — весь прайс клиники (включая снятые с
/// продажи), [activeDirections] — ключи действующих направлений,
/// [moduleOn] — включён ли модуль у клиники.
StandardServicesPlan planStandardServices({
  required List<ServiceItem> existing,
  required Set<String> activeDirections,
  required bool Function(String module) moduleOn,
}) {
  final byName = <String, List<ServiceItem>>{};
  for (final s in existing) {
    byName.putIfAbsent(normalizeForSearch(s.name), () => []).add(s);
  }
  final toAdd = <StandardService>[];
  final toAssign = <(ServiceItem, StandardService)>[];
  final noPrice = <ServiceItem>[];
  final hidden = <StandardService>[];
  for (final std in kStandardServices) {
    if (std.module != null && !moduleOn(std.module!)) continue;
    final same = <ServiceItem>[
      for (final n in <String>[std.name, ...std.aliases])
        ...?byName[normalizeForSearch(n)],
    ];
    if (!activeDirections.contains(std.referral)) {
      // Есть ли смысл говорить — только если услугу добавили бы.
      if (same.isEmpty || same.every((s) => s.referral == null)) {
        hidden.add(std);
      }
      continue;
    }
    if (same.isEmpty) {
      toAdd.add(std);
      continue;
    }
    // Такая услуга уже есть. Направление ставим только той, у которой его
    // нет, — привязку, выбранную клиникой, не перетираем.
    if (same.any((s) => s.referral != null)) continue;
    final withPrice = same.where((s) => s.hasPrice).toList();
    if (withPrice.isEmpty) {
      noPrice.addAll(same);
    } else {
      toAssign.add((withPrice.first, std));
    }
  }
  return StandardServicesPlan(
    toAdd: toAdd,
    toAssign: toAssign,
    noPrice: noPrice,
    hiddenDirection: hidden,
  );
}
