import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../payments/application/cash_availability.dart';
import '../domain/reception_cash.dart';

/// Где показывается плашка кассы в регистратуре.
enum ReceptionCashPlace {
  /// В форме записи — над кнопкой «Зарегистрировать».
  registration,

  /// Над очередью «Приёмы сегодня» — там, где кнопки «Оплатить».
  queue,
}

/// Плашка «касса закрыта» в регистратуре: почему нельзя (или можно только
/// исключением) и куда идти.
///
/// Раньше регистратор узнавал о закрытой кассе только из отказа сервера —
/// «недостаточно прав», и искал ошибку в своей роли. Теперь причина видна
/// до нажатия, у самой кнопки, а при праве кассы — с переходом туда, где
/// смену открывают.
///
/// Ничего не рисует, когда говорить нечего: касса открыта, не ведётся, её
/// состояние ещё грузится или сотруднику не видно (у регистратора нет права
/// кассы — постоянная плашка «не знаю» была бы шумом; платную запись
/// проверит сервер, и отказ придёт словами).
class ReceptionCashNotice extends StatelessWidget {
  const ReceptionCashNotice({
    super.key,
    required this.cash,
    required this.place,
    this.onOpenCash,
    this.canSetUpRegister = true,
    this.registerPricedWhenCashClosed = false,
  });

  final CashAvailability cash;
  final ReceptionCashPlace place;

  /// Клиника разрешила платную запись при закрытой кассе (C6): в форме
  /// записи плашка говорит «запишите без оплаты», а не «нельзя».
  final bool registerPricedWhenCashClosed;

  /// Сотрудник может завести кассу сам (`payments.create`): тогда запись
  /// платного приёма при незаведённой кассе пройдёт — касса заведётся перед
  /// ней, и предупреждать не о чем.
  final bool canSetUpRegister;

  /// Переход в кассу; `null` — раздел «Касса» сотруднику недоступен, и
  /// кнопки нет (она вела бы на экран, откуда роутер выкинет обратно).
  final VoidCallback? onOpenCash;

  /// Текст плашки или `null` — плашки нет.
  static String? textFor(
    CashAvailability cash,
    ReceptionCashPlace place, {
    bool canSetUpRegister = true,
    bool registerPricedWhenCashClosed = false,
  }) {
    final registration = place == ReceptionCashPlace.registration;
    // Исключение у человека есть, а клиника его выключила (C6) — сказать,
    // иначе держатель права искал бы «записать исключением», которого нет.
    final offByClinic = cash.overrideOffByClinic
        ? ' $kCashOverrideOffByClinic'
        : '';
    // «Закрыта» по памяти устройства — связи нет, и смену могли открыть на
    // другом месте. Раньше регистратора отправляли «откройте смену в
    // Кассе», хотя кассир её уже открыл; теперь плашка начинает с того, что
    // это данные этого устройства.
    final offline = cash.fromCache ? '$kCashClosedFromCache ' : '';
    final gate = registration
        ? registrationFormGate(
            paymentsOn: true,
            cash: cash,
            registerPricedWhenCashClosed: registerPricedWhenCashClosed,
          )
        : paymentGate(cash);
    switch (gate) {
      case ReceptionCashGate.registerOnly:
        return offline + kReceptionRegistrationWithoutPayment;
      case ReceptionCashGate.blocked:
        return offline +
            (registration
                ? kReceptionRegistrationClosed
                : kReceptionPaymentClosed) +
            offByClinic;
      case ReceptionCashGate.needsOverride:
        return offline +
            (registration
                ? kReceptionRegistrationOverride
                : kReceptionPaymentOverride);
      case ReceptionCashGate.allowed:
        // Смена открыта, а кассы ещё нет: «касса открыта» обещало бы запись,
        // которую сервер отклонит. Говорим заранее — тому, кто сам кассу не
        // заведёт.
        if (cash.registerMissing && registration && !canSetUpRegister) {
          return kReceptionRegistrationNoRegister;
        }
        if (cash.status != CashStatus.unknown) return null;
        return switch (cash.unknownReason) {
          // Нет связи или сбой чтения — сказать, что состояние неизвестно:
          // запись не запрещаем (решит сервер), но и «открыта» не обещаем.
          CashUnknownReason.offline ||
          CashUnknownReason.error => cash.explanation,
          _ => null,
        };
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = textFor(
      cash,
      place,
      canSetUpRegister: canSetUpRegister,
      registerPricedWhenCashClosed: registerPricedWhenCashClosed,
    );
    if (text == null) return const SizedBox.shrink();
    final gate = place == ReceptionCashPlace.registration
        ? registrationFormGate(
            paymentsOn: true,
            cash: cash,
            registerPricedWhenCashClosed: registerPricedWhenCashClosed,
          )
        : paymentGate(cash);
    final blocked = gate == ReceptionCashGate.blocked;
    final (Color fg, Color bg, IconData icon) = blocked
        ? (AppColors.red, AppColors.redBg, Icons.lock_outline)
        : (AppColors.amber, AppColors.amberBg, Icons.info_outline);
    final open = onOpenCash;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 18, color: fg),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
          if (open != null && gate != ReceptionCashGate.allowed)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: open,
                icon: const Icon(Icons.point_of_sale_outlined, size: 18),
                label: const Text('Перейти в кассу'),
              ),
            ),
        ],
      ),
    );
  }
}
