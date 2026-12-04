/// Данные экрана «Лаборатория» (фаза 3 «Ибн Сина»).
///
/// Все провайдеры — autoDispose: живут, пока открыт экран, и при выходе или
/// смене клиники умирают вместе с ним (в список сброса сессии им не нужно).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/date_range.dart';
import '../../orders/data/orders_repository.dart';
import '../../visits/data/visit_repository.dart';
import '../../visits/domain/visit.dart';

/// Ключ рабочего списка: дни (ISO, включительно) и статусы через запятую.
/// Запись — структурное равенство, семейство не плодит подписок.
typedef LabQueueKey = ({String from, String to, String statuses});

/// Живой рабочий список «Лаборатории» по ключу [LabQueueKey].
final labQueueProvider = StreamProvider.autoDispose
    .family<OrdersWorklist, LabQueueKey>((ref, key) {
      return ref
          .watch(ordersRepositoryProvider)
          .watchLab(
            // Дни — строками ISO: DateTime.parse даёт местную полночь, а
            // DateRange читает из неё только год, месяц и день.
            DateRange(DateTime.parse(key.from), DateTime.parse(key.to)),
            key.statuses.split(','),
          );
    });

/// Живой документ приёма назначения — по нему экран говорит, оплачен ли он.
final labVisitProvider = StreamProvider.autoDispose.family<Visit?, String>((
  ref,
  visitId,
) {
  return ref.watch(visitRepositoryProvider).watchById(visitId);
});
