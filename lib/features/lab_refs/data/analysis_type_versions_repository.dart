import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/role_catalog.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../audit/data/audit_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../domain/analysis_type_version.dart';
import '../domain/lab_refs_approval.dart';

/// Код права утверждения норм (контракт L4).
const String kLabRefsApprovePermission = 'lab.refs.approve';

final analysisTypeVersionsRepositoryProvider =
    Provider<AnalysisTypeVersionsRepository>(
      (ref) => AnalysisTypeVersionsRepository(
        FirebaseFirestore.instance,
        currentUser: () => ref.read(authControllerProvider).user,
      ),
    );

/// Версия N вида — по ключу `(typeId, N)`.
///
/// Отсутствующую версию правила ЧИТАТЬ не дают (`sameClinic()` смотрит на
/// документ, которого нет), поэтому на практике «нет версии» приходит
/// ОШИБКОЙ чтения, а не `null`. Ошибку показывают как «нормы не прочитаны»,
/// а не как «нормы не утверждены»: по номеру из результата версия обязана
/// существовать (правила `analyses`), и её отсутствие — сбой, а не черновик.
///
/// Версии неизменны (правила: update/delete false), поэтому прочитанная один
/// раз версия верна навсегда. Провайдер keep-alive — его читают и в пути
/// записи результата (`ref.read(...future)`), — и стоит в
/// `kClinicScopedProviders`: в нём нормы клиники, и следующий вошедший на
/// общем компьютере не должен получить их из памяти.
final approvedVersionProvider =
    FutureProvider.family<AnalysisTypeVersion?, (String, int)>(
      (ref, key) => ref
          .watch(analysisTypeVersionsRepositoryProvider)
          .getVersion(key.$1, key.$2),
    );

/// Действующая утверждённая версия вида [typeId] — живая: утвердили новую
/// версию, и ввод результата сразу берёт её. `null` — у вида нет
/// утверждённой версии (флаг и норма не ставятся, бланк — черновиком).
///
/// Keep-alive и в `kClinicScopedProviders` — тот же довод, что у
/// [approvedVersionProvider].
final currentApprovedVersionProvider =
    StreamProvider.family<AnalysisTypeVersion?, String>(
      (ref, typeId) => ref
          .watch(analysisTypeVersionsRepositoryProvider)
          .watchCurrentVersion(typeId),
    );

/// История версий вида (новая сверху) — для экрана «Утверждение норм».
final analysisTypeVersionsProvider = StreamProvider.autoDispose
    .family<List<AnalysisTypeVersion>, String>(
      (ref, typeId) => ref
          .watch(analysisTypeVersionsRepositoryProvider)
          .watchVersions(typeId),
    );

/// Утверждённые версии норм (`analysis_type_versions`, контракт L3).
///
/// Запись — только [approve]: ОДНИМ пакетом документ версии и перевод
/// `current_version` у вида. Правок и удаления версии нет вовсе.
class AnalysisTypeVersionsRepository {
  AnalysisTypeVersionsRepository(this._db, {AuthUser? Function()? currentUser})
    : _currentUser = currentUser ?? (() => null);

  final FirebaseFirestore _db;
  final AuthUser? Function() _currentUser;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('analysis_type_versions');

  CollectionReference<Map<String, dynamic>> get _types =>
      _db.collection('analysis_types');

