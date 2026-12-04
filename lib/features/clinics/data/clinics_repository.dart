import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/role_catalog.dart';
import '../../../firebase_options.dart';
import '../../audit/data/audit_repository.dart';
import '../../staff/data/staff_repository.dart' show writeSpecialistMirror;
import '../domain/clinic.dart';

final clinicsRepositoryProvider = Provider<ClinicsRepository>(
  (ref) => ClinicsRepository(FirebaseFirestore.instance, FirebaseAuth.instance),
);

/// Реестр ВСЕХ клиник (виден только платформенному администратору — гейт в
/// firestore.rules и в UI). keep-alive (top-level, НЕ autoDispose): список
/// клиник меняется редко, перечитываем через `ref.invalidate(clinicsProvider)`.
final clinicsProvider = FutureProvider<List<Clinic>>(
  (ref) => ref.watch(clinicsRepositoryProvider).list(),
);

/// Клиника ТЕКУЩЕЙ сессии (`clinics/{ClinicScope.current}`) — по ней app_shell
/// показывает название + специальность в сайдбаре и фильтрует пункты меню по
/// включённым модулям. `null`, пока не выполнен вход / клиника не назначена.
///
/// Точечное чтение документа (НЕ query) — правила Firestore разрешают любому
/// вошедшему сотруднику читать документ СВОЕЙ клиники, даже приостановленной
/// (staffOk), тогда как листинг реестра доступен только платформенному
/// админу.
///
/// ЖИВАЯ ПОДПИСКА, а не разовое чтение: владелец платформы приостанавливает
/// клинику, выключает модуль или продлевает оплату — и это должно дойти до
/// уже открытых сессий сразу, а не при следующем входе. Иначе приостановленная
/// клиника работала бы до конца дня, а только что включённый модуль не
/// появлялся бы до перезахода.
///
/// keep-alive: пересоздаётся через `ref.invalidate(currentClinicProvider)`
/// при входе, выходе и смене клиники (ClinicScope.current меняется).
final currentClinicProvider = StreamProvider<Clinic?>((ref) {
  final id = ClinicScope.current;
  if (id == null) return Stream<Clinic?>.value(null);
  return FirebaseFirestore.instance
      .collection('clinics')
      .doc(id)
      .snapshots()
      .map((doc) {
        final data = doc.data();
        // Нет документа (или офлайн с пустым кэшем) — «клиника неизвестна»:
        // меню и модули без фильтра, как до появления реестра. Защита при
        // этом не слабеет — её держат правила.
        if (!doc.exists || data == null) return null;
        return Clinic.fromMap(<String, dynamic>{...data, 'id': doc.id});
      });
});

/// Управление реестром клиник в **Firestore** (коллекция `clinics`) и
/// провижининг первого администратора каждой клиники.
///
/// ВАЖНО: коллекция `clinics` — это РЕЕСТР арендаторов, а не операционные данные
/// клиники, поэтому она НЕ фильтруется по `clinic_id` (её читает/пишет только
/// платформенный администратор; правила Firestore это гейтят). Изоляция
/// `clinic_id` применяется ко всем ОСТАЛЬНЫМ коллекциям, но не к самому реестру.
///
/// Заведение первого админа клиники повторяет приём из [StaffRepository]: чтобы
/// создать чужой Auth-аккаунт, не разлогинив платформенного администратора,
/// используется ВТОРИЧНОЕ Firebase-приложение (`clinicProvisioner`). Профиль
/// `staff/{uid}` пишется уже из ОСНОВНОЙ сессии.
///
/// ЖУРНАЛ — КЛИНИКИ, О КОТОРОЙ ЗАПИСЬ. Каждое `logAudit` здесь передаёт
/// `clinicId` целевой клиники. Без него запись брала клинику ТЕКУЩЕЙ сессии
/// владельца: переключившись в клинику C и продлив оплату клинике B, он
/// оставлял «Оплата клиники «B»: …», «Клиника «B» приостановлена», ФИО и
/// email её администратора в журнале C — их читал директор чужой клиники, а
/// в журнале самой B следа не было. Сторож — test/clinic_modules_test.dart.
class ClinicsRepository {
  ClinicsRepository(this._db, this._auth);

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;

