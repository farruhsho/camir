import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/date_range.dart';
import '../../../../core/utils/error_messages.dart';
import '../../../auth/application/auth_controller.dart';
import '../../../payments/domain/fiscal.dart' show kFiscalNumberMaxLength;
import '../../../payments/domain/payment.dart';
import '../../../payments/presentation/payment_receipt_dialog.dart';
import '../../application/kkm_providers.dart';
import '../../data/kkm_repository.dart';
import '../../domain/kkm_shift.dart';
import '../../domain/payment_refund.dart';
import '../finance_states.dart';
import '../overview/overview_palette.dart';
import '../overview/overview_widgets.dart';

/// Части экрана ККМ: сверка «система — Z-отчёт», чеки без номера, закрытие
/// и открытие фискальной смены.

/// Момент для экрана: «03.12.2026 08:15»; `null` — запись ещё не
/// подтверждена сервером, и время неизвестно (это не «сейчас»).
String kkmWhen(DateTime? d) {
  if (d == null) return 'время не подтверждено';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${DateRange.dmy(d)} ${two(d.hour)}:${two(d.minute)}';
}

/// Длительность смены словами: «5 ч 20 мин», «2 дн 3 ч».
String kkmDuration(Duration d) {
  if (d.isNegative) return 'меньше минуты';
  if (d.inDays >= 1) return '${d.inDays} дн ${d.inHours % 24} ч';
  if (d.inHours >= 1) return '${d.inHours} ч ${d.inMinutes % 60} мин';
  if (d.inMinutes >= 1) return '${d.inMinutes} мин';
  return 'меньше минуты';
}

/// Расхождение «Z − система» словами для ячейки таблицы.
String kkmDiffText(num? diff, {required bool zEntered}) {
  if (!zEntered) return 'Z не введён';
  if (diff == null) return 'не введено';
  if (sameMoney(diff, 0)) return 'сходится';
  return financeMoneySigned(diff);
}

/// Таблица сверки: наличные, карта, возвраты — по системе, по Z-отчёту и
/// расхождение (Z − система). Расхождения подсвечены и подписаны словами,
/// а не только цветом.
class KkmReconciliationTable extends StatelessWidget {
  const KkmReconciliationTable({super.key, required this.reconciliation});

  final KkmReconciliation reconciliation;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final r = reconciliation;
    final z = r.z;
    final zEntered = z != null;
    final rows = <(String, num, num?, num?)>[
      ('Наличные', r.systemCash, z?.cash, r.cashDiff),
      ('Карта', r.systemCard, z?.card, r.cardDiff),
      ('Возвраты', r.systemRefunds, z?.refunds, r.refundsDiff),
    ];
    final mismatch = rows.where(
      (row) => row.$4 != null && !sameMoney(row.$4!, 0),
    );
    final head = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w700,
      color: p.sub,
    );
    final numStyle = TextStyle(
      fontSize: 13,
      color: p.ink,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (zEntered)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: r.matches ? p.goodBg : p.badBg,
              borderRadius: BorderRadius.circular(AppColors.rField),
            ),
            child: Row(
              children: [
                Icon(
                  r.matches ? Icons.check_circle_outline : Icons.error_outline,
                  size: 18,
                  color: r.matches ? p.good : p.bad,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    r.matches
                        ? 'Сверка сошлась: Z-отчёт совпадает с системой.'
                        : 'Есть расхождения с Z-отчётом: '
                              '${mismatch.map((m) => m.$1.toLowerCase()).join(', ')}.',
                    style: TextStyle(fontWeight: FontWeight.w700, color: p.ink),
                  ),
                ),
              ],
            ),
          ),
        LayoutBuilder(
          builder: (context, c) {
            Color diffColor(num? diff) => !zEntered || diff == null
                ? p.sub
                : (sameMoney(diff, 0) ? p.good : p.bad);
            Decoration? rowBg(num? diff) => diff != null && !sameMoney(diff, 0)
                ? BoxDecoration(
                    color: p.badBg,
                    borderRadius: BorderRadius.circular(6),
                  )
                : null;
            final labelStyle = TextStyle(
              fontWeight: FontWeight.w700,
              color: p.ink,
              fontSize: 13,
            );
            // На телефоне четыре колонки сумм не помещаются: строка
            // раскладывается в две — «что и расхождение», под ней «система
            // и Z». Иначе суммы переносились бы по цифрам.
            if (c.maxWidth < 420) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (label, system, zv, diff) in rows) ...[
                    Divider(height: 10, color: p.line),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 4,
                        horizontal: 4,
                      ),
                      decoration: rowBg(diff),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(child: Text(label, style: labelStyle)),
                              Text(
                                kkmDiffText(diff, zEntered: zEntered),
                                style: numStyle.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: diffColor(diff),
                                ),
                              ),
                            ],
                          ),
                          Text(
                            'система ${financeMoney(system)} · Z '
                            '${zEntered ? financeMoney(zv, empty: 'не введено') : '—'}',
                            style: numStyle.copyWith(
                              fontSize: 12,
                              color: p.sub,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(flex: 3, child: Text('', style: head)),
                    for (final h in <String>[
                      'По системе',
                      'По Z-отчёту',
                      'Z − система',
                    ])
                      Expanded(
                        flex: 4,
                        child: Text(h, style: head, textAlign: TextAlign.right),
                      ),
                  ],
                ),
                for (final (label, system, zv, diff) in rows) ...[
                  Divider(height: 10, color: p.line),
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    decoration: rowBg(diff),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: Text(label, style: labelStyle),
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Text(
                            financeMoney(system),
                            style: numStyle,
                            textAlign: TextAlign.right,
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Text(
                            zEntered
                                ? financeMoney(zv, empty: 'не введено')
                                : '—',
                            style: numStyle,
                            textAlign: TextAlign.right,
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Text(
                              kkmDiffText(diff, zEntered: zEntered),
                              textAlign: TextAlign.right,
                              style: numStyle.copyWith(
                                fontWeight: FontWeight.w700,
                                color: diffColor(diff),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        ),
        if (mismatch.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Плюс — на аппарате больше, чем провела система (оплату не '
              'внесли в систему?). Минус — в системе больше, чем на аппарате '
              '(чек не пробит?). Возвраты — наличными и картой.',
              style: TextStyle(fontSize: 12, color: p.sub, height: 1.3),
            ),
          ),
      ],
    );
  }
}

