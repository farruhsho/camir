/// Кабинет клиники и вызов пациента на табло.
///
/// ЗАЧЕМ. Пациент оплатил и не знает, куда идти: регистратура объясняет
/// голосом, а в зале ожидания стоит очередь. Кабинет как сущность отвечает на
/// вопрос «куда», а вызов — на вопрос «когда».
///
/// ГЛАВНОЕ ОГРАНИЧЕНИЕ ТАБЛО: его видит ВЕСЬ зал ожидания, включая случайных
/// людей. Поэтому на табло идёт только НОМЕР ТАЛОНА, кабинет и фамилия
/// специалиста. Имени пациента там нет и быть не может: «Иванов И. И. →
/// кабинет гепатолога» сообщает посторонним, чем человек болен, ничуть не хуже
/// самого диагноза. Для специализированного центра это особенно верно —
/// достаточно знать профиль клиники.
library;

/// Кабинет (коллекция Firestore `cabinets`).
class Cabinet {
  const Cabinet({
    required this.id,
    required this.name,
    this.floor,
    this.specialistName,
    this.active = true,
  });

  final String id;

  /// Как его называют вслух: «Кабинет 3», «Процедурный», «УЗИ».
  final String name;

  final String? floor;

  /// Кто обычно принимает — подсказка для регистратуры и подпись на табло.
  final String? specialistName;

  final bool active;

  String get displayName =>
      floor == null || floor!.isEmpty ? name : '$name · $floor';

  factory Cabinet.fromMap(Map<String, dynamic> m) {
    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return Cabinet(
      id: m['id']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      floor: str(m['floor']),
      specialistName: str(m['specialist_name']),
      // Старые документы без поля считаем активными.
      active: m['active'] != false,
    );
  }
}

/// Строка табло: кого вызвали и куда.
///
/// Намеренно НЕ содержит ни имени пациента, ни номера карты, ни услуги —
/// только то, что человек и так знает про себя (свой номер) и то, что ему
/// нужно (куда идти).
class BoardCall {
  const BoardCall({
    required this.queueNumber,
    required this.cabinetName,
    this.specialistName,
    required this.calledAt,
  });

  /// Номер талона — единственный идентификатор пациента на табло.
  final int queueNumber;

  final String cabinetName;
  final String? specialistName;
  final DateTime calledAt;

  /// Вызов свежий — его подсвечивают и озвучивают.
  bool isFresh(DateTime now) =>
      now.difference(calledAt) < const Duration(seconds: 30);
}

/// Сколько вызовов держать на табло.
///
/// Больше не нужно: пациент смотрит на своё, а длинный список превращает табло
/// в нечитаемую простыню.
const int kBoardCallsShown = 6;

/// Сортирует вызовы для табло: самый свежий сверху.
List<BoardCall> boardOrder(List<BoardCall> calls) {
  final out = [...calls]..sort((a, b) => b.calledAt.compareTo(a.calledAt));
  return out.length <= kBoardCallsShown
      ? out
      : out.sublist(0, kBoardCallsShown);
}

/// Проверяет кабинет перед сохранением.
String? validateCabinet(String name) {
  if (name.trim().isEmpty) return 'Укажите название кабинета.';
  if (name.trim().length > 40) return 'Название слишком длинное.';
  return null;
}
