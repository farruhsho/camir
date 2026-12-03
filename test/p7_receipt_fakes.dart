import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/storage/workstation_prefs.dart';
import 'package:cadmir/features/payments/domain/receipt.dart';
import 'package:cadmir/features/payments/presentation/receipt_print.dart';

/// Печать без `Printing`: запоминает, что ушло на печать (общая для тестов
/// p7_*). На вебе настоящая печать открыла бы окно печати браузера.
class FakeReceiptPrinter implements ReceiptPrinter {
  FakeReceiptPrinter({this.error, this.result = true});

  /// Бросить при печати (сбой принтера, PDF).
  final Object? error;

  /// `false` — печать отменена в окне печати.
  final bool result;

  final docs = <ReceiptDoc>[];
  final settings = <ReceiptPrintSettings>[];

  @override
  Future<bool> printReceipt(
    ReceiptDoc doc, {
    required ReceiptPrintSettings settings,
    required PdfBrand brand,
  }) async {
    docs.add(doc);
    this.settings.add(settings);
    final e = error;
    if (e != null) throw e;
    return result;
  }
}
