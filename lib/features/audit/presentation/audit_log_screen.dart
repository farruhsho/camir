import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/search/patient_search_index.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/audit_repository.dart';
import '../domain/audit_entry.dart';
import '../../../core/utils/date_range.dart';

/// Экран «Журнал изменений» — только для чтения (гейт по праву `audit.read`).
///
/// Показывает последние записи аудита (кто/что/когда изменил) списком;
/// тап по строке открывает полную карточку со всеми полями, включая детали
/// изменений. Журнал append-only — правки/удаления тут нет.
class AuditLogScreen extends ConsumerStatefulWidget {
  const AuditLogScreen({super.key});

  @override
  ConsumerState<AuditLogScreen> createState() => _AuditLogScreenState();
}

class _AuditLogScreenState extends ConsumerState<AuditLogScreen> {
  /// Период разбора. По умолчанию — неделя: вопрос «кто это сделал вчера»
  /// задают чаще всего, а последние 300 записей без выбора периода в
  /// работающей клинике покрывали два-три дня, и ответа на него не было.
  late DateRange _range = _lastDays(7);

  /// Фильтры. `null` — «все». Строятся из ЗАГРУЖЕННЫХ записей, поэтому в
  /// списке нет пунктов, которые ничего не находят.
  String? _module;
  String? _action;
  String _query = '';