/// Платежи окна смены, которым нужен чек ККМ, а номера нет, — с привязкой
/// номера тут же. Номер привязывается один раз (правила не дают его
/// переписать), поэтому окно привязки — то же, что после оплаты.
class KkmUnfiscalizedList extends ConsumerWidget {
  const KkmUnfiscalizedList({
    super.key,
    required this.shiftId,
    required this.payments,
  });

  final String shiftId;
  final List<Payment> payments;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = FinancePalette.of(context);
    final user = ref.watch(authControllerProvider).user;
    // Правила: номер чека привязывает тот, кто принимает деньги, или тот,
    // кто ведёт ККМ (бухгалтер без права оплаты закрывает «чеки без номера»).
    final canAttach =
        (user?.can('kkm.manage') ?? false) ||
        (user?.can('payments.create') ?? false);
    if (payments.isEmpty) {
      return Row(
        children: [
          Icon(Icons.check_circle_outline, size: 16, color: p.good),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Платежей без номера чека ККМ в окне смены нет.',
              style: TextStyle(color: p.sub, fontSize: 12.5),
            ),
          ),
        ],
      );
    }
    final sum = payments.fold<num>(0, (s, x) => s + x.total);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Платежи без номера чека ККМ: ${payments.length} на '
          '${financeMoney(sum)}',
          style: TextStyle(fontWeight: FontWeight.w800, color: p.ink),
        ),
        const SizedBox(height: 4),
        for (final pay in payments)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(AppColors.rField),
              border: Border.all(color: p.line),
            ),
            child: KkmAdaptiveRow(
              info: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    pay.patientName.trim().isEmpty
                        ? 'Без карты пациента'
                        : pay.patientName.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w700, color: p.ink),
                  ),
                  Text(
                    '${kkmWhen(pay.createdAt)} · ${pay.methodLabel} · '
                    '${financeMoney(pay.total)}',
                    style: TextStyle(fontSize: 12, color: p.sub),
                  ),
                ],
              ),
              action: canAttach
                  ? TextButton.icon(
                      icon: const Icon(Icons.link, size: 18),
                      label: const Text('Привязать номер'),
                      onPressed: () async {
                        await showPaymentReceipt(context, pay);
                        ref.invalidate(kkmCheckProvider(shiftId));
                      },
                    )
                  : null,
            ),
          ),
      ],
    );
  }
}

/// Способы возврата словами: «наличные + карта».
String kkmRefundMethods(PaymentRefund r) {
  final a = r.amounts;
  final parts = <String>[
    if (a.cash != 0) 'наличные',
    if (a.card != 0) 'карта',
    if (a.transfer != 0) 'перевод',
    if (a.other != 0) 'способ не распознан',
  ];
  return parts.isEmpty ? 'способ не указан' : parts.join(' + ');
}

