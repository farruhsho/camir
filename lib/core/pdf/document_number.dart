import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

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

/// Присваивает номер бланку И ЗАПИСЫВАЕТ ФАКТ ВЫДАЧИ.
///
/// ЗАЧЕМ ЗАПИСЬ. [nextDocumentNumber] только крутил счётчик и возвращал
/// строку: номер печатался на бланке и уходил в QR, но нигде не сохранялся.
/// То есть пациент предъявлял документ с «Бланк № 2026-000042», а сверить
/// его было НЕ С ЧЕМ — ровно то, ради чего нумерация и заводилась (сослаться
/// на конкретный выданный документ и проверить подлинность).
///
/// Что пишется: номер, вид документа, на какую запись выдан, ФИО и номер
/// карты, кто выдал и когда (серверным временем). Клинического содержания
/// здесь НЕТ — ни диагноза, ни результата: журнал выдачи нужен, чтобы
/// подтвердить «такой бланк мы выдавали», а не чтобы пересказать его.
///
/// Возвращает номер или `null`, если присвоить не удалось. Печать важнее
/// нумерации: бланк выйдет и без номера, но с явной отметкой «не присвоен»
/// (см. `pdf_signature.dart`).
Future<String?> issueDocumentNumber(
  FirebaseFirestore db, {
  required String kind,
  required String entity,
  required String entityId,
  String? patientName,
  String? mrn,
  DateTime? now,
}) async {
  final number = await nextDocumentNumber(db, now: now);
  if (number == null) return null;
  try {
    await db.collection('document_issues').add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'number': number,
      'kind': kind,
      'entity': entity,
      'entity_id': entityId,
      'patient_name': ?_blank(patientName),
      'mrn': ?_blank(mrn),
      'issued_by': FirebaseAuth.instance.currentUser?.uid,
      'issued_at': FieldValue.serverTimestamp(),
    });
  } catch (e) {
    // Номер уже присвоен и напечатан — откатить его нельзя. Сообщаем о
    // пропущенной записи, но печать не срываем: бланк на руках пациента
    // важнее полноты журнала выдачи.
    await reportError(e, module: 'print', operation: 'document_issue');
  }
  return number;
}

String? _blank(String? v) {
  final t = v?.trim();
  return (t == null || t.isEmpty) ? null : t;
}
