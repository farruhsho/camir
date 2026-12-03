import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/role_catalog.dart';
import '../../../firebase_options.dart';
import '../../audit/data/audit_repository.dart';
import '../../../core/pdf/pdf_signature.dart' show kFacsimileMaxBase64;
import '../domain/staff_member.dart';
import '../../../core/utils/error_reporter.dart';

final staffRepositoryProvider = Provider<StaffRepository>(
  (ref) => StaffRepository(FirebaseFirestore.instance, FirebaseAuth.instance),
);

/// Список сотрудников: платформенный админ — все клиники, клинический
/// супер-админ — только своя (гейт в firestore.rules и в UI).
final staffListProvider = FutureProvider<List<StaffMember>>(
  (ref) => ref.watch(staffRepositoryProvider).list(),
);

/// Специалисты, которым можно записать оказанную услугу.
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ ПРОВАЙДЕР. `PaymentItem.performerId` существовал в модели и
/// читался расчётом выработки, но НЕ ЗАПИСЫВАЛСЯ ниоткуда: `doctor_id` у
/// приёма тоже не писался, и цепочка исполнителя была разорвана от начала до
/// конца. Поэтому модуль «Выработка» не выдавал результата ни разу — экран
/// честно сообщал «нет услуг с указанным исполнителем», но процент врачу
/// посчитать было нечем.
///
/// Отключённые сотрудники исключены: записать услугу на уволенного нельзя.
/// Фильтра по ставке здесь НЕТ намеренно — выработку собирают и по тем, кому
/// процент ещё не задали: сначала видно, кто что принёс, потом решают ставку.
/// Обратный порядок означал бы, что услуги, оказанные до решения о ставке,
/// пропали бы из учёта.
final specialistsProvider = FutureProvider<List<StaffMember>>(
  (ref) => ref.watch(staffRepositoryProvider).specialists(),
);

/// Управление персоналом «Цадмир» в **Firestore** (коллекция `staff`).
///
/// Ключевая тонкость — завести НОВЫЙ Auth-аккаунт из клиента, НЕ разлогинив
/// текущего супер-админа. Firebase не даёт создать чужого пользователя обычным
/// SDK (createUser сразу логинит вас ИМ). Обходим это **вторичным
/// Firebase-приложением**: инициализируем отдельный [FirebaseApp], создаём в нём
/// пользователя, забираем uid, выходим и удаляем приложение — основная сессия
/// (супер-админ) остаётся нетронутой. Профиль staff/{uid} пишем уже из основной
/// сессии (firestore.rules разрешают create/update супер-админу).
class StaffRepository {
  StaffRepository(this._db, this._auth);

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;

  CollectionReference<Map<String, dynamic>> get _staff =>
      _db.collection('staff');

  /// Сотрудники, свежие сверху. Платформенный администратор видит ВСЕХ (без
  /// фильтра); клинический супер-админ — только СВОЮ клинику (фильтр по
  /// `clinic_id`; правила Firestore дублируют это на сервере). Сортируем на
  /// КЛИЕНТЕ, а не через `orderBy('created_at')`, — иначе документы без этого
  /// поля (напр. первый супер-админ, заведённый вручную в консоли) выпали бы
  /// из списка.
  /// Специалисты клиники для выбора исполнителя при оплате.
  ///
  /// Читает ЗЕРКАЛО (`specialists`), а не `staff`: кассиру и ресепшену нужен
  /// список имён, а не права и оклады коллег. Отключённые исключены —
  /// записать услугу на уволенного нельзя. Фильтра по ставке нет намеренно:
  /// выработку собирают и по тем, кому процент ещё не задали, иначе услуги,
  /// оказанные до решения о ставке, выпали бы из учёта.
  Future<List<StaffMember>> specialists() async {
    final snap = await _specialists
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .get();
    final out = <StaffMember>[];
    for (final d in snap.docs) {
      final m = d.data();
      if (m['disabled'] == true) continue;
      out.add(
        StaffMember(
          uid: d.id,
          email: '',
          fullName: (m['full_name'] as String?)?.trim() ?? '',
          role: (m['role'] as String?) ?? '',
        ),
      );
    }
    out.sort((a, b) => a.fullName.compareTo(b.fullName));
    return out;
  }

