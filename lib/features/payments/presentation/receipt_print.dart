/// Печать чека: одна точка для окна «Чек», Кассы, карточки смены, истории
/// и Регистратуры.
///
/// Сама печать ([ReceiptPrinter]) внедряется провайдером: тесты подменяют
/// её и проверяют, ЧТО ушло на печать, не вызывая настоящий `Printing`
/// (на вебе он открыл бы окно печати браузера).
///
/// ПЕРЕД ПЕЧАТЬЮ НЕТ ДИАЛОГОВ. Формат и число копий — настройка рабочего
/// места (`workstation_prefs.dart`), а не вопрос перед каждым чеком: в окне
/// «Цадмир» с `--kiosk-printing` чек уходит на принтер по умолчанию сразу, и
/// любое окно «выберите формат» стало бы лишним нажатием на каждой оплате.
library;

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../core/auth/module_access.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_fonts.dart';
import '../../../core/storage/workstation_prefs.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/error_reporter.dart';
import '../../auth/application/auth_controller.dart';
import '../../finance/domain/ledger_operation.dart';
import '../../finance/domain/payment_refund.dart';
import '../../staff/data/staff_repository.dart';
import '../data/payments_repository.dart';
import '../data/refunds_repository.dart';
import '../domain/payment.dart';
import '../domain/receipt.dart';
import 'cash_operation_tile.dart' show cashStaffName;
import 'receipt_pdf.dart';

/// Печать готового чека.
abstract interface class ReceiptPrinter {
  /// Печатает [doc] форматом и копиями из [settings]. `true` — отправлено на
  /// печать, `false` — печать отменена в окне печати. Сбой — исключение.
  Future<bool> printReceipt(
    ReceiptDoc doc, {
    required ReceiptPrintSettings settings,
    required PdfBrand brand,
  });
}

/// Настоящая печать: PDF (`receipt_pdf.dart`) → `Printing.layoutPdf`.
class PdfReceiptPrinter implements ReceiptPrinter {
  const PdfReceiptPrinter();

  @override
  Future<bool> printReceipt(
    ReceiptDoc doc, {
    required ReceiptPrintSettings settings,
    required PdfBrand brand,
  }) async {
    final font = await loadPdfCyrillicFont();
    final pdf = await buildReceiptPdf(
      doc,
      brand: brand,
      font: font,
      paper: settings.paper,
      copies: settings.copies,
    );
    // На вебе `format` браузеру не передаётся (см. receipt_pdf.dart):
    // размер бумаги — это размер страницы PDF. Конечная высота первой
    // страницы нужна платформам с родным окном печати — бесконечную они не
    // примут. `dynamicLayout: false` — PDF уже собран, перекладывать его под
    // выбранный в окне формат нельзя: лента сжалась бы под лист.
    return Printing.layoutPdf(
      onLayout: (_) async => pdf.bytes,
      name: receiptFileName(doc),
      format: pdf.firstPage,
      dynamicLayout: false,
    );
  }
}

/// Печать чеков. Подменяется в тестах.
final receiptPrinterProvider = Provider<ReceiptPrinter>(
  (ref) => const PdfReceiptPrinter(),
);

/// Чем кончилась печать.
enum ReceiptPrintStatus { sent, cancelled, failed }

class ReceiptPrintResult {
  const ReceiptPrintResult(this.status, this.message);

  final ReceiptPrintStatus status;

  /// Что сказать кассиру.
  final String message;

  bool get sent => status == ReceiptPrintStatus.sent;
}

const String kReceiptSentMessage = 'Чек отправлен на печать';
const String kReceiptCancelledMessage = 'Печать отменена — чек не напечатан';

/// Контейнер провайдеров для печати.
///
/// Не `WidgetRef`: печать ждёт сервер и шрифт, и за это время кнопку могли
/// убрать из списка (платёж вернули, список перестроился). `ref` снятого
/// виджета бросает исключение, а контейнер приложения живёт дальше — тот же
/// приём, что в оплате Регистратуры.
ProviderContainer receiptContainer(BuildContext context) =>
    ProviderScope.containerOf(context, listen: false);