  static DateRange _lastDays(int days) {
    final now = DateTime.now();
    return DateRange(now.subtract(Duration(days: days - 1)), now);
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final canRead = user?.can('audit.read') ?? false;

    if (!canRead) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Журнал изменений')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Раздел доступен сотрудникам с правом на просмотр журнала '
              'изменений.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final log = ref.watch(auditForPeriodProvider(_range));
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Журнал изменений'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(auditForPeriodProvider(_range)),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<AuditPage>(
          value: log,
          onRetry: () => ref.invalidate(auditForPeriodProvider(_range)),
          builder: (page) {
            final items = _applyFilters(page.entries);
            if (items.isEmpty) {
              final filtered =
                  _module != null || _action != null || _query.isNotEmpty;
              // Разные причины пустоты — разный текст: иначе человек решит,
              // что журнал не работает.
              //
              // Усечённая выборка — отдельный случай. РАНЬШЕ здесь стояло
              // «записей нет. Снимите фильтры или расширьте период» даже
              // тогда, когда за период записей было больше, чем прочитано:
              // нужная операция лежала в непрочитанном хвосте, директор
              // заключал, что её не было, а совет РАСШИРИТЬ период уводил ещё
              // дальше от прочитанной части. Помочь может только сужение.
              final String emptyText;
              if (page.truncated) {
                emptyText =
                    'Среди ${page.entries.length} самых свежих записей '
                    '${_range.label} совпадений нет. Но записей за этот '
                    'период больше, чем удалось прочитать, — это НЕ значит, '
                    'что операции не было. Сузьте период.';
              } else if (filtered) {
                emptyText =
                    'По выбранным фильтрам ${_range.label} записей нет. '
                    'Снимите фильтры или расширьте период.';
              } else {
                emptyText = 'Записей в журнале ${_range.label} нет.';
              }
              return Column(
                children: [
                  _filterBar(page.entries),
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          emptyText,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: page.truncated
                                ? AppColors.amber
                                : AppColors.sub,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            }
            // Строки разбиты по ДНЯМ. Плоская лента из сотен записей — это и
            // есть «последовательности нет»: глаз не находит, где кончился
            // вторник и начался понедельник, а разбор всегда идёт по дню.
            final rows = _withDayHeaders(items);
            return Column(
              children: [
                _filterBar(items),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 820),
                      child: RefreshIndicator(
                        onRefresh: () async =>
                            ref.invalidate(auditForPeriodProvider(_range)),
                        child: ListView.separated(
                          padding: const EdgeInsets.all(16),
                          // Плашка об усечении — ПЕРВОЙ строкой списка, а не снизу:
                          // прокрутив до конца и не найдя записи, директор заключал,
                          // что операции не было. Узнать о неполноте надо до того,
                          // как он начнёт искать.
                          itemCount: rows.length + (page.truncated ? 1 : 0),
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, i) {
                            if (page.truncated && i == 0) {
                              return Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: AppColors.amberBg,
                                  borderRadius: BorderRadius.circular(
                                    AppColors.rField,
                                  ),
                                ),
                                child: Text(
                                  // «Прочитаны», а не «показаны»: при
                                  // фильтре на экране меньше, чем прочитано.
                                  'Записей ${_range.label} больше, чем '
                                  'удалось прочитать — прочитаны самые свежие '
                                  '${page.entries.length}. '
                                  'Если нужной операции здесь нет, это НЕ '
                                  'значит, что её не было: сузьте период.',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.amber,
                                  ),
                                ),
                              );
                            }
                            final row = rows[page.truncated ? i - 1 : i];
                            return row.header != null
                                ? Padding(
                                    padding: const EdgeInsets.only(
                                      top: 6,
                                      bottom: 2,
                                    ),
                                    child: Text(
                                      row.header!,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 13,
                                        color: AppColors.sub,
                                      ),
                                    ),
                                  )
                                : _AuditRow(entry: row.entry!);
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Применяет фильтры к загруженным записям.
  ///
  /// Фильтрация КЛИЕНТСКАЯ по уже прочитанному периоду, а не запросом:
  /// составные индексы под каждое сочетание «модуль + действие + период»
  /// пришлось бы объявлять десятками, а записей за период немного — они уже
  /// в памяти.
  List<AuditEntry> _applyFilters(List<AuditEntry> all) {
    return [
      for (final e in all)
        if ((_module == null || e.module == _module) &&
            (_action == null || e.action == _action) &&
            auditEntryMatches(e, _query))
          e,
    ];
  }

  /// Вставляет заголовки дней между записями.
  List<({String? header, AuditEntry? entry})> _withDayHeaders(
    List<AuditEntry> items,
  ) {
    final out = <({String? header, AuditEntry? entry})>[];
    String? lastDay;
    for (final e in items) {
      final day = _dayKey(e.createdAt);
      if (day != lastDay) {
        out.add((header: _dayTitle(e.createdAt), entry: null));
        lastDay = day;
      }
      out.add((header: null, entry: e));
    }
    return out;
  }

  static String _dayKey(DateTime? t) =>
      t == null ? 'нет даты' : '${t.year}-${t.month}-${t.day}';

  /// «Сегодня» / «Вчера» / «14.11.2026».
  ///
  /// Записи без серверного времени (ещё не ушедшие на сервер) попадают в свою
  /// группу: подставлять им сегодняшний день значило бы утверждать, когда они
  /// сделаны, а этого никто не знает.
  static String _dayTitle(DateTime? t) {
    if (t == null) return 'Время ещё не подтверждено сервером';
    final now = DateTime.now();
    final d = DateTime(t.year, t.month, t.day);
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(d).inDays;
    if (diff == 0) return 'Сегодня';
    if (diff == 1) return 'Вчера';
    return '${t.day.toString().padLeft(2, '0')}.'
        '${t.month.toString().padLeft(2, '0')}.${t.year}';
  }

  /// Панель фильтров: период, модуль, действие, поиск.
  ///
  /// Пункты модуля и действия строятся ИЗ ЗАГРУЖЕННЫХ записей: список, где
  /// половина пунктов ничего не находит, хуже отсутствия фильтра — человек
  /// решает, что фильтр сломан.
  Widget _filterBar(List<AuditEntry> all) {
    final modules = <String>{for (final e in all) e.module}.toList()
      ..sort((a, b) => auditModuleLabel(a).compareTo(auditModuleLabel(b)));
    final actions = <String>{for (final e in all) e.action}.toList()
      ..sort((a, b) => auditActionLabel(a).compareTo(auditActionLabel(b)));

    return Container(
      color: AppColors.bg,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Период — быстрыми кнопками: «кто это сделал вчера» и «что
              // было за месяц» — два самых частых вопроса к журналу.
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in const <({String label, int days})>[
                    (label: 'Сегодня', days: 1),
                    (label: '7 дней', days: 7),
                    (label: '30 дней', days: 30),
                  ])
                    ChoiceChip(
                      label: Text(p.label),
                      selected: _isLastDays(p.days),
                      onSelected: (_) =>
                          setState(() => _range = _lastDays(p.days)),
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.date_range, size: 16),
                    label: Text(_isCustom() ? _range.label : 'Период…'),
                    onPressed: _pickRange,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: _module,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Раздел',
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Все разделы'),
                        ),
                        for (final m in modules)
                          DropdownMenuItem<String?>(
                            value: m,
                            child: Text(auditModuleLabel(m)),
                          ),
                      ],
                      onChanged: (v) => setState(() => _module = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: _action,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Действие',
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Любое действие'),
                        ),
                        for (final a in actions)
                          DropdownMenuItem<String?>(
                            value: a,
                            child: Text(auditActionLabel(a)),
                          ),
                      ],
                      onChanged: (v) => setState(() => _action = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                decoration: const InputDecoration(
                  labelText: 'Поиск: пациент, сумма, сотрудник',
                  prefixIcon: Icon(Icons.search, size: 18),
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _isLastDays(int days) {
    final want = _lastDays(days);
    return _range.fromIso == want.fromIso && _range.toIso == want.toIso;
  }

  bool _isCustom() => !_isLastDays(1) && !_isLastDays(7) && !_isLastDays(30);

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _range.from, end: _range.to),
      helpText: 'Период журнала',
      saveText: 'Выбрать',
    );
    if (picked == null || !mounted) return;
    setState(() => _range = DateRange(picked.start, picked.end));
  }
}