  CollectionReference<Map<String, dynamic>> get _clinics =>
      _db.collection('clinics');

  CollectionReference<Map<String, dynamic>> get _staff =>
      _db.collection('staff');

  /// Все клиники, свежие сверху. Сортируем на КЛИЕНТЕ (а не `orderBy`), т.к.
  /// клиника по умолчанию (`default`, заведённая при миграции) может не иметь
  /// поля `created_at` — иначе она выпала бы из выборки.
  Future<List<Clinic>> list() async {
    final snap = await _clinics.get();
    final items = snap.docs
        .map((d) => Clinic.fromMap({...d.data(), 'id': d.id}))
        .toList();
    items.sort((a, b) {
      final ax = a.createdAt;
      final bx = b.createdAt;
      if (ax == null && bx == null) return 0;
      if (ax == null) return 1; // без даты — в конец
      if (bx == null) return -1;
      return bx.compareTo(ax); // свежие сверху
    });
    return items;
  }

  /// Создаёт клинику (doc auto-id) и возвращает её id (он же будущий
  /// `clinic_id` данных этой клиники). Штампует `created_by`/`created_at`.
  ///
  /// [type] — ключ профиля из `kClinicTypes`; вместе с ним сохраняются
  /// подзаголовок специальности и ШАБЛОН включённых модулей этого профиля
  /// (дальше модули можно точечно менять через [setModules]). `modules_v`
  /// пишется сразу: без него список прочитали бы как старый и включили бы
  /// поверх шаблона все модули версии 2 — глазная клиника получила бы
  /// гепатологию.
  Future<String> create({required String name, required String type}) async {
    final normName = name.trim();
    final typeInfo = clinicTypeFor(type);
    final ref = await _clinics.add(<String, dynamic>{
      'name': normName,
      'type': typeInfo.key,
      'subtitle': typeInfo.subtitle,
      ..._modulesFields(typeInfo.modules, null),
      'active': true,
      'created_at': FieldValue.serverTimestamp(),
      'created_by': _auth.currentUser?.uid,
    });
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: ref.id,
      action: 'create',
      summary: 'Создана клиника «$normName» (${typeInfo.label})',
      // Журнал той клиники, о которой запись, — см. описание класса.
      clinicId: ref.id,
    );
    return ref.id;
  }

  /// Переименовывает клинику и/или меняет её профиль (тип).
  ///
  /// При СМЕНЕ типа подзаголовок и модули сбрасываются на шаблон нового
  /// профиля (UI предупреждает об этом через confirmDialog). Если переданный
  /// [type] совпадает с текущим — подзаголовок/модули НЕ трогаем (ручные
  /// настройки модулей сохраняются).
  /// [address], [phone], [licenseNo] — реквизиты для шапки печатных бланков.
  /// Пустая строка означает «очистить поле» (в Firestore пишется `null`), а
  /// `null` — «не трогать».
  Future<void> updateClinic(
    String id, {
    String? name,
    String? type,
    String? address,
    String? phone,
    String? licenseNo,
    String? stampPng,
  }) async {
    final data = <String, dynamic>{
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    };
    final changes = <String, dynamic>{};
    final parts = <String>[];

    final normName = name?.trim();
    if (normName != null && normName.isNotEmpty) {
      data['name'] = normName;
      changes['name'] = normName;
      parts.add('название: «$normName»');
    }

    // Реквизиты бланка: пустая строка = очистить, null = не трогать.
    //
    // Сравниваем с текущим значением в документе: без этого КАЖДОЕ сохранение
    // формы (она всегда передаёт содержимое полей, в т.ч. пустое) писало бы в
    // аудит ложное «адрес: очищен» и плодило пустые записи об изменении.
    // Штамп меняется отдельной веткой: сравнивать base64-картинку с прежним
    // значением бессмысленно, а логировать её содержимое в аудит — тем более.
    if (stampPng != null) {
      final v = stampPng.trim();
      data['stamp_png'] = v.isEmpty ? null : v;
      changes['stamp_png'] = v.isEmpty ? 'очищен' : 'обновлён';
      parts.add(v.isEmpty ? 'штамп: очищен' : 'штамп: обновлён');
    }

    if (address != null || phone != null || licenseNo != null) {
      final current = (await _clinics.doc(id).get()).data() ?? const {};
      void putRequisite(String field, String? raw, String label) {
        if (raw == null) return;
        final v = raw.trim();
        final next = v.isEmpty ? null : v;
        final was = current[field]?.toString().trim();
        if (next == (was == null || was.isEmpty ? null : was)) return;
        data[field] = next;
        changes[field] = next;
        parts.add(next == null ? '$label: очищен' : '$label: «$next»');
      }

      putRequisite('address', address, 'адрес');
      putRequisite('phone', phone, 'телефон');
      putRequisite('license_no', licenseNo, 'лицензия');
    }

    if (type != null) {
      // Читаем текущий тип, чтобы сбрасывать шаблон ТОЛЬКО при реальной смене
      // (иначе повторное сохранение затёрло бы ручную настройку модулей).
      final snap = await _clinics.doc(id).get();
      final oldKey = clinicTypeFor(snap.data()?['type']?.toString()).key;
      final typeInfo = clinicTypeFor(type);
      if (typeInfo.key != oldKey) {
        final fields = _modulesFields(typeInfo.modules, snap.data());
        data['type'] = typeInfo.key;
        data['subtitle'] = typeInfo.subtitle;
        data.addAll(fields);
        changes['type'] = typeInfo.key;
        changes['modules'] = fields['modules'];
        parts.add('тип: ${typeInfo.label} (модули сброшены на шаблон)');
      }
    }

    if (changes.isEmpty) return; // Нечего менять — не пишем пустой update.
    await _clinics.doc(id).update(data);
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: id,
      action: 'update',
      summary: 'Изменена клиника — ${parts.join('; ')}',
      changes: changes,
      clinicId: id,
    );
  }

  /// Точечно включает/выключает модули клиники (тумблеры экрана «Клиники»).
  ///
  /// [modules] — выбор владельца (редактор работает по `storedModules`).
  /// Ключи, которых этот клиент не знает, сохраняются из документа — см.
  /// [_modulesFields]. Аудит пишет РАЗНИЦУ («включены …; выключены …»):
  /// полный список из двадцати модулей в журнале не читается.
  ///
  /// Ничего не изменилось — ничего не пишем.
  Future<void> setModules(String id, Set<String> modules) async {
    final snap = await _clinics.doc(id).get();
    final current = snap.data();
    final fields = _modulesFields(modules, current);
    final before = _storedOf(id, current);
    final after = (fields['modules'] as List<String>).toSet();
    final diff = _modulesDiff(before, after);
    if (diff == null) return;
    await _clinics.doc(id).update(<String, dynamic>{
      ...fields,
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: id,
      action: 'update',
      summary: 'Модули клиники${_nameOf(current)}: $diff',
      changes: <String, dynamic>{'modules': fields['modules']},
      clinicId: id,
    );
  }

  /// «Привести к шаблону профиля»: модули клиники становятся шаблоном её
  /// текущего профиля (как при создании). Ключи, неизвестные этому клиенту,
  /// сохраняются — см. [_modulesFields].
  ///
  /// Возвращает `false`, если модули уже совпадают с шаблоном (ничего не
  /// записано).
  Future<bool> applyTemplate(String id) async {
    final snap = await _clinics.doc(id).get();
    final current = snap.data();
    if (!snap.exists || current == null) {
      throw const ClinicException('Клиника не найдена в реестре.');
    }
    final typeInfo = clinicTypeFor(current['type']?.toString());
    final fields = _modulesFields(typeInfo.modules, current);
    final after = (fields['modules'] as List<String>).toSet();
    final diff = _modulesDiff(_storedOf(id, current), after);
    if (diff == null) return false;
    await _clinics.doc(id).update(<String, dynamic>{
      ...fields,
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: id,
      action: 'update',
      summary:
          'Модули клиники${_nameOf(current)} приведены к шаблону '
          '«${typeInfo.label}»: $diff',
      changes: <String, dynamic>{'modules': fields['modules']},
      clinicId: id,
    );
    return true;
  }

  /// «Оплачено по»: [lastPaidDay] — последний оплаченный день ВКЛЮЧИТЕЛЬНО
  /// (так его выбирает владелец), `null` — без ограничения (поле удаляется).
  ///
  /// В документ пишется ИСКЛЮЧАЮЩАЯ граница — начало следующего дня ПО
  /// БИШКЕКУ ([paidBoundaryFor]), Timestamp. Так её сравнивают и правила
  /// (`request.time < paid_until + льготные дни`), и [ClinicAccess.of]:
  /// «оплачено по 30.11» = работает до 01.12 00:00 по Бишкеку. Хранить сам
  /// последний день было бы неоднозначно: правило не знает, до какого часа
  /// этого дня клиника оплачена.
  ///
  /// Раньше граница была полуночью по поясу УСТРОЙСТВА владельца: из
  /// браузера в UTC она уезжала на 06:00 по Бишкеку, и в последний день
  /// льготы правила с утра отклоняли запись, а клиника до полуночи видела
  /// «льготный период». Из [lastPaidDay] берутся только год, месяц и день.
  Future<void> setPaidUntil(String id, DateTime? lastPaidDay) async {
    final boundary = lastPaidDay == null ? null : paidBoundaryFor(lastPaidDay);
    final snap = await _clinics.doc(id).get();
    final current = snap.data();
    final raw = current?['paid_until'];
    final wasBoundary = raw is Timestamp ? raw.toDate() : null;
    // Сравниваем с сырым полем, а не с разобранным: значение, вписанное
    // руками в консоли не тем типом, разбирается в null — и выбор «без
    // ограничения» иначе оставил бы мусор, на котором споткнутся правила.
    final same = boundary == null
        ? raw == null
        : wasBoundary != null && wasBoundary.isAtSameMomentAs(boundary);
    if (same) return;
    await _clinics.doc(id).update(<String, dynamic>{
      'paid_until': boundary == null
          ? FieldValue.delete()
          : Timestamp.fromDate(boundary),
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    // Дата — по Бишкеку, а не `граница - 1 день` в поясе устройства: иначе
    // владелец в UTC записал бы в журнал «по 29.11» вместо «по 30.11».
    String describe(DateTime? b) =>
        b == null ? 'без ограничения' : 'по ${_dmy(lastPaidDayOf(b))}';
    final wasText = raw != null && wasBoundary == null
        ? 'нераспознанное значение'
        : describe(wasBoundary);
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: id,
      action: 'update',
      summary:
          'Оплата клиники${_nameOf(current)}: $wasText → '
          '${describe(boundary)}',
      changes: <String, dynamic>{
        // Последний оплаченный день — по-человечески; граница — в документе.
        'paid_until': lastPaidDay == null ? null : _iso(lastPaidDay),
      },
      clinicId: id,
    );
  }

  /// «Оплата в Регистратуре»: [atRegistration] — регистрация платного приёма
  /// сразу проводит оплату тем же шагом; `false` — приём ждёт оплаты
  /// (через кассу). Пишет `reception_payment` ∈ {`at_registration`,
  /// `cashier`} — других значений правила не примут.
  ///
  /// Ведёт ТОЛЬКО владелец платформы: это решение о том, как клиника
  /// работает с деньгами, а не настройка рабочего места. Ничего не
  /// изменилось — ничего не пишем (журнал не засоряется пустыми записями).
  Future<void> setReceptionPayment(String clinicId, bool atRegistration) async {
    final next = atRegistration
        ? kReceptionPayAtRegistration
        : kReceptionPayCashier;
    final snap = await _clinics.doc(clinicId).get();
    final current = snap.data();
    // Сравниваем с СЫРЫМ полем: отсутствие поля читается как «через кассу»,
    // но явная запись «через кассу» в документ без поля — не пустая правка,
    // а фиксация решения владельца.
    if (current?['reception_payment'] == next) return;
    await _clinics.doc(clinicId).update(<String, dynamic>{
      'reception_payment': next,
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    final was = readReceptionPayment(current?['reception_payment']);
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: clinicId,
      action: 'update',
      summary:
          'Оплата в Регистратуре${_nameOf(current)}: '
          '${receptionPaymentLabel(next)}'
          '${was == next ? '' : ' (было: ${receptionPaymentLabel(was)})'}',
      changes: <String, dynamic>{'reception_payment': next},
      clinicId: clinicId,
    );
  }

  /// «Оплата без подтверждений» как она ЗАПИСАНА: `null` — поля нет (или в
  /// нём не логическое значение), действует умолчание «выключено».
  /// Отдельно от [Clinic] по той же причине, что [readCashFlags]: диалог
  /// владельца обязан сказать «выключено (по умолчанию)», а не просто
  /// «выключено».
  Future<bool?> readReceptionAutoPay(String clinicId) async {
    final raw = (await _clinics.doc(clinicId).get())
        .data()?[kReceptionAutoPayField];
    return raw is bool ? raw : null;
  }

  /// «Оплата без подтверждений» (`reception_auto_pay`): [on] — после
  /// «Зарегистрировать и оплатить» окно «Чек» не открывается, а закрытая
  /// смена кассы с известным остатком последнего пересчёта открывается сама
  /// (см. `Clinic.receptionAutoPay`).
  ///
  /// Ведёт ТОЛЬКО владелец платформы (правила `clinics`: `isPlatform()`):
  /// это решение о том, как клиника работает с деньгами, а не настройка
  /// рабочего места. Сравнение — по ДЕЙСТВУЮЩЕМУ значению (нет поля =
  /// выключено): запись «выключено» в документ без поля ничего не меняет в
  /// работе клиники, и журнал не засоряется строкой «выключено (было:
  /// выключено)».
  ///
  /// Возвращает `false`, если ничего не записано.
  Future<bool> setReceptionAutoPay(String clinicId, bool on) async {
    final snap = await _clinics.doc(clinicId).get();
    final current = snap.data();
    final was = current?[kReceptionAutoPayField] == true;
    if (was == on) return false;
    await _clinics.doc(clinicId).update(<String, dynamic>{
      kReceptionAutoPayField: on,
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: clinicId,
      action: 'update',
      summary: receptionAutoPayAuditSummary(
        current?['name']?.toString(),
        on: on,
        was: was,
      ),
      changes: <String, dynamic>{kReceptionAutoPayField: on},
      clinicId: clinicId,
    );
    return true;
  }

  /// Флаги кассы клиники как они ЗАПИСАНЫ: `null` — поля нет (действует
  /// умолчание: исключение без смены разрешено, платная запись при закрытой
  /// кассе запрещена). Отдельно от [Clinic]: модель сводит «нет поля» к
  /// умолчанию, а диалог владельца обязан сказать, что решение ещё не
  /// принималось.
  Future<CashFlags> readCashFlags(String clinicId) async {
    final data = (await _clinics.doc(clinicId).get()).data();
    return CashFlags.fromMap(data);
  }

  /// Флаги кассы клиники (C6 фазы 1 «Ибн Сина», docs/ibn_sina/PLAN.md §2.4):
  ///  * [overrideAllowed] — `cash_override_allowed`: можно ли проводить
  ///    деньги без открытой смены (с причиной). `false` — исключения нет ни
  ///    у кого, даже у супер-админа клиники;
  ///  * [registerPriced] — `register_priced_when_cash_closed`: можно ли
  ///    записать платный визит «ждёт оплаты», пока касса закрыта (оплата —
  ///    всё равно только при открытой смене).
  ///
  /// `null` — флаг не трогать. Ведёт ТОЛЬКО владелец платформы (правила
  /// `clinicFieldsOk`): это решение о том, как клиника обращается с
  /// деньгами. Пишется только то, что отличается от ЗАПИСАННОГО: явная
  /// запись умолчания в документ без поля — не пустая правка, а фиксация
  /// решения владельца (как у «Оплаты в Регистратуре»).
  ///
  /// Возвращает `false`, если ничего не записано.
  Future<bool> setCashFlags(
    String clinicId, {
    bool? overrideAllowed,
    bool? registerPriced,
  }) async {
    final snap = await _clinics.doc(clinicId).get();
    final current = snap.data();
    final was = CashFlags.fromMap(current);
    final data = <String, dynamic>{};
    final parts = <String>[];
    if (overrideAllowed != null && was.overrideAllowed != overrideAllowed) {
      data[kCashOverrideAllowedField] = overrideAllowed;
      parts.add(
        'деньги без открытой смены — ${cashOverrideWord(overrideAllowed)} '
        '(было: ${was.overrideLabel})',
      );
    }
    if (registerPriced != null && was.registerPriced != registerPriced) {
      data[kRegisterPricedField] = registerPriced;
      parts.add(
        'платная запись при закрытой кассе — '
        '${cashOverrideWord(registerPriced)} (было: ${was.registerPricedLabel})',
      );
    }
    if (data.isEmpty) return false;
    await _clinics.doc(clinicId).update(<String, dynamic>{
      ...data,
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: clinicId,
      action: 'update',
      summary: 'Касса клиники${_nameOf(current)}: ${parts.join('; ')}',
      changes: data,
      clinicId: clinicId,
    );
    return true;
  }

  /// Активирует / приостанавливает клинику (флаг `active`). Данные
  /// сохраняются; у приостановленной клиники сотрудники не работают (правила
  /// закрывают им чтение и запись), владелец платформы — работает.
  /// [name] — только для понятной строки журнала.
  Future<void> setActive(String id, bool active, {String? name}) async {
    await _clinics.doc(id).update(<String, dynamic>{
      'active': active,
      'updated_by': _auth.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    final who = (name == null || name.trim().isEmpty)
        ? ''
        : ' «${name.trim()}»';
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      entityId: id,
      action: 'status_change',
      summary: active
          ? 'Клиника$who снова работает'
          : 'Клиника$who приостановлена: сотрудники не могут работать, '
                'данные сохранены',
      changes: <String, dynamic>{'active': active},
      clinicId: id,
    );
  }

  /// Поля модулей для записи в документ клиники.
  ///
  /// * Ключи этого клиента — в каноническом порядке [kAllModules], вместе с
  ///   обязательными ([kCoreModules]).
  /// * Ключи, которых этот клиент НЕ знает (устаревший `catalog`, модули
  ///   будущих версий), берутся из [current] документа как есть. Раньше они
  ///   отбрасывались, и сохранение тумблеров из закешированной старой сборки
  ///   молча выключило бы модули, о которых она не знает.
  /// * `modules_v` — версия этого клиента, но не ниже уже записанной.
  ///   Понизить её значило бы заставить более новую сборку снова
  ///   «доприбавить» модули своей версии — включить то, что владелец там
  ///   выключил. Чужие ключи при этом сохранены, так что список для неё
  ///   остаётся верным.
  Map<String, dynamic> _modulesFields(
    Set<String> known,
    Map<String, dynamic>? current,
  ) {
    final chosen = <String>{...known, ...kCoreModules};
    final raw = current?['modules'];
    final foreign = <String>{
      if (raw is List)
        for (final e in raw)
          if (!kAllModules.contains(e.toString())) e.toString(),
    };
    final rawV = current?['modules_v'];
    final v = rawV is num ? rawV.toInt() : 0;
    return <String, dynamic>{
      'modules': <String>[...kAllModules.where(chosen.contains), ...foreign],
      'modules_v': v > kModulesSchemaVersion ? v : kModulesSchemaVersion,
      // Метка «состав модулей записан этой сборкой». Правила требуют её при
      // любой смене состава: старая открытая вкладка, не знающая про
      // modules_v, иначе записала бы список без модулей версии 2 — и у
      // клиники молча выключились бы четырнадцать модулей.
      'modules_at': FieldValue.serverTimestamp(),
    };
  }

  /// Модули так, как их читает клиент (приведение старой схемы — в
  /// [Clinic.fromMap]): база для разницы в журнале.
  Set<String> _storedOf(String id, Map<String, dynamic>? data) =>
      Clinic.fromMap(<String, dynamic>{...?data, 'id': id}).storedModules;

  /// «включены — «А», «Б»; выключены — «В»» по известным модулям или `null`,
  /// если состав не изменился.
  String? _modulesDiff(Set<String> before, Set<String> after) {
    String names(Iterable<String> keys) =>
        keys.map((k) => '«${kModuleLabels[k] ?? k}»').join(', ');
    final on = kAllModules.where(
      (k) => after.contains(k) && !before.contains(k),
    );
    final off = kAllModules.where(
      (k) => before.contains(k) && !after.contains(k),
    );
    if (on.isEmpty && off.isEmpty) return null;
    return <String>[
      if (on.isNotEmpty) 'включены — ${names(on)}',
      if (off.isNotEmpty) 'выключены — ${names(off)}',
    ].join('; ');
  }

  /// Название клиники в кавычках с ведущим пробелом — для строки журнала
  /// (пусто, если названия нет).
  String _nameOf(Map<String, dynamic>? data) {
    final n = data?['name']?.toString().trim() ?? '';
    return n.isEmpty ? '' : ' «$n»';
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  static String _dmy(DateTime d) =>
      '${_two(d.day)}.${_two(d.month)}.${d.year.toString().padLeft(4, '0')}';

  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

  /// Заводит ПЕРВОГО администратора клиники [clinicId] — клинического
  /// супер-админа (`is_superuser: true`, `is_platform_admin: false`), чьи данные
  /// ограничены полем `clinic_id: clinicId`.
  ///
  /// Приём — как в [StaffRepository.createStaff]: создаём Auth-аккаунт во
  /// вторичном приложении (`clinicProvisioner`), пишем профиль `staff/{uid}` из
  /// основной сессии платформенного админа, выходим и удаляем вторичное
  /// приложение. Если запись профиля не удалась — ОТКАТываем осиротевший
  /// Auth-аккаунт (иначе email навсегда «занят»: Admin SDK на клиенте нет).
  Future<void> createClinicAdmin({
    required String clinicId,
    required String email,
    required String password,
    required String fullName,
  }) async {
    final normEmail = email.trim();
    final normName = fullName.trim();
    const role = roleSuperadmin;
    final permissions = permissionsForRole(role);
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
          'is_superuser': true,
          'disabled': false,
          'clinic_id': clinicId,
          'is_platform_admin': false,
          'permissions': permissions,
          'created_at': FieldValue.serverTimestamp(),
          'created_by': createdBy,
        });
        // Зеркало `specialists` — как у createStaff, и ПОСЛЕ профиля:
        // правила (фаза 0) пускают зеркало только сотрудника, чей
        // staff/{uid} уже лежит в той же клинике. Раньше первый
        // администратор новой клиники в зеркало не попадал вовсе, и
        // отчёты «по кассирам» называли его «Сотрудник без имени», пока
        // кто-нибудь не открывал «Сотрудники». Сбой зеркала не отменяет
        // администратора — он уходит в журнал ошибок (writeSpecialistMirror).
        await writeSpecialistMirror(
          _db,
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
        throw const ClinicException(
          'Не удалось сохранить профиль администратора клиники. Аккаунт '
          'отменён — повторите попытку.',
        );
      }
      await secondaryAuth.signOut();
      await logAudit(
        module: 'clinics',
        entity: 'staff',
        entityId: uid,
        action: 'create',
        summary: 'Заведён администратор клиники «$normName» ($normEmail)',
        // ФИО и email администратора — в журнал ЕГО клиники, а не той, где
        // сейчас сидит владелец.
        clinicId: clinicId,
      );
    } on FirebaseAuthException catch (e) {
      throw ClinicException(_mapAuthError(e));
    } finally {
      // Чистим вторичное приложение, но НЕ маскируем исходную ошибку/результат.
      try {
        await app.delete();
      } catch (_) {}
    }
  }

  /// Инициализирует (или переиспользует) вторичное Firebase-приложение — чтобы
  /// завести чужой Auth-аккаунт без разлогина текущего платформенного админа.
  Future<FirebaseApp> _secondaryApp() async {
    try {
      return await Firebase.initializeApp(
        name: 'clinicProvisioner',
        options: DefaultFirebaseOptions.currentPlatform,
      );
    } on FirebaseException catch (e) {
      // Предыдущее приложение не удалилось — переиспользуем его.
      if (e.code == 'duplicate-app') return Firebase.app('clinicProvisioner');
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

/// Поле флага «деньги без открытой смены» в `clinics/{id}`.
const String kCashOverrideAllowedField = 'cash_override_allowed';

/// Поле флага «платная запись при закрытой кассе» в `clinics/{id}`.
const String kRegisterPricedField = 'register_priced_when_cash_closed';

/// «разрешено» / «запрещено».
String cashOverrideWord(bool allowed) => allowed ? 'разрешено' : 'запрещено';

/// Строка журнала «Оплата без подтверждений «Цадмир»: включено (было:
/// выключено)» — отдельной функцией, чтобы слова проверял тест.
String receptionAutoPayAuditSummary(
  String? clinicName, {
  required bool on,
  required bool was,
}) {
  final n = clinicName?.trim() ?? '';
  final who = n.isEmpty ? '' : ' «$n»';
  return 'Оплата без подтверждений$who: ${receptionAutoPayWord(on)} '
      '(было: ${receptionAutoPayWord(was)})';
}

/// Подпись записанного значения «Оплаты без подтверждений» для диалога
/// владельца: `null` — поля нет, действует умолчание, и это сказано.
String receptionAutoPayLabel(bool? written) => written == null
    ? 'выключено (по умолчанию)'
    : receptionAutoPayWord(written);

/// Флаги кассы клиники как записаны в документе: `null` — поля нет.
///
/// Нет поля — действует умолчание, и оно называется словами вместе с тем,
/// что решение не принималось: «не задано — разрешено, как до появления
/// настройки». Значение не логического типа (мусор из консоли) читается так
/// же, как правила: `!= false` у исключения и `== true` у платной записи.
class CashFlags {
  const CashFlags({this.overrideAllowed, this.registerPriced});

  factory CashFlags.fromMap(Map<String, dynamic>? data) {
    final o = data?[kCashOverrideAllowedField];
    final r = data?[kRegisterPricedField];
    return CashFlags(
      overrideAllowed: o is bool ? o : null,
      registerPriced: r is bool ? r : null,
    );
  }

  /// `cash_override_allowed` как записан; `null` — нет поля.
  final bool? overrideAllowed;

  /// `register_priced_when_cash_closed` как записан; `null` — нет поля.
  final bool? registerPriced;

  /// Действует ли исключение (нет поля — да, как правила `!= false`).
  bool get effectiveOverride => overrideAllowed ?? true;

  /// Разрешена ли платная запись (нет поля — нет, как правила `== true`).
  bool get effectiveRegisterPriced => registerPriced ?? false;

  String get overrideLabel => overrideAllowed == null
      ? 'не задано — разрешено, как до появления настройки'
      : cashOverrideWord(overrideAllowed!);

  String get registerPricedLabel => registerPriced == null
      ? 'не задано — запрещено, как до появления настройки'
      : cashOverrideWord(registerPriced!);
}

/// Понятная пользователю ошибка управления клиниками (RU-текст в [message]).
class ClinicException implements Exception {
  const ClinicException(this.message);
  final String message;
  @override
  String toString() => message;
}