  /// Сотрудники, у которых СОХРАНЁННЫЕ права расходятся с их ролью.
  ///
  /// ЗАЧЕМ ЭТО ВИДЕТЬ. `firestore.rules` гейтят по массиву `permissions` в
  /// документе сотрудника, а клиент считает права свежими из
  /// `permissionsForRole(role)`. Когда в каталог ролей добавляют право (так
  /// было с `inventory.write_off` для лаборанта), клиент его сразу видит, а
  /// база — нет: кнопка на экране есть, запись отклоняется правилами.
  ///
  /// Досинхронизация при входе существует, но под прод-правилами writes в
  /// `staff` доступны только супер-админу — у обычного сотрудника она молча
  /// падает, и расхождение живёт вечно. Поэтому его показывают тому, кто может
  /// починить.
  ///
  /// ВЛАДЕЛЕЦ ПЛАТФОРМЫ СЮДА НЕ ПОПАДАЕТ. Его права каталог ролей не задаёт:
  /// `clinics.manage` ему выдаётся при входе, роли у него может не быть вовсе,
  /// а супер-флаг ставят в консоли. «Привести к роли» записало бы ему
  /// `is_superuser: isSuperRole(role)`, то есть при пустой роли сняло бы
  /// супер-флаг. Клиническому супер-админу правила его профиль не отдают
  /// вообще: отказ на нём в последовательном цикле [resyncPermissions]
  /// обрывал бы синхронизацию всех, кто шёл в списке после него.
  List<StaffMember> withStalePermissions(List<StaffMember> all) => [
    for (final m in all)
      if (!m.isPlatformAdmin && !_permsMatchRole(m)) m,
  ];

  bool _permsMatchRole(StaffMember m) {
    final want = permissionsForRole(m.role).toSet();
    final have = m.permissions.toSet();
    return want.length == have.length && have.containsAll(want);
  }

  /// Приводит права сотрудника к его роли. Доступно супер-админу.
  ///
  /// Никакой свободы: записывается РОВНО `permissionsForRole(role)`, то есть
  /// то, что каталог ролей и так обещает. Это не выдача прав, а устранение
  /// расхождения между тем, что показывает интерфейс, и тем, что проверяют
  /// правила.
  Future<int> resyncPermissions(List<StaffMember> all) async {
    final stale = withStalePermissions(all);
    for (final m in stale) {
      await _staff.doc(m.uid).update(<String, dynamic>{
        'permissions': permissionsForRole(m.role),
        // Супер-флаг здесь только СТАВИТСЯ, но не снимается: это приведение
        // прав, а не смена роли. Супер-админ, заведённый в консоли без роли,
        // иначе снял бы флаг сам с себя — он тоже в списке расхождений.
        'is_superuser': isSuperRole(m.role) || m.isSuperuser,
        'updated_by': _auth.currentUser?.uid,
        'updated_at': FieldValue.serverTimestamp(),
      });
      await logAudit(
        module: 'staff',
        entity: 'staff',
        entityId: m.uid,
        action: 'update',
        summary: 'Права приведены к роли «${m.role}» (расходились с каталогом)',
      );
    }
    return stale.length;
  }

  Future<List<StaffMember>> list() async {
    Query<Map<String, dynamic>> query = _staff;
    if (!ClinicScope.isPlatformAdmin) {
      query = query.where('clinic_id', isEqualTo: ClinicScope.current);
    }
    final snap = await query.get();
    final items = snap.docs
        .map((d) => StaffMember.fromMap({...d.data(), 'uid': d.id}))
        .toList();
    items.sort((a, b) {
      final ax = a.createdAt;
      final bx = b.createdAt;
      if (ax == null && bx == null) return 0;
      if (ax == null) return 1; // без даты — в конец
      if (bx == null) return -1;
      return bx.compareTo(ax); // свежие сверху
    });
    // Самовосстановление справочника специалистов. Зеркало пишется при
    // заведении сотрудника и смене роли — но сотрудники, заведённые ДО его
    // появления, туда не попали никогда, и выбор исполнителя при оплате был
    // пуст и потому скрыт. Писать зеркало может только супер-админ, поэтому
    // и досинхронизация — только когда список открывает он.
    final me = _auth.currentUser?.uid;
    if (items.any((m) => m.uid == me && m.isSuperuser)) {
      unawaited(_syncSpecialistsMirror(items));
    }
    return items;
  }

