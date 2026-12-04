/// Окно оплаты посещения — ОДНО для «Оплатить» Регистратуры
/// (`_askPaymentMethod`) и вкладки «К оплате» «Кассы» (фаза 4б «Ибн Сина»,
/// K3/K4): способ (или скидка, разбивка и часть — K5/K2), исполнитель,
/// причина исключения «без смены».
///
/// Ответ — [VisitPayChoice], который проводит общий контроллер оплаты.
/// Поля скидки, разбивки и части — `ReceptionPayOptionsSection` и черновик
/// K5 (только клиники с `lab_reception`). Без опций окно — ровно прежнее
/// окно Регистратуры «Цадмир».
///
/// Раньше окон было два — копия у Регистратуры и копия здесь, — и при
/// интеграции фазы 4б в обеих нашёлся один и тот же дефект: исполнитель
/// искался `firstWhere(..., orElse: () => specialists.first)` — при пустом
/// списке специалистов «Оплатить» молча падала («Bad state: No element»),
/// а врач приёма не из списка записывался именем ПЕРВОГО специалиста, то
/// есть процент уходил не тому. Теперь окно одно, и неизвестный исполнитель
/// — «не указан», а не чужое имя.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../auth/application/auth_controller.dart';
import '../../reception/domain/reception_cash.dart'
    show kReceptionPaymentOverride, validateCashOverrideReason;
import '../../reception/domain/reception_pay_options.dart'
    show ReceptionPayDraft;
import '../../reception/presentation/reception_pay_options.dart'
    show ReceptionPayOptionsSection, receptionPayButtonLabel, receptionPayDraft;
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../../visits/domain/visit.dart';
import '../application/visit_payment_controller.dart';
import '../domain/payment.dart';

