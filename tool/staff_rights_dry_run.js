#!/usr/bin/env node
/*
 * Сухой прогон прав сотрудников перед выкаткой подэтапа 5а «Права из
 * профиля» (docs/ibn_sina/PHASE5_TZ.md: 3.6 — что печатает, раздел 6 —
 * «ДО: запустить tool/staff_rights_dry_run.js (должен ответить «0»)»).
 *
 * ЗАЧЕМ. До 5а кнопки клиента считаются по РОЛИ (permissionsForRole), а база
 * проверяет СПИСОК прав в профиле (staff.permissions). 5а переводит клиент на
 * список. У того, чей список разошёлся с ролью, после выкатки молча
 * поменяются кнопки — пропадёт касса посреди смены или появится раздел,
 * которого ему не давали. Снимок прода 05.12.2026 говорит «ни у кого из
 * четырёх работающих не меняется ничего», но снимок стареет: этот скрипт
 * повторяет проверку по живой базе прямо перед выкаткой.
 *
 * ЗАПУСК (из КОРНЯ репозитория — каталог ролей читается из lib):
 *
 *   TOKEN="$(gcloud auth print-access-token)" node tool/staff_rights_dry_run.js
 *
 * Только чтение: запросы — только GET (staff, clinics списком и
 * clinic_settings/{id} каждой активной клиники; около 10–15 документов).
 * Флага --execute нет и не будет: записывать скрипту нечего, а функция
 * записи в нём отсутствует (api() отказывает любому методу, кроме GET).
 *
 * Параметры:
 *   --after-5a       клиент 5а УЖЕ выкачен (повторные прогоны перед 5г, 5д,
 *                    5е, 5ж): «клиент сегодня» считается из профиля, а не из
 *                    роли. Без флага индивидуальные права, законные после 5а,
 *                    выглядели бы расхождением.
 *   --after-5e       клиент и правила 5е УЖЕ выкачены (прогон перед 5ж):
 *                    temp_until пишет приложение, и он больше не находка
 *                    сам по себе — находка только карта, которую правила 5е
 *                    не приняли бы (не карта, больше 5 кодов, код вне
 *                    мастер-списка или из staff.manage / settings.manage /
 *                    clinics.manage, срок не отметка времени или дальше 31
 *                    дня). Истёкшие сроки — сведения: права они не дают.
 *   --full           печатать полные списки кодов, а не только разницу.
 *   --catalog=ПУТЬ   role_catalog.dart (по умолчанию
 *                    lib/core/auth/role_catalog.dart от текущей папки);
 *                    ui_only_permissions.dart берётся из той же папки.
 *   PROJECT=...      проект Firebase (по умолчанию cadmir-erp)
 *   TOKEN=...        OAuth-токен (gcloud), как у tool/migrate_finance_prod.js.
 *                    Правила к нему не применяются: скрипт видит все профили.
 *
 * Код выхода:
 *   0 — ни у одного включённого сотрудника кнопки не меняются, находок нет;
 *   2 — есть расхождение или находка (напечатано, у кого) — НЕ выкатывать,
 *       прислать вывод разработчику (ТЗ 3.6, «Что делать при коде 2»);
 *   1 — прогон НЕ состоялся (нет токена, не разобран каталог, сбой чтения,
 *       пустая коллекция staff): это не «0» и не «2» — не выкатывать.
 *
 * ЧТО С ЧЕМ СРАВНИВАЕТСЯ (зеркала кода; менять вместе с ним):
 *
 *   Клиент сегодня (до 5а) — auth_repository.dart:_userFromUid на 4b3d2ac:
 *     отключён (disabled == true) → входа нет;
 *     нет клиники и не супер/не владелец → входа нет;
 *     нет роли и не супер/не владелец → входа нет;
 *     permissions = permissionsForRole(role) ∪ {clinics.manage, если
 *     is_platform_admin}; isSuperuser = (is_superuser == true).
 *   Клиент после 5а — ТЗ 5.1, зеркало profilePermissions / signInRefusal
 *     (lib/features/auth/domain/staff_profile.dart):
 *     permissions = строки из staff.permissions (поля нет или не список —
 *     пусто, как в правилах), БЕЗ clinics.manage у не-владельца (ТЗ 4.0
 *     п. 1: «из флага, а не из списка» — правила реестр клиник кодом не
 *     открывают) ∪ {clinics.manage, если is_platform_admin};
 *     вход — роль ИЛИ непустой такой список ИЛИ флаг супера/владельца;
 *     клиника — как до 5а; role и clinic_id не строкой читаются как пустые.
 *     Совпадение с клиентом держит ОБЩАЯ таблица
 *     test/p5a_rights_formula_cases.json: её сверяют и
 *     test/p5a_rights_formula_parity_test.dart (клиент), и
 *     tool/staff_rights_dry_run_test.js (этот файл). Поменял формулу здесь
 *     или в staff_profile.dart — краснеет тест той стороны, что разошлась.
 *     Раньше совпадение держал только этот комментарий.
 *   Что видно на экране (оба клиента) — AuthUser.can (auth_user.dart:38-40)
 *     и hasExplicitPermission (role_catalog.dart): clinics.manage и явные
 *     коды (kExplicitOnlyPermissions) — только по списку; остальное —
 *     супер-флаг ИЛИ код в списке. Кнопки есть только у кодов каталога и
 *     у clinics.manage / staff.manage (grep lib 06.12.2026: других кодов в
 *     can() и пунктах меню нет); прочие коды списка — отдельная находка, а
 *     не «смена кнопок».
 *   Кнопки записи анализа без статуса («Изменить», «Погасить», «Привязать
 *     к карте», форма нового результата) — единственное место 5а, где
 *     кнопка зависит не от can() одного кода. До 5а в клинике без
 *     «Лабораторного процесса» их видел каждый, кто открыл экран анализов
 *     (actionsByRole в result_status.dart и форма в analyses_screen.dart на
 *     4b3d2ac: can('analyses.read') || can('analyses.write')); после 5а —
 *     только can('analyses.write'). Затронуты Директор и Врач (ТЗ 5.1).
 *     Первая версия прогона этого не видела и сказала бы «кнопки не
 *     меняются» тому, у кого они пропадут. Правила: analyses.write (супер —
 *     флагом). Клиника «с процессом» — документ clinics с 'lab_workflow' в
 *     modules (без документа или без списка — процесса нет).
 *   Правила — firestore.rules: permAs = is_superuser || код в permissions;
 *     явные (hasExplicitPerm, labApproveOk) — только список; clinics.manage
 *     правила кодом не читают (реестр клиник — флаг is_platform_admin),
 *     staff.manage — тоже (сотрудники — супер или владелец). Коды «только
 *     интерфейс» (kUiOnlyPermissions) и коды вне мастер-списка правила не
 *     проверяют вовсе — они вне сравнения с правилами. Состояние клиники
 *     (приостановка, оплата) не моделируется: оно одинаково для клиента до
 *     и после 5а.
 *     С 5д staff.manage — в мастер-списке и проверяется правилами
 *     (hasFixedPerm): у правил он есть у супера, владельца и того, у кого
 *     код в списке (роль «Управляющий клиникой»). settings.manage (5д) —
 *     обычный код мастер-списка.
 *
 * Находки (каждая — код 2):
 *   * у включённого сотрудника меняется вход или хоть одна кнопка;
 *   * клиент после 5а покажет кнопку, которой база откажет;
 *   * в списке включённого коды вне каталога (кроме clinics.manage и
 *     staff.manage): после 5а они попадут в права клиента, а откуда они в
 *     профиле — приложение такие не выдаёт — должен решить человек;
 *   * temp_until у любого профиля (до 5е приложение его не пишет — записан в
 *     обход правил; после выкатки 5е эту находку надо пересмотреть);
 *   * sessions_valid_after есть, но не целое число (с 5г такая метка
 *     запирает сотрудника: int > не-int — ошибка правил);
 *   * sessions_valid_after позже «сейчас» больше чем на час (у любого
 *     профиля): с 5г метка только растёт и не удаляется — такая запирает
 *     сотрудника навсегда (ревью безопасности 5а);
 *   * у включённого сотрудника permissions не список, в списке не-строки,
 *     role или clinic_id не строка (вход падает ошибкой).
 * Только сведения (кода не меняют): signature_png; нет поля permissions;
 * явные коды утверждения у суперов и владельцев (до 5а это ещё и смена
 * кнопок — тогда находка); наличие clinic_settings у активных клиник;
 * расхождения у отключённых.
 *
 * Проверка без прода: node tool/staff_rights_dry_run_test.js (поддельный
 * Firestore tool/migrate_finance_prod_fake.js, сеть не трогается).
 *
 * В выводе нет ФИО, почты и телефонов: профиль назван первыми 6 знаками
 * uid, клиника — id и названием клиники.
 */
