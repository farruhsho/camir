/// Реестр медицинского оборудования и контроль поверки.
///
/// ЗАЧЕМ. Фиброскан и анализатор — средства измерений. Результат, полученный на
/// приборе с просроченной поверкой, формально недействителен: его нельзя
/// положить в основание диагноза и нечем защитить при проверке. Клиника про
/// поверку помнит, пока помнит человек, — а сроки разные у каждого прибора.
///
/// Родительский проект (KO'Z SHIFO) ведёт паспорт прибора и приём результатов с
/// него. Нам сейчас нужнее другое: не столько паспорт, сколько СРОК. Поэтому
/// центр модели здесь — поверка и техобслуживание, а не серийный номер.
library;

/// Состояние прибора.
const String kDeviceWorking = 'working';
const String kDeviceRepair = 'repair';
const String kDeviceRetired = 'retired';

const Map<String, String> kDeviceStatusLabels = <String, String>{
  kDeviceWorking: 'В работе',
  kDeviceRepair: 'В ремонте',
  kDeviceRetired: 'Списан',
};

/// За сколько дней до истечения поверки начинать предупреждать.
///
/// Месяц — не произвольное число: поверку заказывают у сторонней организации,
/// и на согласование даты уходят недели. Предупреждение за день бесполезно.
const int kVerificationWarnDays = 30;

/// Прибор (коллекция Firestore `devices`).
class Device {
  const Device({
    required this.id,
    required this.name,
    this.model,
    this.serialNo,
    this.inventoryNo,
    this.cabinetName,
    required this.status,
    this.verifiedIso,
    this.verificationMonths,
    this.servicedIso,
    this.serviceMonths,
    this.note,
    this.createdAt,
  });

  final String id;

  /// Как прибор называют в клинике: «Фиброскан», «Гематологический анализатор».
  final String name;

  final String? model;
  final String? serialNo;

  /// Инвентарный номер — по нему прибор ищут в бухгалтерских документах.
  final String? inventoryNo;

  /// Где стоит.
  final String? cabinetName;

  final String status;

  /// Дата последней поверки, ISO `YYYY-MM-DD`.
  final String? verifiedIso;

  /// Межповерочный интервал в месяцах. У разных приборов он разный, поэтому
  /// хранится у прибора, а не задан константой.
  final int? verificationMonths;

  /// Последнее техобслуживание и его периодичность.
  final String? servicedIso;
  final int? serviceMonths;

  final String? note;
  final DateTime? createdAt;

  String get statusLabel => kDeviceStatusLabels[status] ?? status;

  bool get isRetired => status == kDeviceRetired;

  /// Когда истекает поверка. `null` — данных не хватает.
  ///
  /// Различать «не знаем» и «всё хорошо» здесь критично: прибор без записанной
  /// поверки — это НЕ поверенный прибор, а прибор с неизвестным статусом, и
  /// показывать его зелёным нельзя.
  String? get verificationDueIso {
    final from = verifiedIso;
    final months = verificationMonths;
    if (from == null || months == null || months <= 0) return null;
    return _addMonths(from, months);
  }

  String? get serviceDueIso {
    final from = servicedIso;
    final months = serviceMonths;
    if (from == null || months == null || months <= 0) return null;
    return _addMonths(from, months);
  }

  /// Дней до истечения поверки; отрицательное — просрочена. `null` — неизвестно.
  int? daysToVerification(DateTime today) {
    final due = verificationDueIso;
    if (due == null) return null;
    final d = DateTime.tryParse(due);
    if (d == null) return null;
    return DateTime(
      d.year,
      d.month,
      d.day,
    ).difference(DateTime(today.year, today.month, today.day)).inDays;
  }

  /// Поверка просрочена — результаты с прибора формально недействительны.
  bool verificationExpired(DateTime today) {
    final d = daysToVerification(today);
    return d != null && d < 0;
  }

  /// Поверка истекает скоро — пора заказывать.
  bool verificationSoon(DateTime today) {
    final d = daysToVerification(today);
    return d != null && d >= 0 && d <= kVerificationWarnDays;
  }

  /// Про поверку ничего не известно. Это ОТДЕЛЬНОЕ состояние, а не «в порядке».
  bool get verificationUnknown => verificationDueIso == null;

  factory Device.fromMap(Map<String, dynamic> m) {
    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return Device(
      id: m['id']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      model: str(m['model']),
      serialNo: str(m['serial_no']),
      inventoryNo: str(m['inventory_no']),
      cabinetName: str(m['cabinet_name']),
      status: str(m['status']) ?? kDeviceWorking,
      verifiedIso: str(m['verified_iso']),
      verificationMonths: (m['verification_months'] as num?)?.toInt(),
      servicedIso: str(m['serviced_iso']),
      serviceMonths: (m['service_months'] as num?)?.toInt(),
      note: str(m['note']),
      createdAt: m['created_at'] is DateTime
          ? m['created_at'] as DateTime
          : null,
    );
  }
}

/// Приборы, требующие внимания: просроченная поверка вперёд, затем истекающая.
///
/// Списанные исключены — по ним вопрос закрыт. Приборы с НЕИЗВЕСТНОЙ поверкой
/// идут следом за просроченными, а не прячутся в конец: «мы не знаем, поверен
/// ли прибор» — почти такая же проблема, как «не поверен».
List<Device> devicesNeedingAttention(List<Device> devices, DateTime today) {
  final out = devices
      .where(
        (d) =>
            !d.isRetired &&
            (d.verificationExpired(today) ||
                d.verificationSoon(today) ||
                d.verificationUnknown),
      )
      .toList();
  int rank(Device d) {
    if (d.verificationExpired(today)) return 0;
    if (d.verificationUnknown) return 1;
    return 2;
  }

  out.sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    final da = a.daysToVerification(today);
    final db = b.daysToVerification(today);
    if (da == null && db == null) return a.name.compareTo(b.name);
    if (da == null) return 1;
    if (db == null) return -1;
    return da.compareTo(db);
  });
  return out;
}

/// Проверяет прибор перед сохранением.
String? validateDevice({
  required String name,
  int? verificationMonths,
  String? verifiedIso,
}) {
  if (name.trim().isEmpty) return 'Укажите название прибора.';
  if (verificationMonths != null && verificationMonths <= 0) {
    return 'Межповерочный интервал должен быть больше нуля.';
  }
  // Интервал без даты поверки бесполезен: срок не от чего считать. Обратное
  // допустимо — дату записали, интервал уточнят позже.
  if (verificationMonths != null &&
      (verifiedIso == null || verifiedIso.trim().isEmpty)) {
    return 'Укажите дату последней поверки — иначе срок не от чего считать.';
  }
  if (verifiedIso != null &&
      verifiedIso.trim().isNotEmpty &&
      DateTime.tryParse(verifiedIso) == null) {
    return 'Неверная дата поверки.';
  }
  return null;
}

/// Прибавляет месяцы к ISO-дате.
String _addMonths(String iso, int months) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  final r = DateTime(d.year, d.month + months, d.day);
  return '${r.year.toString().padLeft(4, '0')}-'
      '${r.month.toString().padLeft(2, '0')}-'
      '${r.day.toString().padLeft(2, '0')}';
}
