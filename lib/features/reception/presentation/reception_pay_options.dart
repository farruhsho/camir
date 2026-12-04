/// Скидка, смешанная оплата и (за выключателем) часть оплаты в окне оплаты
/// Регистратуры — поля окна (фаза 4б «Ибн Сина», K5 и K2).
///
/// Показывается ТОЛЬКО у клиники с модулем `lab_reception` (решает экран
/// через `labReceptionEnabled`, закрыто при неизвестности): у «Цадмир
/// (основная)» окно оплаты — прежнее, с одним выбором способа.
///
/// Поведение полей — то же, что в окне «Новый платёж» «Кассы»: чипы «Всё
/// наличными / картой / переводом», «введите наличные — остаток уйдёт на
/// карту», «Распределено X / Y» и «Остаток» / «Перебор!» красным, скидка
/// суммой или процентом (процент — до сома) с обязательным основанием. Окно
/// «Кассы» не трогаем: им каждый день работает живая клиника, а логика здесь
/// своя только в раскладке по полям — числа и проверки берутся из тех же
/// функций (`parseMoneyInput`, `sameMoney`, `normalizePaymentMethod`,
/// `validateDiscounts` через `PaymentsRepository.create`).
library;

import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../payments/domain/payment.dart';
import '../../payments/presentation/cash_ui_logic.dart' show moneyInputText;
import '../domain/reception_pay_options.dart';

/// Подписи чипов «весь итог одним способом» — как в «Кассе».
const Map<String, String> kPayAllByLabels = <String, String>{
  kPayCash: 'Всё наличными',
  kPayCard: 'Всё картой',
  kPayTransfer: 'Всё переводом',
};

/// Подпись переключателя смешанной оплаты.
const String kPaySplitToggleLabel = 'Несколькими способами';

/// Подпись переключателя частичной оплаты (K2).
const String kPayPartialToggleLabel = 'Оплатить часть, остальное — в долг';

/// Черновик окна оплаты для клиники с `lab_reception`: цена [gross],
/// способ [method] (не из перечня — наличные, как и окно без опций),
/// право скидки и разрешение части оплаты.
ReceptionPayDraft receptionPayDraft({
  required num gross,
  required String method,
  required bool canDiscount,
  bool partialAllowed = false,
}) => ReceptionPayDraft(
  gross: gross,
  method: kPayMethods.contains(method) ? method : kPayCash,
  canDiscount: canDiscount,
  partialAllowed: partialAllowed,
);

/// Состояние полей окна: черновик [ReceptionPayDraft] плюс поля ввода.
///
/// Живёт в [State] секции ([ReceptionPayOptionsSection]) и освобождается
/// вместе с ней — когда маршрут окна действительно ушёл из дерева. Раньше
/// окно освобождало поля сразу по возврату `showDialog`, а анимация
/// закрытия ещё перестраивала их: «TextEditingController was used after
/// being disposed» (поймано тестом k5).
class ReceptionPayOptionsController extends ValueNotifier<ReceptionPayDraft> {
  ReceptionPayOptionsController(super.initial);

  final discount = TextEditingController();
  final reason = TextEditingController();
  final cash = TextEditingController();
  final card = TextEditingController();
  final transfer = TextEditingController();
  final payNow = TextEditingController();

  /// Кассир правил суммы способов вручную — не переустанавливаем их за
  /// суммой к оплате (как `_splitTouched` «Кассы»).
  bool _splitTouched = false;

  /// Способ, в котором стоит вся сумма, пока разбивку не правили руками.
  String _defaultMethod = kPayCash;

  ReceptionPayDraft _read() => value.copyWith(
    discountText: discount.text,
    reasonText: reason.text,
    cashText: cash.text,
    cardText: card.text,
    transferText: transfer.text,
    payNowText: payNow.text,
  );

  void _commit() => value = _read();

  /// Сумма, которую раскладывают по способам: «сейчас» (`dueNow`);
  /// `null` — не читается (скидка или «сейчас» набраны неверно).
  num? get _splitTarget => _read().dueNow;

  void setMethod(String m) {
    value = _read().copyWith(method: m);
  }

  void setDiscountMode(DiscountInput mode) {
    value = _read().copyWith(discountMode: mode);
    _syncDefaultSplit();
  }

  /// Скидка, основание или «сейчас» изменились — пересчёт; нетронутая
  /// разбивка идёт за суммой к оплате.
  void edited() {
    _commit();
    _syncDefaultSplit();
  }

