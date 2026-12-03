import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/workstation_prefs.dart';
import '../../../core/theme/app_colors.dart';
import '../domain/receipt.dart';
import 'receipt_print.dart';

/// Окно «Печать чеков» — настройки ЭТОГО рабочего места.
///
/// Открывается из окна «Чек» (значок настроек) и из Кассы. Настройка
/// сохраняется сразу при выборе — отдельной кнопки «Сохранить», которую
/// забывают нажать, нет.
Future<void> showReceiptSettings(BuildContext context) => showDialog<void>(
  context: context,
  builder: (_) => const ReceiptSettingsDialog(),
);

class ReceiptSettingsDialog extends ConsumerStatefulWidget {
  const ReceiptSettingsDialog({super.key});

  @override
  ConsumerState<ReceiptSettingsDialog> createState() =>
      _ReceiptSettingsDialogState();
}

class _ReceiptSettingsDialogState extends ConsumerState<ReceiptSettingsDialog> {
  ReceiptPrintSettings? _s;

  /// Хранилище не прочиталось или не записалось — сказать словами.
  String? _storageNote;

  bool _printing = false;
  ReceiptPrintResult? _test;

  static const String _readFailed =
      'Настройки этого компьютера не прочитались (браузер не даёт доступа к '
      'хранилищу) — показаны стандартные: лента 80 мм, печать по кнопке, '
      'одна копия.';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await ref.read(workstationPrefsProvider).readReceiptSettings();
    if (!mounted) return;
    setState(() {
      _s = r.settings;
      // Выбранное, но не записанное — не «стандартные»: на экране и в
      // печати именно оно, до перезагрузки страницы.
      _storageNote = r.unsaved
          ? const WorkstationPrefsException().toString()
          : r.failed
          ? _readFailed
          : null;
    });
  }

  Future<void> _set(ReceiptPrintSettings next) async {
    setState(() => _s = next);
    try {
      await ref.read(workstationPrefsProvider).writeReceiptSettings(next);
      if (mounted) setState(() => _storageNote = null);
    } catch (e) {
      if (mounted) setState(() => _storageNote = e.toString());
    }
  }

  Future<void> _testPrint() async {
    final s = _s;
    if (s == null || _printing) return;
    setState(() => _printing = true);
    final c = receiptContainer(context);
    final r = await printReceiptDoc(
      c,
      sampleReceipt(kkmOn: receiptKkmOn(c)),
      settings: s,
    );
    if (!mounted) return;
    setState(() {
      _printing = false;
      _test = r;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    return AlertDialog(
      title: const Text('Печать чеков'),
      content: SizedBox(
        width: 420,
        child: s == null
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Действует на этом компьютере (в этом браузере). У коллег '
                      'на других местах свои настройки.',
                      style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                    ),
                    if (_storageNote != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _storageNote!,
                        key: const Key('receipt-settings-storage'),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.amber,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    const Text(
                      'Бумага',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final p in ReceiptPaper.values)
                          ChoiceChip(
                            key: Key('receipt-paper-${p.name}'),
                            label: Text(
                              p == ReceiptPaper.roll80
                                  ? '${kReceiptPaperLabels[p]} (обычно)'
                                  : kReceiptPaperLabels[p]!,
                            ),
                            selected: s.paper == p,
                            onSelected: (_) => _set(s.copyWith(paper: p)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Копий',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final n in ReceiptPrintSettings.allowedCopies)
                          ChoiceChip(
                            key: Key('receipt-copies-$n'),
                            label: Text(
                              n == 1
                                  ? '1 — пациенту'
                                  : '2 — пациенту и клинике',
                            ),
                            selected: s.copies == n,
                            onSelected: (_) => _set(s.copyWith(copies: n)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      key: const Key('receipt-auto-print'),
                      contentPadding: EdgeInsets.zero,
                      value: s.autoPrint,
                      onChanged: (v) => _set(s.copyWith(autoPrint: v)),
                      title: const Text('Печатать чек сразу после оплаты'),
                      subtitle: const Text(
                        'Без нажатия «Печать чека»: чек уходит на печать, как '
                        'только оплата проведена.',
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Принтер выбирается в окне печати браузера. Для '
                      'чековой ленты там, в дополнительных настройках: '
                      'масштаб — по умолчанию или фактический размер (не '
                      '«по размеру страницы»), размер бумаги — как у ленты '
                      '(80 или 58 мм, задаётся в драйвере принтера).',
                      style: TextStyle(fontSize: 12, color: AppColors.sub),
                    ),
                    if (_test != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _test!.status == ReceiptPrintStatus.sent
                            ? 'Образец отправлен на печать'
                            : _test!.message,
                        key: const Key('receipt-test-status'),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: _test!.status == ReceiptPrintStatus.failed
                              ? AppColors.red
                              : AppColors.green,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton.icon(
          key: const Key('receipt-test-print'),
          onPressed: s == null || _printing ? null : _testPrint,
          icon: _printing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.print_outlined, size: 18),
          label: const Text('Пробная печать'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Готово'),
        ),
      ],
    );
  }
}