'use strict';

const fs = require('fs');
const path = require('path');

const EXIT_OK = 0;
const EXIT_NOT_RUN = 1;
const EXIT_FOUND = 2;

const USAGE =
  'Запуск из корня репозитория:\n' +
  '  TOKEN="$(gcloud auth print-access-token)" node tool/staff_rights_dry_run.js\n' +
  'Параметры: --after-5a (клиент 5а уже выкачен), --after-5e (5е уже ' +
  'выкачен), --full (полные списки), ' +
  '--catalog=ПУТЬ';

const CLINICS_MANAGE = 'clinics.manage';
const STAFF_MANAGE = 'staff.manage';
const ANALYSES_READ = 'analyses.read';
const ANALYSES_WRITE = 'analyses.write';

/// Кнопки записи анализа без статуса — не код права, а место экрана (см.
/// шапку). Ключ стоит в тех же множествах, что коды, поэтому в «+/−» и в
/// «база откажет» он попадает тем же путём; в подсчёте «N кодов» — нет.
const ROW_ACTIONS = 'анализ без статуса: «Изменить»/«Погасить»/форма';

// ── Каталог ролей и пометки «только интерфейс» (разбор lib) ────────────────

/// Разбирает role_catalog.dart: роли → коды, мастер-список, явные коды.
/// Разбор грубый (регулярные выражения по известной форме файла), поэтому
/// результат сверяется: не сошлось — остановка (код 1), а не догадка.
function parseCatalog(src) {
  const code = src.replace(/\r\n/g, '\n').replace(/\/\/[^\n]*/g, '');
  const consts = {};
  for (const m of code.matchAll(/const String (\w+)\s*=\s*'([^']+)';/g)) {
    consts[m[1]] = m[2];
  }
  const problems = [];
  const slice = (name, open, close) => {
    const at = code.indexOf(`${name} =`);
    if (at < 0) return null;
    const a = code.indexOf(open, at);
    const b = code.indexOf(close, at);
    return a < 0 || b < 0 || b < a ? null : code.slice(a + 1, b);
  };
  const lits = (s) => [...s.matchAll(/'([^']+)'/g)].map((x) => x[1]);

  const roles = {};
  const rolesBlock = slice('kRolePermissions', '{', '\n};');
  if (rolesBlock === null) problems.push('не найден kRolePermissions');
  else {
    for (const m of rolesBlock.matchAll(/(\w+)\s*:\s*<String>\[([^\]]*)\]/g)) {
      const name = consts[m[1]];
      if (!name) problems.push(`роль ${m[1]}: константа не найдена`);
      else roles[name] = lits(m[2]);
    }
  }
  const assignBlock = slice('kAssignablePermissions', '[', '];');
  const assignable = assignBlock === null ? [] : lits(assignBlock);
  if (assignBlock === null) problems.push('не найден kAssignablePermissions');

  const explicit = new Set();
  const explicitBlock = slice('kExplicitOnlyPermissions', '{', '};');
  if (explicitBlock === null) problems.push('не найден kExplicitOnlyPermissions');
  else {
    for (const raw of explicitBlock.split(',').map((x) => x.trim()).filter(Boolean)) {
      const lit = /^'([^']+)'$/.exec(raw);
      const value = lit ? lit[1] : consts[raw];
      if (!value) problems.push(`kExplicitOnlyPermissions: не разобран элемент ${raw}`);
      else explicit.add(value);
    }
  }

  // Сверка разбора: без неё сломанный разбор дал бы «у всех 0 прав» и
  // уверенный «код 0».
  if (!roles[consts.roleSuperadmin || '\u0000']) problems.push('нет роли супер-админа');
  if (!roles[consts.roleReception || '\u0000']) problems.push('нет роли «Ресепшен»');
  if (assignable.length < 30) problems.push(`мастер-список подозрительно мал: ${assignable.length}`);
  if (!explicit.size) problems.push('пуст kExplicitOnlyPermissions');
  for (const c of explicit) {
    if (!assignable.includes(c)) problems.push(`явный код ${c} не в мастер-списке`);
  }
  for (const [role, codes] of Object.entries(roles)) {
    for (const c of codes) {
      if (!assignable.includes(c)) problems.push(`«${role}»: код ${c} не в мастер-списке`);
    }
  }
  // Мастер-список = объединение ролей (инвариант test/role_catalog_test.dart).
  // Если разбор потерял код роли (комментарий посреди списка, новая форма
  // записи), объединение станет меньше мастер-списка: без этой сверки роль
  // «сегодня» молча считалась бы без кода, и прогон назвал бы сменой кнопок
  // то, чего нет, — или промолчал бы о том, что есть.
  const union = new Set(Object.values(roles).flat());
  for (const c of assignable) {
    if (!union.has(c)) problems.push(`код ${c} мастер-списка не найден ни в одной роли — разбор ролей неполон`);
  }
  return problems.length ? { problems } : { roles, assignable, explicit, problems: [] };
}

