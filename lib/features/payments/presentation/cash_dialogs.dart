/// Диалоги кассы: открытие и закрытие смены, возврат, внесение, изъятие,
/// расход, корректировка, сторно.
///
/// ОБЩЕЕ УСТРОЙСТВО. Каждый диалог сам выполняет действие (через
/// переданный `on…`), а не возвращает поля вызывающему: так отказ слоя
/// данных («смену только что открыли на другом месте», «пока шёл
/// пересчёт, появились операции») показывается В ОКНЕ, рядом с введёнными
/// числами, а не всплывашкой после закрытия окна, когда пересчёт ящика
/// приходится начинать заново.
///
/// Двойное нажатие не создаёт двух операций: пока действие идёт, кнопка
/// выключена; после «нет связи» (`WriteNotConfirmed`) она не включается
/// вовсе — запись уже в очереди, и повтор провёл бы деньги дважды.
///
/// Проверки — чистые функции `cash_ui_logic.dart`, тексты — оттуда же.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/cash_register.dart';
import '../../finance/domain/payment_refund.dart';
import '../../finance/domain/shift_report.dart';
import '../data/cash_register_repository.dart' show ShiftCloseResult;
import '../data/expenses_repository.dart';
import '../domain/cash_shift.dart';
import '../domain/expense_category.dart';
import '../domain/payment.dart';
import '../domain/refund_lines.dart';
import 'cash_ui_logic.dart';
import 'shift_report_view.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Общие части
// ─────────────────────────────────────────────────────────────────────────────

/// Выполнение действия диалога: занятость, ошибка в окне, «нет связи».
mixin CashSubmit<W extends StatefulWidget> on State<W> {
  bool busy = false;
  bool queued = false;
  String? failure;

  Future<void> submit<T>(Future<T> Function() action) async {
    if (busy || queued) return;
    setState(() {
      busy = true;
      failure = null;
    });
    try {
      final r = await action();
      if (mounted) Navigator.of(context).pop(r);
    } on WriteNotConfirmed catch (e) {
      // Запись в очереди и уйдёт сама. Кнопку больше не включаем: повтор
      // провёл бы операцию второй раз.
      if (!mounted) return;
      setState(() {
        busy = false;
        queued = true;
        failure = e.toString();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        failure = friendlyError(e);
      });
    }
  }

  /// Кнопка подтверждения: занято — крутилка, в очереди — «Ожидает связи».
  Widget submitButton({
    required String label,
    required bool enabled,
    bool danger = false,
    Key? key,
  }) => FilledButton(
    key: key,
    style: danger
        ? FilledButton.styleFrom(backgroundColor: AppColors.red)
        : null,
    onPressed: (!enabled || busy || queued) ? null : onSubmit,
    child: busy
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Text(queued ? 'Ожидает связи' : label),
  );

  Widget cancelButton() => TextButton(
    onPressed: busy ? null : () => Navigator.of(context).pop(),
    child: Text(queued ? 'Закрыть' : 'Отмена'),
  );

  /// Ошибка действия или сообщение «нет связи».
  Widget failureBox() {
    final f = failure;
    if (f == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: CashNote(
        text: f,
        tone: queued ? CashTone.warning : CashTone.error,
      ),
    );
  }

  void onSubmit();
}

enum CashTone { info, warning, error, success }

/// Плашка-пояснение.
class CashNote extends StatelessWidget {
  const CashNote({
    super.key,
    required this.text,
    this.tone = CashTone.info,
    this.icon,
  });

  final String text;
  final CashTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final (Color fg, Color bg, IconData ic) = switch (tone) {
      CashTone.info => (
        AppColors.tealDark,
        AppColors.tealBg,
        Icons.info_outline,
      ),
      CashTone.warning => (
        AppColors.amber,
        AppColors.amberBg,
        Icons.warning_amber_rounded,
      ),
      CashTone.error => (AppColors.red, AppColors.redBg, Icons.error_outline),
      CashTone.success => (
        AppColors.green,
        AppColors.greenBg,
        Icons.check_circle_outline,
      ),
    };
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon ?? ic, size: 18, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, color: fg, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }
}

/// Поле причины исключения «без смены».
class CashOverrideField extends StatelessWidget {
  const CashOverrideField({
    super.key,
    required this.controller,
    required this.onChanged,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const CashNote(
        tone: CashTone.warning,
        icon: Icons.lock_clock_outlined,
        text:
            'Касса закрыта — операция пройдёт как ИСКЛЮЧЕНИЕ без смены. '
            'Причина обязательна (не короче $kOverrideReasonMinLength '
            'символов): она попадёт в документ, отчёты и журнал.',
      ),
      const SizedBox(height: 8),
      TextField(
        key: const Key('cash-override-reason'),
        controller: controller,
        maxLength: 200,
        onChanged: (_) => onChanged(),
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'Причина исключения',
          hintText: 'Кассир задерживается, смену откроет в 10:00…',
          isDense: true,
        ),
      ),
    ],
  );
}

Widget _moneyField(
  TextEditingController c,
  String label, {
  Key? key,
  VoidCallback? onChanged,
  bool autofocus = false,
  String? helper,
}) => TextField(
  key: key,
  controller: c,
  autofocus: autofocus,
  keyboardType: const TextInputType.numberWithOptions(decimal: true),
  inputFormatters: money(),
  onChanged: (_) => onChanged?.call(),
  decoration: InputDecoration(
    labelText: label,
    helperText: helper,
    helperMaxLines: 2,
    isDense: true,
  ),
);