  /// Дописывает в зеркало недостающих и исправляет расхождения.
  ///
  /// Сравнивает имя, роль, клинику и отключение — ровно то, что зеркало
  /// хранит. Сбой не роняет экран «Сотрудники»: он уходит в журнал ошибок.
  Future<void> _syncSpecialistsMirror(List<StaffMember> all) async {
    // Неоплаченная или приостановленная клиника: правила отклонят запись, и
    // каждое открытие «Сотрудников» писало бы в журнал ошибок одно и то же.
    // Зеркало догонится само после продления оплаты.
    final level = ClinicScope.accessLevel;
    if (level == ClinicAccessLevel.readOnly ||
        level == ClinicAccessLevel.suspended) {
      return;
    }
    try {
      final snap = await _specialists
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .get();
      final have = {for (final d in snap.docs) d.id: d.data()};
      for (final m in all) {
        if (m.clinicId != ClinicScope.current) continue;
        // Владелец платформы — не исполнитель услуг клиники, и его профиль
        // клиника не ведёт: правка staff владельца открыта только владельцу
        // платформы. Без пропуска супер-админ домашней клиники при каждом
        // открытии «Сотрудников» дописывал бы владельца в список исполнителей
        // кассы. Уже существующую запись зеркала не трогаем: удалять её
        // молча — решение не этого цикла.
        if (m.isPlatformAdmin) continue;
        final cur = have[m.uid];
        final same =
            cur != null &&
            cur['full_name'] == m.fullName &&
            cur['role'] == m.role &&
            cur['disabled'] == m.disabled;
        if (same) continue;
        await _mirrorSpecialist(
          m.uid,
          fullName: m.fullName,
          role: m.role,
          clinicId: m.clinicId,
          disabled: m.disabled,
        );
      }
    } catch (e) {
      await reportError(e, module: 'staff', operation: 'sync_specialists');
    }
  }

  /// Заводит сотрудника В КЛИНИКУ [clinicId]: создаёт Auth-аккаунт во вторичном
  /// приложении и пишет профиль staff/{uid} с полем `clinic_id`. Клинический
  /// супер-админ может передать только свою клинику (правила отвергнут чужую);
  /// платформенный администратор — любую. Если запись профиля не удалась —
  /// ОТКАТывает осиротевший Auth-аккаунт (иначе email навсегда «занят», а
  /// завести его из клиента повторно нельзя — нет Admin SDK). Возвращает
  /// [StaffMember]; бросает [StaffException] с RU-текстом при ошибке.
  /// Справочник специалистов — ЗЕРКАЛО `staff` без чувствительных полей.
  ///
  /// ЗАЧЕМ ОТДЕЛЬНАЯ КОЛЛЕКЦИЯ. Выбор исполнителя при оплате нужен кассиру и
  /// ресепшену — только у них есть `payments.create`. Но читать `staff` им
  /// нельзя: в документе сотрудника лежат права, супер-флаг и ПРОЦЕНТ
  /// ЗАРПЛАТЫ, и открывать кассиру оклады коллег ради выпадающего списка —
  /// несоразмерная плата. Правила Firestore не умеют отдавать часть полей,
  /// поэтому «прочитать только имя» невозможно: читается документ целиком.
  ///
  /// Здесь лежит ровно то, что нужно списку: кто это, как зовут, в какой роли
  /// и работает ли ещё. Ни ставки, ни прав, ни почты.
  CollectionReference<Map<String, dynamic>> get _specialists =>
      _db.collection('specialists');

  /// Пишет (или обновляет) зеркало. Best-effort: сбой зеркала не должен
  /// ронять операцию с самим сотрудником — но и молчать о нём нельзя, иначе
  /// список исполнителей тихо разойдётся с составом клиники.
  Future<void> _mirrorSpecialist(
    String uid, {
    String? fullName,
    String? role,
    String? clinicId,
    bool? disabled,
  }) => writeSpecialistMirror(
    _db,
    uid,
    fullName: fullName,
    role: role,
    clinicId: clinicId,
    disabled: disabled,
  );