/// Печатает [doc] с настройками рабочего места ([settings] — если уже
/// прочитаны). Никогда не бросает: сбой — словами в результате.
Future<ReceiptPrintResult> printReceiptDoc(
  ProviderContainer c,
  ReceiptDoc doc, {
  ReceiptPrintSettings? settings,
}) async {
  final printer = c.read(receiptPrinterProvider);
  final prefs = c.read(workstationPrefsProvider);
  final brand = c.read(pdfBrandProvider);
  try {
    final s = settings ?? (await prefs.readReceiptSettings()).settings;
    final ok = await printer.printReceipt(doc, settings: s, brand: brand);
    return ok
        ? ReceiptPrintResult(
            ReceiptPrintStatus.sent,
            doc.isRefund
                ? 'Чек возврата отправлен на печать'
                : kReceiptSentMessage,
          )
        : const ReceiptPrintResult(
            ReceiptPrintStatus.cancelled,
            kReceiptCancelledMessage,
          );
  } catch (e, st) {
    // В отчёт — без ФИО и сумм: только что сломалось.
    unawaited(
      reportError(
        e.runtimeType.toString(),
        module: 'print',
        operation: 'receipt',
        stack: st,
      ),
    );
    // Кассир должен понять главное: деньги проведены, не напечаталась
    // только бумага — второй раз платёж проводить не нужно. У образца
    // («Пробная печать») операции нет — и слов о ней тоже.
    return ReceiptPrintResult(
      ReceiptPrintStatus.failed,
      doc.sample
          ? 'Образец не напечатан. Причина: ${friendlyError(e)}'
          : 'Чек не напечатан. Операция при этом проведена — повторите '
                'печать (чек можно напечатать и позже). Причина: '
                '${friendlyError(e)}',
    );
  }
}

/// Имя сотрудника [uid] для строки «Кассир»: вошедший — из сессии, коллеги —
/// из списка сотрудников, если его можно читать (иначе правила отказали бы).
/// Имени нет — хвост id, а не пустота и не чужое имя.
Future<String> receiptStaffName(ProviderContainer c, String? uid) async {
  final user = c.read(authControllerProvider).user;
  if (uid == null || uid.isEmpty) return cashStaffName(uid, const {});
  if (user != null && user.id == uid && user.fullName.trim().isNotEmpty) {
    return user.fullName.trim();
  }
  final canRead =
      user != null &&
      (user.can('payments.create') ||
          user.can('finance.view') ||
          user.can('payroll.manage') ||
          user.can('dashboard.view'));
  if (!canRead) return cashStaffName(uid, const {});
  try {
    final staff = await c
        .read(specialistsProvider.future)
        .timeout(const Duration(seconds: 3));
    final names = <String, String>{
      for (final s in staff)
        if (s.fullName.trim().isNotEmpty) s.uid: s.fullName.trim(),
    };
    return cashStaffName(uid, names);
  } catch (_) {
    // Список сотрудников не загрузился — чек всё равно печатается, а
    // вместо имени хвост id: «неизвестно», а не чужое имя.
    return cashStaffName(uid, const {});
  }
}

/// Модуль «ККМ» у клиники.
bool receiptKkmOn(ProviderContainer c) => c.read(kkmEnabledProvider);

/// Чек об оплате [p], проведённой только что: платёж подтверждён сервером,
/// возвратов по нему ещё нет — печатается то, что на руках, без чтения с
/// сервера. Одна функция для первой печати окна «Чек» и для автопечати
/// Регистратуры без окна («Оплата без подтверждений»): чек не должен
/// отличаться от того, каким путём он напечатан.
Future<ReceiptPrintResult> printJustPaidReceipt(
  ProviderContainer c,
  Payment p, {
  ReceiptPrintSettings? settings,
}) async {
  final kkmOn = receiptKkmOn(c);
  final cashier = await receiptStaffName(c, p.createdBy);
  return printReceiptDoc(
    c,
    receiptOfPayment(p, kkmOn: kkmOn, cashier: cashier),
    settings: settings,
  );
}

