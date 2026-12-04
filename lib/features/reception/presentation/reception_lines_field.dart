import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../payments/domain/service_item.dart';
import '../../payments/presentation/service_picker.dart';
import '../../referrals/domain/referral_kind.dart';
import '../../visits/domain/visit.dart' show kVisitItemQtyMax, kVisitItemsMax;
import '../domain/reception_lines.dart';

/// Высота встроенного списка услуг: видно 6–7 строк (группа анализов
/// целиком у небольшой лаборатории), а форма под ним не уезжает за экран
/// ноутбука.
const double _kPickerHeight = 360;

/// Правка строк формы ОТ ТЕКУЩЕГО их состояния у владельца.
///
/// Не готовый список: два быстрых тапа подряд, пришедшие до перестройки
/// экрана, иначе оба считались бы от одного и того же старого списка, и
/// первая отмеченная услуга молча пропадала бы.
typedef ReceptionLinesUpdate =
    List<ReceptionLine> Function(List<ReceptionLine> current);

/// Поле «Услуги» Регистратуры для посещения из нескольких услуг (модуль
/// «Несколько услуг в посещении»).
///
/// Список прайса стоит прямо в форме, а не окном: тап по анализу — строка
/// посещения. Пять анализов — пять нажатий, без «открыть окно» и «добавить»:
/// владелец принимает регистрацию пятерых анализов с оплатой за шесть
/// действий после выбора пациента. Список — тот же, что «Из прайса» в
/// «Кассе» ([ServicePickerList]): поиск по названию и категории, услуга без
/// цены видна словами «цена не задана» и не выбирается. Своей цены нет —
/// кроме услуги с выключенной «Фиксированной ценой»: у её строки поле
/// «Стоимость за ед., сом» с ценой прайса подсказкой.
///
/// Под списком — выбранные строки: количество, «убрать», сумма строки и
/// итог в сомах. Итог неизвестен (цену стёрли, услугу сняли с прайса, пока
/// форма открыта) — так и написано, а не «0 сом».
class ReceptionLinesField extends StatelessWidget {
  const ReceptionLinesField({
    super.key,
    required this.services,
    required this.kinds,
    required this.selectable,
    required this.lines,
    required this.onChanged,
    required this.paymentsOn,
    required this.onRetryServices,
    required this.onRetryKinds,
    this.errorText,
  });

  /// Действующий прайс.
  final AsyncValue<List<ServiceItem>> services;

  /// Справочник направлений клиники (активные): от него зависит, какие
  /// услуги предлагать и как их сгруппировать.
  final AsyncValue<List<ReferralKind>> kinds;

  /// Направления, которые сейчас можно выбрать (раздел у клиники включён).
  final List<ReferralKind> selectable;

  final List<ReceptionLine> lines;
  final ValueChanged<ReceptionLinesUpdate> onChanged;

  /// Есть ли у клиники «Касса»: тогда услуга обязательна (то, за что платят).
  final bool paymentsOn;
  final VoidCallback onRetryServices;
  final VoidCallback onRetryKinds;
  final String? errorText;

  bool _picked(ServiceItem s) => lines.any((l) => l.service.id == s.id);

  void _toggle(ServiceItem s) => onChanged((cur) => toggleLine(cur, s));

  void _setQty(ReceptionLine line, int qty) =>
      onChanged((cur) => setLineQty(cur, line.service.id, qty));

  void _remove(ReceptionLine line) =>
      onChanged((cur) => removeLine(cur, line.service.id));

  void _setPrice(ReceptionLine line, String text) =>
      onChanged((cur) => setLinePrice(cur, line.service.id, text));

