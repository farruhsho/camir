import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../data/services_repository.dart';
import '../domain/service_item.dart';

/// Выбор услуг прайса: поиск и отметка нескольких позиций — ОДИН виджет
/// для «Кассы» (окно «Из прайса», [ServicePickerDialog]) и Регистратуры
/// (форма посещения из нескольких услуг, встроенным списком).
///
/// ЗАЧЕМ ОБЩИЙ. Раньше выбор жил приватным окном «Кассы». Регистратуре
/// «Ибн Сина» нужен тот же выбор нескольких анализов; вторая копия поиска
/// разошлась бы с первой на первой же правке — а поиск здесь уже чинили:
/// «печен» не находил «Печёночные пробы».
///
/// Сам список ничего не хранит: что отмечено, решает владелец
/// ([isPicked]/[onToggle]). Услуга без цены видна со словами
/// [kServiceNoPriceLabel] и не отмечается — «цены нет» не «бесплатно».
class ServicePickerList extends StatefulWidget {
  const ServicePickerList({
    super.key,
    required this.services,
    required this.isPicked,
    required this.onToggle,
    required this.noMatchText,
    this.onPickSingle,
    this.onSubmitEmpty,
    this.groupOf,
    this.autofocus = true,
    this.compact = false,
  });

  /// Услуги в порядке показа (прайс загружен целиком — пустой результат
  /// поиска здесь честный ответ).
  final List<ServiceItem> services;

  final bool Function(ServiceItem s) isPicked;

  /// Тап по строке с ценой: отметить или снять.
  final ValueChanged<ServiceItem> onToggle;

  /// Enter в поиске при единственном совпадении с ценой: отметить его (если
  /// ещё не отмечено); поле очищается под следующую услугу.
  final ValueChanged<ServiceItem>? onPickSingle;

  /// Enter в пустом поиске.
  final VoidCallback? onSubmitEmpty;

  /// Текст вместо списка, когда по запросу ничего нет. Говорит, ГДЕ искали
  /// и что делать дальше — у «Кассы» и Регистратуры это разное.
  final String Function(String query) noMatchText;

  /// Подпись группы услуги — заголовок перед первой услугой группы (услуги
  /// уже в порядке групп). `null` — список без заголовков.
  final String? Function(ServiceItem s)? groupOf;

  final bool autofocus;

  /// Плотные строки без подписи категории — когда категория уже в
  /// заголовке группы ([groupOf]). Регистратура: пять анализов должны быть
  /// на виду без прокрутки. «Касса» — как была.
  final bool compact;

  @override
  State<ServicePickerList> createState() => _ServicePickerListState();
}

class _ServicePickerListState extends State<ServicePickerList> {
  final _q = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  /// Фильтр по названию и категории.
  ///
  /// РАНЬШЕ сравнивали `toLowerCase().contains`: «печен» не находил
  /// «Печёночные пробы», и окно уверенно писало «в прайсе нет», хотя услуга
  /// там была. Теперь обе стороны проходят [normalizeForSearch] — ё и
  /// кыргызские буквы сводятся так же, как в поиске пациентов.
  List<ServiceItem> _filter(List<ServiceItem> all) {
    final q = normalizeForSearch(_q.text);
    if (q.isEmpty) return all;
    return all
        .where(
          (s) =>
              normalizeForSearch(s.name).contains(q) ||
              normalizeForSearch(s.category ?? '').contains(q),
        )
        .toList();
  }