/// Ключи kUiOnlyPermissions из ui_only_permissions.dart.
function parseUiOnly(src) {
  const code = src.replace(/\r\n/g, '\n').replace(/^\s*\/\/[^\n]*$/gm, '');
  const at = code.indexOf('kUiOnlyPermissions =');
  if (at < 0) return null;
  const open = code.indexOf('{', at);
  const close = code.indexOf('\n};', at);
  if (open < 0 || close < 0) return null;
  const keys = [...code.slice(open, close).matchAll(/^\s*'([a-z0-9_.]+)'\s*:/gm)].map((m) => m[1]);
  return keys.length ? new Set(keys) : null;
}

// ── Значения Firestore REST ─────────────────────────────────────────────────

/// Значение Firestore → JS. Числа int и double — оба number (как num в Dart).
function decode(v) {
  if (v == null) return undefined;
  if ('nullValue' in v) return null;
  if ('stringValue' in v) return v.stringValue;
  if ('booleanValue' in v) return v.booleanValue;
  if ('integerValue' in v) return Number(v.integerValue);
  if ('doubleValue' in v) return v.doubleValue;
  if ('timestampValue' in v) return v.timestampValue;
  if ('arrayValue' in v) return (v.arrayValue.values || []).map(decode);
  if ('mapValue' in v) return decodeFields(v.mapValue.fields || {});
  return undefined;
}

function decodeFields(fields) {
  const o = {};
  for (const [k, v] of Object.entries(fields || {})) o[k] = decode(v);
  return o;
}

/// Тип значения REST словами (для находок про тип метки).
function restType(v) {
  if (v == null) return 'нет';
  if ('integerValue' in v) return 'целое';
  if ('doubleValue' in v) return 'дробное';
  if ('timestampValue' in v) return 'Timestamp';
  if ('stringValue' in v) return 'строка';
  if ('nullValue' in v) return 'null';
  if ('booleanValue' in v) return 'да/нет';
  if ('arrayValue' in v) return 'список';
  if ('mapValue' in v) return 'карта';
  return 'иное';
}

function docId(doc) {
  return doc.name.split('/').pop();
}

// ── Формулы прав (зеркала кода — см. шапку) ─────────────────────────────────

/// `(data[k] as String?)?.trim() ?? ''` из Dart: null → '', строка → обрезанная,
/// иное → ошибка приведения типа (вход падает).
function dartStringField(d, k) {
  const v = d[k];
  if (v === undefined || v === null) return { ok: true, value: '' };
  if (typeof v === 'string') return { ok: true, value: v.trim() };
  return { ok: false, value: '' };
}

/// Коды из staff.permissions так, как их читают правила: поля нет — пусто;
/// не список — пусто (hasAny на не-списке — ошибка, то есть отказ);
/// не-строки ни с одним кодом не совпадут.
function storedCodes(d) {
  return Array.isArray(d.permissions)
    ? d.permissions.filter((x) => typeof x === 'string')
    : [];
}

/// Клиент ДО 5а: auth_repository.dart:_userFromUid на 4b3d2ac.
function clientToday(d, cat) {
  if (d.disabled === true) return { login: false, why: 'отключён' };
  const role = dartStringField(d, 'role');
  if (!role.ok) return { login: false, why: 'поле role не строка — вход падает ошибкой' };
  const isSuper = d.is_superuser === true;
  const isPlat = d.is_platform_admin === true;
  const clinic = dartStringField(d, 'clinic_id');
  if (!clinic.ok) return { login: false, why: 'поле clinic_id не строка — вход падает ошибкой' };
  if (!clinic.value && !isSuper && !isPlat) return { login: false, why: 'нет клиники' };
  if (!role.value && !isSuper && !isPlat) return { login: false, why: 'нет роли' };
  const base = cat.roles[role.value] || [];
  const perms = new Set(base);
  if (isPlat) perms.add(CLINICS_MANAGE);
  return { login: true, isSuper, perms };
}

/// Права клиента ПОСЛЕ 5а — зеркало profilePermissions
/// (lib/features/auth/domain/staff_profile.dart): строки из списка (поля
/// нет или не список — пусто), clinics.manage из списка у НЕ владельца не
/// берётся (правила открывают реестр клиник только флагом — ТЗ 4.0 п. 1,
/// «из флага, а не из списка»), владельцу — clinics.manage по флагу.
function profilePermissions(d) {
  const isPlat = d.is_platform_admin === true;
  const out = new Set(storedCodes(d).filter((c) => c !== CLINICS_MANAGE || isPlat));
  if (isPlat) out.add(CLINICS_MANAGE);
  return out;
}

