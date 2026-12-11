import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/role_catalog.dart';
import '../../../core/auth/session_checks.dart' show kUnblockAuditTail;
import '../../../core/auth/temp_rights.dart';
import '../../audit/domain/audit_diff.dart' show auditValuesEqual;
import '../../../firebase_options.dart';
import '../../audit/data/audit_repository.dart';
import '../../auth/data/auth_repository.dart';
import '../../auth/data/session_mark.dart';
import '../domain/clinic_roles.dart';
import '../domain/login_history.dart';
import 'staff_invite.dart';
import 'staff_media_repository.dart';
import '../../../core/pdf/pdf_signature.dart' show kFacsimileMaxBase64;
import '../domain/staff_member.dart';
import 'staff_change.dart';
import '../../../core/utils/error_reporter.dart';

export 'staff_change.dart'
    show StaffDisableKind, kBlockReasonMin, kBlockReasonMax;
export 'staff_invite.dart' show InviteResult, kInviteExplainText;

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
  StaffRepository(this._db, this._auth, {StaffMediaRepository? media})
    : _media = media ?? StaffMediaRepository(() => _db);

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;
  final StaffMediaRepository _media;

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

  // Здесь до фазы 5а были `withStalePermissions` и `resyncPermissions` —
  // плашка «права расходятся с ролью» и массовое «Привести права к ролям».
  // Они исходили из того, что кнопки считаются по роли, а база — по списку,
  // и расхождение — ошибка. С 5а кнопки и правила читают один и тот же
  // сохранённый список, а отличие от роли — осознанная настройка (решение
  // владельца 1, ТЗ раздел 9): массово её не стирают. Отличие видно на
  // плитке сотрудника — «индивидуальные права: +X / −Y к роли».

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
  /// супер-админ может передать только свою клинику (правила отвергнут чужую)
  /// и не роль «Супер-админ» — её заводит только владелец платформы (решение
  /// 07.12.2026; выпадашка её суперу клиники не предлагает);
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
    String? phone,
  }) async {
    final normEmail = email.trim();
    final normName = fullName.trim();
    final permissions = permissionsForRole(role);
    final isSuper = isSuperRole(role);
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
        // Профиль и запись журнала «create» — одним пакетом (фаза 5б):
        // правила принимают создание профиля только с журналом.
        final profile = <String, dynamic>{
          'full_name': normName,
          'email': normEmail,
          'role': role,
          'permissions': permissions,
          'is_superuser': isSuper,
          'disabled': false,
          'clinic_id': clinicId,
          'phone': normalizeStaffPhone(phone),
        };
        await createStaffProfile(
          _db,
          uid: uid,
          fields: profile,
          summary:
              'Заведён сотрудник «$normName» ($normEmail), роль: '
              '${role.isEmpty ? 'без роли' : role}',
        );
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

  /// Приглашает сотрудника письмом (фаза 5в, ТЗ 5.5): учётная запись со
  /// случайным паролем, которого не видит никто ([runInvite]); профиль с
  /// `invited_at` (время сервера) и журналом — одним пакетом, сбой — откат
  /// учётной записи; письмо «Сброс пароля» на русском; ушло — отметка
  /// `invite_sent_at` правкой с журналом.
  ///
  /// Бросает [StaffException] с текстом для человека, если учётная запись
  /// или профиль не созданы. Письмо, которое не ушло, — не исключение:
  /// сотрудник заведён, а исход письма — в [InviteResult.mail].
  Future<InviteResult> inviteStaff({
    required String email,
    required String fullName,
    required String role,
    required String clinicId,
    String? phone,
  }) async {
    final normEmail = email.trim();
    final normName = fullName.trim();
    final permissions = permissionsForRole(role);
    final isSuper = isSuperRole(role);
    final app = await _secondaryApp();
    final secondaryAuth = FirebaseAuth.instanceFor(app: app);
    User? newUser;
    try {
      return await runInvite(
        createAccount: (password) async {
          final cred = await secondaryAuth.createUserWithEmailAndPassword(
            email: normEmail,
            password: password,
          );
          newUser = cred.user;
          return cred.user!.uid;
        },
        writeProfile: (uid) async {
          await createStaffProfile(
            _db,
            uid: uid,
            fields: <String, Object?>{
              'full_name': normName,
              'email': normEmail,
              'role': role,
              'permissions': permissions,
              'is_superuser': isSuper,
              'disabled': false,
              'clinic_id': clinicId,
              'phone': normalizeStaffPhone(phone),
              // Правило: только при создании и только временем сервера.
              'invited_at': FieldValue.serverTimestamp(),
            },
            summary:
                'Приглашён сотрудник «$normName» ($normEmail), роль: '
                '${role.isEmpty ? 'без роли' : role}',
          );
          await _mirrorSpecialist(
            uid,
            fullName: normName,
            role: role,
            clinicId: clinicId,
            disabled: false,
          );
        },
        // Сессия вторичного приложения ещё вошла как этот пользователь.
        rollbackAccount: () async => newUser?.delete(),
        sendMail: () async {
          try {
            await secondaryAuth.signOut();
          } catch (_) {}
          return AuthRepository(_auth, _db).requestPasswordReset(normEmail);
        },
        markSent: markInviteSent,
      );
    } on FirebaseAuthException catch (e) {
      throw StaffException(_mapAuthError(e));
    } on InviteProfileFailed catch (e) {
      throw StaffException(e.toString());
    } finally {
      try {
        await app.delete();
      } catch (_) {}
    }
  }

  /// «Письмо-приглашение ушло»: `invite_sent_at` (время сервера) правкой
  /// с журналом — тем же кругом, что заводит сотрудника (ТЗ 3.1, 4.3).
  Future<void> markInviteSent(String uid) async {
    final written = await writeStaffChange(
      _db,
      uid: uid,
      fields: <String, Object?>{'invite_sent_at': FieldValue.serverTimestamp()},
      action: 'invite_sent',
      summary: (before) =>
          'Отправлено письмо-приглашение: «${_nameOf(before)}»',
    );
    if (!written) {
      throw const StaffException('Профиль сотрудника не найден.');
    }
  }

  /// «Отправить письмо ещё раз» (ТЗ 5.4, 5.5): письмо «Сброс пароля» и,
  /// если ушло, отметка `invite_sent_at`. Исход письма — словами.
  Future<InviteResult> resendInvite(StaffMember s) async {
    final mail = await AuthRepository(_auth, _db).requestPasswordReset(s.email);
    var markFailed = false;
    if (mail.sent) {
      try {
        await markInviteSent(s.uid);
      } catch (_) {
        markFailed = true;
      }
    }
    return InviteResult(uid: s.uid, mail: mail, sentMarkFailed: markFailed);
  }

  /// Телефон сотрудника (фаза 5в) — правкой с журналом. Пусто — стереть.
  Future<void> updatePhone(String uid, String? phone) async {
    final p = normalizeStaffPhone(phone);
    if (p != null && p.length > kStaffPhoneMax) {
      throw const StaffException(
        'Телефон — не длиннее $kStaffPhoneMax знаков.',
      );
    }
    await writeStaffChange(
      _db,
      uid: uid,
      fields: <String, Object?>{'phone': p},
      action: 'update',
      summary: (before) => p == null
          ? 'Стёрт телефон сотрудника «${_nameOf(before)}»'
          : 'Телефон сотрудника «${_nameOf(before)}»: $p',
    );
  }

  /// ФИО и должность ДРУГОГО сотрудника (сверка 09.12.2026, §2 п. 5, §3) —
  /// правкой с журналом тем же писателем, что телефон и роль
  /// ([writeStaffChange]: `change_id` + запись `audit` одним пакетом,
  /// `updated_by`/`updated_at`). Правила пускают `full_name` и `position`
  /// чужого профиля главной веткой (владелец платформы; супер-админ своей
  /// клиники — кроме профиля владельца) и веткой `staff.manage` (`mgrUpdOk`:
  /// цель не супер и не владелец). Ключей прав здесь нет — пар «было/стало»
  /// правила не требуют, но журнал пишет и их.
  ///
  /// Пишутся ТОЛЬКО изменённые ключи ([staffNameFields]); ничего не
  /// изменилось — не пишет ничего и возвращает `false`. Пустая должность —
  /// стереть. Имя поменялось — следом зеркало `specialists` (список
  /// исполнителей кассы), как при заведении; профиль владельца платформы в
  /// зеркало не пишется (см. [_syncSpecialistsMirror]).
  Future<bool> updateNameAndPosition(
    String uid, {
    required String fullName,
    String? position,
  }) async {
    final problem = staffNameProblem(fullName, position);
    if (problem != null) throw StaffException(problem);
    final name = fullName.trim();
    var nameChanged = false;
    var platformTarget = false;
    final written = await writeStaffChange(
      _db,
      uid: uid,
      action: 'update',
      fieldsFrom: (before) {
        final f = staffNameFields(before, fullName: name, position: position);
        nameChanged = f?.containsKey('full_name') ?? false;
        platformTarget = before['is_platform_admin'] == true;
        return f;
      },
      summary: (before) {
        final pos = normalizeStaffPosition(position);
        return 'ФИО и должность сотрудника «${_nameOf(before)}»: '
            '«$name», ${pos == null ? 'должность не указана' : '«$pos»'}';
      },
    );
    if (written && nameChanged && !platformTarget) {
      await _mirrorSpecialist(uid, fullName: name);
    }
    return written;
  }

  /// История входов сотрудника [s] — последние [kLoginHistoryLimit], новые
  /// сверху (ТЗ 5.7). Фильтр клиники обязателен: правило чтения
  /// администратора — `sameClinic()`, и запрос без него получил бы отказ
  /// (ТЗ 4.3). Индекс `login_events (clinic_id ↑, uid ↑, at ↓)`.
  Future<List<LoginEvent>> loginHistory(StaffMember s) async {
    final snap = await _db
        .collection('login_events')
        .where('clinic_id', isEqualTo: s.clinicId)
        .where('uid', isEqualTo: s.uid)
        .orderBy('at', descending: true)
        .limit(kLoginHistoryLimit)
        .get();
    return <LoginEvent>[
      for (final d in snap.docs) LoginEvent.fromMap(d.id, d.data()),
    ];
  }

  /// `login_events` для СВОИХ записей — отдельным геттером: сторож фильтра
  /// клиники (test/clinic_query_guard_test.dart) держит этот запрос в
  /// исключениях по имени, и другой запрос к коллекции им не прикроется.
  CollectionReference<Map<String, dynamic>> get _ownLoginEvents =>
      _db.collection('login_events');

  /// СВОЯ история входов [uid] («Моя подпись»; проверка V0 владельца, ТЗ
  /// раздел 6) — последние [kLoginHistoryLimit], новые сверху. Правило
  /// чтения «свои записи» фильтра клиники не требует: свои входы видны и
  /// владельцу платформы, открывшему чужую клинику. Индекс
  /// `login_events (uid ↑, at ↓)`.
  Future<List<LoginEvent>> myLoginHistory(String uid) async {
    final snap = await _ownLoginEvents
        .where('uid', isEqualTo: uid)
        .orderBy('at', descending: true)
        .limit(kLoginHistoryLimit)
        .get();
    return <LoginEvent>[
      for (final d in snap.docs) LoginEvent.fromMap(d.id, d.data()),
    ];
  }

  /// Меняет роль сотрудника (пересчитывает права и супер-флаг). Только
  /// супер-админ или владелец платформы; роль «Супер-админ» (флаг
  /// `is_superuser`) ставит только владелец платформы — супер клиники её
  /// не назначает никому (правила `staff`, решение владельца 07.12.2026).
  /// Понизить другого супера супер клиники может.
  Future<void> updateRole(String uid, String role) =>
      updateRoles(uid, roleRefsForCatalogRole(role));

  /// Назначает роли [roles] (фаза 5д, ТЗ 5.8): до [kRoleIdsMax], первая —
  /// подпись `role`; права — объединение ролей; `role_ids` — тем же
  /// пакетом с журналом ([roleAssignmentFields]). [reason] — причина, если
  /// окно предупредило о конфликте прав (пишется в запись журнала).
  ///
  /// Управляющий клиникой (не супер, не владелец) — этой же записью: его
  /// пределы проверяют правила (ветка `staff.manage`), а экран заранее не
  /// предлагает ролей, которые они не пропустят.
  Future<void> updateRoles(
    String uid,
    List<RoleRef> roles, {
    String? reason,
  }) async {
    if (roles.length > kRoleIdsMax) {
      throw const StaffException('Не больше $kRoleIdsMax ролей.');
    }
    final label = roles.isEmpty ? '' : roles.first.label;
    final names = roles.isEmpty
        ? 'без роли'
        : roles.map((r) => r.label).join(', ');
    final written = await writeStaffChange(
      _db,
      uid: uid,
      fieldsFrom: (before) => roleAssignmentFields(
        roles,
        hadRoleIds: before.containsKey('role_ids'),
        hadSuperFlag: before.containsKey('is_superuser'),
      ),
      action: 'role_change',
      summary: (before) {
        final was = before['role']?.toString() ?? '';
        return 'Роль сотрудника «${_nameOf(before)}»: '
            '«${was.isEmpty ? 'без роли' : was}» → «$names»';
      },
      reason: reason,
    );
    if (written) await _mirrorSpecialist(uid, role: label);
  }

  /// «Привести к роли» (ТЗ 5.3): права ОДНОГО сотрудника — ровно
  /// объединение его ролей [permissions]; индивидуальные отличия снимаются.
  /// С причиной в журнале.
  Future<void> resetToRoles(
    String uid,
    List<String> permissions, {
    required String reason,
  }) async {
    final why = reason.trim();
    if (why.length < kBlockReasonMin || why.length > kBlockReasonMax) {
      throw const StaffException(
        'Причина — от $kBlockReasonMin до $kBlockReasonMax знаков.',
      );
    }
    await writeStaffChange(
      _db,
      uid: uid,
      fields: <String, Object?>{'permissions': permissions},
      action: 'rights_reset',
      summary: (before) =>
          'Права сотрудника «${_nameOf(before)}» приведены к ролям',
      reason: why,
    );
  }

  /// Разносит правку роли клиники [roleId] носителям [holders] (ТЗ 5.8):
  /// по ОДНОЙ паре «профиль + журнал» на пакет, у каждой записи журнала
  /// `role_change_id` = [roleChangeId]. Индивидуальные «+» и «−» носителя
  /// сохраняются ([propagatedPermissions]); права остальных его ролей берутся
  /// из [clinicRoles].
  ///
  /// [managerPermissions] — права управляющего (не супер и не владелец):
  /// носителю, чью правку правила ему не пропустят
  /// ([managerRightsViolations]), запись не отправляется — он в
  /// [RolePropagation.skipped] (их разносит супер-админ). Свой профиль
  /// автора правки — тоже в [RolePropagation.skipped]: себе права не меняет
  /// никто (правила 5а).
  ///
  /// Сбой одного носителя не останавливает остальных: он в
  /// [RolePropagation.failed], и экран честно говорит «у N сотрудников права
  /// ещё по прежней версии роли — Продолжить».
  Future<RolePropagation> propagateRole({
    required String roleId,
    required String roleName,
    required String roleChangeId,
    required Set<String> oldPermissions,
    required Set<String> newPermissions,
    required List<StaffMember> holders,
    required List<ClinicRole> clinicRoles,
    Set<String>? managerPermissions,
  }) async {
    final done = <String>[];
    final skipped = <String>[];
    final failed = <String>[];
    final me = _auth.currentUser?.uid;
    for (final h in holders) {
      var skip = false;
      try {
        await writeStaffChange(
          _db,
          uid: h.uid,
          action: 'role_propagate',
          roleChangeId: roleChangeId,
          summary: (before) =>
              'Права сотрудника «${_nameOf(before)}» — по новой версии роли '
              '«$roleName»',
          fieldsFrom: (before) {
            final next = propagationFieldsFor(
              before,
              roleId: roleId,
              oldPermissions: oldPermissions,
              newPermissions: newPermissions,
              clinicRoles: clinicRoles,
            );
            if (next == null) return null;
            // Свои права не меняет никто (правила 5а: запрет «себе») — свой
            // профиль разносит другой администратор. Без этой отсечки
            // управляющий, сам носящий роль, получал бы отказ (сведение 5д).
            if (h.uid == me) {
              skip = true;
              return null;
            }
            if (managerPermissions != null &&
                managerRightsViolations(
                  _permsOf(before),
                  next['permissions']! as List<String>,
                  managerPermissions,
                ).isNotEmpty) {
              skip = true;
              return null;
            }
            return next;
          },
        );
        if (skip) {
          skipped.add(h.uid);
        } else {
          // Записано или писать было нечего (уже по новой версии) — носитель
          // разнесён.
          done.add(h.uid);
        }
      } catch (e) {
        failed.add(h.uid);
        await reportError(e, module: 'staff', operation: 'role_propagate');
      }
    }
    return RolePropagation(done: done, skipped: skipped, failed: failed);
  }

  static List<String> _permsOf(Map<String, dynamic> d) =>
      d['permissions'] is List
      ? (d['permissions'] as List).map((e) => e.toString()).toList()
      : const <String>[];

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
    await writeStaffChange(
      _db,
      uid: uid,
      // null — поле удаляется («ставка не задана»).
      fields: <String, Object?>{'salary_percent': percent},
      action: 'update',
      summary: (before) => percent == null
          ? 'Снята ставка процента — «${_nameOf(before)}»'
          : 'Ставка процента «${_nameOf(before)}»: $percent%',
    );
  }

  /// [reason] — причина, если окно предупредило о конфликте прав (ТЗ 5.8):
  /// пишется в запись журнала.
  Future<void> updatePermissions(
    String uid,
    List<String> permissions, {
    String? reason,
  }) async {
    await writeStaffChange(
      _db,
      uid: uid,
      fields: <String, Object?>{'permissions': permissions},
      reason: reason,
      action: 'update',
      summary: (before) {
        final was = before['permissions'] is List
            ? (before['permissions'] as List).map((e) => '$e').toSet()
            : <String>{};
        final now = permissions.toSet();
        final added = now.difference(was).length;
        final removed = was.difference(now).length;
        return 'Права сотрудника «${_nameOf(before)}»: добавлено $added, '
            'снято $removed';
      },
    );
  }

  /// Временные права сотрудника [uid] (фаза 5е, ТЗ 4.6, 5.9): выдать или
  /// продлить [grant] (код → срок), снять [revoke]. Одна запись: карта
  /// `temp_until` ЦЕЛИКОМ (`tempMapToWrite`: истёкшие ключи выброшены, путь
  /// с точкой не используется — `temp_until.payments.create` Firestore понял
  /// бы как вложенный), отметка правки и журнал с парой «было/стало» карты
  /// — пакетом ([writeStaffChange]); правила принимают её только своей
  /// узкой веткой (ключи — карта, `change_id`, `updated_*`).
  ///
  /// Карта считается по профилю, прочитанному В ТРАНЗАКЦИИ: «было» в журнале
  /// обязано совпасть с картой в базе (`tempAudited`). Ничего не меняется
  /// (та же карта; карты не было и писать нечего) — не пишет ничего и
  /// возвращает `false`. Без связи транзакция не идёт — ошибка словами,
  /// ничего не записано.
  ///
  /// [now] — «сейчас» для отсева истёкших (по умолчанию серверное, если
  /// известно, — `tempNow`).
  Future<bool> updateTempRights(
    String uid, {
    Map<String, DateTime> grant = const <String, DateTime>{},
    Set<String> revoke = const <String>{},
    DateTime? now,
    String Function(String code) label = _codeAsIs,
  }) => writeStaffChange(
    _db,
    uid: uid,
    action: 'temp_rights',
    summary: (before) => tempRightsSummary(
      _nameOf(before),
      grant: grant,
      revoke: revoke,
      before: before['temp_until'],
      label: label,
    ),
    fieldsFrom: (before) =>
        tempRightsFields(before, grant: grant, revoke: revoke, now: now),
  );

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
      // Журнал клиники СОТРУДНИКА (своей), а не той, что открыта у
      // владельца платформы (ТЗ 5.10).
      clinicId: ClinicScope.homeClinic ?? ClinicScope.current,
    );
    // Фаза 5в: факсимиле — и в staff_media, его читает лаборант своей
    // клиники. До приёмки 5в — в ОБА места (ТЗ раздел 6, откат 5в): старый
    // клиент берёт подпись только из профиля. Клиника — СВОЕГО профиля
    // (правило сверяет), а не открытая у владельца платформы.
    if (signaturePng != null) {
      final home = ClinicScope.homeClinic ?? ClinicScope.current ?? '';
      await _media.setOwnSignature(clinicId: home, signaturePng: png);
    }
  }

  /// Закрывает доступ сотруднику — блокировка или деактивация, с причиной
  /// (фаза 5б, ТЗ 5.6). Auth-аккаунт при этом не удаляется (для этого нужен
  /// Admin SDK). Граница — правила (`staffOk`): отключённому они отказывают
  /// на каждом запросе. Клиент вторит: вход не пускает (`signInRefusal`), а
  /// открытая вкладка выходит сама за секунды — по подписке на свой профиль
  /// (`ownStaffProvider`).
  ///
  /// Одна запись: `disabled`, вид, `blocked_*` и журнал (с причиной) —
  /// одним пакетом. Кто блокирует — из подписки на СВОЙ профиль
  /// ([AuditSession]): правила сверяют ФИО и супер-флаг с ним.
  Future<void> block(
    String uid, {
    required StaffDisableKind kind,
    required String reason,
  }) async {
    final why = reason.trim();
    if (why.length < kBlockReasonMin || why.length > kBlockReasonMax) {
      throw const StaffException(
        'Причина — от $kBlockReasonMin до $kBlockReasonMax знаков.',
      );
    }
    final me = _auth.currentUser?.uid;
    final written = await writeStaffChange(
      _db,
      uid: uid,
      fields: staffBlockFields(
        kind: kind,
        reason: why,
        actorUid: me,
        actorName: AuditSession.authorUid == me ? AuditSession.authorName : '',
        actorIsSuperuser:
            AuditSession.authorUid == me && AuditSession.authorIsSuperuser,
      ),
      action: kind == StaffDisableKind.blocked ? 'block' : 'deactivate',
      summary: (before) => '${kind.noun}: «${_nameOf(before)}»',
      reason: why,
    );
    // Уволенный исчезает и из списка исполнителей: записать на него услугу
    // после отзыва доступа нельзя. Отдельной записью ПОСЛЕ пакета (ТЗ 5.6).
    if (written) await _mirrorSpecialist(uid, disabled: true);
  }

  /// Возвращает доступ — с причиной в записи журнала (правила требуют её
  /// при `disabled: true → false`). Поля `blocked_*` не трогаются: они
  /// остаются «последней блокировкой», история — в журнале.
  ///
  /// С 5г — и со свежей меткой «сеансы до этого момента недействительны»
  /// (правило `unblockMarkOk` без неё разблокировку не примет): учётная
  /// запись входа при блокировке жива, и без метки ожили бы и прежний вход,
  /// и вход, сделанный ВО ВРЕМЯ блокировки. Метка — `iat` своего свежего
  /// токена ([freshSessionMarkSec]); без связи — отказ словами, ничего не
  /// записано.
  Future<void> unblock(String uid, {required String reason}) async {
    final why = reason.trim();
    if (why.length < kBlockReasonMin || why.length > kBlockReasonMax) {
      throw const StaffException(
        'Причина — от $kBlockReasonMin до $kBlockReasonMax знаков.',
      );
    }
    final me = _auth.currentUser;
    final iat = await freshSessionMarkSec(me);
    final written = await writeStaffChange(
      _db,
      uid: uid,
      fields: const <String, Object?>{'disabled': false},
      fieldsOf: (before) => sessionMarkFields(
        iat: iat,
        before: before,
        actorUid: me?.uid,
        mustChange: true,
      ),
      action: 'unblock',
      summary: (before) =>
          'Доступ восстановлен: «${_nameOf(before)}»; $kUnblockAuditTail',
      reason: why,
    );
    if (written) await _mirrorSpecialist(uid, disabled: false);
  }

  /// «Завершить все сеансы» сотрудника [uid] (фаза 5г, ТЗ 4.4, 5.7) —
  /// администратор на карточке. Одна запись: метка = `iat` своего свежего
  /// токена (серверное время), кто поставил, журнал — пакетом
  /// ([writeStaffChange]). После неё правила отказывают каждому входу
  /// сотрудника, сделанному не позже метки; открытая вкладка сотрудника на
  /// связи выходит сама по подписке на свой профиль.
  Future<void> endSessionsOf(String uid) async {
    final me = _auth.currentUser;
    final iat = await freshSessionMarkSec(me);
    await writeStaffChange(
      _db,
      uid: uid,
      fields: const <String, Object?>{},
      fieldsOf: (before) =>
          sessionMarkFields(iat: iat, before: before, actorUid: me?.uid),
      action: 'sessions_end',
      summary: (before) =>
          'Завершены все сеансы сотрудника «${_nameOf(before)}»',
    );
  }

  /// «Выйти на всех устройствах, включая это» (фаза 5г, ТЗ 4.4, 5.7) —
  /// СВОЯ метка, своей узкой веткой правил (ключи метки, `change_id`,
  /// `updated_*`; журнал о себе — в журнал своей клиники). Своя метка не
  /// может оставить в живых «только этот» вход: вход, сделанный позже на
  /// другом компьютере, пережил бы её. Поэтому — и этот тоже.
  Future<void> endMySessions() async {
    final me = _auth.currentUser;
    if (me == null) throw const StaffException('Не выполнен вход.');
    final iat = await freshSessionMarkSec(me);
    await writeStaffChange(
      _db,
      uid: me.uid,
      fields: const <String, Object?>{},
      fieldsOf: (before) =>
          sessionMarkFields(iat: iat, before: before, actorUid: me.uid),
      action: 'sessions_end',
      summary: (before) =>
          'Выход на всех устройствах: «${_nameOf(before)}» завершил все свои '
          'сеансы',
    );
  }

  /// Входы клиники [clinicId] из истории — для окна «Срок сеанса» в
  /// «Клиниках» (ТЗ 5.7: «по истории входов: K»). Последние [limit], новые
  /// сверху; индекс `login_events (clinic_id ↑, at ↓)`.
  Future<List<LoginEvent>> clinicLoginHistory(
    String clinicId, {
    int limit = kClinicLoginScanLimit,
  }) async {
    final snap = await _db
        .collection('login_events')
        .where('clinic_id', isEqualTo: clinicId)
        .orderBy('at', descending: true)
        .limit(limit)
        .get();
    return <LoginEvent>[
      for (final d in snap.docs) LoginEvent.fromMap(d.id, d.data()),
    ];
  }

  /// ФИО (или email) сотрудника из профиля — для строки журнала.
  static String _nameOf(Map<String, dynamic> d) {
    final n = d['full_name']?.toString().trim() ?? '';
    if (n.isNotEmpty) return n;
    return d['email']?.toString().trim() ?? '';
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

/// Предел телефона — то же число, что в правилах (`staffPhoneOk`).
const int kStaffPhoneMax = 40;

/// Телефон для записи: обрезанные пробелы; пусто — `null` (поле не пишется
/// при создании и стирается при правке).
String? normalizeStaffPhone(String? phone) {
  final t = phone?.trim() ?? '';
  return t.isEmpty ? null : t;
}

/// Пределы ФИО и должности в окне администратора. Правила длину этих полей
/// не проверяют (ни в своей ветке «подпись и должность», ни в чужой правке);
/// предел — клиентский, чтобы в шапку бланка и журнал не легла простыня.
const int kStaffNameMax = 120;
const int kStaffPositionMax = 120;

/// Должность для записи: обрезанные пробелы; пусто — `null` (стереть), как
/// в своей ветке «Моя подпись» (`setOwnSignature`).
String? normalizeStaffPosition(String? position) {
  final t = position?.trim() ?? '';
  return t.isEmpty ? null : t;
}

/// Что не так с ФИО и должностью — словами, или `null`. ФИО обязательно:
/// пустое имя стёрло бы подпись сотрудника в журнале, на бланках и в списке
/// исполнителей кассы.
String? staffNameProblem(String fullName, String? position) {
  final name = fullName.trim();
  if (name.isEmpty) return 'Укажите ФИО сотрудника.';
  if (name.length > kStaffNameMax) {
    return 'ФИО — не длиннее $kStaffNameMax знаков.';
  }
  final pos = normalizeStaffPosition(position);
  if (pos != null && pos.length > kStaffPositionMax) {
    return 'Должность — не длиннее $kStaffPositionMax знаков.';
  }
  return null;
}

/// Поля правки ФИО и должности по профилю [before] — только изменённые
/// ключи, или `null`, если писать нечего. ФИО — обрезанное; должность
/// пустая — `null` (поле удаляется), но только если в профиле она есть
/// (иначе удаление несуществующего ключа было бы пустой записью с журналом).
Map<String, Object?>? staffNameFields(
  Map<String, dynamic> before, {
  required String fullName,
  String? position,
}) {
  final name = fullName.trim();
  final pos = normalizeStaffPosition(position);
  final out = <String, Object?>{};
  if ((before['full_name']?.toString() ?? '') != name) out['full_name'] = name;
  final had = before['position'];
  if (pos == null) {
    if (had != null) out['position'] = null;
  } else if (had?.toString() != pos) {
    out['position'] = pos;
  }
  return out.isEmpty ? null : out;
}

/// Новые поля носителя роли [roleId] при её правке или `null` — писать
/// нечего (ТЗ 5.8). Чистая функция — по профилю [before], прочитанному в
/// транзакции разноса.
Map<String, Object?>? propagationFieldsFor(
  Map<String, dynamic> before, {
  required String roleId,
  required Set<String> oldPermissions,
  required Set<String> newPermissions,
  required List<ClinicRole> clinicRoles,
}) {
  final ids = before['role_ids'] is List
      ? (before['role_ids'] as List).map((e) => e.toString()).toList()
      : const <String>[];
  if (!ids.contains(roleId)) return null;
  // Устаревший role_ids (ревью 5д): роль сменили прежним клиентом, ключ
  // остался от снятой роли. Разнос выдал бы права по ней — пропускаем;
  // плитка такого сотрудника просит назначить роль заново.
  if (roleIdsStale(before['role']?.toString() ?? '', ids)) return null;
  // Супер-админу права даёт флаг, а не список: разносить нечего.
  if (before['is_superuser'] == true) return null;
  final others = <String>{
    for (final id in ids)
      if (id != roleId) ...?resolveRoleId(id, clinicRoles)?.permissions,
  };
  final perms = before['permissions'] is List
      ? (before['permissions'] as List).map((e) => e.toString()).toList()
      : const <String>[];
  final next = propagatedPermissions(
    perms: perms,
    others: others,
    oldRole: oldPermissions,
    newRole: newPermissions,
  );
  if (next == null) return null;
  return <String, Object?>{'permissions': next};
}

/// Итог разноса правки роли: uid носителей — разнесено, пропущено (правку
/// делает супер-админ), не удалось.
class RolePropagation {
  const RolePropagation({
    required this.done,
    required this.skipped,
    required this.failed,
  });

  final List<String> done;
  final List<String> skipped;
  final List<String> failed;

  /// Сколько носителей ещё по прежней версии роли.
  int get pending => skipped.length + failed.length;
}

/// Поля записи временных прав по профилю [before] — `{'temp_until': карта}`
/// или `null`, если писать нечего (карта та же; карты не было и новая
/// пустая — правило «карта изменилась» такую запись и не примет). Нарушение
/// пределов правил — [StaffException] словами до записи.
Map<String, Object?>? tempRightsFields(
  Map<String, dynamic> before, {
  required Map<String, DateTime> grant,
  required Set<String> revoke,
  DateTime? now,
}) {
  final at = now ?? tempNow();
  final current = before['temp_until'];
  final next = tempMapToWrite(
    current: current,
    grant: grant,
    revoke: revoke,
    now: at,
  );
  final problem = tempGrantProblem(grant: grant, mapAfter: next, now: at);
  if (problem != null) throw StaffException(problem);
  final was = current is Map ? current : const <String, Object>{};
  if (auditValuesEqual(was, next)) return null;
  return <String, Object?>{'temp_until': next};
}

/// Строка журнала о временных правах сотрудника [name].
///
/// [before] — карта `temp_until` профиля ДО записи (как её прочёл
/// писатель): код, который в ней уже был, — «продлено» (срок изменён),
/// которого не было — «выдано». Так строка списка журнала говорит то же,
/// что раскрытие изменений («выданы… / срок изменён…»).
///
/// [label] — подпись кода (`kPermissionLabels` живёт в слое экрана, его
/// передаёт окно); по умолчанию — сам код.
String tempRightsSummary(
  String name, {
  required Map<String, DateTime> grant,
  required Set<String> revoke,
  Object? before,
  String Function(String code) label = _codeAsIs,
}) {
  final had = before is Map ? before : const <String, Object>{};
  String item(MapEntry<String, DateTime> e) =>
      '${label(e.key)} до ${formatTempUntil(e.value)}';
  final granted = [
    for (final e in grant.entries)
      if (!had.containsKey(e.key)) item(e),
  ];
  final extended = [
    for (final e in grant.entries)
      if (had.containsKey(e.key)) item(e),
  ];
  final parts = <String>[
    if (granted.isNotEmpty) 'выдано ${granted.join(', ')}',
    if (extended.isNotEmpty) 'продлено ${extended.join(', ')}',
    if (revoke.isNotEmpty) 'снято ${revoke.map(label).join(', ')}',
  ];
  final head = 'Временные права «$name»';
  if (parts.isEmpty) return '$head: истёкшие убраны';
  return '$head: ${parts.join('; ')}';
}

String _codeAsIs(String code) => code;

/// Понятная пользователю ошибка управления персоналом (RU-текст в [message]).
class StaffException implements Exception {
  const StaffException(this.message);
  final String message;
  @override
  String toString() => message;
}