  /// Enter в поиске: единственное совпадение отмечается, поле очищается под
  /// следующую услугу. Пустое поле — [ServicePickerList.onSubmitEmpty].
  void _onSubmitted() {
    final q = _q.text.trim();
    if (q.isEmpty) {
      widget.onSubmitEmpty?.call();
      return;
    }
    final found = _filter(widget.services);
    final pick = widget.onPickSingle;
    if (pick != null && found.length == 1 && found.first.hasPrice) {
      pick(found.first);
      setState(_q.clear);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _filter(widget.services);
    final groupOf = widget.groupOf;
    // Строки списка: заголовок группы — перед первой услугой группы среди
    // НАЙДЕННЫХ (пустая группа заголовка не получает).
    final rows = <Object>[];
    String? group;
    for (final s in items) {
      final g = groupOf?.call(s);
      if (g != null && g != group) rows.add(g);
      group = g;
      rows.add(s);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('service-picker-search'),
          controller: _q,
          autofocus: widget.autofocus,
          textInputAction: TextInputAction.done,
          // Фокус остаётся в поле после Enter — сразу печатают
          // следующую услугу.
          onEditingComplete: () {},
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _onSubmitted(),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: 'Название или категория',
            isDense: true,
            suffixIcon: _q.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Очистить',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(_q.clear),
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Text(
                    widget.noMatchText(_q.text.trim()),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.sub),
                  ),
                )
              : ListView.separated(
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final row = rows[i];
                    if (row is String) {
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
                        child: Text(
                          row,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.sub,
                          ),
                        ),
                      );
                    }
                    final s = row as ServiceItem;
                    final picked = widget.isPicked(s);
                    final price = s.price;
                    return ListTile(
                      key: Key('service-pick-${s.id}'),
                      dense: true,
                      visualDensity: widget.compact
                          ? VisualDensity.compact
                          : null,
                      selected: picked,
                      // Без цены — видна, но не выбирается: «цены нет» не
                      // «бесплатно».
                      enabled: price != null,
                      leading: Icon(
                        picked
                            ? Icons.check_box
                            : Icons.check_box_outline_blank,
                        color: picked ? AppColors.accent : null,
                      ),
                      title: Text(s.name),
                      subtitle: s.category != null && !widget.compact
                          ? Text(s.category!)
                          : null,
                      trailing: price == null
                          ? const Text(
                              kServiceNoPriceLabel,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: AppColors.amber,
                              ),
                            )
                          : Text(
                              formatMoney(price.toString()),
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                      onTap: price == null ? null : () => widget.onToggle(s),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// Окно «Выберите услуги» «Кассы»: поиск и несколько позиций за раз.
///
/// Раньше это был длинный список без поиска в окошке 380 px, и после выбора
/// окно закрывалось: пациенту с пятью анализами его открывали и листали пять
/// раз. Теперь тап отмечает строку, окно остаётся, «Добавить (N)» возвращает
/// все отмеченные. Возвращает `List<ServiceItem>` в порядке отметки.
class ServicePickerDialog extends ConsumerStatefulWidget {
  const ServicePickerDialog({super.key});

  @override
  ConsumerState<ServicePickerDialog> createState() =>
      _ServicePickerDialogState();
}

class _ServicePickerDialogState extends ConsumerState<ServicePickerDialog> {
  /// Отмеченные услуги в порядке отметки — в этом порядке они встанут в чек.
  final List<ServiceItem> _picked = <ServiceItem>[];

  bool _isPicked(ServiceItem s) => _picked.any((x) => x.id == s.id);

  void _toggle(ServiceItem s) => setState(() {
    // Цены нет — продать нельзя: раньше она читалась как 0, и строка чека
    // уходила бесплатной.
    if (!s.hasPrice) return;
    if (_isPicked(s)) {
      _picked.removeWhere((x) => x.id == s.id);
    } else {
      _picked.add(s);
    }
  });

  void _done() => Navigator.pop(context, List<ServiceItem>.of(_picked));

  @override
  Widget build(BuildContext context) {
    final services = ref.watch(activeServicesProvider);
    return AlertDialog(
      title: const Text('Выберите услуги'),
      content: SizedBox(
        width: 400,
        height: 460,
        child: AsyncValueWidget<List<ServiceItem>>(
          value: services,
          onRetry: () => ref.invalidate(activeServicesProvider),
          builder: (all) {
            if (all.isEmpty) {
              return const Center(
                child: Text(
                  'Прайс-лист пуст. Услуги заводят в разделе '
                  '«Направления и услуги».',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.sub),
                ),
              );
            }
            return ServicePickerList(
              services: all,
              isPicked: _isPicked,
              onToggle: _toggle,
              onPickSingle: (s) => setState(() {
                if (!_isPicked(s)) _picked.add(s);
              }),
              onSubmitEmpty: () {
                if (_picked.isNotEmpty) _done();
              },
              // «Действующем»: снятые с прайса услуги сюда не загружаются, и
              // сказать «в прайсе нет» про них было бы неправдой.
              noMatchText: (q) =>
                  'В действующем прайсе нет услуг по запросу «$q». Если её '
                  'там и нет, закройте окно и нажмите «Своя».',
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _picked.isEmpty ? null : _done,
          child: Text(
            _picked.isEmpty ? 'Добавить' : 'Добавить (${_picked.length})',
          ),
        ),
      ],
    );
  }
}