/// Спрашивает способ оплаты посещения [v] (и исполнителя, и — при
/// [needsReason] — причину исключения «без смены»).
///
/// [withOptions] — скидка и разбивка по способам (K5): только у клиники
/// СЕССИИ с `lab_reception` (решает вызывающий через
/// `labReceptionEnabled`). Без них окно — с одним выбором способа.
/// [partialAllowed] — «Оплатить часть, остальное — в долг» (K2; решает
/// вызывающий через `visitPartialPaymentAvailable`), только вместе с
/// [withOptions]. [title] — заголовок окна (у Регистратуры — «Оплата
/// приёма», как было).
///
/// `null` — окно закрыли «Отменой».
Future<VisitPayChoice?> askVisitPayChoice(
  BuildContext context,
  WidgetRef ref,
  Visit v, {
  bool needsReason = false,
  String? initialReason,
  bool withOptions = false,
  bool partialAllowed = false,
  String title = 'Оплата посещения',
}) async {
  // Начинаем с последнего способа этой сессии: раньше всегда стояли
  // «Наличные», и оплата картой, если не заметить, уходила в кассу
  // наличными.
  final last = ref.read(lastPayMethodProvider);
  var method = kPayMethods.contains(last) ? last : kPayCash;
  // Предзаполняем врачом приёма, если он известен.
  String? performerId = (v.doctorId?.isNotEmpty ?? false) ? v.doctorId : null;
  final specialistsAsync = ref.read(specialistsProvider);
  final specialists = specialistsAsync.valueOrNull ?? const <StaffMember>[];
  // Врач приёма, которого нет в списке специалистов (уволен, список не
  // загрузился), в выпадающий список не подставляется: значения без пункта
  // DropdownButton не принимает, а «первый в списке» — чужое имя в платеже.
  if (performerId != null && !specialists.any((sp) => sp.uid == performerId)) {
    performerId = null;
  }
  // Исполнитель — данные самого платежа (их читают и отчёты), поэтому поле
  // остаётся и без «Выработки». Подсказка про процент — только при ней:
  // иначе она отсылала бы к разделу, которого у клиники нет.
  final payrollOn = ref.read(moduleOnProvider(kModPayroll));
  final sum = formatMoney((v.servicePrice ?? 0).toString());
  final reason = TextEditingController(text: initialReason ?? '');
  // Скидка и оплата несколькими способами (K5) — только у клиники СЕССИИ с
  // `lab_reception` ([withOptions]). У «Цадмир (основная)» `opts == null`:
  // окно и платёж — прежние, строка в строку. Поле скидки — только
  // держателю `payments.discount` (правила требуют то же право,
  // `discountOk`).
  ReceptionPayDraft? opts = withOptions
      ? receptionPayDraft(
          gross: v.servicePrice ?? 0,
          method: method,
          canDiscount:
              ref.read(authControllerProvider).user?.can('payments.discount') ??
              false,
          partialAllowed: partialAllowed,
        )
      : null;
  final choice = await showDialog<VisitPayChoice>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final reasonError = needsReason
            ? validateCashOverrideReason(reason.text)
            : null;
        return AlertDialog(
          title: Text(needsReason ? 'Оплата при закрытой кассе' : title),
          // Ширина задана явно: AlertDialog меряет содержимое по
          // собственной ширине, а ряд кнопок способа оплаты растягивается
          // на всю доступную — без рамки окно стало бы узким и подписи
          // обрезались.
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    v.patientName,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${v.hasItems ? (v.serviceLabel ?? 'Услуги') : (v.serviceName ?? 'Приём')} · $sum',
                    style: const TextStyle(color: AppColors.sub),
                  ),
                  // Посещение из нескольких услуг: что именно оплачивают —
                  // каждой строкой, как в чеке.
                  for (final line in v.serviceLines)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        line,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.sub,
                        ),
                      ),
                    ),
                  const SizedBox(height: 14),
                  const Text(
                    'Способ оплаты',
                    style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                  ),
                  const SizedBox(height: 6),
                  if (opts == null)
                    PayMethodSelector(
                      value: method,
                      onChanged: (x) => setLocal(() => method = x),
                    )
                  else
                    ReceptionPayOptionsSection(
                      initial: opts!,
                      onChanged: (d) => setLocal(() => opts = d),
                    ),
                  if (specialistsAsync.hasError)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text(
                        'Список специалистов не загрузился — исполнитель '
                        'записан не будет.',
                        style: TextStyle(fontSize: 12, color: AppColors.red),
                      ),
                    ),
                  if (specialists.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String?>(
                      initialValue: performerId,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: 'Кто оказал услугу',
                        helperText: payrollOn
                            ? 'Нужно для выработки и процента специалиста'
                            : null,
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('не указан'),
                        ),
                        for (final sp in specialists)
                          DropdownMenuItem<String?>(
                            value: sp.uid,
                            child: Text('${sp.fullName} · ${sp.role}'),
                          ),
                      ],
                      onChanged: (x) => setLocal(() => performerId = x),
                    ),
                  ],
                  if (needsReason) ...[
                    const SizedBox(height: 14),
                    const Text(
                      kReceptionPaymentOverride,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.amber,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('visit-pay-override-reason'),
                      controller: reason,
                      // Причину печатают первой: способ и исполнитель уже
                      // подставлены, а без причины оплата не пройдёт.
                      autofocus: (initialReason ?? '').isEmpty,
                      maxLength: 160,
                      onChanged: (_) => setLocal(() {}),
                      decoration: InputDecoration(
                        labelText: 'Причина оплаты без смены',
                        hintText: 'напр. кассир заболел, смену откроют позже',
                        errorText: reason.text.isEmpty ? null : reasonError,
                        isDense: true,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              key: const Key('visit-pay-submit'),
              // Enter подтверждает оплату сразу — сумма и способ уже на
              // экране. При исключении фокус сначала в поле причины.
              autofocus: !needsReason || (initialReason ?? '').isNotEmpty,
              // Скидка без основания, способы не сходятся с суммой, нет
              // причины исключения — кнопка выключена, причина сказана в
              // окне словами.
              onPressed: reasonError != null || opts?.problem != null
                  ? null
                  : () => Navigator.pop(
                      ctx,
                      VisitPayChoice(
                        method: opts?.effectiveMethod ?? method,
                        options: opts?.toOptions(),
                        performerId: performerId,
                        // Имя — того, кого выбрали; не нашёлся — без имени
                        // (не «первый в списке»: см. шапку файла).
                        performerName: specialists
                            .where((sp) => sp.uid == performerId)
                            .firstOrNull
                            ?.fullName,
                        overrideReason: needsReason ? reason.text.trim() : null,
                      ),
                    ),
              // Без опций — прежняя подпись «Оплатить · <цена>»; со скидкой
              // или частью — сумма, которую возьмут сейчас.
              child: Text(
                receptionPayButtonLabel(opts, sum: sum, override: needsReason),
              ),
            ),
          ],
        );
      },
    ),
  );
  reason.dispose();
  return choice;
}