  void setSplit(bool on) {
    if (on && !value.splitOn) {
      _defaultMethod = value.method;
      _splitTouched = false;
    }
    value = _read().copyWith(splitOn: on);
    _syncDefaultSplit();
  }

  void setPartial(bool on) {
    value = _read().copyWith(partialOn: on);
    _syncDefaultSplit();
  }

  /// Пока разбивку не правили — вся сумма в способе по умолчанию.
  void _syncDefaultSplit() {
    if (!value.splitOn || _splitTouched) {
      _commit();
      return;
    }
    final target = _splitTarget;
    // Сумма не читается — разбивку не трогаем: раньше нетронутые поля
    // стирались до пустых, будто к оплате 0, и после исправления скидки
    // их приходилось набирать заново.
    if (target == null) {
      _commit();
      return;
    }
    final all = target > 0 ? moneyInputText(target) : '';
    cash.text = _defaultMethod == kPayCash ? all : '';
    card.text = _defaultMethod == kPayCard ? all : '';
    transfer.text = _defaultMethod == kPayTransfer ? all : '';
    _commit();
  }

  /// Чип «Всё картой» и т. п.: вся сумма одним способом, он же — умолчание.
  void payAllBy(String m) {
    _defaultMethod = m;
    _splitTouched = false;
    _syncDefaultSplit();
  }

  /// Вся сумма сейчас лежит в способе [m].
  bool isAllBy(String m) {
    final d = value;
    if (!_splitTouched) return _defaultMethod == m;
    final e = d.splitEntries;
    return e.length == 1 &&
        e.containsKey(m) &&
        sameMoney(d.distributed, d.dueNow ?? 0);
  }

  /// Первая ручная правка: нетронутую сумму в ДРУГОМ поле убираем (иначе
  /// «Перебор!» при вводе наличных поверх дефолта «перевод» — тот же дефект,
  /// что разобран у `_dropUntouchedDefault` «Кассы»).
  void _dropUntouchedDefault(TextEditingController edited) {
    if (_splitTouched) return;
    final holder = switch (_defaultMethod) {
      kPayCash => cash,
      kPayCard => card,
      kPayTransfer => transfer,
      _ => null,
    };
    if (holder != null && !identical(holder, edited)) holder.text = '';
  }

  /// Правка «Наличные»/«Перевод»: остаток от суммы — на «Карту».
  void cashOrTransferChanged(TextEditingController edited) {
    _dropUntouchedDefault(edited);
    _splitTouched = true;
    final d = _read();
    final rest = (d.dueNow ?? 0) - d.cashAmount - d.transferAmount;
    card.text = rest > 0 ? moneyInputText(rest) : '';
    _commit();
  }

  /// Правка «Карты» вручную: уважаем ввод.
  void cardChanged() {
    _dropUntouchedDefault(card);
    _splitTouched = true;
    _commit();
  }

  /// Скидка процентом: чип «−10 %» и т. п.
  void setPercent(int p) {
    discount.text = '$p';
    value = _read().copyWith(discountMode: DiscountInput.percent);
    _syncDefaultSplit();
  }

  @override
  void dispose() {
    discount.dispose();
    reason.dispose();
    cash.dispose();
    card.dispose();
    transfer.dispose();
    payNow.dispose();
    super.dispose();
  }
}

/// Сумма «X сом».
String _som(num v) => formatMoney(v.toString());