/// Возвраты окна смены, которым нужен чек возврата ККМ, а номера нет, — с
/// привязкой номера тут же.
///
/// РАНЬШЕ экрана для них не было: номер чека частичного возврата можно было
/// ввести только при оформлении, а пропущенный не находился нигде, хотя на
/// аппарате возврат — отдельный чек и его пропуск — отдельный разрыв
/// фискализации. [refunds] `null` — номера не проверены: это сказано
/// словами, а не показано как «всё привязано».
class KkmUnfiscalizedRefundList extends ConsumerWidget {
  const KkmUnfiscalizedRefundList({
    super.key,
    required this.shiftId,
    required this.refunds,
  });

  final String shiftId;
  final List<PaymentRefund>? refunds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = FinancePalette.of(context);
    final list = refunds;
    if (list == null) {
      return const PartialNote(
        'Номера чеков возвратов в окне смены не проверены — возвраты без '
        'номера здесь не показаны. Это не значит, что их нет.',
      );
    }
    final user = ref.watch(authControllerProvider).user;
    // Правила (payment_refunds update): номер привязывает тот, кто принимает
    // деньги, или тот, кто ведёт ККМ.
    final canAttach =
        (user?.can('kkm.manage') ?? false) ||
        (user?.can('payments.create') ?? false);
    if (list.isEmpty) {
      return Row(
        children: [
          Icon(Icons.check_circle_outline, size: 16, color: p.good),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Возвратов без номера чека ККМ в окне смены нет.',
              style: TextStyle(color: p.sub, fontSize: 12.5),
            ),
          ),
        ],
      );
    }
    final sum = list.fold<num>(0, (s, r) => s + r.amount);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Возвраты без номера чека ККМ: ${list.length} на '
          '${financeMoney(sum)}',
          style: TextStyle(fontWeight: FontWeight.w800, color: p.ink),
        ),
        const SizedBox(height: 4),
        for (final r in list)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(AppColors.rField),
              border: Border.all(color: p.line),
            ),
            child: KkmAdaptiveRow(
              info: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Возврат ${financeMoney(r.amount)} · ${kkmRefundMethods(r)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w700, color: p.ink),
                  ),
                  Text(
                    '${kkmWhen(r.createdAt)}'
                    '${r.reason.trim().isEmpty ? '' : ' · ${r.reason.trim()}'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.sub),
                  ),
                ],
              ),
              action: canAttach
                  ? TextButton.icon(
                      icon: const Icon(Icons.link, size: 18),
                      label: const Text('Привязать номер'),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (_) => KkmRefundFiscalDialog(refund: r),
                        );
                        if (ok != true) return;
                        ref.invalidate(kkmCheckProvider(shiftId));
                        messenger.showSnackBar(
                          const SnackBar(
                            content: Text('Номер чека возврата привязан'),
                          ),
                        );
                      },
                    )
                  : null,
            ),
          ),
      ],
    );
  }
}

/// Привязка номера чека ККМ к документу возврата — один раз (правила не дают
/// его переписать). Пустой номер не принимается.
class KkmRefundFiscalDialog extends ConsumerStatefulWidget {
  const KkmRefundFiscalDialog({super.key, required this.refund});

  final PaymentRefund refund;

  @override
  ConsumerState<KkmRefundFiscalDialog> createState() =>
      _KkmRefundFiscalDialogState();
}

class _KkmRefundFiscalDialogState extends ConsumerState<KkmRefundFiscalDialog> {
  final _number = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_number.text.trim().isEmpty) {
      setState(() => _error = 'Введите номер чека возврата с ленты ККМ.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final navigator = Navigator.of(context);
    try {
      await ref
          .read(kkmRepositoryProvider)
          .attachRefundFiscalNumber(widget.refund.id, _number.text);
      navigator.pop(true);
    } catch (e, st) {
      // «Уже есть номер», «пустой номер» — состояние, а не сбой.
      if (e is! KkmException) await reportKkmError(e, 'refund_fiscal', st);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final r = widget.refund;
    return AlertDialog(
      title: const Text('Номер чека возврата'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Возврат ${financeMoney(r.amount)} (${kkmRefundMethods(r)}) от '
              '${kkmWhen(r.createdAt)}. Перепишите номер чека возврата с ленты '
              'аппарата. Привязать номер можно один раз — исправить его потом '
              'нельзя.',
              style: TextStyle(fontSize: 12.5, color: p.sub, height: 1.3),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _number,
              readOnly: _busy,
              autofocus: true,
              maxLength: kFiscalNumberMaxLength,
              onSubmitted: (_) => _busy ? null : _submit(),
              decoration: const InputDecoration(
                labelText: 'Номер чека возврата',
                counterText: '',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(color: p.bad, fontWeight: FontWeight.w600),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Позже'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'Привязываю…' : 'Привязать'),
        ),
      ],
    );
  }
}

/// Строка платежа: сведения и кнопка. На узком экране кнопка уходит под
/// сведения — рядом с ней имя пациента сжималось бы до буквы в строке.
class KkmAdaptiveRow extends StatelessWidget {
  const KkmAdaptiveRow({super.key, required this.info, this.action});

  final Widget info;
  final Widget? action;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final a = action;
      if (a == null) return info;
      if (c.maxWidth < 420) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            info,
            Align(alignment: Alignment.centerRight, child: a),
          ],
        );
      }
      return Row(
        children: [
          Expanded(child: info),
          a,
        ],
      );
    },
  );
}

