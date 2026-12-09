import 'audit_entry.dart';

/// «Все клиники» в журнале у владельца платформы (фаза 5б, ТЗ 5.10).
///
/// ЗАЧЕМ ТАК. Один запрос «журнал всех клиник за период» отдал бы самые
/// свежие записи самой занятой клиники и ни одной — тихой: «Ибн Сина» с
/// десятком записей в день утонула бы в «Цадмир». Поэтому — запрос по
/// КАЖДОЙ клинике (200 записей за раз, индекс `audit (clinic_id,
/// created_at ↓)` уже есть), слияние по времени и честная пометка по каждой
/// клинике, где прочитаны не все. Квота: не больше 200 чтений на клинику
/// за одно нажатие.

/// Сколько записей одной клиники читать за раз.
const int kAllClinicsAuditPage = 200;

/// Прочитанное по одной клинике.
class ClinicAuditFeed {
  const ClinicAuditFeed({
    required this.clinicId,
    required this.clinicName,
    this.entries = const <AuditEntry>[],
    this.hasMore = false,
    this.cursor,
    this.failed = false,
    this.medClosed = false,
  });

  final String clinicId;
  final String clinicName;

  /// Прочитанные записи, свежие сверху.
  final List<AuditEntry> entries;

  /// За период записей больше, чем прочитано.
  final bool hasMore;

  /// Откуда читать следующую порцию (документ Firestore); домену не нужен.
  final Object? cursor;

  /// Чтение не удалось (нет связи, отказ правил).
  final bool failed;

  /// Нет разрешения клиники на медданные (фаза 5ж): читаются только записи
  /// о сотрудниках, ролях, клинике и настройках (`module in`).
  final bool medClosed;

  /// Следующая порция дописана к прочитанному.
  ClinicAuditFeed append(
    List<AuditEntry> more, {
    required bool hasMore,
    Object? cursor,
  }) => ClinicAuditFeed(
    clinicId: clinicId,
    clinicName: clinicName,
    entries: <AuditEntry>[...entries, ...more],
    hasMore: hasMore,
    cursor: cursor,
    medClosed: medClosed,
  );

  /// Самая старая прочитанная запись (по времени сервера).
  DateTime? get oldest {
    DateTime? min;
    for (final e in entries) {
      final t = e.createdAt;
      if (t != null && (min == null || t.isBefore(min))) min = t;
    }
    return min;
  }
}

/// Записи всех клиник одной лентой, свежие сверху. Записи без времени
/// сервера (ещё не подтверждены) — первыми, как на экране одной клиники.
/// Порядок равных по времени — по порядку клиник (стабильная сортировка).
List<AuditEntry> mergeClinicAudit(List<ClinicAuditFeed> feeds) {
  final all = <(int, AuditEntry)>[];
  var i = 0;
  for (final f in feeds) {
    for (final e in f.entries) {
      all.add((i++, e));
    }
  }
  all.sort((a, b) {
    final ta = a.$2.createdAt;
    final tb = b.$2.createdAt;
    if (ta == null && tb == null) return a.$1.compareTo(b.$1);
    if (ta == null) return -1;
    if (tb == null) return 1;
    final c = tb.compareTo(ta);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final x in all) x.$2];
}

/// Граница полноты слитой ленты: старше неё у клиник, прочитанных не до
/// конца, могут быть записи, которых в ленте нет. `null` — лента полная.
///
/// Это САМОЕ ПОЗДНЕЕ из «самых старых прочитанных» среди неполных клиник:
/// выше него в ленте есть всё, ниже — только то, что успели прочитать.
DateTime? allClinicsHorizon(List<ClinicAuditFeed> feeds) {
  DateTime? h;
  for (final f in feeds) {
    if (!f.hasMore) continue;
    final o = f.oldest;
    if (o != null && (h == null || o.isAfter(h))) h = o;
  }
  return h;
}

String _two(int v) => v.toString().padLeft(2, '0');

String _dt(DateTime d) =>
    '${_two(d.day)}.${_two(d.month)}.${d.year} ${_two(d.hour)}:${_two(d.minute)}';

/// Клинику стоит читать по «Загрузить ещё»: прочитаны не все — или чтение
/// не удалось. Упавшее чтение повторяется с того же места: курсор и
/// прочитанное [AuditRepository.clinicPage] при сбое сохраняет (первое
/// чтение — с начала периода). Иначе, если неполной оставалась только
/// упавшая клиника, кнопка пропадала и дочитать можно было лишь полным
/// «Обновить» — всё заново, с квотой (ревью 5б).
bool clinicFeedWantsMore(ClinicAuditFeed f) => f.hasMore || f.failed;

/// Пометки по клиникам: где прочитаны не все и где чтение не удалось.
/// Пусто — прочитано всё. Упавшее «Загрузить ещё» не стирает уже
/// прочитанное — и пометка говорит, что записи клиники в ленте ЕСТЬ, но
/// дальше чтение не удалось (ревью 5б: раньше над 200 строками «Цадмир»
/// стояло «записей этой клиники в ленте нет»).
List<String> allClinicsNotes(List<ClinicAuditFeed> feeds) => <String>[
  // Фаза 5ж (ТЗ 5.10): клиника без разрешения на медданные — показаны
  // только записи о сотрудниках, ролях, клинике и настройках.
  for (final f in feeds)
    if (f.medClosed)
      '«${f.clinicName}»: нет разрешения клиники на медданные — показаны '
          'только записи о сотрудниках, ролях, клинике и настройках клиники.',
  for (final f in feeds)
    if (f.failed && f.entries.isEmpty)
      '«${f.clinicName}»: журнал не прочитан — нет связи или доступа. '
          'Записей этой клиники в ленте нет — «Загрузить ещё» повторит чтение.'
    else if (f.failed)
      '«${f.clinicName}»: прочитаны последние ${f.entries.length}'
          '${f.oldest == null ? '' : ' (с ${_dt(f.oldest!)})'}, '
          'дальше чтение не удалось — нет связи или доступа. '
          'Более ранних записей этой клиники в ленте нет — «Загрузить ещё» '
          'повторит чтение.'
    else if (f.hasMore)
      '«${f.clinicName}»: прочитаны не все — последние '
          '${f.entries.length}'
          '${f.oldest == null ? '' : ' (с ${_dt(f.oldest!)})'}. '
          'Более ранних записей этой клиники в ленте нет — «Загрузить ещё».',
];