/// Поля окна оплаты: способ (или разбивка по способам), скидка для
/// держателя `payments.discount`, часть оплаты (K2, если разрешена).
///
/// [initial] — черновик при открытии окна (читается один раз: дальше
/// черновик ведут поля). [onChanged] — окну: новый черновик, чтобы
/// пересчитать кнопку «Оплатить» (её сумму и доступность).
class ReceptionPayOptionsSection extends StatefulWidget {
  const ReceptionPayOptionsSection({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  final ReceptionPayDraft initial;
  final ValueChanged<ReceptionPayDraft> onChanged;

  @override
  State<ReceptionPayOptionsSection> createState() =>
      _ReceptionPayOptionsSectionState();
}

class _ReceptionPayOptionsSectionState
    extends State<ReceptionPayOptionsSection> {
  late final controller = ReceptionPayOptionsController(widget.initial);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _after(void Function() f) {
    f();
    widget.onChanged(controller.value);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: controller,
    builder: (context, d, _) => Column(
      key: const Key('reception-pay-options'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!d.splitOn)
          PayMethodSelector(
            value: d.method,
            onChanged: (m) => _after(() => controller.setMethod(m)),
          ),
        CheckboxListTile(
          key: const Key('reception-pay-split'),
          value: d.splitOn,
          dense: true,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text(kPaySplitToggleLabel),
          onChanged: (x) => _after(() => controller.setSplit(x ?? false)),
        ),
        if (d.splitOn) _split(context, d),
        if (d.canDiscount) ...[const SizedBox(height: 8), _discount(d)],
        if (d.partialAllowed) ...[const SizedBox(height: 4), _partial(d)],
        _summary(d),
      ],
    ),
  );

  Widget _split(BuildContext context, ReceptionPayDraft d) {
    // Сумма к оплате не читается (скидка «10,555», «.»): раньше здесь
    // стояло «Распределено 500 / 0 сом» и красное «Перебор!» — ноль вместо
    // «не знаем». Теперь — словами; что исправить, говорит строка ошибки.
    final target = d.dueNow;
    final over = target != null && d.distributed > target;
    final balanced =
        target != null &&
        d.splitEntries.isNotEmpty &&
        sameMoney(d.distributed, target);
    Widget field(
      TextEditingController c,
      String label,
      String key,
      VoidCallback onEdit,
    ) => TextField(
      key: Key(key),
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: money(),
      onChanged: (_) => _after(onEdit),
      decoration: InputDecoration(labelText: label, isDense: true),
    );
    final fields = <Widget>[
      field(
        controller.cash,
        'Наличные',
        'reception-pay-cash',
        () => controller.cashOrTransferChanged(controller.cash),
      ),
      field(
        controller.card,
        'Карта',
        'reception-pay-card',
        controller.cardChanged,
      ),
      field(
        controller.transfer,
        'Перевод',
        'reception-pay-transfer',
        () => controller.cashOrTransferChanged(controller.transfer),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Введите наличные — остаток уйдёт на карту.',
          style: TextStyle(color: AppColors.sub, fontSize: 12),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in kPayMethods)
              ChoiceChip(
                label: Text(kPayAllByLabels[m] ?? m),
                selected: controller.isAllBy(m),
                onSelected: (_) => _after(() => controller.payAllBy(m)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, c) => c.maxWidth < 360
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < fields.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      fields[i],
                    ],
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < fields.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(child: fields[i]),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Распределено',
                style: TextStyle(color: AppColors.sub),
              ),
            ),
            Text(
              target == null
                  ? '${_som(d.distributed)} / сумма не читается'
                  : '${_som(d.distributed)} / ${_som(target)}',
              key: const Key('reception-pay-distributed'),
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: balanced ? AppColors.green : AppColors.ink,
              ),
            ),
          ],
        ),
        if (target != null && !sameMoney(d.distributed, target))
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              over ? 'Перебор!' : 'Остаток: ${_som(target - d.distributed)}',
              style: const TextStyle(
                color: AppColors.red,
                fontWeight: FontWeight.w600,
                fontSize: 12.5,
              ),
            ),
          ),
      ],
    );
  }

  Widget _discount(ReceptionPayDraft d) {
    final amount = d.discount ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const Key('reception-pay-discount'),
                controller: controller.discount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: money(),
                onChanged: (_) => _after(controller.edited),
                decoration: InputDecoration(
                  labelText: d.discountMode == DiscountInput.percent
                      ? 'Скидка, %'
                      : 'Скидка, сом',
                  hintText: 'необязательно',
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            SegmentedButton<DiscountInput>(
              key: const Key('reception-pay-discount-mode'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: DiscountInput.amount, label: Text('сом')),
                ButtonSegment(value: DiscountInput.percent, label: Text('%')),
              ],
              selected: {d.discountMode},
              onSelectionChanged: (s) =>
                  _after(() => controller.setDiscountMode(s.first)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            for (final p in const <int>[5, 10, 15, 20, 50])
              ActionChip(
                label: Text('−$p%'),
                onPressed: () => _after(() => controller.setPercent(p)),
              ),
          ],
        ),
        if (amount > 0) ...[
          const SizedBox(height: 8),
          TextField(
            key: const Key('reception-pay-discount-reason'),
            controller: controller.reason,
            maxLength: 120,
            onChanged: (_) => _after(controller.edited),
            decoration: const InputDecoration(
              labelText: 'Основание скидки',
              hintText: 'пенсионеру, сотруднику, акция…',
              isDense: true,
              counterText: '',
            ),
          ),
          const Text(
            'Обязательно: основание попадёт в чек и в журнал. Без него '
            'скидка — это просто меньше денег в кассе без объяснения.',
            style: TextStyle(fontSize: 11.5, color: AppColors.sub),
          ),
        ],
      ],
    );
  }

  Widget _partial(ReceptionPayDraft d) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      CheckboxListTile(
        key: const Key('reception-pay-partial'),
        value: d.partialOn,
        dense: true,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text(kPayPartialToggleLabel),
        onChanged: (x) => _after(() => controller.setPartial(x ?? false)),
      ),
      if (d.partialOn) ...[
        TextField(
          key: const Key('reception-pay-partial-now'),
          controller: controller.payNow,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: money(),
          onChanged: (_) => _after(controller.edited),
          decoration: const InputDecoration(
            labelText: 'Сейчас, сом',
            isDense: true,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          d.debt == null
              ? 'В долг: сумма не читается'
              : 'В долг: ${_som(d.debt!)} — счётом на пациента, оплата в '
                    '«Долгах»',
          key: const Key('reception-pay-partial-debt'),
          style: const TextStyle(fontSize: 12.5, color: AppColors.amber),
        ),
      ],
    ],
  );

  /// «К оплате» после скидки и причина, по которой оплатить нельзя, —
  /// словами (кнопка при этом выключена).
  Widget _summary(ReceptionPayDraft d) {
    final problem = d.problem;
    final due = d.dueTotal;
    final discount = d.discount ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (discount > 0 && due != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(
                child: Text('Скидка', style: TextStyle(color: AppColors.sub)),
              ),
              Text(
                '− ${_som(discount)}',
                key: const Key('reception-pay-discount-sum'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.accent,
                ),
              ),
            ],
          ),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'К оплате',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                _som(due),
                key: const Key('reception-pay-due'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
        ],
        if (problem != null && _touched(d)) ...[
          const SizedBox(height: 6),
          Text(
            problem,
            key: const Key('reception-pay-options-problem'),
            style: const TextStyle(fontSize: 12, color: AppColors.red),
          ),
        ],
      ],
    );
  }

  /// Ошибку показываем, когда в окне что-то набрали или включили: только
  /// что открытое окно без опций ошибок не имеет.
  bool _touched(ReceptionPayDraft d) =>
      d.discountText.trim().isNotEmpty || d.splitOn || d.partialOn;
}

