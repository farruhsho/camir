/// Печать «Направления в лабораторию» — одна дорога для двух рабочих мест:
/// «Лаборатория → Взятие» и Регистратура (сверка 09.12.2026, §3:
/// регистратор не мог напечатать направление со своего места).
///
/// Лист ([buildLabDirectionPdf]) и подбор его строк ([labDirectionContent])
/// — в `lab_direction_pdf.dart`; здесь только чтение назначений посещения и
/// сама печать, чтобы оба экрана печатали одно и то же одинаково.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/error_reporter.dart';
import '../../orders/data/orders_repository.dart';
import '../../orders/domain/lab_order.dart';
import '../../orders/presentation/specimen_label_pdf.dart'
    show SpecimenLabelStyle;
import '../../orders/presentation/specimen_style.dart';
import '../../visits/domain/visit.dart';
import '../domain/lab_queue.dart';
import 'lab_direction_pdf.dart';

/// Печать готового направления: по умолчанию — окно печати браузера
/// ([printLabDirection]); тесты подменяют, чтобы не звать `Printing`.
typedef LabDirectionPrinter =
    Future<void> Function({
      required PdfBrand brand,
      required LabVisitGroup group,
      required SpecimenLabelStyle style,
      String? note,
    });

final labDirectionPrinterProvider = Provider<LabDirectionPrinter>(
  (ref) => printLabDirection,
);

/// Что печатать по группе [g]: ВСЕ назначения посещения (чтение
/// [OrdersRepository.listForVisit]), а не только те, что знает экран. Сбой
/// чтения — не отказ: печатается то, что есть, со словами «неполное»
/// ([labDirectionContent]), сбой уходит в отчёт об ошибках.
Future<LabDirectionContent> loadLabDirectionContent(
  OrdersRepository orders,
  LabVisitGroup g, {
  LabDirectionSource source = LabDirectionSource.collection,
}) async {
  List<LabOrder>? all;
  final vid = g.visitId;
  if (vid != null) {
    try {
      all = await orders.listForVisit(vid);
    } catch (e) {
      all = null;
      unawaited(
        reportError(e, module: 'orders', operation: 'lab_direction_orders'),
      );
    }
  }
  return labDirectionContent(g, all, source: source);
}

/// Группа направления для посещения [v] Регистратуры по его назначениям
/// [orders] (назначения дня этого посещения). `null` — печатать нечего: нет
/// ни одного не отменённого назначения.
LabVisitGroup? receptionDirectionGroup(Visit v, List<LabOrder>? orders) {
  if (orders == null) return null;
  final mine = <LabOrder>[
    for (final o in orders)
      if (o.visitId == v.id) o,
  ];
  if (!mine.any((o) => o.status != kOrderCancelled)) return null;
  // Та же группировка, что во вкладке «Взятие»: порядок строк листа один.
  return groupOrdersByVisit(mine).first;
}

/// Показывать ли «Печать направления» у посещения [v] Регистратуры.
///
/// Только оплаченное или завершённое посещение (у клиники без «Кассы» —
/// любое не закрытое отменой или неявкой): направление едет с пробирками,
/// а материал берут только у оплаченного. Отменённому и неявке — нет.
bool receptionCanPrintDirection(Visit v, {required bool paymentsOn}) {
  if (v.isCancelled || v.isNoShow) return false;
  if (v.isPaid || v.isDone) return true;
  return !paymentsOn;
}

/// Кнопка «Печать направления» на плитке посещения Регистратуры.
///
/// Читает стиль номеров клиники (как вкладка «Взятие»): пока настройки
/// лаборатории не загрузились, номер исследования на листе не знать, и
/// кнопка говорит это словами, а не печатает лист с чужим префиксом.
class ReceptionDirectionButton extends ConsumerStatefulWidget {
  const ReceptionDirectionButton({super.key, required this.group});

  final LabVisitGroup group;

  @override
  ConsumerState<ReceptionDirectionButton> createState() =>
      _ReceptionDirectionButtonState();
}

class _ReceptionDirectionButtonState
    extends ConsumerState<ReceptionDirectionButton> {
  bool _busy = false;

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: AppColors.red,
        duration: const Duration(seconds: 8),
      ),
    );
  }

  Future<void> _print() async {
    if (_busy) return;
    final style = ref.read(specimenStyleProvider);
    if (style == null) {
      _say(kSpecimenStyleUnknownText);
      return;
    }
    setState(() => _busy = true);
    try {
      final content = await loadLabDirectionContent(
        ref.read(ordersRepositoryProvider),
        widget.group,
        source: LabDirectionSource.reception,
      );
      if (!mounted) return;
      await ref.read(labDirectionPrinterProvider)(
        brand: ref.read(pdfBrandProvider),
        group: content.group,
        style: style,
        note: content.note,
      );
    } catch (e) {
      _say(friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Слушаем, чтобы настройки клиники начали грузиться заранее, а не в
    // момент нажатия (autoDispose: без слушателя стиль не держится).
    ref.watch(specimenStyleProvider);
    return TextButton.icon(
      onPressed: _busy ? null : _print,
      icon: _busy
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.assignment_outlined, size: 18),
      label: const Text('Печать направления'),
    );
  }
}