/// Клиент ПОСЛЕ 5а: ТЗ 5.1, зеркало signInRefusal и authUserFromProfile
/// (staff_profile.dart). role и clinic_id не строкой читаются как пустые
/// (`_trimmed`), а не роняют вход, как до 5а.
function clientAfter5a(d) {
  if (d.disabled === true) return { login: false, why: 'отключён' };
  const isSuper = d.is_superuser === true;
  const isPlat = d.is_platform_admin === true;
  const role = typeof d.role === 'string' ? d.role.trim() : '';
  const clinic = typeof d.clinic_id === 'string' ? d.clinic_id.trim() : '';
  const perms = profilePermissions(d);
  if (!clinic && !isSuper && !isPlat) return { login: false, why: 'нет клиники' };
  if (!role && !perms.size && !isSuper && !isPlat) {
    return { login: false, why: 'ни роли, ни прав' };
  }
  return { login: true, isSuper, perms };
}

/// AuthUser.can и hasExplicitPermission: clinics.manage и явные коды —
/// только по списку, остальное — супер-флаг ИЛИ код в списке.
function canSee(u, c, explicit) {
  return c === CLINICS_MANAGE || explicit.has(c) ? u.perms.has(c) : u.isSuper || u.perms.has(c);
}

/// Какие ключи из [universe] откроют кнопку: AuthUser.can и
/// hasExplicitPermission; [ROW_ACTIONS] — по формуле клиента [client]:
/// 'today' — до 5а (кто открыл экран анализов), 'after' — 5а
/// (analyses.write).
function visibleCodes(u, universe, explicit, client = 'after') {
  if (!u.login) return new Set();
  return new Set(
    [...universe].filter((c) => {
      if (c !== ROW_ACTIONS) return canSee(u, c, explicit);
      if (client === 'today') return canSee(u, ANALYSES_READ, explicit) || canSee(u, ANALYSES_WRITE, explicit);
      return canSee(u, ANALYSES_WRITE, explicit);
    }),
  );
}

/// Есть ли у клиники экран анализов «без процесса» — там до 5а кнопки
/// записи без статуса решались не правами (см. шапку). [clinic] — поля
/// документа clinics или undefined (документа нет). Без документа или без
/// списка модулей — «есть»: клиент тогда берёт шаблон профиля, а в шаблонах
/// «Лаборатория» есть и «Лабораторного процесса» нет (clinic_types.dart);
/// ошибиться в эту сторону — лишняя строка в выводе, в обратную —
/// «кнопки не меняются» у того, у кого они пропадут.
function rowActionsApply(clinic) {
  if (!clinic || !Array.isArray(clinic.modules)) return true;
  return clinic.modules.includes('analyses') && !clinic.modules.includes('lab_workflow');
}

/// Что дают правила: код → да/нет, только для кодов, которые правила
/// проверяют (см. шапку).
function rulesView(d, cat, uiOnly, universe) {
  const working = d.disabled !== true;
  const isSuper = d.is_superuser === true;
  const isPlat = d.is_platform_admin === true;
  const stored = new Set(storedCodes(d));
  const out = new Map();
  for (const c of universe) {
    let v;
    if (uiOnly.has(c)) continue;
    if (c === ROW_ACTIONS) v = isSuper || stored.has(ANALYSES_WRITE);
    else if (c === CLINICS_MANAGE) v = isPlat;
    // С 5д staff.manage — в мастер-списке, правила проверяют его постоянным
    // кодом (hasFixedPerm: супер-флаг или код в списке); владелец платформы
    // ведёт сотрудников своими ветками, как до 5д.
    else if (c === STAFF_MANAGE) v = isSuper || isPlat || stored.has(c);
    else if (!cat.assignable.includes(c)) continue;
    else if (cat.explicit.has(c)) v = stored.has(c);
    else v = isSuper || stored.has(c);
    out.set(c, working && v);
  }
  return out;
}

// ── Разбор профилей и итог (чистая функция: на входе документы REST) ─────────

const minus = (a, b) => [...a].filter((x) => !b.has(x)).sort();

/// [staffDocs], [clinicDocs] — документы REST; [settings] — id клиники →
/// true или { grant } (документ настроек есть; grant — разрешение 5ж) /
/// false (нет). Возвращает строки вывода и
/// код выхода.
/// Насколько метка сеансов может быть «впереди» часов этого компьютера,
/// прежде чем стать находкой (см. analyze).
const SVA_FUTURE_SLACK_SEC = 3600;

/// «ДД.ММ.ГГГГ» по UTC для целых секунд Unix.
function utcDate(sec) {
  const d = new Date(sec * 1000);
  const two = (n) => String(n).padStart(2, '0');
  return `${two(d.getUTCDate())}.${two(d.getUTCMonth() + 1)}.${d.getUTCFullYear()}`;
}

/// Разрешение владельцу платформы на медданные (5ж,
/// clinic_settings.platform_medical_read_until) — словами для строки клиники.
/// [entry] — значение settings[id]: false (документа нет), true (есть, поле
/// не читали) или { grant } — значение поля (undefined — поля нет, null —
/// закрыто, строка — Timestamp ISO). Только сведения: на код выхода не
/// влияет. Без документа настроек правила читают «разрешения нет» (отказ) —
/// супер клиники выдаст его своей веткой создания (ТЗ 4.7).
function medGrantText(entry, nowSec) {
  if (!entry || typeof entry !== 'object') return '';
  const g = entry.grant;
  if (g === undefined) return '; разрешения на медданные владельцу нет (поля нет)';
  if (g === null) return '; разрешение на медданные: закрыто';
  if (typeof g !== 'string') return `; разрешение на медданные: значение не Timestamp (${String(g)}) — правила читают как «закрыто»`;
  const sec = Math.floor(Date.parse(g) / 1000);
  if (!Number.isFinite(sec)) return `; разрешение на медданные: не распознано (${g})`;
  return sec > nowSec
    ? `; разрешение на медданные ОТКРЫТО до ${g}`
    : `; разрешение на медданные истекло (${g})`;
}