/// Подходит ли запись журнала под строку поиска.
///
/// РАНЬШЕ сравнение шло через `toLowerCase().contains`, и поле с подписью
/// «Поиск: пациент, сумма, сотрудник» обещало больше, чем умело:
///   * суммы в описаниях пишет `formatMoney` — с неразрывным пробелом между
///     разрядами («1 500 сом»), и запрос «1500» (как и «1 500» с обычным
///     пробелом) не находил ни одного платежа от тысячи;
///   * «Омурбеков» не находил «Өмүрбеков», «Алешин» — «Алёшин».
/// Экран отвечал «записей нет», и директор делал вывод, что операции не было.
///
/// Теперь запрос и поля приводятся к одному виду через [normalizeForSearch]
/// (тот же, что у поиска картотеки), а пробелы ВНУТРИ числа убираются с обеих
/// сторон. Каждое слово запроса ищется отдельно и в любом из полей: «Иванов
/// 1500» находит «Проведён платёж: Иванов И. · 1 500 сом», хотя подряд эти
/// слова там не стоят.
bool auditEntryMatches(AuditEntry e, String query) {
  final words = _auditSearchForm(query).split(' ').where((w) => w.isNotEmpty);
  if (words.isEmpty) return true;
  // Ищем по тому, что человек видит в строке и в карточке записи.
  final fields = <String>[
    for (final raw in <String?>[
      e.summary,
      e.createdByName,
      e.entity,
      e.entityId,
      e.moduleLabel,
      e.actionLabel,
    ])
      if (raw != null && raw.isNotEmpty) _auditSearchForm(raw),
  ];
  return words.every((w) => fields.any((f) => f.contains(w)));
}

/// Вид строки для сравнения: [normalizeForSearch] плюс склейка разрядов
/// числа («1 500 000» → «1500000»). Склеиваются только цифры, стоящие через
/// пробел, — слова остаются раздельными.
String _auditSearchForm(String raw) => normalizeForSearch(
  raw,
).replaceAllMapped(RegExp(r'(\d) (?=\d)'), (m) => m[1]!);

/// Семантический цвет бейджа для действия.
BadgeKind _kindFor(String action) => switch (action) {
  'create' => BadgeKind.success,
  'update' || 'status_change' || 'role_change' => BadgeKind.info,
  'delete' || 'void' || 'disable' => BadgeKind.danger,
  'refund' || 'archive' => BadgeKind.warning,
  _ => BadgeKind.neutral,
};