Widget _reasonField(
  TextEditingController c,
  String label, {
  Key? key,
  VoidCallback? onChanged,
  String? hint,
  int minLength = 0,
}) => TextField(
  key: key,
  controller: c,
  maxLength: 200,
  minLines: 1,
  maxLines: 3,
  textCapitalization: TextCapitalization.sentences,
  onChanged: (_) => onChanged?.call(),
  decoration: InputDecoration(
    labelText: label,
    hintText: hint,
    helperText: minLength > 0 ? 'Не короче $minLength символов' : null,
    isDense: true,
  ),
);

/// Ширина содержимого окна: на телефоне — почти весь экран.
double _dialogWidth(BuildContext context, double max) {
  final w = MediaQuery.sizeOf(context).width - 48;
  return w < max ? w : max;
}

Widget _row(String label, String value, {bool strong = false, Color? color}) =>
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: strong ? AppColors.ink : AppColors.sub,
                fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
              color: color ?? AppColors.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );

String _dmyHm(DateTime? d) {
  if (d == null) return '—';
  final l = d.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.day)}.${two(l.month)}.${l.year} ${two(l.hour)}:${two(l.minute)}';
}

// ─────────────────────────────────────────────────────────────────────────────
// Открытие смены
// ─────────────────────────────────────────────────────────────────────────────

/// Открытие смены: остаток на начало предзаполнен пересчётом прошлой смены
/// (`last_counted`); при расхождении причина обязательна — раньше остаток
/// правили без следа, и разница между «пересчитано вчера» и «на начало
/// сегодня» исчезала.
class CashOpenShiftDialog extends StatefulWidget {
  const CashOpenShiftDialog({
    super.key,
    required this.register,
    required this.onOpen,
  });

  /// Касса (её `last_counted`); `null` — кассы ещё нет.
  final CashRegister? register;
  final Future<CashShift> Function(num opening, String? reason) onOpen;

  @override
  State<CashOpenShiftDialog> createState() => _CashOpenShiftDialogState();
}

