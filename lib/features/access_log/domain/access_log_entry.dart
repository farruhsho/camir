/// Журнал доступа к медицинским данным (`access_log`, фаза 3 «Ибн Сина»,
/// PLAN §2.8, контракт P5).
///
/// ЧТО ЭТО И ЧЕГО ЭТО НЕ ДАЁТ. Запись пишет КЛИЕНТ: открыл карту пациента,
/// напечатал бланк, выгрузил медданные. Сервера нет, поэтому изменённый
/// клиент журнал просто не напишет — и экран говорит это прямо («журнал
/// ведёт приложение»), а не выдаёт его за серверный аудит. Правила держат
/// то, что держать могут: запись только о себе (`uid == auth.uid`), только
/// в своей клинике, время — серверное, правки и удаления нет.
library;

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

/// Действия журнала — тот же список, что проверяют правила.
const String kAccessView = 'view';
const String kAccessPrint = 'print';
const String kAccessExport = 'export';

const List<String> kAccessActions = <String>[
  kAccessView,
  kAccessPrint,
  kAccessExport,
];

/// Действие → слова на экране.
const Map<String, String> kAccessActionLabels = <String, String>{
  kAccessView: 'Открыл карту пациента',
  kAccessPrint: 'Напечатал бланк',
  kAccessExport: 'Выгрузил медданные',
};

/// Ключи записи — ровно их пишет [buildAccessLogEntry]; `object_id` — только
/// когда он есть.
const List<String> kAccessLogKeys = <String>[
  'clinic_id',
  'uid',
  'patient_id',
  'action',
  'object_id',
  'at',
];

/// Не чаще одной записи о ПРОСМОТРЕ карты одного пациента за это время в
/// одной сессии (PLAN §2.8: открыл карту дважды за минуту — одна запись).
/// Квота Spark общая для обеих клиник, а карту за приём открывают и
/// закрывают по нескольку раз.
const Duration kAccessViewDedupe = Duration(minutes: 1);

/// Документ записи журнала.
Map<String, dynamic> buildAccessLogEntry({
  required String clinicId,
  required String uid,
  required String patientId,
  required String action,
  String? objectId,
  required Object serverTime,
}) => <String, dynamic>{
  'clinic_id': clinicId,
  'uid': uid,
  'patient_id': patientId,
  'action': action,
  if (objectId != null && objectId.trim().isNotEmpty)
    'object_id': objectId.trim(),
  'at': serverTime,
};

/// Решает, писать ли запись: просмотр карты одного пациента одним
/// сотрудником в одной клинике — не чаще [window]; печать и выгрузка —
/// всегда (каждая — отдельный документ, ушедший из системы).
///
/// Ключ включает клинику и сотрудника: на общем компьютере следующий
/// вошедший (или та же сессия после переключения клиники владельцем) не
/// должен «унаследовать» чужую минуту тишины.
class AccessLogThrottle {
  AccessLogThrottle({DateTime Function()? now, this.window = kAccessViewDedupe})
    : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final Duration window;
  final Map<String, DateTime> _last = <String, DateTime>{};

  bool shouldLog({
    required String clinicId,
    required String uid,
    required String patientId,
    required String action,
  }) {
    if (action != kAccessView) return true;
    final key = '$clinicId|$uid|$patientId';
    final now = _now();
    final prev = _last[key];
    if (prev != null && now.difference(prev) < window) return false;
    _last[key] = now;
    // Память сессии не растёт без конца: давние отметки уже ничего не
    // гасят.
    if (_last.length > 500) {
      _last.removeWhere((_, t) => now.difference(t) >= window);
    }
    return true;
  }
}

/// Запись журнала — для экрана.
class AccessLogEntry {
  const AccessLogEntry({
    required this.id,
    required this.uid,
    required this.patientId,
    required this.action,
    this.objectId,
    this.at,
  });

  final String id;
  final String uid;
  final String patientId;
  final String action;
  final String? objectId;

  /// Серверное время; `null` — запись ещё не подтверждена сервером.
  final DateTime? at;

  String get actionLabel => kAccessActionLabels[action] ?? action;

  factory AccessLogEntry.fromMap(String id, Map<String, dynamic> m) {
    String str(dynamic v) => v is String ? v.trim() : '';
    final at = m['at'];
    final obj = str(m['object_id']);
    return AccessLogEntry(
      id: id,
      uid: str(m['uid']),
      patientId: str(m['patient_id']),
      action: str(m['action']),
      objectId: obj.isEmpty ? null : obj,
      at: at is Timestamp ? at.toDate() : (at is DateTime ? at : null),
    );
  }
}