/// Одна строка журнала: бейдж действия + модуль/сущность + описание + кто/когда.
class _AuditRow extends StatelessWidget {
  const _AuditRow({required this.entry});

  final AuditEntry entry;

  @override
  Widget build(BuildContext context) {
    final subtitle = entry.summary ?? _entityLine(entry);
    return AppCard(
      padding: const EdgeInsets.all(14),
      onTap: () => _showDetail(context, entry),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    StatusBadge(
                      entry.actionLabel,
                      kind: _kindFor(entry.action),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        entry.moduleLabel,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.ink,
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                  ],
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppColors.sub, fontSize: 13),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  '${entry.whoDisplay} · ${entry.whenDisplay}',
                  style: const TextStyle(color: AppColors.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: AppColors.muted, size: 20),
        ],
      ),
    );
  }
}

/// Строка «сущность №id», когда у записи нет краткого описания.
String _entityLine(AuditEntry e) {
  final parts = <String>[
    if (e.entity.isNotEmpty) e.entity,
    if (e.entityId != null) '№ ${e.entityId}',
  ];
  return parts.join(' ');
}

/// Полная карточка записи журнала: все поля + детали изменений.
Future<void> _showDetail(BuildContext context, AuditEntry e) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: AppColors.card,
      title: Row(
        children: [
          StatusBadge(e.actionLabel, kind: _kindFor(e.action)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              e.moduleLabel,
              style: const TextStyle(
                color: AppColors.ink,
                fontWeight: FontWeight.w800,
                fontSize: 16,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _DetailRow('Действие', e.actionLabel),
              _DetailRow('Модуль', e.moduleLabel),
              if (e.entity.isNotEmpty) _DetailRow('Сущность', e.entity),
              if (e.entityId != null) _DetailRow('ID записи', e.entityId!),
              if (e.summary != null) _DetailRow('Описание', e.summary!),
              _DetailRow('Кто', e.whoDisplay),
              _DetailRow('Когда', e.whenDisplay),
              if (e.hasChanges) ...[
                const SizedBox(height: 12),
                const Text(
                  'Изменения',
                  style: TextStyle(
                    color: AppColors.ink,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 6),
                _ChangesBlock(changes: e.changes),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    ),
  );
}

/// Строка «метка: значение» в карточке детали.
class _DetailRow extends StatelessWidget {
  const _DetailRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(color: AppColors.ink, fontSize: 13.5),
            ),
          ),
        ],
      ),
    );
  }
}

/// Блок деталей изменений: перечисляет пары «поле → значение».
class _ChangesBlock extends StatelessWidget {
  const _ChangesBlock({required this.changes});

  final Map<String, dynamic> changes;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.line2,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final entry in changes.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: RichText(
                text: TextSpan(
                  style: const TextStyle(color: AppColors.ink, fontSize: 13),
                  children: [
                    TextSpan(
                      text: '${entry.key}: ',
                      style: const TextStyle(
                        color: AppColors.sub,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextSpan(text: _fmtValue(entry.value)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Аккуратно приводит значение изменения к строке. Пара «до → после»
/// (`{from/before, to/after}` или список `[до, после]`) показывается как «a → b».
String _fmtValue(dynamic value) {
  if (value == null) return '—';
  if (value is Map) {
    final before = value['from'] ?? value['before'] ?? value['old'];
    final after = value['to'] ?? value['after'] ?? value['new'];
    if (before != null || after != null) {
      return '${_scalar(before)} → ${_scalar(after)}';
    }
    return value.entries.map((e) => '${e.key}: ${_scalar(e.value)}').join(', ');
  }
  if (value is List) {
    if (value.length == 2) return '${_scalar(value[0])} → ${_scalar(value[1])}';
    return value.map(_scalar).join(', ');
  }
  return _scalar(value);
}

String _scalar(dynamic v) => v == null ? '—' : v.toString();