function analyze({ staffDocs, clinicDocs, settings, cat, uiOnly, after5a = false, after5e = false, full = false,
  net = null, nowSec = Math.floor(Date.now() / 1000) }) {
  const lines = [];
  const say = (s = '') => lines.push(s);
  if (!staffDocs.length) {
    return {
      code: EXIT_NOT_RUN,
      lines: [
        'ОСТАНОВКА: в коллекции staff не найдено ни одного профиля. Это не ' +
          '«ни у кого ничего не меняется»: скорее всего, не тот проект ' +
          '(PROJECT) или у токена нет доступа. Не выкатывать.',
      ],
    };
  }

  const clinics = new Map(clinicDocs.map((c) => [docId(c), decodeFields(c.fields)]));
  const profiles = staffDocs.map((doc) => ({ id: docId(doc), raw: doc.fields || {}, d: decodeFields(doc.fields) }));

  // Короткие имена: 6 знаков uid; совпадения начала различаются «·N».
  const seen = new Map();
  for (const p of profiles) seen.set(p.id.slice(0, 6), (seen.get(p.id.slice(0, 6)) || 0) + 1);
  const counter = new Map();
  for (const p of profiles) {
    const u6 = p.id.slice(0, 6);
    if (seen.get(u6) > 1) {
      counter.set(u6, (counter.get(u6) || 0) + 1);
      p.tag = `${u6}·${counter.get(u6)}`;
    } else p.tag = u6;
  }

  // Ключи, у которых в приложении есть кнопка (см. шапку). Коды списка вне
  // них кнопки не меняют — о них отдельная находка ниже. Первая версия
  // прогона клала сюда и их и назвала бы «+old.code» сменой кнопок.
  const universe = new Set([...cat.assignable, CLINICS_MANAGE, STAFF_MANAGE]);

  const clinicLabel = (id) => {
    if (id !== undefined && id !== null && typeof id !== 'string') return '(clinic_id не строка)';
    if (typeof id !== 'string' || !id.trim()) return '(клиники нет)';
    const c = clinics.get(id.trim());
    if (!c) return `[${id}] (документа clinics нет)`;
    const off = c.active === false ? ', приостановлена' : '';
    return `«${typeof c.name === 'string' ? c.name : '?'}» [${id}${off}]`;
  };
  const describe = (u, vis) => {
    if (!u.login) return `входа нет (${u.why})`;
    const ex = [...vis].filter((c) => cat.explicit.has(c)).sort();
    const parts = [u.isSuper ? 'супер-флаг: все коды, кроме явных' : `${minus(vis, new Set([CLINICS_MANAGE, ROW_ACTIONS, ...cat.explicit])).length} кодов`];
    parts.push(ex.length ? `явные: ${ex.join(', ')}` : 'явных нет');
    if (vis.has(CLINICS_MANAGE)) parts.push(CLINICS_MANAGE);
    return `вход есть; ${parts.join('; ')}`;
  };

  const found = []; // [тег, текст] — находки (код 2)
  const info = {
    signature: [],
    noPerms: [],
    temp: [],
    explicit: [],
    sva: [],
    svaFuture: [],
    disabledDiff: [],
  };

  say(`Клиент сейчас: ${after5a ? 'права из ПРОФИЛЯ (5а уже выкачен, --after-5a)' : 'права из РОЛИ (до 5а)'}.`);
  say(`Сотрудников в staff: ${profiles.length}; включённых: ${profiles.filter((p) => p.d.disabled !== true).length}.`);
  say();
  say('== Сотрудники ==');

  for (const p of profiles) {
    const { d, raw, tag } = p;
    const enabled = d.disabled !== true;
    const isSuper = d.is_superuser === true;
    const isPlat = d.is_platform_admin === true;
    const today = after5a ? clientAfter5a(d) : clientToday(d, cat);
    const after = clientAfter5a(d);
    const todayMode = after5a ? 'after' : 'today';
    // Кнопки записи анализа без статуса — у клиники сотрудника без
    // «Лабораторного процесса» (см. шапку).
    const homeClinic = typeof d.clinic_id === 'string' ? d.clinic_id.trim() : '';
    const uni = rowActionsApply(homeClinic ? clinics.get(homeClinic) : undefined)
      ? new Set([...universe, ROW_ACTIONS])
      : universe;
    const visToday = visibleCodes(today, uni, cat.explicit, todayMode);
    const visAfter = visibleCodes(after, uni, cat.explicit, 'after');
    const rules = rulesView(d, cat, uiOnly, uni);
    const rulesTrue = new Set([...rules].filter(([, v]) => v).map(([c]) => c));
    const ruled = new Set(rules.keys());

    const flags = [isSuper ? 'супер' : null, isPlat ? 'владелец платформы' : null].filter(Boolean);
    const role = typeof d.role === 'string' && d.role.trim() ? `роль «${d.role.trim()}»` : 'роли нет';
    say(
      `${tag}  ${clinicLabel(d.clinic_id)}  ${role}` +
        `${flags.length ? `  ${flags.join(' + ')}` : ''}  ${enabled ? 'включён' : 'ОТКЛЮЧЁН'}`,
    );
    let storedNote;
    if (!('permissions' in raw)) storedNote = 'поля permissions нет (= пустой список, как в правилах)';
    else if (!Array.isArray(d.permissions)) storedNote = `permissions не список (${restType(raw.permissions)})`;
    else storedNote = `в permissions ${d.permissions.length} код(ов)`;
    say(`  сохранено: ${storedNote}`);
    say(`  клиент сегодня:  ${describe(today, visToday)}`);
    say(`  клиент после 5а: ${describe(after, visAfter)}`);
    if (!enabled) {
      say('  правила:         не работает (отключён) — база не даёт ничего');
    } else {
      const rulesSuper = isSuper ? 'супер-флаг: все проверяемые коды, кроме явных' : `${minus(rulesTrue, new Set([CLINICS_MANAGE, STAFF_MANAGE, ROW_ACTIONS, ...cat.explicit])).length} кодов`;
      const rulesEx = [...rulesTrue].filter((c) => cat.explicit.has(c)).sort();
      // Кнопки по кодам «только интерфейс» правила не проверяют: без этой
      // строки «29 кодов у клиента, 27 у правил» читалось бы как расхождение.
      const uiShown = [...visAfter].filter((c) => !ruled.has(c)).sort();
      say(
        `  правила:         работает; ${rulesSuper}; ` +
          `${rulesEx.length ? `явные: ${rulesEx.join(', ')}` : 'явных нет'}` +
          `${rulesTrue.has(CLINICS_MANAGE) ? '; реестр клиник (флаг владельца)' : ''}` +
          `${uiShown.length && !isSuper ? `; не проверяют (только интерфейс): ${uiShown.join(', ')}` : ''}`,
      );
    }
    if (full) {
      say(`    сегодня:  ${[...visToday].sort().join(', ') || '—'}`);
      say(`    после 5а: ${[...visAfter].sort().join(', ') || '—'}`);
      say(`    правила:  ${[...rulesTrue].sort().join(', ') || '—'}`);
    }

    // Смена входа и кнопок. Отключённый не входит ни до, ни после — у него
    // разница считается «если включить»: иначе прогон молчал бы о том, что
    // увидит человек в момент, когда его профиль включат обратно.
    const asIfEnabled = enabled ? d : { ...d, disabled: false };
    const tE = enabled ? today : after5a ? clientAfter5a(asIfEnabled) : clientToday(asIfEnabled, cat);
    const aE = enabled ? after : clientAfter5a(asIfEnabled);
    const visTE = enabled ? visToday : visibleCodes(tE, uni, cat.explicit, todayMode);
    const visAE = enabled ? visAfter : visibleCodes(aE, uni, cat.explicit, 'after');
    const gained = minus(visAE, visTE);
    const lost = minus(visTE, visAE);
    const loginChange = tE.login !== aE.login
      ? `вход: ${tE.login ? 'есть' : `нет (${tE.why})`} → ${aE.login ? 'есть' : `нет (${aE.why})`}`
      : null;
    const change = [loginChange, gained.length ? `+${gained.join(', +')}` : null, lost.length ? `−${lost.join(', −')}` : null]
      .filter(Boolean)
      .join('; ');
    const prefix = enabled ? '' : 'если включить — ';
    if (change) {
      say(`  ${prefix}КНОПКИ МЕНЯЮТСЯ: ${change}`);
      if (enabled) found.push([tag, `кнопки меняются: ${change}`]);
      else info.disabledDiff.push(`${tag}: ${change}`);
    } else {
      say(`  ${prefix}кнопки после 5а: без изменений`);
    }

    // Клиент после 5а против правил (у отключённого — «если включить»).
    const rulesE = enabled ? rules : rulesView(asIfEnabled, cat, uiOnly, uni);
    const rulesTrueE = new Set([...rulesE].filter(([, v]) => v).map(([c]) => c));
    const clientDeny = [...visAE].filter((c) => rulesE.has(c) && !rulesTrueE.has(c)).sort();
    const rulesHide = [...rulesTrue].filter((c) => !visAfter.has(c)).sort();
    if (clientDeny.length) {
      say(`  ${prefix}после 5а клиент покажет то, что база откажет: ${clientDeny.join(', ')}`);
      if (enabled) found.push([tag, `кнопка, которой база откажет: ${clientDeny.join(', ')}`]);
    }
    if (rulesHide.length && enabled) {
      say(`  (сведения) база разрешает, а кнопки нет: ${rulesHide.join(', ')}`);
    }
    const todayDeny = [...visToday].filter((c) => ruled.has(c) && !rulesTrue.has(c)).sort();
    if (todayDeny.length && enabled && !after5a) {
      say(`  (сведения) клиент СЕГОДНЯ показывает то, что база откажет: ${todayDeny.join(', ')}`);
    }

    // Находки по полям.
    if ('temp_until' in raw && after5e) {
      // С 5е карту пишет приложение (узкая ветка правил): находка — только
      // карта, которую правила 5е не приняли бы, — значит, записана в обход.
      const bad = tempMapProblems(raw.temp_until, cat, nowSec);
      if (bad.problems.length) {
        say(`  temp_until НЕ ПО ПРАВИЛАМ 5е: ${bad.problems.join('; ')}`);
        found.push([tag, `temp_until не по правилам 5е (${bad.problems.join('; ')}) — записан в обход`]);
      } else {
        say(`  temp_until: действуют ${bad.active.length ? bad.active.join(', ') : 'нет'}` +
          `${bad.expired.length ? `; истекли (права не дают): ${bad.expired.join(', ')}` : ''}`);
      }
      info.temp.push(tag);
    } else if ('temp_until' in raw) {
      say(`  temp_until ЕСТЬ (${restType(raw.temp_until)}) — до 5е приложение его не пишет`);
      found.push([tag, 'temp_until есть: записан в обход правил, разобрать до выкатки']);
      info.temp.push(tag);
    }
    if ('sessions_valid_after' in raw && !('integerValue' in raw.sessions_valid_after)) {
      const t = restType(raw.sessions_valid_after);
      say(`  sessions_valid_after не целое (${t}) — с 5г запрёт сотрудника`);
      found.push([tag, `sessions_valid_after не целое число (${t})`]);
      info.sva.push(`${tag} (${t})`);
    }
    // Метка в будущем (ревью безопасности 5а). До правил 5а супер и
    // владелец ставили ДРУГОМУ sessions_valid_after любой; с 5г метка только
    // растёт, не удаляется и не может быть позже «сейчас» — метка 2100
    // запирает сотрудника навсегда, исправить её можно только консолью.
    // Запас — час: часы компьютера владельца могут спешить, а метка на
    // минуты вперёд запирает в худшем случае на минуты.
    if ('sessions_valid_after' in raw && 'integerValue' in raw.sessions_valid_after) {
      const v = Number(raw.sessions_valid_after.integerValue);
      if (Number.isFinite(v) && v > nowSec + SVA_FUTURE_SLACK_SEC) {
        const when = utcDate(v);
        say(`  sessions_valid_after в будущем (${when}) — с 5г запрёт сотрудника навсегда`);
        found.push([tag, `sessions_valid_after в будущем (${when}): метка только растёт — исправить до 5г консолью`]);
        info.svaFuture.push(`${tag} (${when})`);
      }
    }
    if ('permissions' in raw && enabled) {
      if (!Array.isArray(d.permissions)) {
        found.push([tag, `permissions не список (${restType(raw.permissions)}): база не даст ни одного права, кроме супер-флага`]);
      } else if (d.permissions.some((x) => typeof x !== 'string')) {
        found.push([tag, 'в permissions есть элементы не-строки: приложение такие не пишет']);
      }
    }
    if (enabled && (!dartStringField(d, 'role').ok || !dartStringField(d, 'clinic_id').ok)) {
      found.push([tag, 'role или clinic_id не строка: до 5а вход падает ошибкой, после 5а поле '
        + 'читается как пустое; приложение такое не пишет — записано в обход']);
    }
    // Коды вне каталога: кнопок по ним нет и правила их не проверяют, но
    // после 5а они — права клиента, а редактор «Права» сохраняет их
    // нетронутыми (ТЗ 5.3). Откуда такой код в профиле, должен решить
    // человек: «кнопки не меняются» здесь правда, но не вся.
    const extra = [...new Set(storedCodes(d).filter((c) => !universe.has(c)))].sort();
    if (extra.length) {
      say(`  ${prefix}коды вне каталога (кнопок по ним нет, правила их не проверяют): ${extra.join(', ')}`);
      if (enabled) found.push([tag, `коды вне каталога в permissions: ${extra.join(', ')} — после 5а они права клиента; выяснить, откуда они`]);
      else info.disabledDiff.push(`${tag}: коды вне каталога ${extra.join(', ')}`);
    }

    // Сведения.
    if ('signature_png' in raw) {
      const v = d.signature_png;
      info.signature.push(`${tag}${typeof v === 'string' && v.trim() ? '' : ' (пустое)'}`);
    }
    if (!('permissions' in raw)) info.noPerms.push(`${tag} (${enabled ? 'включён' : 'отключён'})`);
    const ex = storedCodes(d).filter((c) => cat.explicit.has(c));
    if ((isSuper || isPlat) && ex.length) {
      info.explicit.push(`${tag} (${enabled ? 'включён' : 'отключён'}): ${ex.join(', ')}`);
    }
  }

  // Клиники.
  say();
  say('== Сведения (ТЗ 3.6) ==');
  say(`signature_png: ${info.signature.length ? info.signature.join(', ') : 'нет ни у одного профиля'}`);
  say(
    `Нет поля permissions: ${info.noPerms.length ? info.noPerms.join(', ') : 'нет таких'}` +
      `${info.noPerms.length ? ' — после 5а у них нет прав (кроме супер-флага); на плитке «права не записаны — назначьте роль»' : ''}`,
  );
  say(`temp_until: ${info.temp.length ? info.temp.join(', ') : 'нет ни у кого'}`);
  say(`sessions_valid_after не целым числом: ${info.sva.length ? info.sva.join(', ') : 'нет'}`);
  say(`sessions_valid_after в будущем: ${info.svaFuture.length ? info.svaFuture.join(', ') : 'нет'}`);
  if (info.explicit.length) {
    say('Явные коды утверждения у суперов и владельцев:');
    for (const l of info.explicit) say(`  ${l}`);
    say(
      '  После выкатки 5а клиент до 5а НЕ выкатывать: старый клиент при входе ' +
        'перепишет им права ролью и сотрёт эти коды (ТЗ раздел 6, «Откат»).',
    );
  } else {
    say('Явные коды утверждения у суперов и владельцев: нет');
  }
  if (info.disabledDiff.length) {
    say('Расхождения у ОТКЛЮЧЁННЫХ (войти не могут; на код выхода не влияют):');
    for (const l of info.disabledDiff) say(`  ${l}`);
  }
  const settingsIds = Object.keys(settings).sort();
  say('clinic_settings активных клиник (нужно для 5д и 5ж):');
  if (!settingsIds.length) say('  активных клиник не найдено');
  for (const id of settingsIds) {
    say(`  ${clinicLabel(id)} — ${settings[id] ? 'есть' : 'НЕТ документа настроек'}${medGrantText(settings[id], nowSec)}`);
  }

  say();
  say('== Итог ==');
  if (net) say(`Чтение: запросов ${net.requests} (все GET), документов ${net.docs}.`);
  if (!profiles.some((p) => p.d.disabled !== true)) {
    say(
      'ОСТАНОВКА: ни одного включённого сотрудника — проверять нечего. Это ' +
        'не «ни у кого ничего не меняется». Не выкатывать.',
    );
    return { code: EXIT_NOT_RUN, lines };
  }
  if (!found.length) {
    say('Код выхода 0: ни у одного включённого сотрудника кнопки не меняются, находок нет.');
    return { code: EXIT_OK, lines };
  }
  say('Находки:');
  for (const [tag, text] of found) say(`  ${tag}: ${text}`);
  say(
    'Код выхода 2: НЕ выкатывать. Прислать этот вывод разработчику. У каждого ' +
      'включённого с расхождением решить, что верно — роль или сохранённый ' +
      'список, и привести вручную с записью в журнале; профиль с temp_until — ' +
      'разобрать. Потом прогнать снова до кода 0 (ТЗ 3.6).',
  );
  return { code: EXIT_FOUND, lines };
}