/// Автопечать рабочего места БЕЗ окна «Чек» (Регистратура, «Оплата без
/// подтверждений»): `null` — на этом рабочем месте «Печатать чек сразу
/// после оплаты» выключена (или хранилище отказало — тогда, как и в окне,
/// умолчание «по кнопке»).
///
/// Окно «Чек» печатало сразу после оплаты при этой настройке; убрав окно,
/// нельзя молча убрать и бумагу, которую рабочее место просило печатать.
Future<ReceiptPrintResult?> autoPrintJustPaid(
  ProviderContainer c,
  Payment p,
) async {
  final read = await c.read(workstationPrefsProvider).readReceiptSettings();
  if (!read.settings.autoPrint) return null;
  return printJustPaidReceipt(c, p, settings: read.settings);
}

/// Без связи чек по сохранённому платежу не печатаем: без сервера не
/// проверить, не вернули ли по нему деньги, — а чек возвращённого платежа,
/// напечатанный как действующий, хуже никакого.
const String kReceiptOfflineMessage =
    'Нет связи с сервером — чек не напечатан: без сервера не проверить, были '
    'ли по платежу возвраты. Повторите, когда связь вернётся.';

const String kReceiptNotFoundMessage =
    'Платёж на сервере не найден — чек не напечатан. Если платёж только что '
    'проведён без связи, он ещё не подтверждён: печать — после подтверждения.';

/// Платёж с сервера для повторной печати.
Future<Payment> _freshPayment(ProviderContainer c, String id) async {
  final repo = c.read(paymentsRepositoryProvider);
  try {
    final p = await repo.byId(id, fromServer: true);
    if (p == null) throw const _ReceiptLoadError(kReceiptNotFoundMessage);
    return p;
  } on FirebaseException catch (e) {
    if (e.code == 'unavailable') {
      throw const _ReceiptLoadError(kReceiptOfflineMessage);
    }
    rethrow;
  }
}