  Future<StaffMember> createStaff({
    required String email,
    required String password,
    required String fullName,
    required String role,
    required String clinicId,
  }) async {
    final normEmail = email.trim();
    final normName = fullName.trim();
    final permissions = permissionsForRole(role);
    final isSuper = isSuperRole(role);
    final createdBy = _auth.currentUser?.uid;

    final app = await _secondaryApp();
    final secondaryAuth = FirebaseAuth.instanceFor(app: app);
    try {
      final cred = await secondaryAuth.createUserWithEmailAndPassword(
        email: normEmail,
        password: password,
      );
      final newUser = cred.user!;
      final uid = newUser.uid;
      try {
        await _staff.doc(uid).set(<String, dynamic>{
          'full_name': normName,
          'email': normEmail,
          'role': role,
          'permissions': permissions,
          'is_superuser': isSuper,
          'disabled': false,
          'clinic_id': clinicId,
          'created_at': FieldValue.serverTimestamp(),
          'created_by': createdBy,
        });
        await _mirrorSpecialist(
          uid,
          fullName: normName,
          role: role,
          clinicId: clinicId,
          disabled: false,
        );
      } catch (_) {
        // Профиль не записался — удаляем осиротевший Auth-аккаунт (сессия
        // вторичного приложения ещё залогинена как этот пользователь).
        try {
          await newUser.delete();
        } catch (_) {}
        throw const StaffException(
          'Не удалось сохранить профиль сотрудника. Аккаунт отменён — '
          'повторите попытку.',
        );
      }
      await secondaryAuth.signOut();
      await logAudit(
        module: 'staff',
        entity: 'staff',
        entityId: uid,
        action: 'create',
        summary:
            'Заведён сотрудник «$normName» ($normEmail), роль: '
            '${role.isEmpty ? 'без роли' : role}',
      );
      return StaffMember(
        uid: uid,
        email: normEmail,
        fullName: normName,
        role: role,
        clinicId: clinicId,
        isSuperuser: isSuper,
      );
    } on FirebaseAuthException catch (e) {
      throw StaffException(_mapAuthError(e));
    } finally {
      // Чистим вторичное приложение, но НЕ маскируем исходную ошибку/результат.
      try {
        await app.delete();
      } catch (_) {}
    }
  }

