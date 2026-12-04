/// Поиск назначения по идентификатору (фаза 3 «Ибн Сина», этап 3 «поиск по
/// идентификатору»): по номеру исследования с этикетки или бланка и по коду
/// пробирки со сканера.
///
/// ПОЧЕМУ ТОЛЬКО ТАК. Оба поиска — точечные: код пробирки несёт id
/// назначения (чтение документа), номер исследования — равенства по
/// клинике, году и номеру (запрос без составного индекса). Поэтому ответ
/// «не найдено» здесь честный — искали по всей клинике, а не среди
/// загруженных. Единственная оговорка — год: голый номер «123» ищется в
/// текущем году, и экран это говорит.
library;

import '../../orders/domain/study_number.dart';
import '../../orders/presentation/specimen_style.dart' show parseClinicSpecimen;

/// Что ввели в поле поиска.
sealed class LabSearchQuery {
  const LabSearchQuery();
}

/// Код пробирки — id назначения.
class LabSearchTube extends LabSearchQuery {
  const LabSearchTube(this.orderId);
  final String orderId;
}

/// Номер исследования.
class LabSearchStudy extends LabSearchQuery {
  const LabSearchStudy(this.query);
  final StudyNoQuery query;
}

/// Не номер и не код этой клиники — словами, что не так.
class LabSearchInvalid extends LabSearchQuery {
  const LabSearchInvalid(this.message);
  final String message;
}

/// Номер исследования в полном виде (`IBS-26-000123`): код, год, номер.
final RegExp _studyShape = RegExp(
  r'^(?:[A-ZА-ЯЁ0-9]{2,6}[-\s])?(\d{2}|\d{4})[-\s/]\d{1,9}$',
);

/// Разбирает ввод [raw] по префиксам пробирок клиники [tubePrefixes].
///
/// Сначала — номер исследования (его форма строгая: код, две или четыре
/// цифры года, номер), потом код пробирки: id назначения не содержит
/// дефисов и короче десяти символов не бывает, так что «IBS-26-000123» за
/// пробирку не примется.
LabSearchQuery classifyLabSearch(
  String raw, {
  required List<String> tubePrefixes,
  required int currentYear,
}) {
  final v = raw.trim();
  if (v.isEmpty) {
    return const LabSearchInvalid(
      'Введите номер исследования (например, 26-000123) или отсканируйте '
      'пробирку.',
    );
  }
  final upper = v.toUpperCase();
  if (_studyShape.hasMatch(upper) || RegExp(r'^№?\s*\d{1,9}$').hasMatch(v)) {
    final q = parseStudyNoQuery(v, currentYear: currentYear);
    if (q != null) return LabSearchStudy(q);
  }
  final id = parseClinicSpecimen(v, tubePrefixes);
  if (id != null && !id.contains('-') && id.length >= 10) {
    return LabSearchTube(id);
  }
  return LabSearchInvalid(
    '«$v» — не номер исследования и не код пробирки этой клиники '
    '(${tubePrefixes.join(' или ')}…). Проверьте, та ли наклейка.',
  );
}

/// Слова, когда ничего не нашлось.
String labSearchNotFoundText(LabSearchQuery q) => switch (q) {
  LabSearchTube() =>
    'Назначение по этому коду пробирки не найдено (или оно другой клиники).',
  LabSearchStudy(:final query) =>
    query.yearAssumed
        ? 'Исследования № ${query.seq} за ${query.year} год нет. Искали '
              'только в номерах ${query.year} года — номер прошлого года '
              'введите с годом, например ${(query.year - 1) % 100}-${query.seq}.'
        : 'Исследования № ${query.seq} за ${query.year} год нет.',
  LabSearchInvalid(:final message) => message,
};
