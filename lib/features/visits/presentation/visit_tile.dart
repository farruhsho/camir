import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../referrals/domain/referral_kind.dart';
import '../domain/visit.dart';

/// Плитка приёма для списка «Сегодня» регистратуры: пациент, услуга, статус и
/// действия по стадии приёма.
///
/// Действия зависят от статуса и переданных колбэков:
///  * `awaiting_payment` → «Оплатить» ([onPay]);
///  * `paid` → «Направить: …» ([onRoute], если у направления есть экран) и
///    «Завершить» ([onDone]);
///  * `done` → действий по приёму нет.
/// «Карта» ([onOpenCard]) — при любом статусе. [busy] блокирует кнопки во
/// время запроса. Тап по плитке открывает единый детальный просмотр со ВСЕМИ
/// полями приёма.
///
/// Без «Кассы» стадии оплаты нет: «Вызвать» доступно уже у `awaiting_payment`
/// (см. [paymentsOn]).
class VisitTile extends StatelessWidget {
  const VisitTile({
    super.key,
    required this.visit,
    this.busy = false,
    this.paymentsOn = true,
    this.onPay,
    this.onRoute,
    this.onDone,
    this.onCancel,
    this.onNoShow,
    this.onCall,
    this.onOpenCard,
    this.referralKinds = const <ReferralKind>[],
    this.labOrdersLine,
  });

  /// Назначения посещения в лабораторию словами («В лабораторию назначено
  /// анализов: 5 · материал взят: 2») — только у клиники с «Лабораторным
  /// процессом» (фаза 3 «Ибн Сина»). `null` — строки нет: у «Цадмир»
  /// плитка прежняя.
  final String? labOrdersLine;

  final Visit visit;
  final bool busy;

  /// Справочник направлений клиники (включая скрытые) — для подписи
  /// направления у приёма БЕЗ снимка `referral_name` (записанного до
  /// справочника или старой версией программы). Снимок важнее: он — то, что
  /// видел регистратор, и переименование направления его не переписывает.
  /// Пусто — подписи прежних версий и стандартного набора (см.
  /// [Visit.referralLabelIn]).
  final List<ReferralKind> referralKinds;

  /// Подпись направления приёма (или `null`).
  String? get _referralLabel => visit.referralLabelIn(referralKinds);

  /// Подключена ли у клиники «Касса».
  ///
  /// Без неё приём так и остаётся в `awaiting_payment`: переходы статусов
  /// задают правила Firestore, и другого начального статуса там нет. Но
  /// «Ожидает оплаты» на экране было бы неправдой — оплату в системе здесь
  /// никто не ждёт и провести её негде. Поэтому такой приём подписан
  /// «Зарегистрирован», а «Вызвать» доступно сразу, без стадии оплаты, —
  /// иначе в клинике без кассы пациента нельзя было бы вызвать вовсе.
  final bool paymentsOn;

  /// Провести оплату приёма (только для `awaiting_payment`).
  final VoidCallback? onPay;

  /// Направить к специалисту (только для `paid`; `null`, если у направления нет
  /// профильного экрана, напр. консультация).
  final VoidCallback? onRoute;

  /// Завершить приём (только для `paid`).
  final VoidCallback? onDone;

  /// Отменить приём (спрашивает причину) — только до оплаты.
  final VoidCallback? onCancel;

  /// Отметить неявку пациента — только до оплаты.
  final VoidCallback? onNoShow;

  /// Вызвать пациента в кабинет — номер загорится на табло в зале ожидания.
  final VoidCallback? onCall;

  /// Открыть карту пациента. `null` — кнопки «Карта» нет (нет права
  /// `patients.read` или у приёма нет карты).
  ///
  /// Раньше из очереди карту было не открыть: врач шёл «Пациенты» → набирал
  /// фамилию заново → карта, хотя пациент уже был перед глазами.
  final VoidCallback? onOpenCard;

  /// Приём без кассы: в документе `awaiting_payment`, но оплаты не ждёт (см.
  /// [paymentsOn]).
  bool get _registeredOnly => !paymentsOn && visit.isAwaitingPayment;

  String get _statusLabel =>
      _registeredOnly ? 'Зарегистрирован' : visit.statusLabel;

  BadgeKind get _statusKind =>
      _registeredOnly ? BadgeKind.info : visit.statusKind;