class _CashOpenShiftDialogState extends State<CashOpenShiftDialog>
    with CashSubmit<CashOpenShiftDialog> {
  late final _amount = TextEditingController(
    text: widget.register?.lastCounted == null
        ? ''
        : moneyInputText(widget.register!.lastCounted!),
  );
  final _reason = TextEditingController();

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  OpeningCheck get _check => checkShiftOpening(
    register: widget.register,
    amountText: _amount.text,
    reason: _reason.text,
  );

  @override
  void onSubmit() {
    final c = _check;
    if (!c.canSubmit) return;
    submit(
      () => widget.onOpen(c.opening!, c.needsReason ? _reason.text : null),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _check;
    final last = c.lastCounted;
    return AlertDialog(
      title: const Text('Открыть смену'),
      scrollable: true,
      content: SizedBox(
        width: _dialogWidth(context, 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CashNote(
              text: last == null
                  ? 'Пересчёт прошлой смены неизвестен — пересчитайте деньги в '
                        'ящике и введите сумму.'
                  : 'При закрытии прошлой смены в ящике пересчитано '
                        '${cashMoney(last)}. Если сумма другая (инкассация, '
                        'размен) — укажите причину.',
            ),
            const SizedBox(height: 12),
            _moneyField(
              _amount,
              'Остаток на начало, сом',
              key: const Key('cash-open-amount'),
              autofocus: true,
              onChanged: () => setState(() {}),
            ),
            if (c.needsReason) ...[
              const SizedBox(height: 10),
              _reasonField(
                _reason,
                'Почему сумма отличается от пересчёта',
                key: const Key('cash-open-reason'),
                hint: 'инкассация вечером, размен…',
                minLength: kOpeningReasonMinLength,
                onChanged: () => setState(() {}),
              ),
            ],
            if (c.error != null && _amount.text.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                c.error!,
                style: const TextStyle(fontSize: 12, color: AppColors.red),
              ),
            ],
            failureBox(),
          ],
        ),
      ),
      actions: [
        cancelButton(),
        submitButton(label: 'Открыть смену', enabled: c.canSubmit),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Закрытие смены
// ─────────────────────────────────────────────────────────────────────────────

/// Закрытие смены с ПОЛНЫМ отчётом до подтверждения.
///
/// Ожидаемый остаток — из [report] (`CashRegisterRepository.prepareClose`:
/// все документы смены, прочитанные С СЕРВЕРА). При подтверждении он
/// передаётся как `expectedSeen`: если за время пересчёта в смене появились
/// операции, слой данных откажет с новой суммой, а не запишет недостачу,
/// которой не было. Тогда «Пересчитать отчёт» ([onReload]) обновит окно.
///
/// Чеки без номера ККМ закрытию НЕ мешают — о них только сказано, и только
/// у клиники с модулем «ККМ»: без него [report] приходит без сведений о
/// чеках (`fiscalGapCount` = `null`), и окно о ККМ молчит.
class CashCloseShiftDialog extends StatefulWidget {
  const CashCloseShiftDialog({
    super.key,
    required this.shift,
    required this.report,
    required this.onClose,
    this.onReload,
    this.title,
    this.notes = const <String>[],
  });

  final CashShift shift;
  final ShiftReport report;
  final Future<ShiftCloseResult> Function(
    num counted,
    String? reason,
    num expectedSeen,
  )
  onClose;
  final Future<ShiftReport> Function()? onReload;
  final String? title;

  /// Пояснения над отчётом (например, «смена прошлого дня»).
  final List<String> notes;

  @override
  State<CashCloseShiftDialog> createState() => _CashCloseShiftDialogState();
}

class _CashCloseShiftDialogState extends State<CashCloseShiftDialog>
    with CashSubmit<CashCloseShiftDialog> {
  final _counted = TextEditingController();
  final _reason = TextEditingController();
  late ShiftReport _report = widget.report;
  bool _reloading = false;

  @override
  void dispose() {
    _counted.dispose();
    _reason.dispose();
    super.dispose();
  }

  CloseCheck get _check => checkShiftClose(
    expected: _report,
    countedText: _counted.text,
    reason: _reason.text,
  );

  @override
  void onSubmit() {
    final c = _check;
    if (!c.canSubmit) return;
    final expected = _report.expectedCash;
    submit(
      () => widget.onClose(
        c.counted!,
        c.needsReason ? _reason.text.trim() : null,
        expected,
      ),
    );
  }

  Future<void> _reload() async {
    final reload = widget.onReload;
    if (reload == null || _reloading || busy) return;
    setState(() => _reloading = true);
    try {
      final r = await reload();
      if (!mounted) return;
      setState(() {
        _report = r;
        failure = null;
        _reloading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        failure = friendlyError(e);
        _reloading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _check;
    final s = widget.shift;
    final gap = fiscalGapNote(_report.fiscalGapCount);
    final diff = c.difference;
    return AlertDialog(
      title: Text(widget.title ?? 'Закрыть смену'),
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      content: SizedBox(
        width: _dialogWidth(context, 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Открыта ${_dmyHm(s.openedAt)} · на начало '
              '${cashMoney(s.openingAmount)}',
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            for (final n in widget.notes) ...[
              const SizedBox(height: 8),
              CashNote(text: n, tone: CashTone.warning),
            ],
            const SizedBox(height: 12),
            ShiftReportTable(report: _report, dense: true),
            if (gap != null) ...[
              const SizedBox(height: 10),
              CashNote(
                key: const Key('cash-close-fiscal'),
                text: gap,
                icon: Icons.receipt_long_outlined,
              ),
            ],
            const SizedBox(height: 14),
            _moneyField(
              _counted,
              'Пересчитано в ящике по факту, сом',
              key: const Key('cash-close-counted'),
              autofocus: true,
              onChanged: () => setState(() {}),
              helper:
                  'Ожидается ${cashMoney(_report.expectedCash)} — пересчитайте '
                  'наличные и введите фактическую сумму.',
            ),
            if (diff != null) ...[
              const SizedBox(height: 10),
              _row(
                'Расхождение',
                diff == 0 ? 'нет' : cashMoneySigned(diff),
                strong: true,
                color: diff == 0 ? AppColors.green : AppColors.red,
              ),
              Text(
                differenceLabel(diff),
                key: const Key('cash-close-diff'),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: diff == 0 ? AppColors.green : AppColors.red,
                ),
              ),
            ],
            if (c.needsReason) ...[
              const SizedBox(height: 10),
              _reasonField(
                _reason,
                'Объяснение расхождения',
                key: const Key('cash-close-reason'),
                hint: 'сдача выдана дважды, не проведён расход на воду…',
                minLength: 10,
                onChanged: () => setState(() {}),
              ),
            ],
            if (c.error != null && _counted.text.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                c.error!,
                style: const TextStyle(fontSize: 12, color: AppColors.red),
              ),
            ],
            failureBox(),
          ],
        ),
      ),
      actions: [
        if (widget.onReload != null)
          TextButton.icon(
            onPressed: (busy || _reloading) ? null : _reload,
            icon: _reloading
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh, size: 18),
            label: const Text('Пересчитать отчёт'),
          ),
        cancelButton(),
        submitButton(
          key: const Key('cash-close-submit'),
          label: 'Закрыть смену',
          enabled: c.canSubmit && !_reloading,
        ),
      ],
    );
  }
}

/// Итог закрытой смены: что сохранено снимком, и печать.
class CashShiftClosedDialog extends StatelessWidget {
  const CashShiftClosedDialog({
    super.key,
    required this.result,
    required this.onPrint,
  });

  final ShiftCloseResult result;
  final Future<void> Function() onPrint;

  @override
  Widget build(BuildContext context) {
    final r = result.report;
    final diff = r.difference ?? 0;
    return AlertDialog(
      title: const Text('Смена закрыта'),
      content: SizedBox(
        width: _dialogWidth(context, 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _row('Ожидалось наличных', cashMoney(r.expectedCash)),
            _row('Пересчитано', cashMoney(r.counted ?? 0)),
            _row(
              differenceLabel(diff),
              diff == 0 ? '' : cashMoneySigned(diff),
              strong: true,
              color: diff == 0 ? AppColors.green : AppColors.red,
            ),
            // Без модуля «ККМ» снимок не несёт чеков (null) — и ни слова о
            // ККМ в итоге закрытия.
            if (fiscalGapNote(r.fiscalGapCount) case final gap?) ...[
              const SizedBox(height: 8),
              CashNote(text: gap),
            ],
            if (!result.releasedLock) ...[
              const SizedBox(height: 8),
              const CashNote(
                text:
                    'Закрыта смена вне замка кассы (старой схемы). Касса при '
                    'этом не менялась.',
              ),
            ],
            const SizedBox(height: 8),
            const Text(
              'Отчёт сохранён снимком: закрытую смену можно перепечатать из '
              'истории кассы, а исправить — только корректировкой с причиной.',
              style: TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Готово'),
        ),
        FilledButton.icon(
          onPressed: () async {
            await onPrint();
          },
          icon: const Icon(Icons.print_outlined, size: 18),
          label: const Text('Печать отчёта смены'),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Возврат
// ─────────────────────────────────────────────────────────────────────────────

/// Что нужно форме возврата: платёж и прежние возвраты С СЕРВЕРА.
typedef RefundableData = ({
  Payment payment,
  List<PaymentRefund> previous,
  MethodAmounts? left,
});

/// Окно возврата: загружает свежий платёж и прежние возвраты, затем форма.
///
/// Свежие данные обязательны: правило сверяет `refunded_amount == прежний +
/// сумма`, и по копии из кэша (без чужого возврата минуту назад) возврат
/// был бы отклонён без понятной причины.
class CashRefundDialog extends StatefulWidget {
  const CashRefundDialog({
    super.key,
    required this.load,
    required this.onRefund,
    this.needsOverride = false,
    this.note,
    this.loadLines,
    this.onRefundLines,
  });

  final Future<RefundableData> Function() load;

  /// Возврат по строкам (K1, только клиники с `lab_reception`): строки
  /// прежних возвратов платежа С СЕРВЕРА. `null` — окно прежнее, возврат
  /// только суммой.
  final Future<PreviousRefundLines> Function()? loadLines;

  /// Оформить возврат выбранных строк (сумма — их стоимость).
  final Future<PaymentRefund> Function(
    Payment payment,
    MethodAmounts amounts,
    String reason,
    String? overrideReason,
    List<RefundLine> lines,
  )?
  onRefundLines;
  final Future<PaymentRefund> Function(
    Payment payment,
    MethodAmounts amounts,
    String reason,
    String? overrideReason,
  )
  onRefund;
  final bool needsOverride;

  /// Пояснение над формой: откуда выдаются деньги (платёж из прошлой смены
  /// возвращается из ТЕКУЩЕЙ), исключение «без смены» и т.п.
  final String? note;

  @override
  State<CashRefundDialog> createState() => _CashRefundDialogState();
}

class _CashRefundDialogState extends State<CashRefundDialog> {
  late Future<RefundableData> _future = widget.load();

  /// Строки прежних возвратов (K1) — отдельно от платежа: их сбой не
  /// отнимает возврат суммой, он лишь говорит «по строкам — нельзя».
  late final Future<({PreviousRefundLines? lines, Object? error})>? _lines =
      _loadLines();

  Future<({PreviousRefundLines? lines, Object? error})>? _loadLines() {
    final load = widget.loadLines;
    if (load == null) return null;
    return load().then<({PreviousRefundLines? lines, Object? error})>(
      (l) => (lines: l, error: null),
      onError: (Object e) => (lines: null, error: e),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<RefundableData>(
    future: _future,
    builder: (context, snap) {
      if (snap.hasData) {
        final d = snap.data!;
        final linesFuture = _lines;
        if (linesFuture == null || !lineRefundApplies(d.payment)) {
          return CashRefundForm(
            payment: d.payment,
            previous: d.previous,
            left: d.left,
            needsOverride: widget.needsOverride,
            note: widget.note,
            onRefund: (a, r, o) => widget.onRefund(d.payment, a, r, o),
          );
        }
        return FutureBuilder<({PreviousRefundLines? lines, Object? error})>(
          future: linesFuture,
          builder: (context, ls) {
            if (!ls.hasData) {
              return const AlertDialog(
                title: Text('Возврат'),
                content: Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: CircularProgressIndicator()),
                ),
              );
            }
            final r = ls.data!;
            final states = r.lines == null
                ? null
                : lineRefundStates(d.payment, r.lines!);
            final onLines = widget.onRefundLines;
            return CashRefundForm(
              payment: d.payment,
              previous: d.previous,
              left: d.left,
              needsOverride: widget.needsOverride,
              note: widget.note,
              onRefund: (a, rs, o) => widget.onRefund(d.payment, a, rs, o),
              lineStates: onLines == null ? null : states,
              linesNote: r.error != null
                  ? 'Строки прежних возвратов не прочитались '
                        '(${friendlyError(r.error)}) — вернуть можно только '
                        'суммой.'
                  : (states == null ? kLineRefundUnknownPrevious : null),
              onRefundLines: onLines == null
                  ? null
                  : (a, rs, o, lines) => onLines(d.payment, a, rs, o, lines),
            );
          },
        );
      }
      return AlertDialog(
        title: const Text('Возврат'),
        content: SizedBox(
          width: _dialogWidth(context, 420),
          child: snap.hasError
              ? CashNote(text: friendlyError(snap.error), tone: CashTone.error)
              : const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: CircularProgressIndicator()),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Отмена'),
          ),
          if (snap.hasError)
            FilledButton(
              onPressed: () => setState(() => _future = widget.load()),
              child: const Text('Повторить'),
            ),
        ],
      );
    },
  );
}

/// Форма возврата: суммы по способам (не больше доступного по способу),
/// причина, история прежних возвратов. Полный и частичный возврат.
class CashRefundForm extends StatefulWidget {
  const CashRefundForm({
    super.key,
    required this.payment,
    required this.previous,
    required this.left,
    required this.onRefund,
    this.needsOverride = false,
    this.note,
    this.lineStates,
    this.linesNote,
    this.onRefundLines,
  });

  /// Строки платежа для возврата по строкам (K1). `null` — выбора строк
  /// нет (прежнее окно «Цадмир», платёж из одной строки, прежний возврат
  /// суммой — тогда почему, говорит [linesNote]).
  final List<LineRefundState>? lineStates;

  /// Почему выбор строк недоступен — словами (или `null`).
  final String? linesNote;

  /// Оформить возврат выбранных строк.
  final Future<PaymentRefund> Function(
    MethodAmounts amounts,
    String reason,
    String? overrideReason,
    List<RefundLine> lines,
  )?
  onRefundLines;

  final Payment payment;
  final List<PaymentRefund> previous;

  /// Пояснение над суммами (см. [CashRefundDialog.note]).
  final String? note;

  /// Остаток по способам; `null` — неизвестен, возврат не оформляется.
  final MethodAmounts? left;
  final Future<PaymentRefund> Function(
    MethodAmounts amounts,
    String reason,
    String? overrideReason,
  )
  onRefund;
  final bool needsOverride;

  @override
  State<CashRefundForm> createState() => _CashRefundFormState();
}

class _CashRefundFormState extends State<CashRefundForm>
    with CashSubmit<CashRefundForm> {
  late final Map<String, TextEditingController> _fields = {
    for (final m in kPayMethods) m: TextEditingController(),
  };
  final _reason = TextEditingController();
  final _override = TextEditingController();

  /// Выбор строк (K1): индекс строки платежа → сколько единиц вернуть.
  final Map<int, int> _picks = <int, int>{};

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    _reason.dispose();
    _override.dispose();
    super.dispose();
  }

  /// Выбранные строки (пусто — возврат суммой, как раньше).
  List<RefundLine> get _lines {
    final states = widget.lineStates;
    if (states == null || refundLinesProblem(states, _picks) != null) {
      return const <RefundLine>[];
    }
    return planRefundLines(states, _picks);
  }

  RefundCheck get _check {
    final c = checkRefund(
      payment: widget.payment,
      previous: widget.previous,
      left: widget.left,
      inputs: {for (final e in _fields.entries) e.key: e.value.text},
      reason: _reason.text,
      needsOverride: widget.needsOverride,
      overrideReason: _override.text,
    );
    final states = widget.lineStates;
    if (states == null || c.error == kRefundBreakdownUnknown) return c;
    // Возврат по строкам: сумма по способам — ровно сумма строк. Сверх
    // строк вернуть «заодно» нельзя, меньше — тоже: документ говорил бы
    // одно, а из ящика ушло бы другое.
    final problem = refundLinesProblem(states, _picks);
    final lines = _lines;
    String? err = problem ?? c.error;
    if (err == null && lines.isNotEmpty) {
      final total = refundLinesTotal(lines);
      if (!sameMoney(total, c.amounts.total)) {
        err = refundLinesMismatchText(total);
      }
    }
    return RefundCheck(amounts: c.amounts, full: c.full, error: err);
  }

  /// Выбор [qty] единиц строки [i]. Платили одним способом — сумма по нему
  /// встаёт сама (её можно поправить, но тогда кнопка скажет, что не так).
  void _pick(int i, int qty) {
    setState(() {
      if (qty <= 0) {
        _picks.remove(i);
      } else {
        _picks[i] = qty;
      }
      final left = widget.left;
      final lines = _lines;
      if (left == null) return;
      final usable = <String>[
        for (final m in refundMethodsOf(widget.payment))
          if (left.of(m) > 0.005) m,
      ];
      if (usable.length != 1) return;
      final total = refundLinesTotal(lines);
      for (final m in kPayMethods) {
        _fields[m]!.text = m == usable.single && total > 0
            ? moneyInputText(total)
            : '';
      }
    });
  }

  bool get _touched =>
      _fields.values.any((c) => c.text.isNotEmpty) || _reason.text.isNotEmpty;

  void _fillAll() {
    final left = widget.left;
    if (left == null) return;
    setState(() {
      for (final m in kPayMethods) {
        final v = left.of(m);
        _fields[m]!.text = v > 0.005 ? moneyInputText(v) : '';
      }
    });
  }

  @override
  void onSubmit() {
    final c = _check;
    if (!c.canSubmit) return;
    final lines = _lines;
    final byLines = widget.onRefundLines;
    if (lines.isNotEmpty && byLines != null) {
      submit(
        () => byLines(
          c.amounts,
          _reason.text.trim(),
          widget.needsOverride ? _override.text.trim() : null,
          lines,
        ),
      );
      return;
    }
    submit(
      () => widget.onRefund(
        c.amounts,
        _reason.text.trim(),
        widget.needsOverride ? _override.text.trim() : null,
      ),
    );
  }

  /// Выбор строк платежа (K1).
  List<Widget> _lineSection(List<LineRefundState> states) {
    final lines = _lines;
    return <Widget>[
      const SizedBox(height: 10),
      const Text(
        'Что вернуть — по строкам',
        style: TextStyle(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 2),
      const Text(
        'Выберите услуги и количество — сумма возврата будет их '
        'стоимостью, а назначения в лабораторию по ним, где материал ещё не '
        'взят, отменятся. Ничего не выбрано — возврат суммой, как раньше.',
        style: TextStyle(fontSize: 12, color: AppColors.sub),
      ),
      for (final s in states) _lineRow(s),
      if (lines.isNotEmpty)
        _row(
          'Сумма выбранных строк',
          cashMoney(refundLinesTotal(lines)),
          strong: true,
        ),
    ];
  }

  Widget _lineRow(LineRefundState s) {
    final i = s.lineIndex;
    final q = _picks[i] ?? 0;
    final it = s.item;
    final done = s.leftQty <= 0;
    // Часть строки K2 (остаток услуги — в счёте на долг) по строке не
    // возвращается: «+» выключен, почему — словами (ревью фазы 4б).
    final part = s.isPart;
    final sub = <String>[
      '${it.qty} × ${cashMoney(it.price)}',
      if (it.discount > 0) 'скидка ${cashMoney(it.discount)}',
      if (s.refundedQty > 0) 'уже возвращено ${s.refundedQty}',
      if (part) kLineRefundPartLine,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  it.service,
                  style: TextStyle(
                    fontSize: 13,
                    color: done ? AppColors.sub : AppColors.ink,
                    decoration: done ? TextDecoration.lineThrough : null,
                  ),
                ),
                Text(
                  done ? '$sub · возвращена полностью' : sub,
                  style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
                ),
              ],
            ),
          ),
          IconButton(
            key: Key('refund-line-minus-$i'),
            visualDensity: VisualDensity.compact,
            onPressed: q > 0 ? () => _pick(i, q - 1) : null,
            icon: const Icon(Icons.remove, size: 18),
          ),
          Text('$q', key: Key('refund-line-qty-$i')),
          IconButton(
            key: Key('refund-line-plus-$i'),
            visualDensity: VisualDensity.compact,
            onPressed: !part && q < s.leftQty ? () => _pick(i, q + 1) : null,
            icon: const Icon(Icons.add, size: 18),
          ),
          SizedBox(
            width: 84,
            child: Text(
              q > 0 ? cashMoney(s.amountFor(q)) : '',
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.payment;
    final left = widget.left;
    final c = _check;
    final methods = refundMethodsOf(p);
    return AlertDialog(
      title: const Text('Возврат'),
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      content: SizedBox(
        width: _dialogWidth(context, 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              p.patientName,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${p.itemsSummary} · ${p.methodLabel}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            if (widget.note != null) ...[
              const SizedBox(height: 8),
              CashNote(text: widget.note!, key: const Key('cash-refund-note')),
            ],
            const SizedBox(height: 8),
            _row('Сумма платежа', cashMoney(p.total)),
            _row('Уже возвращено', cashMoney(p.refundedTotal)),
            _row('Можно вернуть', cashMoney(p.retainedAmount), strong: true),
            if (widget.previous.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text(
                'Прежние возвраты',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: AppColors.ink,
                ),
              ),
              for (final r in widget.previous)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${_dmyHm(r.createdAt)} · ${cashMoney(r.amount)} · '
                    '${_methodsText(r.amounts)} · ${r.reason}'
                    '${r.isOverride ? ' · без смены' : ''}',
                    style: const TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                ),
            ] else if (p.isLegacyRefund) ...[
              const SizedBox(height: 8),
              const CashNote(
                text: 'Платёж возвращён полностью (старая схема).',
              ),
            ],
            if (widget.linesNote != null) ...[
              const SizedBox(height: 8),
              CashNote(
                key: const Key('cash-refund-lines-note'),
                text: widget.linesNote!,
                tone: CashTone.warning,
              ),
            ],
            if (left != null && widget.lineStates != null)
              ..._lineSection(widget.lineStates!),
            const SizedBox(height: 12),
            if (left == null)
              const CashNote(
                text: kRefundBreakdownUnknown,
                tone: CashTone.error,
              )
            else ...[
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Сколько вернуть',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    onPressed: _fillAll,
                    child: const Text('Весь остаток'),
                  ),
                ],
              ),
              for (final m in methods) ...[
                _moneyField(
                  _fields[m]!,
                  kPayMethodLabels[m] ?? m,
                  key: Key('cash-refund-$m'),
                  onChanged: () => setState(() {}),
                  helper: 'можно до ${cashMoney(left.of(m))}',
                ),
                const SizedBox(height: 8),
              ],
              _reasonField(
                _reason,
                'Причина возврата',
                key: const Key('cash-refund-reason'),
                hint: 'услуга не оказана, ошибка суммы…',
                minLength: kRefundReasonMinLength,
                onChanged: () => setState(() {}),
              ),
              if (widget.needsOverride) ...[
                const SizedBox(height: 8),
                CashOverrideField(
                  controller: _override,
                  onChanged: () => setState(() {}),
                ),
              ],
              const SizedBox(height: 8),
              _row(
                c.full ? 'Полный возврат' : 'Частичный возврат',
                cashMoney(c.amounts.total),
                strong: true,
              ),
              if (c.error != null && _touched)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    c.error!,
                    key: const Key('cash-refund-error'),
                    style: const TextStyle(fontSize: 12, color: AppColors.red),
                  ),
                ),
            ],
            failureBox(),
          ],
        ),
      ),
      actions: [
        cancelButton(),
        submitButton(
          key: const Key('cash-refund-submit'),
          label: 'Вернуть ${cashMoney(c.amounts.total)}',
          enabled: c.canSubmit,
          danger: true,
        ),
      ],
    );
  }
}

