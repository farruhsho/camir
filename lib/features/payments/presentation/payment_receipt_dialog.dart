import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/module_access.dart';
import '../../../core/storage/workstation_prefs.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../data/payments_repository.dart';
import '../domain/fiscal.dart';
import '../domain/payment.dart';
import '../domain/receipt.dart';
import 'receipt_print.dart';
import 'receipt_settings_dialog.dart';

/// Показывает окно «Чек» для платежа [p].
///
/// Одно окно на Кассу и Регистратуру: регистратор, принявший оплату приёма,
/// печатает пациенту тот же чек, что и кассир, — и (у клиники с модулем
/// «ККМ») привязывает номер чека ККМ там же, где проведён платёж.
///
/// [afterPayment] — окно открыто сразу после проведения оплаты. Только тогда
/// действует настройка рабочего места «Печатать чек сразу после оплаты»:
/// окно открывают и из реестра ККМ — привязать номер к старому платежу, и
/// печатать при этом чек сам по себе оно не должно.
Future<void> showPaymentReceipt(
  BuildContext context,
  Payment p, {
  bool afterPayment = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) =>
        _PaymentReceiptDialog(payment: p, afterPayment: afterPayment),
  );
}

/// Окно «Чек» после проведения платежа.
///
/// ГЛАВНОЕ ДЕЙСТВИЕ — «Печать чека» (Enter). Раньше окно только показывало
/// чек на экране и предлагало «Готово»: пациент уходил без бумаги, а в
/// клинике без кассового аппарата не было вообще никакого документа об
/// оплате.
///
/// Поле номера чека ККМ — только у клиники с модулем «ККМ». Без модуля о
/// ККМ в окне нет ни слова: клиника без аппарата раньше видела после
/// каждой оплаты наличными «Номер чека ККМ» и «Позже», которые ей ни к чему.
/// С модулем всё как было: для наличных и карты номер вводится здесь же
/// (раньше его переносили отдельно — 9–11 нажатий на каждую оплату картой),
/// пустое поле ничего не блокирует, «Позже» оставляет платёж с пометкой
/// «без чека ККМ».
class _PaymentReceiptDialog extends ConsumerStatefulWidget {
  const _PaymentReceiptDialog({
    required this.payment,
    required this.afterPayment,
  });

  final Payment payment;
  final bool afterPayment;

  @override
  ConsumerState<_PaymentReceiptDialog> createState() =>
      _PaymentReceiptDialogState();
}

class _PaymentReceiptDialogState extends ConsumerState<_PaymentReceiptDialog> {
  final _number = TextEditingController();
  bool _busy = false;

  /// Чек готовится или уходит на печать.
  bool _printing = false;

  /// Итог последней печати (`null` — ещё не печатали).
  ReceiptPrintResult? _printed;

  @override
  void initState() {
    super.initState();
    if (widget.afterPayment) _autoPrint();
  }

  /// Автопечать после оплаты — если она включена на ЭТОМ рабочем месте.
  /// Настройки читаются из хранилища браузера; отказ хранилища — это
  /// умолчание «по кнопке», а не падение окна оплаты.
  Future<void> _autoPrint() async {
    final read = await ref.read(workstationPrefsProvider).readReceiptSettings();
    if (!mounted || !read.settings.autoPrint || _printing) return;
    await _print(settings: read.settings);
  }

  /// Поле номера показываем, только когда у клиники есть ККМ, чек нужен и
  /// его ещё нет: перевод ККМ не пробивает, а номер, привязанный при
  /// проведении, переписать нельзя.
  bool _askFiscal(bool kkmOn) {
    final p = widget.payment;
    return kkmOn &&
        paymentNeedsFiscal(p) &&
        (p.fiscalNumber?.trim().isEmpty ?? true);
  }

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  Future<void> _print({ReceiptPrintSettings? settings}) async {
    if (_printing) return;
    setState(() => _printing = true);
    final c = receiptContainer(context);
    final p = widget.payment;
    final ReceiptPrintResult r;
    if (widget.afterPayment && _printed == null) {
      // Первый чек сразу после оплаты: платёж только что подтверждён
      // сервером, возвратов по нему ещё нет — печатаем то, что на руках.
      final kkmOn = receiptKkmOn(c);
      final cashier = await receiptStaffName(c, p.createdBy);
      r = await printReceiptDoc(
        c,
        receiptOfPayment(p, kkmOn: kkmOn, cashier: cashier),
        settings: settings,
      );
    } else {
      // Повтор или окно из реестра ККМ (платёж загружен раньше): по платежу
      // могли оформить возврат на другом месте — перечитываем с сервера,
      // как любая повторная печать. Возвращённый платёж, напечатанный как
      // действующий, хуже, чем никакой чек.
      r = await printPaymentReceiptById(c, p.id);
    }
    if (!mounted) return;
    setState(() {
      _printing = false;
      _printed = r;
    });
  }

