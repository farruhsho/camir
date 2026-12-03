import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../visits/domain/visit.dart';
import '../domain/visit_journal.dart';
import '../domain/visit_journal_status.dart';

/// Общие части строки посещения — журнал и карта пациента говорят об одном
/// посещении одними словами.

/// Услуги посещения: сводка строк или услуга прежнего приёма. Нет ни того,
/// ни другого — так и сказано, а не пустое место.
String visitServicesText(Visit v) => v.serviceLabel ?? 'услуга не указана';

/// Цена посещения словами: нет цены — «цена не указана», а не «0 сом».
String visitPriceText(Visit v) {
  final p = v.servicePrice;
  if (p == null) return 'цена не указана';
  if (p <= 0) return 'бесплатно';
  return formatMoney(p.toString());
}

/// `ДД.ММ.ГГГГ` из ISO-дня посещения.
String visitDayText(Visit v) {
  final p = v.day.split('-');
  return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : 'день не записан';
}

/// День и время записи по Бишкеку.
String visitDayTimeText(Visit v) =>
    '${visitDayText(v)} · ${journalTimeOf(v) ?? 'время не записано'}';

/// Деньги посещения словами: сколько возвращено, или оговорка «возвраты не
/// проверены». `null` — сказать нечего.
String? visitMoneyLine(VisitStatusView s) {
  if (s.status == JournalStatus.refunded) {
    final r = s.refunded, p = s.paid;
    if (r != null && p != null) {
      return 'Возвращено ${formatMoney(r.toString())} из '
          '${formatMoney(p.toString())}';
    }
  }
  final note = s.note;
  return note == null ? null : 'Оплата проведена, $note';
}

/// Известен ли документ клиники ЭТОЙ сессии — можно ли верить модулям.
///
/// `moduleOnProvider` до загрузки клиники отвечает «да» (чтобы меню не
/// мигало). Для меню это безвредно, а для запроса — нет: раздел, открытый в
/// первое мгновение, спросил бы коллекцию выключенного модуля, правила
/// отказали бы, и человек увидел бы ошибку там, где функции просто нет.
/// Так и случилось бы со счетами в карте у клиники без «Долгов» — это
/// поймал тест. Поэтому запросы ждут документа клиники; не загрузился он с
/// ошибкой — ждать нечего, решают правила.
bool sessionClinicKnown(WidgetRef ref) {
  final value = ref.watch(currentClinicProvider);
  if (value.hasError && !value.isLoading) return true;
  final c = value.valueOrNull;
  return c != null && c.id == ClinicScope.current;
}

/// Значок статуса: короткая подпись, полная — во всплывающей подсказке.
class VisitStatusBadge extends StatelessWidget {
  const VisitStatusBadge(this.status, {super.key});

  final VisitStatusView status;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: status.label,
    child: StatusBadge(status.shortLabel, kind: status.kind),
  );
}