  /// Меняет роль сотрудника (пересчитывает права и супер-флаг). Только супер-админ.
  Future<void> updateRole(String uid, String role) async {
    await _staff.doc(uid).update(<String, dynamic>{
      'role': role,
      'permissions': permissionsForRole(role),
      'is_superuser': isSuperRole(role),
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await _mirrorSpecialist(uid, role: role);
    await logAudit(
      module: 'staff',
      entity: 'staff',
      entityId: uid,
      action: 'role_change',
      summary:
          'Изменена роль сотрудника на «${role.isEmpty ? 'без роли' : role}»',
      changes: <String, dynamic>{'role': role},
    );
  }

  /// Точечно переопределяет ГРАНУЛЯРНЫЕ права сотрудника, НЕ трогая его роль
  /// (роль остаётся прежней; смена роли позже пересчитает права заново — см.
  /// [updateRole]). Платформенный владелец использует это, чтобы «донастроить»
  /// доступ поверх шаблона роли. Только супер-админ/владелец (гейт в
  /// firestore.rules).
  /// Ставка процента от выработки.
  ///
  /// `null` очищает поле — это «ставка не задана» (специалист на окладе либо
  /// про него забыли), и система тогда не начисляет ничего и говорит об этом.
  /// Ноль — осознанная ставка, начисление будет нулевым.
  Future<void> updateSalaryPercent(String uid, num? percent) async {
    if (percent != null && (percent < 0 || percent > 100)) {
      throw ArgumentError.value(percent, 'percent', 'Ставка вне 0–100%');
    }
    await _staff.doc(uid).update(<String, dynamic>{
      'salary_percent': percent ?? FieldValue.delete(),
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'staff',
      entity: 'staff',
      entityId: uid,
      action: 'update',
      summary: percent == null
          ? 'Снята ставка процента'
          : 'Ставка процента: $percent%',
      changes: <String, dynamic>{'salary_percent': percent},
    );
  }

  Future<void> updatePermissions(String uid, List<String> permissions) async {
    await _staff.doc(uid).update(<String, dynamic>{
      'permissions': permissions,
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'staff',
      entity: 'staff',
      entityId: uid,
      action: 'update',
      summary: 'Изменены права сотрудника (${permissions.length} шт.)',
      changes: <String, dynamic>{'permissions': permissions},
    );
  }

  /// Сохраняет факсимиле подписи и должность СОБСТВЕННОГО профиля.
  ///
  /// Пустая строка очищает поле. Размер ограничен на клиенте, чтобы понятная
  /// ошибка пришла раньше отказа правил: документ Firestore не резиновый, и
  /// профиль сотрудника — не файловое хранилище.
  Future<void> setOwnSignature({String? signaturePng, String? position}) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) throw StateError('Не выполнен вход');
    final png = signaturePng?.trim();
    if (png != null && png.length > kFacsimileMaxBase64) {
      throw ArgumentError(
        'Изображение слишком большое. Уменьшите его до '
        '${(kFacsimileMaxBase64 / 1024).round()} КБ.',
      );
    }
    await _staff.doc(uid).update(<String, dynamic>{
      if (signaturePng != null)
        'signature_png': (png == null || png.isEmpty) ? null : png,
      if (position != null)
        'position': position.trim().isEmpty ? null : position.trim(),
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'staff',
      entity: 'staff',
      entityId: uid,
      action: 'update',
      summary: 'Обновлены реквизиты для бланков (подпись/должность)',
    );
  }

  /// Отзывает/возвращает доступ сотруднику (флаг `disabled`). Auth-аккаунт при
  /// этом не удаляется (для этого нужен Admin SDK); вход блокируется клиентом
  /// (`AuthRepository._userFromUid`) и может блокироваться правилами.
  Future<void> setDisabled(String uid, bool disabled) async {
    await _staff.doc(uid).update(<String, dynamic>{
      'disabled': disabled,
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    // Уволенный исчезает и из списка исполнителей: записать на него услугу
    // после отзыва доступа нельзя.
    await _mirrorSpecialist(uid, disabled: disabled);
    await logAudit(
      module: 'staff',
      entity: 'staff',
      entityId: uid,
      action: 'disable',
      summary: disabled
          ? 'Доступ сотруднику отозван'
          : 'Доступ сотруднику восстановлен',
      changes: <String, dynamic>{'disabled': disabled},
    );
  }

  /// Инициализирует (или переиспользует) вторичное Firebase-приложение — чтобы
  /// завести чужой Auth-аккаунт без разлогина текущего супер-админа.
  Future<FirebaseApp> _secondaryApp() async {
    try {
      return await Firebase.initializeApp(
        name: 'staffProvisioner',
        options: DefaultFirebaseOptions.currentPlatform,
      );
    } on FirebaseException catch (e) {
      // Предыдущее приложение не удалилось — переиспользуем его.
      if (e.code == 'duplicate-app') return Firebase.app('staffProvisioner');
      rethrow;
    }
  }

  String _mapAuthError(FirebaseAuthException e) => switch (e.code) {
    'invalid-email' => 'Некорректный email.',
    'email-already-in-use' => 'Этот email уже занят.',
    'weak-password' => 'Слишком простой пароль (минимум 6 символов).',
    'operation-not-allowed' =>
      'Вход по email/паролю отключён в настройках Firebase.',
    'network-request-failed' =>
      'Нет связи с сервером. Проверьте интернет-соединение.',
    _ => e.message ?? 'Не удалось создать аккаунт (${e.code}).',
  };
}

/// Пишет (или обновляет) зеркало `specialists/{uid}` — ОДНА реализация для
/// «Сотрудников» ([StaffRepository]) и для первого администратора новой
/// клиники (`ClinicsRepository.createClinicAdmin`). Раньше второй путь
/// зеркала не писал вовсе: администратор «Ибн Сина» в отчётах «по
/// кассирам» оставался без имени.
///
/// Вызывать ПОСЛЕ записи `staff/{uid}`: правила пускают зеркало только
/// сотрудника, чей профиль уже лежит в той же клинике (фаза 0).
///
/// Best-effort: сбой зеркала не роняет операцию с самим сотрудником, но и
/// не молчит — уходит в журнал ошибок, иначе список исполнителей тихо
/// разошёлся бы с составом клиники.
Future<void> writeSpecialistMirror(
  FirebaseFirestore db,
  String uid, {
  String? fullName,
  String? role,
  String? clinicId,
  bool? disabled,
}) async {
  try {
    await db
        .collection('specialists')
        .doc(uid)
        .set(
          specialistMirrorData(
            fullName: fullName,
            role: role,
            clinicId: clinicId,
            disabled: disabled,
          ),
          SetOptions(merge: true),
        );
  } catch (e) {
    await reportError(e, module: 'staff', operation: 'mirror_specialist');
  }
}

/// Поля зеркала: только то, что нужно списку исполнителей (кто, как зовут,
/// роль, работает ли) — без прав, ставки и почты. `null` — поле не
/// трогается (запись слиянием).
Map<String, dynamic> specialistMirrorData({
  String? fullName,
  String? role,
  String? clinicId,
  bool? disabled,
}) => <String, dynamic>{
  'clinic_id': ?clinicId,
  'full_name': ?fullName,
  'role': ?role,
  'disabled': ?disabled,
  'updated_at': FieldValue.serverTimestamp(),
};

/// Понятная пользователю ошибка управления персоналом (RU-текст в [message]).
class StaffException implements Exception {
  const StaffException(this.message);
  final String message;
  @override
  String toString() => message;
}
