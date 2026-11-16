import 'package:cloud_firestore/cloud_firestore.dart';

import '../auth/clinic_scope.dart';
import '../utils/error_reporter.dart';

/// Сквозной номер печатного бланка.
///
/// Формат `ГГГГ-NNNNNN` («2026-000042»). Год в номере не украшение: счётчик
/// обнуляется каждый год, как в бумажных журналах, поэтому без года номера
/// повторялись бы.
///
/// Зачем номер вообще. Раньше бланк результата не имел ни номера, ни автора:
/// сослаться на конкретный выданный документ было нельзя, а проверить
/// подлинность — тем более. Номер даёт и то, и другое: он же уходит в QR.
///
/// Нумерация идёт тем же приёмом, что MRN и талоны, — транзакцией по документу
/// `counters/{clinic_id}__docs-{год}`. Правило доступа к счётчикам уже сверяет
/// префикс имени с клиникой сотрудника, поэтому чужую нумерацию не сломать.
Future<String?> nextDocumentNumber(
  FirebaseFirestore db, {
  DateTime? now,
}) async {
  final clinic = ClinicScope.current;
  if (clinic == null || clinic.isEmpty) return null;
  final year = (now ?? DateTime.now()).year;
  final ref = db.collection('counters').doc('${clinic}__docs-$year');

  try {
    final seq = await db.runTransaction<int>((tx) async {
      final snap = await tx.get(ref);
      final current = (snap.data()?['seq'] as num?)?.toInt() ?? 0;
      final next = current + 1;
      tx.set(ref, <String, dynamic>{'seq': next}, SetOptions(merge: true));
      return next;
    });
    return formatDocumentNumber(year, seq);
  } catch (e) {
    // Печать важнее нумерации: если счётчик недоступен (нет прав, нет сети),
    // бланк всё равно должен выйти — просто без номера и QR.
    await reportError(e, module: 'print', operation: 'document_number');
    return null;
  }
}

/// `2026-000042`.
String formatDocumentNumber(int year, int seq) =>
    '$year-${seq.toString().padLeft(6, '0')}';