// ── Запуск ──────────────────────────────────────────────────────────────────

function stop(msg) {
  console.error(`ОСТАНОВКА: ${msg}\nПрогон не состоялся: это не «0» и не «2» — не выкатывать.`);
  process.exit(EXIT_NOT_RUN);
}

/// Карта temp_until (значение REST) против правил 5е (tempOk, tempValOk):
/// problems — почему правила её не приняли бы; active / expired — коды.
function tempMapProblems(v, cat, nowSec) {
  const problems = [];
  const active = [];
  const expired = [];
  if (!v || !('mapValue' in v)) return { problems: [`не карта (${restType(v)})`], active, expired };
  const fields = (v.mapValue && v.mapValue.fields) || {};
  const keys = Object.keys(fields).sort();
  if (keys.length > 5) problems.push(`кодов ${keys.length} > 5`);
  for (const k of keys) {
    if (['staff.manage', 'settings.manage', 'clinics.manage'].includes(k)) {
      problems.push(`${k} временным не бывает`);
      continue;
    }
    if (!cat.assignable.includes(k)) problems.push(`${k} вне мастер-списка`);
    const f = fields[k];
    if (!f || !('timestampValue' in f)) {
      problems.push(`${k}: срок не отметка времени (${restType(f)})`);
      continue;
    }
    const sec = Math.floor(Date.parse(f.timestampValue) / 1000);
    if (sec > nowSec + 31 * 86400) problems.push(`${k}: срок дальше 31 дня (${f.timestampValue})`);
    else if (sec > nowSec) active.push(`${k} до ${f.timestampValue}`);
    else expired.push(k);
  }
  return { problems, active, expired };
}