  Future<void> _attachAndClose() async {
    final n = _number.text.trim();
    // Пустой Enter — не «привязать пустоту»: репозиторий отказал бы, а кассир
    // увидел бы ошибку на ровном месте. Закрыть без номера — кнопка «Позже».
    if (n.isEmpty || _busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(paymentsRepositoryProvider)
          .attachFiscalNumber(widget.payment.id, n);
      messenger.showSnackBar(SnackBar(content: Text('Чек № $n привязан')));
      if (mounted) Navigator.pop(context);
    } on WriteNotConfirmed {
      // Связь пропала между проверкой и записью: номер уже в очереди и уйдёт
      // сам. Окно закрываем — держать его открытым незачем, а повторный ввод
      // упёрся бы в «у платежа уже есть чек». Раньше запись без связи ждала
      // сервер без конца: крутилка, обе кнопки неактивны, ни слова о связи,
      // а в регистратуре — вся очередь без «Оплатить».
      messenger.showSnackBar(
        const SnackBar(
          content: Text(kFiscalQueuedMessage),
          duration: Duration(seconds: 8),
        ),
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      // Окно НЕ закрываем: набранный номер остаётся в поле, и после сбоя
      // связи его можно отправить ещё раз, а не вспоминать заново.
      // Текст «нет связи» — для ЭТОГО окна: здесь есть «Позже».
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            fiscalAttachErrorText(
              friendlyError(e),
              FiscalAttachPlace.receiptWindow,
            ),
          ),
          backgroundColor: AppColors.red,
        ),
      );
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Enter без поля номера: до печати — «Печать чека», после — «Готово».
  void _primary() {
    if (_printing) return;
    if (_printed?.sent ?? false) {
      Navigator.pop(context);
    } else {
      _print();
    }
  }

  Widget _printStatus() {
    if (_printing) {
      return const Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Чек готовится к печати…',
              style: TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
          ),
        ],
      );
    }
    final r = _printed;
    if (r == null) return const SizedBox.shrink();
    final failed = r.status == ReceiptPrintStatus.failed;
    return Text(
      r.message,
      key: const Key('receipt-print-status'),
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: failed
            ? AppColors.red
            : (r.sent ? AppColors.green : AppColors.amber),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.payment;
    final kkmOn = ref.watch(kkmEnabledProvider);
    final askFiscal = _askFiscal(kkmOn);
    final sent = _printed?.sent ?? false;

    final printButton = askFiscal
        // С полем номера Enter привязывает номер — печать отдельной кнопкой.
        ? TextButton.icon(
            onPressed: _printing ? null : () => _print(),
            icon: const Icon(Icons.print_outlined, size: 18),
            label: Text(sent ? 'Печать ещё раз' : 'Печать чека'),
          )
        : null;

    final content = SizedBox(
      width: 360,
      child: SingleChildScrollView(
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
            const SizedBox(height: 8),
            for (final it in p.items)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        it.qty > 1 ? '${it.service} ×${it.qty}' : it.service,
                        style: const TextStyle(color: AppColors.sub),
                      ),
                    ),
                    Text(formatMoney(it.subtotal.toString())),
                  ],
                ),
              ),
            const Divider(height: 20),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Итого',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  formatMoney(p.total.toString()),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              p.methodLabel,
              style: const TextStyle(color: AppColors.sub, fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            _printStatus(),
            if (askFiscal) ...[
              const SizedBox(height: 14),
              TextField(
                controller: _number,
                autofocus: true,
                // readOnly, а не disabled: отключённое поле теряет фокус, и
                // после ошибки кассиру пришлось бы снова щёлкать в него.
                readOnly: _busy,
                maxLength: kFiscalNumberMaxLength,
                textInputAction: TextInputAction.done,
                // Пустой onEditingComplete оставляет фокус в поле: по
                // умолчанию Enter снимает его ещё до отправки.
                onEditingComplete: () {},
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _attachAndClose(),
                decoration: const InputDecoration(
                  labelText: 'Номер чека ККМ',
                  hintText: 'как напечатан на чеке ККМ',
                  isDense: true,
                  counterText: '',
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Можно привязать позже — из списка платежей.',
                style: TextStyle(fontSize: 11.5, color: AppColors.sub),
              ),
            ],
          ],
        ),
      ),
    );

    final dialog = AlertDialog(
      title: Row(
        children: [
          const Expanded(child: Text('Чек')),
          IconButton(
            tooltip: 'Настройки печати чеков на этом компьютере',
            icon: const Icon(Icons.settings_outlined, size: 20),
            onPressed: () => showReceiptSettings(context),
          ),
        ],
      ),
      content: content,
      actions: askFiscal
          ? [
              ?printButton,
              TextButton(
                onPressed: _busy ? null : () => Navigator.pop(context),
                child: const Text('Позже'),
              ),
              FilledButton(
                onPressed: _busy || _number.text.trim().isEmpty
                    ? null
                    : _attachAndClose,
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Привязать и закрыть'),
              ),
            ]
          : [
              if (sent)
                TextButton.icon(
                  onPressed: _printing ? null : () => _print(),
                  icon: const Icon(Icons.print_outlined, size: 18),
                  label: const Text('Печать ещё раз'),
                )
              else
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Закрыть'),
                ),
              if (sent)
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Готово'),
                )
              else
                FilledButton.icon(
                  key: const Key('receipt-print'),
                  onPressed: _printing ? null : () => _print(),
                  icon: const Icon(Icons.print_outlined, size: 18),
                  label: const Text('Печать чека'),
                ),
            ],
    );

    if (askFiscal) return dialog;
    // Без поля номера Enter — главное действие окна: «Печать чека», после
    // печати — «Готово». С полем Enter принадлежит полю (привязать номер).
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.enter): _primary,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _primary,
      },
      child: Focus(autofocus: true, child: dialog),
    );
  }
}