  /// Утверждает черновик [draft] новой версией.
  ///
  /// [draft] — ровно тот вид, который утверждающий видел на экране. В
  /// транзакции вид перечитывается с сервера: если за это время утвердили
  /// другую версию или правили черновик — отказ словами
  /// ([approvalConflict]), ничего не записано. Иначе версия N+1 и правка
  /// вида уходят одним пакетом ([buildApprovalWrites]).
  ///
  /// Транзакция, а не пакет: ей нужен сервер (офлайн она отказывает сразу),
  /// и «утверждено» на экране значит «записано на сервере», а не «лежит в
  /// очереди кэша» — версия, которой ещё нет на сервере, не должна давать
  /// флаги.
  ///
  /// Возвращает номер утверждённой версии.
  Future<int> approve(
    AnalysisType draft, {
    required String refSource,
    required String refSourceKind,
    String changeNote = '',
  }) async {
    final user = _currentUser();
    // Клиент только объясняет — граница в правилах. Но сказать «у вас нет
    // права» лучше до записи, чем после отказа «Недостаточно прав».
    if (!hasExplicitPermission(user, kLabRefsApprovePermission)) {
      throw const ApprovalException(
        'Утверждать нормы может только сотрудник с правом «Утверждение '
        'референсных значений (норм)». Супер-админу оно не даётся '
        'автоматически.',
      );
    }
    if (ClinicScope.isForeign) {
      throw const ApprovalException(
        'Это не ваша домашняя клиника: здесь только просмотр.',
      );
    }
    final clinicId = ClinicScope.current ?? '';
    final blockers = approvalBlockers(draft);
    if (blockers.isNotEmpty) {
      throw ApprovalException(
        'Черновик утверждать нельзя: ${blockers.join('; ')}.',
      );
    }
    final typeRef = _types.doc(draft.id);
    final staffRef = _db.collection('staff').doc(user!.id);

    // Отказ возвращается ЗНАЧЕНИЕМ и бросается после транзакции — см.
    // ApprovalTxOutcome (на web исключение из обработчика теряло текст).
    final outcome = await _db.runTransaction<ApprovalTxOutcome>((tx) async {
      final snap = await tx.get(typeRef);
      final staff = await tx.get(staffRef);
      final step = planApprovalTransaction(
        viewed: draft,
        typeId: snap.id,
        typeData: snap.exists ? snap.data() : null,
        staffData: staff.data(),
        clinicId: clinicId,
        approverUid: user.id,
        refSource: refSource,
        refSourceKind: refSourceKind,
        changeNote: changeNote,
        serverTime: FieldValue.serverTimestamp(),
      );
      final w = step.writes;
      if (w == null) return step;
      // Документ версии создаётся, а не перезаписывается: id детерминирован
      // (`<вид>__v<N>`), и если такой уже есть, правила отклонят запись как
      // правку неизменной версии — дубль невозможен.
      tx.set(_col.doc(w.versionId), w.versionDoc);
      tx.update(typeRef, w.typeUpdate);
      return step;
    });
    final writes = outcome.writes;
    if (writes == null) {
      throw ApprovalException(outcome.refusal ?? 'Утверждение не выполнено.');
    }

    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type_version',
      entityId: writes.versionId,
      action: 'create',
      summary:
          'Утверждена версия ${writes.version} норм вида «${draft.name.trim()}»'
          ' · источник: ${kRefSourceKinds[refSourceKind] ?? refSourceKind} — '
          '${refSource.trim()}',
      changes: <String, dynamic>{
        'version': writes.version,
        'ref_source_kind': refSourceKind,
        'ref_source': refSource.trim(),
        if (changeNote.trim().isNotEmpty) 'change_note': changeNote.trim(),
      },
    );
    return writes.version;
  }

  /// История версий вида [typeId] (новая сверху).
  ///
  /// Только фильтры равенства (клиника, вид) — составной индекс не нужен;
  /// сортирует клиент ([sortVersionsNewestFirst]). Выборка без предела:
  /// версий у вида единицы, и история должна быть полной, а не усечённой.
  Stream<List<AnalysisTypeVersion>> watchVersions(String typeId) => _col
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('analysis_type_id', isEqualTo: typeId)
      .snapshots()
      .map(
        (s) => sortVersionsNewestFirst(
          s.docs.map((d) => AnalysisTypeVersion.fromMap(d.data(), id: d.id)),
        ),
      );

  /// Версия [version] вида [typeId] или `null`, если документа нет (при
  /// нынешних правилах отсутствующий документ не читается вовсе и приходит
  /// отказом — см. [approvedVersionProvider]).
  ///
  /// Ошибка чтения (нет связи, отказ правил) — исключение, а не `null`:
  /// «версии нет» и «версию не прочитали» — разные вещи, и по второму
  /// нельзя печатать «нормы не утверждены».
  Future<AnalysisTypeVersion?> getVersion(String typeId, int version) async {
    final snap = await _col.doc(versionDocId(typeId, version)).get();
    final data = snap.data();
    if (!snap.exists || data == null) return null;
    final v = AnalysisTypeVersion.fromMap(data, id: snap.id);
    if (v.analysisTypeId != typeId || v.version != version) {
      throw FormatException(
        'Документ ${snap.id} описывает другую версию '
        '(${v.analysisTypeId} v${v.version}) — нормы не применяются.',
      );
    }
    return v;
  }

  /// Действующая версия вида [typeId], живая: следит за документом вида и
  /// подгружает версию, на которую указывает `current_version`.
  ///
  /// У вида нет `current_version` — `null` (норм нет). Указанной версии нет
  /// — ошибка, а не `null`: правила создают версию и указатель одним
  /// пакетом, и разрыв между ними — повреждение, а не «нормы не утверждены».
  Stream<AnalysisTypeVersion?> watchCurrentVersion(String typeId) async* {
    final cache = <int, AnalysisTypeVersion>{};
    await for (final snap in _types.doc(typeId).snapshots()) {
      final data = snap.data();
      if (!snap.exists || data == null) {
        yield null;
        continue;
      }
      final n = AnalysisType.fromMap(<String, dynamic>{
        ...data,
        'id': snap.id,
      }).currentVersion;
      if (n == null) {
        yield null;
        continue;
      }
      final known = cache[n];
      if (known != null) {
        yield known;
        continue;
      }
      // Ошибка чтения версии — событие ошибки, а НЕ конец потока: первая
      // версия бросала исключение из генератора, поток завершался, и
      // keep-alive провайдер оставался в ошибке до выхода из системы, даже
      // когда связь вернулась и вид пришёл заново.
      try {
        final v = await getVersion(typeId, n);
        if (v == null) {
          throw StateError(
            'У вида указана версия норм $n, но её документа нет — нормы не '
            'применяются. Сообщите администратору.',
          );
        }
        cache[n] = v;
        yield v;
      } catch (e, st) {
        yield* Stream<AnalysisTypeVersion?>.error(e, st);
      }
    }
  }
}