class _ReceiptLoadError implements Exception {
  const _ReceiptLoadError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Повторная печать чека об оплате [paymentId] (Касса, карточка смены,
/// история, Регистратура). Платёж перечитывается с сервера: на чеке должны
/// быть возвраты, оформленные на других местах минуту назад.
Future<ReceiptPrintResult> printPaymentReceiptById(
  ProviderContainer c,
  String paymentId,
) async {
  final kkmOn = receiptKkmOn(c);
  final Payment p;
  try {
    p = await _freshPayment(c, paymentId);
  } catch (e) {
    return ReceiptPrintResult(ReceiptPrintStatus.failed, _loadText(e));
  }
  final cashier = await receiptStaffName(c, p.createdBy);
  return printReceiptDoc(
    c,
    receiptOfPayment(p, kkmOn: kkmOn, cashier: cashier),
  );
}

/// Повторная печать чека возврата. [refundId] — документ возврата; `null` —
/// возврат старой схемы (отметка на самом платеже).
Future<ReceiptPrintResult> printRefundReceiptById(
  ProviderContainer c, {
  required String paymentId,
  String? refundId,
}) async {
  final kkmOn = receiptKkmOn(c);
  final Payment p;
  PaymentRefund? r;
  try {
    p = await _freshPayment(c, paymentId);
    if (refundId != null) {
      final List<PaymentRefund> all;
      try {
        all = await c
            .read(refundsRepositoryProvider)
            .forPayment(paymentId, fromServer: true);
      } on PaymentException {
        // Репозиторий бросает здесь только «нет связи» — его текст про
        // оформление возврата, а не про печать.
        throw const _ReceiptLoadError(kReceiptOfflineMessage);
      }
      r = all.where((x) => x.id == refundId).firstOrNull;
      if (r == null) {
        throw const _ReceiptLoadError(
          'Возврат на сервере не найден — чек возврата не напечатан.',
        );
      }
    } else if (!p.isLegacyRefund) {
      throw const _ReceiptLoadError(
        'По платежу нет возврата старой схемы — чек возврата не напечатан.',
      );
    }
  } catch (e) {
    return ReceiptPrintResult(ReceiptPrintStatus.failed, _loadText(e));
  }
  final cashier = await receiptStaffName(
    c,
    r != null ? r.createdBy : p.refundedBy,
  );
  return printReceiptDoc(
    c,
    receiptOfRefund(p, refund: r, kkmOn: kkmOn, cashier: cashier),
  );
}

/// Печать чека возврата, который только что оформили.
///
/// Перечитывает платёж и документ возврата С СЕРВЕРА, а не печатает то, что
/// вернул `RefundsRepository.refund()`: у того объекта нет `created_at`
/// (время ставит сервер), и чек выходил с «время не записано», хотя время
/// записано. Возврат к этому моменту уже подтверждён сервером, так что
/// чтение — обычное; без связи — отказ словами и печать позже из Кассы.
Future<ReceiptPrintResult> printFreshRefundReceipt(
  ProviderContainer c,
  Payment p,
  PaymentRefund refund,
) => printRefundReceiptById(c, paymentId: p.id, refundId: refund.id);

String _loadText(Object e) => e is _ReceiptLoadError
    ? e.message
    : 'Чек не напечатан: ${friendlyError(e)}';

/// Печать чека по операции кассы: продажа и оплата долга — чек об оплате,
/// возврат — чек возврата. Другие операции чеков не имеют (`null`).
Future<ReceiptPrintResult> Function(ProviderContainer c)? receiptPrintFor(
  LedgerOperation op,
) {
  switch (op.type) {
    case LedgerOpType.sale || LedgerOpType.debtPayment:
      if (op.collection != 'payments' || op.docId.isEmpty) return null;
      return (c) => printPaymentReceiptById(c, op.docId);
    case LedgerOpType.refund:
      final pid = op.paymentId;
      if (pid == null || pid.isEmpty) return null;
      return (c) => printRefundReceiptById(
        c,
        paymentId: pid,
        refundId: op.legacy ? null : op.docId,
      );
    default:
      return null;
  }
}

/// Кнопка печати чека в списке: занята, пока чек готовится; итог — снэком,
/// а отказ — окном поверх всего.
///
/// Почему отказ окном: кнопка стоит и в нижних листах (деталь платежа,
/// операции смены на телефоне), а снэк рисуется на экране ПОД листом — кассир
/// видел бы только, что крутилка остановилась, и не знал, что чек не вышел.
class ReceiptPrintButton extends StatefulWidget {
  const ReceiptPrintButton({
    super.key,
    required this.label,
    required this.onPrint,
    this.compact = true,
  });

  final String label;
  final Future<ReceiptPrintResult> Function(ProviderContainer c) onPrint;
  final bool compact;

  @override
  State<ReceiptPrintButton> createState() => _ReceiptPrintButtonState();
}

class _ReceiptPrintButtonState extends State<ReceiptPrintButton> {
  bool _busy = false;

  Future<void> _run() async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Корневой навигатор — окно отказа должно встать поверх листа, а сама
    // кнопка к концу печати может исчезнуть (лист закрыли).
    final nav = Navigator.maybeOf(context, rootNavigator: true);
    final r = await widget.onPrint(receiptContainer(context));
    if (mounted) setState(() => _busy = false);
    if (r.status == ReceiptPrintStatus.failed && nav != null && nav.mounted) {
      await showDialog<void>(
        context: nav.context,
        builder: (ctx) => AlertDialog(
          title: const Text('Чек не напечатан'),
          content: Text(r.message),
          actions: [
            FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Понятно'),
            ),
          ],
        ),
      );
      return;
    }
    messenger?.showSnackBar(
      SnackBar(
        content: Text(r.message),
        backgroundColor: r.status == ReceiptPrintStatus.failed
            ? AppColors.red
            : null,
        duration: Duration(
          seconds: r.status == ReceiptPrintStatus.failed ? 8 : 3,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: _busy ? null : _run,
      style: widget.compact
          ? TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            )
          : null,
      icon: _busy
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.print_outlined, size: 16),
      label: Text(widget.label),
    );
  }
}