  /// Открывает единый детальный просмотр «список → деталь» со ВСЕМИ полями приёма.
  void _showDetail(BuildContext context) {
    final v = visit;
    final openCard = onOpenCard;
    showDetailSheet(
      context,
      title: v.patientName.isEmpty ? 'Приём' : v.patientName,
      extra: [
        if (openCard != null)
          // Builder — чтобы закрыть именно лист деталей, а не экран под ним:
          // его контекст появляется только внутри листа.
          Builder(
            builder: (sheetCtx) => OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(sheetCtx);
                openCard();
              },
              icon: const Icon(Icons.badge_outlined, size: 18),
              label: const Text('Открыть карту пациента'),
            ),
          ),
      ],
      rows: [
        DetailRow('№ приёма', '${v.queueNumber}', strong: true),
        DetailRow('Статус', _statusLabel, strong: true),
        DetailRow.section('Пациент'),
        DetailRow('ФИО', v.patientName),
        DetailRow('№ карты', v.mrn),
        DetailRow('Год рождения', '${v.birthYear}'),
        if (v.phone != null) DetailRow('Телефон', v.phone!),
        DetailRow('Направление', _referralLabel ?? ''),
        if (v.hasItems) ...[
          // Посещение из нескольких услуг: каждая строкой, как в чеке, и
          // итог — цена посещения (её и оплачивают).
          DetailRow.section('Услуги'),
          for (final (i, line) in v.serviceLines.indexed)
            DetailRow('${i + 1}', line),
          DetailRow(
            'Итого',
            v.servicePrice == null
                ? 'цена не указана'
                : formatMoney(v.servicePrice.toString()),
            strong: true,
          ),
        ] else ...[
          DetailRow.section('Услуга'),
          DetailRow('Наименование', v.serviceName ?? ''),
          if (v.servicePrice != null)
            DetailRow('Цена', formatMoney(v.servicePrice.toString())),
        ],
        if (v.note != null)
          DetailRow('Заметка (консультация регистратуры)', v.note!),
        // Платный приём, записанный при закрытой кассе по праву
        // cash.override: причина видна прямо в приёме, а не только в
        // журнале — по ней разбирают, почему пациента записали, когда
        // принять оплату было некому.
        if (v.overrideReason != null)
          DetailRow('Записан при закрытой кассе', v.overrideReason!),
        DetailRow.section('Время'),
        DetailRow('Зарегистрирован', _fmtTs(v.createdAt)),
        DetailRow('Оплачен', _fmtTs(v.paidAt)),
        DetailRow('Завершён', _fmtTs(v.doneAt)),
        DetailRow.section('Служебное'),
        DetailRow('ID приёма', v.id),
        // Платёж, которым оплачен приём (ставится тем же пакетом, что и
        // платёж): по нему находят чек в кассе и в расшифровке «Финансов».
        if (v.paymentId != null) DetailRow('ID платежа', v.paymentId!),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final sub = <String>[
      '№ ${visit.mrn}',
      'г.р. ${visit.birthYear}',
      if (visit.phone != null) visit.phone!,
    ].join('  ·  ');

    final actions = _buildActions();

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppColors.rField),
        child: InkWell(
          onTap: () => _showDetail(context),
          borderRadius: BorderRadius.circular(AppColors.rField),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppColors.rField),
              border: Border.all(color: AppColors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _QueueBadge(visit.queueNumber),
                    const SizedBox(width: 12),
                    InitialsAvatar(visit.initials, size: 36, fontSize: 12.5),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            visit.patientName,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AppColors.ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            sub,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.sub,
                            ),
                          ),
                          // Посещение из нескольких услуг — сводкой
                          // («ОАК, Глюкоза крови +3») и итогом; строки — в
                          // деталях по тапу. Без сводки — «услуги не
                          // указаны», а не пустая плашка.
                          if (visit.hasItems) ...[
                            const SizedBox(height: 6),
                            _ServiceChip(
                              name: visit.serviceLabel ?? 'услуги не указаны',
                              price: visit.servicePrice,
                            ),
                          ] else if (visit.serviceName != null) ...[
                            const SizedBox(height: 6),
                            _ServiceChip(
                              name: visit.serviceName!,
                              price: visit.servicePrice,
                            ),
                          ],
                          if (labOrdersLine != null) ...[
                            const SizedBox(height: 6),
                            Pill(
                              key: const Key('visit-tile-lab-orders'),
                              label: labOrdersLine!,
                              color: AppColors.tealDark,
                              bg: AppColors.tealBg,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        StatusBadge(_statusLabel, kind: _statusKind),
                        if (_referralLabel != null) ...[
                          const SizedBox(height: 6),
                          Pill(
                            label: _referralLabel!,
                            color: AppColors.tealDark,
                            bg: AppColors.tealBg,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: actions,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Все кнопки плитки: действия по стадии приёма плюс «Карта».
  List<Widget> _buildActions() {
    final card = onOpenCard;
    return [
      ..._stageActions(),
      if (card != null)
        _ActionButton(
          label: 'Карта',
          icon: Icons.badge_outlined,
          style: _ActionStyle.neutral,
          // Открыть карту можно и во время оплаты соседнего действия: это
          // только чтение, ничего не проводит повторно.
          busy: false,
          onTap: card,
        ),
    ];
  }

  /// Кнопки действий для текущего статуса приёма (только те, для которых
  /// передан колбэк).
  List<Widget> _stageActions() {
    final call = onCall;
    // Вызов — первым: пациент ждёт в зале ровно одного — когда назовут его
    // номер и скажут кабинет.
    final callButton = call == null
        ? null
        : _ActionButton(
            label: visit.calledAt == null
                ? 'Вызвать'
                : 'Вызвать снова${visit.cabinetName == null ? '' : ' · ${visit.cabinetName}'}',
            icon: Icons.campaign_outlined,
            style: _ActionStyle.primary,
            busy: busy,
            onTap: call,
          );
    if (visit.isAwaitingPayment) {
      return [
        // Без кассы стадии оплаты нет — звать можно сразу (см. [paymentsOn]).
        if (_registeredOnly && callButton != null) callButton,
        if (onPay != null)
          _ActionButton(
            label: 'Оплатить',
            icon: Icons.payments_outlined,
            style: _ActionStyle.primary,
            busy: busy,
            onTap: onPay!,
          ),
        // Отмена и неявка доступны только до оплаты: по оплаченному приёму
        // деньги уже в кассе, и закрывать его надо возвратом.
        if (onNoShow != null)
          _ActionButton(
            label: 'Не явился',
            icon: Icons.person_off_outlined,
            style: _ActionStyle.neutral,
            busy: busy,
            onTap: onNoShow!,
          ),
        if (onCancel != null)
          _ActionButton(
            label: 'Отменить',
            icon: Icons.cancel_outlined,
            style: _ActionStyle.neutral,
            busy: busy,
            onTap: onCancel!,
          ),
        // Без кассы приём закрывают сразу после визита: иначе он до конца дня
        // висел бы в «Активных» как незавершённый.
        if (_registeredOnly && onDone != null)
          _ActionButton(
            label: 'Завершить',
            icon: Icons.check_circle_outline,
            style: _ActionStyle.neutral,
            busy: busy,
            onTap: onDone!,
          ),
      ];
    }
    if (visit.isPaid) {
      return [
        ?callButton,
        if (onRoute != null)
          _ActionButton(
            label: 'Направить: $_referralLabel',
            icon: Icons.arrow_forward,
            style: _ActionStyle.primary,
            busy: busy,
            onTap: onRoute!,
          ),
        if (onDone != null)
          _ActionButton(
            label: 'Завершить',
            icon: Icons.check_circle_outline,
            style: _ActionStyle.neutral,
            busy: busy,
            onTap: onDone!,
          ),
      ];
    }
    return const [];
  }
}

/// Форматирует таймстамп события приёма как `ДД.ММ.ГГГГ ЧЧ:ММ`
/// (или пустую строку — тогда строка детали скрывается).
String _fmtTs(DateTime? d) {
  if (d == null) return '';
  final l = d.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.day)}.${two(l.month)}.${l.year.toString().padLeft(4, '0')} '
      '${two(l.hour)}:${two(l.minute)}';
}

/// Квадратный бейдж с номером приёма (#N).
class _QueueBadge extends StatelessWidget {
  const _QueueBadge(this.number);
  final int number;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.tealBg,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(
        '$number',
        style: const TextStyle(
          color: AppColors.tealDark,
          fontWeight: FontWeight.w800,
          fontSize: 15,
        ),
      ),
    );
  }
}

/// Чип услуги приёма: наименование + цена «сом».
class _ServiceChip extends StatelessWidget {
  const _ServiceChip({required this.name, required this.price});

  final String name;
  final num? price;

  @override
  Widget build(BuildContext context) {
    final label = price != null
        ? '$name · ${formatMoney(price.toString())}'
        : name;
    return Pill(label: label, color: AppColors.sub, bg: AppColors.line2);
  }
}

/// Визуальный стиль кнопки действия.
enum _ActionStyle { primary, neutral }

/// Компактная кнопка действия с семантическим стилем.
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.icon,
    required this.style,
    required this.busy,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final _ActionStyle style;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final onPressed = busy ? null : onTap;
    final iconWidget = Icon(icon, size: 17);
    final labelWidget = Text(label);

    switch (style) {
      case _ActionStyle.primary:
        return FilledButton.icon(
          onPressed: onPressed,
          icon: iconWidget,
          label: labelWidget,
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.accent,
            foregroundColor: Colors.white,
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
        );
      case _ActionStyle.neutral:
        return OutlinedButton.icon(
          onPressed: onPressed,
          icon: iconWidget,
          label: labelWidget,
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.tealDark,
            side: const BorderSide(color: AppColors.line),
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
        );
    }
  }
}