/// Сверка смены целиком: неполнота словами, таблица, чеки без номера.
class KkmCheckView extends StatelessWidget {
  const KkmCheckView({super.key, required this.check});

  final KkmCheck check;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final n in check.notes)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: PartialNote(n),
          ),
        if (check.windowUnknown)
          Text(
            'Сверка появится, когда сервер подтвердит время открытия смены.',
            style: TextStyle(color: p.sub),
          )
        else ...[
          KkmReconciliationTable(reconciliation: check.reconciliation),
          const SizedBox(height: 14),
          KkmUnfiscalizedList(
            shiftId: check.shift.id,
            payments: check.reconciliation.unfiscalized,
          ),
          const SizedBox(height: 12),
          KkmUnfiscalizedRefundList(
            shiftId: check.shift.id,
            refunds: check.reconciliation.unfiscalizedRefunds,
          ),
        ],
      ],
    );
  }
}

/// Лист «Сверка смены ККМ» для смены из истории.
Future<void> showKkmCheckSheet(BuildContext context, KkmShift shift) =>
    showOverviewSheet(context, builder: (_) => _KkmCheckSheet(shift: shift));

class _KkmCheckSheet extends ConsumerWidget {
  const _KkmCheckSheet({required this.shift});

  final KkmShift shift;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(kkmCheckProvider(shift.id));
    final z = shift.zNumber;
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            title: 'Сверка смены ККМ',
            subtitle:
                '${kkmWhen(shift.openedAt)} – '
                '${shift.isOpen ? 'идёт' : kkmWhen(shift.closedAt)}'
                '${z == null ? '' : ' · Z-отчёт № $z'}',
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                async.when(
                  loading: () =>
                      const FinanceSkeleton(tiles: 0, chart: false, rows: 3),
                  error: (e, _) => FinanceSectionError(
                    error: e,
                    title: 'Сверка смены ККМ',
                    onRetry: () => ref.invalidate(kkmCheckProvider(shift.id)),
                  ),
                  data: (c) => KkmCheckView(check: c),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Пустое поле — `null` («не введено»), а не ноль.
num? parseKkmAmount(String s) {
  final t = s.trim().replaceAll(RegExp(r'\s'), '').replaceAll(',', '.');
  if (t.isEmpty) return null;
  return num.tryParse(t);
}

/// Закрытие фискальной смены: номер Z-отчёта и три итога, все обязательны.
/// Под каждым полем — что насчитала система и расхождение с введённым,
/// чтобы ошибку переписывания было видно ДО закрытия: после закрытия смена
/// неизменна.
class KkmCloseDialog extends ConsumerStatefulWidget {
  const KkmCloseDialog({super.key, required this.shift});

  final KkmShift shift;

  @override
  ConsumerState<KkmCloseDialog> createState() => _KkmCloseDialogState();
}

class _KkmCloseDialogState extends ConsumerState<KkmCloseDialog> {
  final _z = TextEditingController();
  final _cash = TextEditingController();
  final _card = TextEditingController();
  final _refunds = TextEditingController();
  final _note = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _z.dispose();
    _cash.dispose();
    _card.dispose();
    _refunds.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final cash = parseKkmAmount(_cash.text);
    final card = parseKkmAmount(_card.text);
    final refunds = parseKkmAmount(_refunds.text);
    final bad = <String>[
      if (_cash.text.trim().isNotEmpty && cash == null) 'наличные',
      if (_card.text.trim().isNotEmpty && card == null) 'карта',
      if (_refunds.text.trim().isNotEmpty && refunds == null) 'возвраты',
    ];
    if (bad.isNotEmpty) {
      setState(() => _error = 'Не число: ${bad.join(', ')}.');
      return;
    }
    final err = validateKkmClose(
      zNumber: _z.text,
      cash: cash,
      card: card,
      refunds: refunds,
    );
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final navigator = Navigator.of(context);
    try {
      await ref
          .read(kkmRepositoryProvider)
          .close(
            widget.shift,
            zNumber: _z.text,
            totals: KkmZTotals(cash: cash, card: card, refunds: refunds),
            note: _note.text,
          );
      navigator.pop(true);
    } catch (e, st) {
      // «Нет связи», «уже закрыли» — состояние, а не сбой.
      if (e is! KkmException) await reportKkmError(e, 'close', st);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final check = ref.watch(kkmCheckProvider(widget.shift.id)).valueOrNull;
    final r = check?.windowUnknown == false ? check!.reconciliation : null;
    final fmt = <TextInputFormatter>[
      FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\s]')),
    ];
    Widget money(TextEditingController c, String label, num? system) {
      final entered = parseKkmAmount(c.text);
      final diff = (entered == null || system == null)
          ? null
          : entered - system;
      final helper = system == null
          ? null
          : 'по системе: ${financeMoney(system)}'
                '${diff == null ? '' : (sameMoney(diff, 0) ? ' · сходится' : ' · расхождение ${financeMoneySigned(diff)}')}';
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: TextField(
          controller: c,
          readOnly: _busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: fmt,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: label,
            suffixText: 'сом',
            helperText: helper,
            helperStyle: TextStyle(
              color: diff != null && !sameMoney(diff, 0) ? p.bad : p.sub,
              fontWeight: diff != null && !sameMoney(diff, 0)
                  ? FontWeight.w700
                  : FontWeight.w400,
            ),
          ),
        ),
      );
    }