function parseArgs(argv) {
  const out = { after5a: false, after5e: false, full: false, catalog: path.join('lib', 'core', 'auth', 'role_catalog.dart') };
  for (const a of argv) {
    if (a === '--after-5a') out.after5a = true;
    else if (a === '--after-5e') out.after5e = true;
    else if (a === '--full') out.full = true;
    else if (a.startsWith('--catalog=')) out.catalog = a.slice('--catalog='.length);
    else if (a === '--execute' || a.startsWith('--execute=')) {
      stop('у сухого прогона нет --execute: он только читает и ничего не записывает (ТЗ 3.6).');
    } else stop(`неизвестный параметр: ${a}\n${USAGE}`);
  }
  out.catalog = path.resolve(out.catalog);
  return out;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (!fs.existsSync(args.catalog)) {
    stop(`не найден каталог ролей ${args.catalog} — запустите из корня репозитория или укажите --catalog=ПУТЬ.`);
  }
  const cat = parseCatalog(fs.readFileSync(args.catalog, 'utf8'));
  if (cat.problems.length) {
    stop(`каталог ролей не разобран (${args.catalog}):\n  ${cat.problems.join('\n  ')}`);
  }
  const uiPath = path.join(path.dirname(args.catalog), 'ui_only_permissions.dart');
  if (!fs.existsSync(uiPath)) stop(`не найден ${uiPath}`);
  const uiOnly = parseUiOnly(fs.readFileSync(uiPath, 'utf8'));
  if (!uiOnly) stop(`не разобран kUiOnlyPermissions в ${uiPath}`);

  const project = process.env.PROJECT || 'cadmir-erp';
  const token = (process.env.TOKEN || '').trim();
  if (!token) stop('нет токена: задайте TOKEN="$(gcloud auth print-access-token)".');
  const base = `https://firestore.googleapis.com/v1/projects/${project}/databases/(default)/documents`;
  const net = { requests: 0, docs: 0 };

  /// Только GET: записи в этом скрипте нет и быть не может.
  async function api(method, url) {
    if (method !== 'GET') throw new Error(`сухой прогон не пишет (запрошен ${method})`);
    net.requests++;
    const res = await fetch(url, { method, headers: { Authorization: `Bearer ${token}` } });
    if (res.status === 404) return null;
    const text = await res.text();
    if (!res.ok) {
      let msg = text;
      try {
        msg = JSON.parse(text).error.message || text;
      } catch (_) {
        /* текст как есть */
      }
      throw new Error(`GET ${res.status}: ${msg}`);
    }
    return text ? JSON.parse(text) : {};
  }
  async function listCollection(coll) {
    const out = [];
    let pageToken = '';
    do {
      const q = `pageSize=300${pageToken ? `&pageToken=${encodeURIComponent(pageToken)}` : ''}`;
      const page = await api('GET', `${base}/${coll}?${q}`);
      for (const d of (page && page.documents) || []) out.push(d);
      pageToken = (page && page.nextPageToken) || '';
    } while (pageToken);
    net.docs += out.length;
    return out;
  }

  console.log('Сухой прогон прав сотрудников (ТЗ фазы 5, 3.6) — только чтение.');
  console.log(`Проект: ${project}. Каталог ролей: ${path.relative(process.cwd(), args.catalog)}.`);
  const staffDocs = await listCollection('staff');
  const clinicDocs = await listCollection('clinics');

  // Активные клиники: документ clinics без active == false, плюс клиника
  // включённого сотрудника без документа clinics («наследие»: правила
  // считают её активной, clinicAllows).
  const active = new Set();
  for (const c of clinicDocs) if (decodeFields(c.fields).active !== false) active.add(docId(c));
  const known = new Set(clinicDocs.map(docId));
  for (const s of staffDocs) {
    const d = decodeFields(s.fields);
    if (d.disabled !== true && typeof d.clinic_id === 'string' && d.clinic_id.trim() && !known.has(d.clinic_id.trim())) {
      active.add(d.clinic_id.trim());
    }
  }
  const settings = {};
  for (const id of [...active].sort()) {
    const doc = await api('GET', `${base}/clinic_settings/${encodeURIComponent(id)}`);
    if (doc) net.docs++;
    // Документ есть — заодно разрешение на медданные (5ж), только сведения.
    settings[id] = doc ? { grant: decodeFields(doc.fields).platform_medical_read_until } : false;
  }

  const report = analyze({ staffDocs, clinicDocs, settings, cat, uiOnly, after5a: args.after5a || args.after5e,
    after5e: args.after5e, full: args.full, net });
  for (const l of report.lines) console.log(l);
  process.exit(report.code);
}

if (require.main === module) {
  main().catch((e) => stop(`сбой чтения — ${e.message}`));
}

module.exports = {
  medGrantText,
  parseCatalog,
  profilePermissions,
  parseUiOnly,
  clientToday,
  clientAfter5a,
  visibleCodes,
  rowActionsApply,
  ROW_ACTIONS,
  rulesView,
  analyze,
  decodeFields,
  EXIT_OK,
  EXIT_NOT_RUN,
  EXIT_FOUND,
};