  @override
  Widget build(BuildContext context) {
    final label = paymentsOn ? 'Услуги (оплата)' : 'Услуги (необязательно)';
    return InputDecorator(
      key: const Key('reception-lines'),
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        errorText: errorText,
        errorMaxLines: 3,
      ),
      child: AsyncValueWidget<List<ServiceItem>>(
        value: services,
        onRetry: onRetryServices,
        builder: (catalog) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _picker(catalog),
            if (lines.isNotEmpty) ...[
              const SizedBox(height: 10),
              _selected(catalog),
            ],
          ],
        ),
      ),
    );
  }

  Widget _picker(List<ServiceItem> catalog) {
    // Направления не загрузились — какие услуги предлагать, неизвестно:
    // показать весь прайс значило бы предложить и услуги направлений,
    // выключенных у клиники. Говорим словами и даём повторить.
    if (!kinds.hasValue) {
      final err = kinds.error;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: err == null
            ? const Text(
                'Список направлений загружается…',
                style: TextStyle(color: AppColors.sub),
              )
            : Row(
                children: [
                  Expanded(
                    child: Text(
                      'Список направлений не загрузился: ${friendlyError(err)}',
                      style: const TextStyle(color: AppColors.red),
                    ),
                  ),
                  TextButton(
                    onPressed: onRetryKinds,
                    child: const Text('Повторить'),
                  ),
                ],
              ),
      );
    }
    final offered = receptionLineCatalog(catalog, selectable);
    if (offered.isEmpty) {
      return Text(
        catalog.isEmpty
            ? 'Прайс пуст — добавьте услуги в «Направления и услуги»'
            : 'У направлений, доступных для записи, нет услуг — добавьте их '
                  'в «Направления и услуги»',
        key: const Key('reception-lines-empty'),
        style: const TextStyle(color: AppColors.sub, fontSize: 13),
      );
    }
    return SizedBox(
      height: _kPickerHeight,
      child: ServicePickerList(
        services: offered,
        isPicked: _picked,
        onToggle: _toggle,
        onPickSingle: (s) => onChanged((cur) => addLine(cur, s)),
        // Курсор у стойки — в «Фамилии»: поиск услуг его не забирает.
        autofocus: false,
        // Заголовок — направление и категория; строки тогда плотные, без
        // подписи категории (её уже сказал заголовок).
        groupOf: (s) => receptionLineHeader(s, selectable),
        compact: selectable.isNotEmpty,
        // Искали только среди услуг, которые можно записать: услуги
        // скрытых направлений и направлений выключенных разделов сюда не
        // загружены, и «в прайсе нет» про них было бы неправдой.
        noMatchText: (q) => selectable.isEmpty
            ? 'В действующем прайсе нет услуг по запросу «$q».'
            : 'Среди услуг для записи нет «$q» (услуги скрытых направлений '
                  'здесь не показываются).',
      ),
    );
  }

  Widget _selected(List<ServiceItem> catalog) {
    final total = receptionLinesTotal(lines, catalog);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Выбрано: ${lines.length}',
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: AppColors.sub,
          ),
        ),
        if (lines.length > kVisitItemsMax)
          Text(
            'В одном посещении — не больше $kVisitItemsMax услуг: уберите '
            '${lines.length - kVisitItemsMax}.',
            style: const TextStyle(fontSize: 12.5, color: AppColors.red),
          ),
        const SizedBox(height: 4),
        for (final l in lines) _lineRow(l, currentService(l, catalog)),
        const Divider(height: 14),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Итого',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
            ),
            Text(
              total == null
                  // Причина — та, что есть: услугу могли снять с прайса, а
                  // не стереть ей цену (тогда строка сама пишет «нет в
                  // прайсе», и «нет цены» здесь было бы неправдой).
                  ? (lines.any((l) => currentService(l, catalog) == null)
                        ? 'неизвестен — части услуг нет в прайсе'
                        : lines.any(
                            (l) =>
                                !(currentService(l, catalog)?.hasPrice ??
                                    false),
                          )
                        ? 'неизвестен — у части услуг нет цены'
                        : 'неизвестен — стоимость введена неверно')
                  : formatMoney(total.toString()),
              key: const Key('reception-lines-total'),
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: total == null ? AppColors.red : AppColors.ink,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _lineRow(ReceptionLine l, ServiceItem? now) {
    final id = l.service.id;
    final price = lineUnitPrice(l, now);
    final variable = now != null && now.hasPrice && !now.priceFixed;
    final String sum;
    if (now == null) {
      sum = 'нет в прайсе';
    } else if (!now.hasPrice) {
      sum = kServiceNoPriceLabel;
    } else if (price == null) {
      sum = 'не введена';
    } else {
      sum = formatMoney((price * l.qty).toString());
    }
    final row = Row(
      children: [
        Expanded(
          child: Text(
            now?.name ?? l.service.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.ink),
          ),
        ),
        IconButton(
          key: Key('reception-line-minus-$id'),
          tooltip: 'Меньше',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.remove, size: 18),
          onPressed: l.qty > 1 ? () => _setQty(l, l.qty - 1) : null,
        ),
        Text(
          '${l.qty}',
          key: Key('reception-line-qty-$id'),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        IconButton(
          key: Key('reception-line-plus-$id'),
          tooltip: 'Больше',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.add, size: 18),
          onPressed: l.qty < kVisitItemQtyMax
              ? () => _setQty(l, l.qty + 1)
              : null,
        ),
        SizedBox(
          width: 96,
          child: Text(
            sum,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: price == null ? AppColors.red : AppColors.ink,
            ),
          ),
        ),
        IconButton(
          key: Key('reception-line-remove-$id'),
          tooltip: 'Убрать',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.close, size: 18),
          onPressed: () => _remove(l),
        ),
      ],
    );
    return Padding(
      key: Key('reception-line-$id'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: !variable
          ? row
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [row, _priceRow(l, now)],
            ),
    );
  }

  /// «Стоимость за ед., сом» строки услуги с нефиксированной ценой. Поле
  /// живёт само (initialValue): ключ строки держит его между перестройками,
  /// а набранное уходит в строку ([setLinePrice]) и в итог сразу.
  Widget _priceRow(ReceptionLine l, ServiceItem now) => Padding(
    padding: const EdgeInsets.only(top: 2, bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 170,
          child: TextFormField(
            key: Key('reception-line-price-${l.service.id}'),
            initialValue: l.priceText ?? servicePriceInput(now.price!),
            // Целые сомы — как в форме одной услуги.
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9 ]')),
            ],
            decoration: const InputDecoration(
              labelText: 'Стоимость за ед., сом',
              isDense: true,
            ),
            validator: validateRegistrationPrice,
            onChanged: (t) => _setPrice(l, t),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Цена меняется. В прайсе — '
              '${formatMoney(now.price.toString())}',
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ),
        ),
      ],
    ),
  );
}