    return AlertDialog(
      title: const Text('Закрыть фискальную смену'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Перепишите итоги с Z-отчёта аппарата. Все поля обязательны: '
                'если операций не было — введите 0. После закрытия смену '
                'изменить нельзя. Смену кассы это не закрывает — её '
                'закрывают отдельно, в «Кассе».',
                style: TextStyle(fontSize: 12.5, color: p.sub, height: 1.3),
              ),
              if (check != null && !check.isComplete)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: PartialNote(
                    'Суммы «по системе» посчитаны по неполным данным — '
                    'см. сверку.',
                  ),
                ),
              const SizedBox(height: 6),
              TextField(
                controller: _z,
                readOnly: _busy,
                maxLength: kFiscalNumberMaxLength,
                decoration: const InputDecoration(
                  labelText: 'Номер Z-отчёта',
                  counterText: '',
                ),
              ),
              money(_cash, 'Наличные', r?.systemCash),
              money(_card, 'Карта', r?.systemCard),
              money(_refunds, 'Возвраты (наличные и карта)', r?.systemRefunds),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextField(
                  controller: _note,
                  readOnly: _busy,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: 'Примечание (необязательно)',
                    counterText: '',
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(color: p.bad, fontWeight: FontWeight.w600),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'Закрываю…' : 'Закрыть смену'),
        ),
      ],
    );
  }
}

/// Открытие фискальной смены — с подтверждением (открытая по ошибке смена
/// тянет сверку не туда) и необязательным примечанием.
class KkmOpenDialog extends ConsumerStatefulWidget {
  const KkmOpenDialog({super.key});

  @override
  ConsumerState<KkmOpenDialog> createState() => _KkmOpenDialogState();
}

class _KkmOpenDialogState extends ConsumerState<KkmOpenDialog> {
  final _note = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final navigator = Navigator.of(context);
    try {
      await ref.read(kkmRepositoryProvider).open(note: _note.text);
      navigator.pop(true);
    } catch (e, st) {
      // «Уже открыта» — не сбой, а состояние: в журнал ошибок его не пишем.
      if (e is! KkmException) await reportKkmError(e, 'open', st);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return AlertDialog(
      title: const Text('Открыть фискальную смену?'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Откройте её, когда открыли смену на самом аппарате ККМ: с этого '
              'момента продажи системы будут сверяться с Z-отчётом. Смена '
              'кассы открывается отдельно, в «Кассе».',
              style: TextStyle(fontSize: 12.5, color: p.sub, height: 1.3),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _note,
              readOnly: _busy,
              maxLength: 200,
              decoration: const InputDecoration(
                labelText: 'Примечание (необязательно)',
                counterText: '',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(color: p.bad, fontWeight: FontWeight.w600),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'Открываю…' : 'Открыть'),
        ),
      ],
    );
  }
}
