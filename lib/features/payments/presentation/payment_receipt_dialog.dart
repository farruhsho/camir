import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../data/payments_repository.dart';
import '../domain/fiscal.dart';
import '../domain/payment.dart';

/// Показывает окно «Чек» для только что проведённого платежа.
///
/// Одно окно на Кассу и Регистратуру: регистратор, принявший оплату приёма,
/// пробивает тот же чек ККМ, что и кассир, и номер должен привязываться там
/// же, где проведён платёж, — а не через поиск платежа в списке Кассы.
Future<void> showPaymentReceipt(BuildContext context, Payment p) {
  return showDialog<void>(
    context: context,
    builder: (_) => _PaymentReceiptDialog(payment: p),
  );
}

/// Окно «Чек» сразу после проведения платежа.
///
/// Для наличных и карты здесь же вводится номер чека ККМ. Раньше окно умело
/// только «Готово», и номер переносили отдельно: найти платёж в списке, «Чек
/// ККМ», набрать, мышкой «Привязать» — 9–11 нажатий на каждую оплату картой.
/// Пустое поле ничего не блокирует: ККМ ломается, и «Позже» оставляет платёж
/// в списке с пометкой «без чека ККМ», как и раньше.
class _PaymentReceiptDialog extends ConsumerStatefulWidget {
  const _PaymentReceiptDialog({required this.payment});

  final Payment payment;

  @override
  ConsumerState<_PaymentReceiptDialog> createState() =>
      _PaymentReceiptDialogState();
}

class _PaymentReceiptDialogState extends ConsumerState<_PaymentReceiptDialog> {
  final _number = TextEditingController();
  bool _busy = false;

  /// Поле номера показываем, только когда чек нужен и его ещё нет: перевод
  /// ККМ не пробивает, а номер, привязанный при проведении, переписать нельзя.
  bool get _askFiscal {
    final p = widget.payment;
    return paymentNeedsFiscal(p) && (p.fiscalNumber?.trim().isEmpty ?? true);
  }

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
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

  @override
  Widget build(BuildContext context) {
    final p = widget.payment;
    final askFiscal = _askFiscal;
    return AlertDialog(
      title: const Text('Чек'),
      content: SizedBox(
        width: 340,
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
      ),
      actions: askFiscal
          ? [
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
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Готово'),
              ),
            ],
    );
  }
}