String _methodsText(MethodAmounts a) {
  final parts = <String>[
    for (final e in a.toBreakdown().entries)
      '${e.key == kPayUnknownMethod ? kPayUnknownLabel : (kPayMethodLabels[e.key] ?? e.key)} '
          '${cashMoney(e.value)}',
  ];
  return parts.isEmpty ? '—' : parts.join(' + ');
}

// ─────────────────────────────────────────────────────────────────────────────
// Внесение
// ─────────────────────────────────────────────────────────────────────────────

/// Внесение наличных в ящик (размен): сумма и причина.
class CashDepositDialog extends StatefulWidget {
  const CashDepositDialog({super.key, required this.onSubmit});

  final Future<CashAdjustment> Function(num amount, String reason) onSubmit;

  @override
  State<CashDepositDialog> createState() => _CashDepositDialogState();
}

class _CashDepositDialogState extends State<CashDepositDialog>
    with CashSubmit<CashDepositDialog> {
  final _amount = TextEditingController();
  final _reason = TextEditingController();

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  String? get _error => checkAdjustment(
    type: kAdjDeposit,
    amountText: _amount.text,
    method: kPayCash,
    reason: _reason.text,
  );

  @override
  void onSubmit() {
    if (_error != null) return;
    submit(() => widget.onSubmit(parseMoneyInput(_amount.text)!, _reason.text));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Внесение в кассу'),
    scrollable: true,
    content: SizedBox(
      width: _dialogWidth(context, 400),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const CashNote(
            text:
                'Наличные, положенные в ящик не за услугу (размен, '
                'возврат подотчёта). Ожидаемый остаток увеличится.',
          ),
          const SizedBox(height: 12),
          _moneyField(
            _amount,
            'Сумма, сом',
            autofocus: true,
            onChanged: () => setState(() {}),
          ),
          const SizedBox(height: 10),
          _reasonField(
            _reason,
            'Откуда деньги',
            hint: 'размен из банка…',
            minLength: kDepositReasonMinLength,
            onChanged: () => setState(() {}),
          ),
          failureBox(),
        ],
      ),
    ),
    actions: [
      cancelButton(),
      submitButton(label: 'Внести', enabled: _error == null),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Изъятие
// ─────────────────────────────────────────────────────────────────────────────

/// Изъятие наличных: сумма, причина (обязательна), при закрытой кассе с
/// правом исключения — причина исключения.
class CashWithdrawDialog extends StatefulWidget {
  const CashWithdrawDialog({
    super.key,
    required this.onSubmit,
    this.needsOverride = false,
  });

  final Future<void> Function(num amount, String reason, String? override)
  onSubmit;
  final bool needsOverride;

  @override
  State<CashWithdrawDialog> createState() => _CashWithdrawDialogState();
}

class _CashWithdrawDialogState extends State<CashWithdrawDialog>
    with CashSubmit<CashWithdrawDialog> {
  final _amount = TextEditingController();
  final _reason = TextEditingController();
  final _override = TextEditingController();

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    _override.dispose();
    super.dispose();
  }

  String? get _error => checkWithdrawal(
    amountText: _amount.text,
    reason: _reason.text,
    needsOverride: widget.needsOverride,
    overrideReason: _override.text,
  );

  @override
  void onSubmit() {
    if (_error != null) return;
    submit<bool>(() async {
      await widget.onSubmit(
        parseMoneyInput(_amount.text)!,
        _reason.text.trim(),
        widget.needsOverride ? _override.text.trim() : null,
      );
      return true;
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Изъятие из кассы'),
    scrollable: true,
    content: SizedBox(
      width: _dialogWidth(context, 400),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _moneyField(
            _amount,
            'Сумма, сом',
            autofocus: true,
            onChanged: () => setState(() {}),
          ),
          const SizedBox(height: 10),
          _reasonField(
            _reason,
            'Куда и зачем',
            hint: 'инкассация, сдано директору…',
            minLength: 3,
            onChanged: () => setState(() {}),
          ),
          if (widget.needsOverride) ...[
            const SizedBox(height: 10),
            CashOverrideField(
              controller: _override,
              onChanged: () => setState(() {}),
            ),
          ],
          if (_error != null && _amount.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: AppColors.red),
              ),
            ),
          failureBox(),
        ],
      ),
    ),
    actions: [
      cancelButton(),
      submitButton(label: 'Изъять', enabled: _error == null, danger: true),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Расход
// ─────────────────────────────────────────────────────────────────────────────

/// Сентинел выпадашки статей: «+ Новая статья».
const String _kNewCategory = '__new_category__';

/// Результат окна расхода (статью-новинку вызывающий сохраняет в
/// справочник сам).
typedef ExpenseInput = ({
  num amount,
  String category,
  String? description,
  String method,
  String? overrideReason,
});

/// Расход из кассы: сумма, статья (с новой), описание, способ; при закрытой
/// кассе с правом исключения — причина исключения.
class CashExpenseDialog extends ConsumerStatefulWidget {
  const CashExpenseDialog({
    super.key,
    required this.onSubmit,
    this.needsOverride = false,
  });

  final Future<void> Function(ExpenseInput input) onSubmit;
  final bool needsOverride;

  @override
  ConsumerState<CashExpenseDialog> createState() => _CashExpenseDialogState();
}

class _CashExpenseDialogState extends ConsumerState<CashExpenseDialog>
    with CashSubmit<CashExpenseDialog> {
  final _amount = TextEditingController();
  final _newCategory = TextEditingController();
  final _description = TextEditingController();
  final _override = TextEditingController();
  String? _category;
  String _method = kPayCash;

  @override
  void dispose() {
    _amount.dispose();
    _newCategory.dispose();
    _description.dispose();
    _override.dispose();
    super.dispose();
  }

  /// Дефолтные статьи в исходном порядке, затем сохранённые (без повторов
  /// без учёта регистра).
  List<String> _options(List<ExpenseCategory> stored) {
    final options = <String>[...kDefaultExpenseCategories];
    final lower = {for (final o in options) o.toLowerCase()};
    for (final c in stored) {
      final name = c.name.trim();
      if (name.isEmpty) continue;
      if (lower.add(name.toLowerCase())) options.add(name);
    }
    return options;
  }

  String? get _categoryValue =>
      _category == _kNewCategory ? _newCategory.text.trim() : _category;

  String? get _error => checkExpense(
    amountText: _amount.text,
    category: _categoryValue,
    needsOverride: widget.needsOverride,
    overrideReason: _override.text,
  );

  @override
  void onSubmit() {
    if (_error != null) return;
    final desc = _description.text.trim();
    submit<bool>(() async {
      await widget.onSubmit((
        amount: parseMoneyInput(_amount.text)!,
        category: _categoryValue!,
        description: desc.isEmpty ? null : desc,
        method: _method,
        overrideReason: widget.needsOverride ? _override.text.trim() : null,
      ));
      return true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final stored =
        ref.watch(expenseCategoriesProvider).valueOrNull ??
        const <ExpenseCategory>[];
    final options = _options(stored);
    return AlertDialog(
      title: const Text('Расход из кассы'),
      scrollable: true,
      content: SizedBox(
        width: _dialogWidth(context, 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _moneyField(
              _amount,
              'Сумма, сом',
              autofocus: true,
              onChanged: () => setState(() {}),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _category,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Статья',
                isDense: true,
              ),
              items: [
                for (final c in options)
                  DropdownMenuItem<String>(value: c, child: Text(c)),
                const DropdownMenuItem<String>(
                  value: _kNewCategory,
                  child: Text('+ Новая статья'),
                ),
              ],
              onChanged: (v) => setState(() => _category = v),
            ),
            if (_category == _kNewCategory) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _newCategory,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Название статьи',
                  isDense: true,
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _description,
              textCapitalization: TextCapitalization.sentences,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Описание (необязательно)',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Способ',
              style: TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              children: [
                for (final m in kPayMethods)
                  ChoiceChip(
                    label: Text(kPayMethodLabels[m] ?? m),
                    selected: _method == m,
                    onSelected: (_) => setState(() => _method = m),
                  ),
              ],
            ),
            if (_method != kPayCash)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Безналичный расход ящик не уменьшает, но входит в расходы '
                  'смены и периода.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.sub),
                ),
              ),
            if (widget.needsOverride) ...[
              const SizedBox(height: 10),
              CashOverrideField(
                controller: _override,
                onChanged: () => setState(() {}),
              ),
            ],
            failureBox(),
          ],
        ),
      ),
      actions: [
        cancelButton(),
        submitButton(
          label: 'Провести расход',
          enabled: _error == null,
          danger: true,
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Корректировка
// ─────────────────────────────────────────────────────────────────────────────

/// Корректировка остатка (право `cash.adjust`): в ящик или из ящика, способ,
/// причина от 10 символов.
///
/// [targetShift] — закрытая смена, которую поправляют задним числом: сама
/// смена (и её снимок) не меняется, поправка видна рядом с ней.
class CashCorrectionDialog extends StatefulWidget {
  const CashCorrectionDialog({
    super.key,
    required this.onSubmit,
    this.targetShift,
  });

  final CashShift? targetShift;
  final Future<CashAdjustment> Function(
    String type,
    num amount,
    String method,
    String reason,
  )
  onSubmit;

  @override
  State<CashCorrectionDialog> createState() => _CashCorrectionDialogState();
}

class _CashCorrectionDialogState extends State<CashCorrectionDialog>
    with CashSubmit<CashCorrectionDialog> {
  final _amount = TextEditingController();
  final _reason = TextEditingController();
  String _type = kAdjCorrectionIn;
  String _method = kPayCash;

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  String? get _error => checkAdjustment(
    type: _type,
    amountText: _amount.text,
    method: _method,
    reason: _reason.text,
  );

  @override
  void onSubmit() {
    if (_error != null) return;
    submit(
      () => widget.onSubmit(
        _type,
        parseMoneyInput(_amount.text)!,
        _method,
        _reason.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = widget.targetShift;
    return AlertDialog(
      title: Text(
        target == null ? 'Корректировка кассы' : 'Корректировка закрытой смены',
      ),
      scrollable: true,
      content: SizedBox(
        width: _dialogWidth(context, 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CashNote(
              text: target == null
                  ? 'Исправление ошибки в открытой смене. Корректировка '
                        'наличными меняет ожидаемый остаток; безналичная — '
                        'только учёт по способу.'
                  : 'Смена открыта ${_dmyHm(target.openedAt)}, закрыта '
                        '${_dmyHm(target.closedAt)}. Снимок закрытия НЕ '
                        'меняется: поправка сохраняется отдельно и видна '
                        'рядом с ним во всех отчётах.',
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: kAdjCorrectionIn,
                  label: Text('В кассу (+)'),
                ),
                ButtonSegment(
                  value: kAdjCorrectionOut,
                  label: Text('Из кассы (−)'),
                ),
              ],
              selected: {_type},
              onSelectionChanged: (s) => setState(() => _type = s.first),
            ),
            const SizedBox(height: 12),
            _moneyField(
              _amount,
              'Сумма, сом',
              autofocus: true,
              onChanged: () => setState(() {}),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              children: [
                for (final m in kPayMethods)
                  ChoiceChip(
                    label: Text(kPayMethodLabels[m] ?? m),
                    selected: _method == m,
                    onSelected: (_) => setState(() => _method = m),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            _reasonField(
              _reason,
              'Причина корректировки',
              hint: 'не проведён расход на воду 12.11…',
              minLength: kAdjustmentReasonMinLength,
              onChanged: () => setState(() {}),
            ),
            failureBox(),
          ],
        ),
      ),
      actions: [
        cancelButton(),
        submitButton(label: 'Провести', enabled: _error == null),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Сторно
// ─────────────────────────────────────────────────────────────────────────────

/// Сторно расхода или изъятия (право `cash.adjust`): причина от 10
/// символов. Погашенная запись остаётся видимой перечёркнутой и выбывает из
/// сумм; повторно погасить нельзя.
class CashVoidDialog extends StatefulWidget {
  const CashVoidDialog({
    super.key,
    required this.title,
    required this.description,
    required this.onSubmit,
  });

  final String title;
  final String description;
  final Future<void> Function(String reason) onSubmit;

  @override
  State<CashVoidDialog> createState() => _CashVoidDialogState();
}

class _CashVoidDialogState extends State<CashVoidDialog>
    with CashSubmit<CashVoidDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  void onSubmit() {
    if (checkVoid(_reason.text) != null) return;
    submit<bool>(() async {
      await widget.onSubmit(_reason.text.trim());
      return true;
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    scrollable: true,
    content: SizedBox(
      width: _dialogWidth(context, 420),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.description,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 8),
          const CashNote(
            text:
                'Запись не удаляется: она останется в списке перечёркнутой с '
                'причиной и выбудет из всех сумм, отчётов и печати. Отменить '
                'сторно нельзя.',
          ),
          const SizedBox(height: 10),
          _reasonField(
            _reason,
            'Причина сторно',
            hint: 'проведено дважды, ошибка суммы…',
            minLength: 10,
            onChanged: () => setState(() {}),
          ),
          failureBox(),
        ],
      ),
    ),
    actions: [
      cancelButton(),
      submitButton(
        label: 'Сторнировать',
        enabled: checkVoid(_reason.text) == null,
        danger: true,
      ),
    ],
  );
}