/// Подпись отметки «оплатить через окно» в форме «Оплата при регистрации».
const String kPayInWindowLabel = 'Скидка или несколько способов оплаты';

/// Подпись главной кнопки Регистратуры, когда отмечено «Скидка или несколько
/// способов»: это нажатие записывает, а оплата — в окне сразу после записи.
const String kRegisterThenPayWindowLabel = 'Зарегистрировать и открыть оплату';

/// Строка блока «Оплата при регистрации» вместо «тем же нажатием», когда
/// отмечено «Скидка или несколько способов».
const String kPayInWindowBoxText =
    'Этим нажатием деньги не берутся: оплата — в окне сразу после записи.';

/// Пояснение под отметкой: что изменится после нажатия.
const String kPayInWindowNote =
    'После записи откроется окно оплаты: в нём скидка и разбивка по '
    'способам. «Отмена» в окне оставит приём ждать оплаты.';

/// Отметка в форме «Оплата при регистрации» (только `lab_reception`, см.
/// `registrationPayModeFor`): оплатить не тем же нажатием, а в окне.
class ReceptionPayInWindowToggle extends StatelessWidget {
  const ReceptionPayInWindowToggle({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => CheckboxListTile(
    key: const Key('reception-pay-in-window'),
    value: value,
    dense: true,
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    title: const Text(kPayInWindowLabel),
    subtitle: value
        ? const Text(
            kPayInWindowNote,
            style: TextStyle(fontSize: 12, color: AppColors.sub),
          )
        : null,
    onChanged: (x) => onChanged(x ?? false),
  );
}

/// Подпись кнопки оплаты в окне: сумма «сейчас» после скидки и части.
///
/// Без опций — РОВНО прежняя «Оплатить · <цена>» (её ищут тесты и
/// регистратор). [sum] — отформатированная цена приёма.
String receptionPayButtonLabel(
  ReceptionPayDraft? d, {
  required String sum,
  required bool override,
}) {
  final verb = override ? 'Оплатить исключением' : 'Оплатить';
  if (d == null) return '$verb · $sum';
  final now = d.dueNow;
  final part = d.partialAllowed && d.partialOn;
  // Сумма не читается — так и сказано (кнопка при этом выключена). Раньше
  // подставлялась полная цена — сумма, которую не возьмут.
  final shown = now == null ? 'сумма не читается' : _som(now);
  return part ? '$verb часть · $shown' : '$verb · $shown';
}
