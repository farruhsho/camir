#!/usr/bin/env node
/*
 * Миграция прода «Цадмир» под «Финансы и аналитику» (docs/finance/PLAN.md §9).
 *
 * ЗАЧЕМ ОН В РЕПОЗИТОРИИ. Первая версия лежала во временной папке сессии:
 * deploy.sh о ней не знал, и выкатка по инструкции публиковала правила, которые
 * берут права из сохранённого staff.permissions, — у действующих сотрудников
 * новых кодов не было, директор терял выплаты процента, кассир — экран ККМ.
 * Очистка временной папки ломала бы прод. Теперь скрипт здесь, deploy.sh
 * требует подтвердить шаг staff ДО правил и печатает команды шагов ПОСЛЕ.
 *
 * ДВЕ ОТДЕЛЬНЫЕ КОМАНДЫ (запуск из КОРНЯ репозитория: скрипт сверяет свои
 * списки с lib/core/auth/role_catalog.dart и clinic_types.dart):
 *
 *   1) ДО выкатки правил (до `bash tool/deploy.sh`):
 *        TOKEN="$(gcloud auth print-access-token)" \
 *          node tool/migrate_finance_prod.js --steps=staff
 *        … проверили вывод — то же с --execute.
 *
 *   2) СРАЗУ ПОСЛЕ выкатки правил И приложения и жёсткой перезагрузки всех
 *      рабочих мест (клиника закрыта, касса не работает):
 *        TOKEN="$(gcloud auth print-access-token)" \
 *          node tool/migrate_finance_prod.js --after-deploy \
 *          --steps=registers,finance,invoices,refunds,visits
 *        … проверили вывод — то же с --execute.
 *
 * Без --steps скрипт НЕ работает: раньше по умолчанию шли все шаги, и пример
 * «--execute» из шапки, запущенный ДО выкатки, заводил кассу под старыми
 * правилами — замок указывал на смену, которую старый клиент потом закрывал,
 * не трогая кассы, и платная запись проходила при закрытой кассе.
 * Шаги после выкатки без --after-deploy тоже не работают.
 *
 * Без --execute — только проверка: читает и печатает, что сделал бы.
 * Повторный запуск безопасен: каждый шаг пишет только то, чего ещё нет или что
 * расходится, и с условием «документ не менялся с момента чтения». Касса
 * (registers) пишется в транзакции вместе с чтением смен, по которым она
 * посчитана. Расхождение, которое скрипт не может объяснить, он НЕ пишет:
 * называет и завершается с кодом 1.
 *
 * Код выхода: 0 — всё записано (при проверке — записать можно всё); 1 — что-то
 * НЕ записано или не будет записано (конфликт с параллельной операцией, сбой
 * записи, расхождение в данных — список в «Итоге»); 2 — остановка до любой
 * записи.
 *
 * ШАГИ.
 *
 *  staff     — сотруднику ДОБАВИТЬ новые права его роли: финансовые
 *              (finance.view, finance.export, cash.adjust, cash.override,
 *              payroll.manage, kkm.manage — то, что роль получила в
 *              role_catalog.dart) и, по решению владельца D-1, директору —
 *              payments.create, payments.refund, payments.discount (директор =
 *              владелец клиники, полный доступ к финансам). Только добавление
 *              (arrayUnion): ручные настройки «Права» не стираются, расхождения
 *              с каталогом только называются числом.
 *              ЗАЧЕМ ДО ВЫКАТКИ: клиент считает права из роли, а правила — из
 *              сохранённого staff.permissions. Без шага директор после выкатки
 *              видит «Выработку» под payroll.manage, а правила её закрывают;
 *              кассир видит ККМ и получает «Недостаточно прав». Под СТАРЫМИ
 *              правилами шаг безвреден: они новых кодов не знают.
 *
 *  registers — касса cash_registers/{клиника}__main каждой активной клиники:
 *              open_shift_id = единственная открытая смена с day == сегодня
 *              (по Бишкеку), иначе null. last_counted / last_closed_shift_id —
 *              по последней закрытой смене, НО только если вне кассы не
 *              осталось незакрытых смен: такую смену кассир закроет утром, а
 *              касса этого не узнает (замок её не держит), и окно открытия
 *              предложило бы устаревший пересчёт как факт. Тогда null —
 *              «пересчёт неизвестен». Существующая касса не трогается.
 *              Чтение кассы и смен и запись кассы — ОДНА транзакция Firestore:
 *              смену, закрытую или открытую между чтением и записью, сервер
 *              превращает в конфликт (касса не записана, шаг называет её —
 *              запустить ещё раз), а не в замок на уже закрытой смене со
 *              старым пересчётом.
 *
 *  finance   — клинике --finance-clinic (по умолчанию default) включить модуль
 *              finance (modules в понимании клиента + finance, modules_v ≥ 2,
 *              modules_at). Плюс отчёт по ВСЕМ клиникам.
 *
 *  invoices  — счёт получает paid_amount (решение D-3): ЧИСТАЯ сумма,
 *              оставшаяся у клиники по счёту = Σ по платежам с invoice_id этого
 *              счёта (любой статус) того, что не вернули: refunded_amount
 *              числом → max(0, total − refunded_amount); старый полный возврат
 *              (status refunded без суммы) → 0; иначе total. Документы
 *              payment_refunds второй раз не вычитаются — они уже в
 *              refunded_amount. Это ровно Payment.retainedAmount клиента.
 *              Поле ставится на КАЖДЫЙ счёт и перезаписывается, если
 *              расходится: между выкаткой и миграцией правила считают старый
 *              счёт с нуля, и поле может уже держать недосчёт или минус.
 *              Старые «оплачен, но долг вернулся» (status paid, а по платежам
 *              меньше суммы) — только перечисляются; переоткрыть их (status
 *              open, settle_payment_id null — тот же переход, что правила
 *              делают при возврате) — флаг --reopen-legacy-paid: это смена
 *              статуса, решение владельца, и она пишется в журнал.
 *
 *  refunds   — платёж, по которому есть возвраты новой схемы (payment_refunds),
 *              получает refunded_cash / refunded_card / refunded_transfer =
 *              Σ частей его возвратов: правило сверяет по ним остаток каждого
 *              способа. Нет возвратов новой схемы — шаг ничего не делает.
 *              Порядок чтения: СНАЧАЛА платёж, ПОТОМ его возвраты (where
 *              payment_id), запись — с условием «платёж не менялся». Если
 *              refunded_amount платежа не равен Σ amount его возвратов, шаг
 *              НЕ пишет ничего, а называет платёж (код выхода 1): это либо
 *              возврат, оформленный прямо сейчас, либо данные, которые
 *              разбирает человек. На проде до выкатки payment_refunds не
 *              было, а правила после неё пишут части при каждом возврате, —
 *              ожидаемый итог шага: «совпадает» по всем платежам.
 *
 *  visits    — приёмы «ждёт оплаты», по которым есть проведённый платёж
 *              (старый поток: платёж и отметка были двумя записями, сбой между
 *              ними оставлял «деньги взяты, приём ждёт оплаты»). По умолчанию
 *              только перечисляются; --link-visits привязывает платёж тем же
 *              изменением, что пропускают правила (status paid + payment_id
 *              платежа ЭТОГО приёма), с записью в журнал. Два и больше
 *              проведённых платежа — не привязываются: возможно, деньги взяли
 *              дважды, это разбирает человек.
 *
 * Параметры:
 *   --steps=a,b,c          ОБЯЗАТЕЛЬНО: staff | registers, finance, invoices,
 *                          refunds, visits
 *   --after-deploy         разрешает шаги после выкатки (все, кроме staff)
 *   --execute              записывать (иначе — только проверка)
 *   --reopen-legacy-paid   invoices: переоткрыть старые «оплачен, но долг
 *                          вернулся»
 *   --link-visits          visits: привязать единственный проведённый платёж
 *   --finance-clinic=ID    клиника для шага finance (по умолчанию default)
 *   --catalog=PATH         путь к role_catalog.dart (по умолчанию
 *                          lib/core/auth/role_catalog.dart от текущей папки)
 *   PROJECT=...            проект Firebase (по умолчанию cadmir-erp)
 *   TOKEN=...              OAuth-токен учётной записи с доступом к Firestore
 *                          (IAM, не Firebase ID-токен): правила к нему не
 *                          применяются, поэтому скрипт сам держит все
 *                          ограничения.
 *
 * Проверка без прода: node tool/migrate_finance_prod_test.js (поддельный
 * Firestore, tool/migrate_finance_prod_fake.js).
 *
 * В выводе нет ФИО, телефонов и почты: только идентификаторы документов,
 * роли, клиники, коды прав и суммы.
 */
'use strict';

const fs = require('fs');
const path = require('path');

// ── Параметры ───────────────────────────────────────────────────────────────

const argv = process.argv.slice(2);
function flag(name) {
  return argv.includes(`--${name}`);
}
function opt(name, dflt) {
  const p = argv.find((a) => a.startsWith(`--${name}=`));
  return p ? p.slice(name.length + 3) : dflt;
}

const BEFORE_DEPLOY_STEPS = ['staff'];
const AFTER_DEPLOY_STEPS = ['registers', 'finance', 'invoices', 'refunds', 'visits'];
const ALL_STEPS = [...BEFORE_DEPLOY_STEPS, ...AFTER_DEPLOY_STEPS];

const USAGE =
  'Две отдельные команды (из корня репозитория):\n' +
  '  ДО выкатки правил:\n' +
  '    node tool/migrate_finance_prod.js --steps=staff [--execute]\n' +
  '  СРАЗУ ПОСЛЕ выкатки правил и приложения:\n' +
  '    node tool/migrate_finance_prod.js --after-deploy ' +
  '--steps=registers,finance,invoices,refunds,visits [--execute]';

const KNOWN_ARGS = [
  '--execute',
  '--after-deploy',
  '--reopen-legacy-paid',
  '--link-visits',
  '--steps=',
  '--finance-clinic=',
  '--catalog=',
];
for (const a of argv) {
  if (!KNOWN_ARGS.some((k) => (k.endsWith('=') ? a.startsWith(k) : a === k))) {
    fail(`Неизвестный параметр: ${a}\n${USAGE}`);
  }
}

const EXECUTE = flag('execute');
const AFTER_DEPLOY = flag('after-deploy');
const REOPEN_LEGACY_PAID = flag('reopen-legacy-paid');
const LINK_VISITS = flag('link-visits');
const PROJECT = process.env.PROJECT || 'cadmir-erp';
const TOKEN = (process.env.TOKEN || '').trim();
const STEPS_RAW = opt('steps', null);
if (STEPS_RAW === null) {
  fail(`Не указаны шаги (--steps). По умолчанию скрипт ничего не делает.\n${USAGE}`);
}
const STEPS = STEPS_RAW.split(',')
  .map((s) => s.trim())
  .filter(Boolean);
if (!STEPS.length) fail(`Пустой список шагов.\n${USAGE}`);
for (const s of STEPS) {
  if (!ALL_STEPS.includes(s)) fail(`Неизвестный шаг: ${s}\n${USAGE}`);
}
const early = STEPS.filter((s) => AFTER_DEPLOY_STEPS.includes(s));
if (early.length && !AFTER_DEPLOY) {
  fail(
    `Шаги ${early.join(', ')} выполняются только ПОСЛЕ выкатки правил и ` +
      'приложения (флаг --after-deploy). Под старыми правилами касса ' +
      'заводится с замком, который старый клиент не освобождает, а paid_amount ' +
      `счетов старый клиент не ведёт.\n${USAGE}`,
  );
}
if (REOPEN_LEGACY_PAID && !STEPS.includes('invoices')) {
  fail('--reopen-legacy-paid относится к шагу invoices — добавьте его в --steps.');
}
if (LINK_VISITS && !STEPS.includes('visits')) {
  fail('--link-visits относится к шагу visits — добавьте его в --steps.');
}
const FINANCE_CLINIC = opt('finance-clinic', 'default');
const CATALOG_PATH = path.resolve(
  opt('catalog', path.join('lib', 'core', 'auth', 'role_catalog.dart')),
);

if (!TOKEN) {
  fail('Нет токена: задайте TOKEN="$(gcloud auth print-access-token)".');
}

const BASE = `https://firestore.googleapis.com/v1/projects/${PROJECT}/databases/(default)/documents`;
const DOC_PREFIX = `projects/${PROJECT}/databases/(default)/documents/`;

/// Кем помечена запись миграции (updated_by, created_by журнала). Не uid
/// сотрудника — честно говорит, откуда правка, и не выдаёт миграцию за
/// действие человека.
const MIGRATION_ACTOR = 'migration:finance-2026-12-03';
const MIGRATION_ACTOR_NAME = 'Миграция данных («Финансы», 03.12.2026)';

/// Допуск сравнения денег — тот же, что sameMoney в правилах и клиенте.
const EPS = 0.005;

// ── Что добавляется (зеркало role_catalog.dart, сверяется при запуске) ──────

/// Новые финансовые права (kFinancePermissions в role_catalog.dart).
const NEW_CODES = [
  'finance.view',
  'finance.export',
  'cash.adjust',
  'cash.override',
  'payroll.manage',
  'kkm.manage',
];

/// Роль → новые финансовые коды, которые она получила. Роли, которых здесь
/// нет, не получили ничего (врач, лаборант, медсестра, кладовщик,
/// регистратор, супер-админ — у него полный доступ флагом is_superuser).
/// «Главный бухгалтер» и «Администратор» — новые роли: сотрудников с ними до
/// выкатки быть не может, но если такой найдётся (роль вписали руками), он
/// получит свои новые коды так же, как остальные.
const ROLE_NEW_CODES = {
  'Директор': [
    'finance.view',
    'finance.export',
    'cash.adjust',
    'cash.override',
    'payroll.manage',
    'kkm.manage',
  ],
  'Главный бухгалтер': [
    'finance.view',
    'finance.export',
    'cash.adjust',
    'payroll.manage',
    'kkm.manage',
  ],
  'Администратор': ['cash.override', 'kkm.manage'],
  'Кассир': ['kkm.manage'],
  'Ресепшен': ['kkm.manage'],
  // Фаза 5д: новые роли каталога. Сотрудников с ними до выкатки 5д быть не
  // может (роли никому не назначаются сами); зеркало — чтобы сверка с
  // role_catalog.dart не останавливала скрипт и роль, вписанная руками,
  // получила бы свои финансовые коды так же, как остальные.
  'Руководитель (просмотр)': ['finance.view', 'finance.export'],
  'Управляющий клиникой': [
    'finance.view',
    'finance.export',
    'payroll.manage',
    'kkm.manage',
  ],
};

/// Прежние коды, которые роль получила этой выкаткой (не финансовые новые).
///
/// Решение владельца D-1: директор = владелец клиники, полный доступ к
/// финансам — принимает оплату, оформляет возвраты и скидки. Без этого его
/// исключение «без смены» работало только для выплат процента, а закрыть
/// забытую кассиром смену или аннулировать долг он не мог.
///
/// Отдельно от NEW_CODES НАМЕРЕННО: payments.create есть и у кассира, и если
/// бы скрипт «добавлял недостающие коды роли» целиком, кассир, у которого
/// владелец снял право руками, получил бы его обратно.
const ROLE_EXTRA_CODES = {
  'Директор': ['payments.create', 'payments.refund', 'payments.discount'],
};

/// Модули в каноническом порядке kModuleCatalog (clinic_types.dart) — в нём
/// клиент пишет список (_modulesFields), чужие ключи идут следом.
const ALL_MODULES = [
  'patients',
  'reception',
  'lab_reception',
  'cabinets',
  'payments',
  'kkm',
  'debts',
  'payroll',
  'encounters',
  'analyses',
  'lab_workflow',
  'orders',
  'attachments',
  'messaging',
  'inventory',
  'service_costing',
  'devices',
  'fibroscan',
  'fibrosis_indices',
  'therapy',
  'followup',
  'notices',
  'dashboard',
  'reports',
  'finance',
  'audit',
];

/// kModulesAddedInV2 (clinic_types.dart) = modulesV2() (firestore.rules).
const MODULES_V2 = [
  'cabinets',
  'debts',
  'payroll',
  'encounters',
  'orders',
  'service_costing',
  'devices',
  'attachments',
  'messaging',
  'fibrosis_indices',
  'therapy',
  'followup',
  'notices',
  'reports',
];

const FINANCE = 'finance';
const PAYMENTS = 'payments';

// ── Сверка с каталогом ролей ────────────────────────────────────────────────

/// Разбирает kRolePermissions из role_catalog.dart: роль → коды.
///
/// Разбор нарочно грубый (регулярные выражения по известной форме файла), и
/// потому он проверяется: каждая роль из зеркала должна найтись, а её коды —
/// совпасть с каталогом. Любое расхождение — остановка, а не догадка.
function parseRoleCatalog(src) {
  const code = src.replace(/\/\/[^\n]*/g, '');
  const consts = {};
  for (const m of code.matchAll(/const String (role\w+)\s*=\s*'([^']+)';/g)) {
    consts[m[1]] = m[2];
  }
  const at = code.indexOf('kRolePermissions');
  if (at < 0) return null;
  const open = code.indexOf('{', at);
  const close = code.indexOf('\n};', at);
  if (open < 0 || close < 0) return null;
  const block = code.slice(open, close);
  const roles = {};
  for (const m of block.matchAll(/(role\w+)\s*:\s*<String>\[([^\]]*)\]/g)) {
    const name = consts[m[1]];
    if (!name) return null;
    roles[name] = [...m[2].matchAll(/'([^']+)'/g)].map((x) => x[1]);
  }
  return Object.keys(roles).length ? roles : null;
}

function loadCatalog() {
  if (!fs.existsSync(CATALOG_PATH)) {
    fail(
      `Не найден каталог ролей: ${CATALOG_PATH}\n` +
        'Запустите из корня репозитория или укажите --catalog=ПУТЬ. Без сверки ' +
        'скрипт не пишет: зеркало прав могло устареть.',
    );
  }
  const catalog = parseRoleCatalog(fs.readFileSync(CATALOG_PATH, 'utf8'));
  if (!catalog) fail(`Не разобран kRolePermissions в ${CATALOG_PATH}`);
  const problems = [];
  for (const [role, perms] of Object.entries(catalog)) {
    const fromCatalog = perms.filter((p) => NEW_CODES.includes(p)).sort();
    const mirror = [...(ROLE_NEW_CODES[role] || [])].sort();
    if (fromCatalog.join(',') !== mirror.join(',')) {
      problems.push(
        `«${role}»: в каталоге [${fromCatalog.join(', ')}], ` +
          `в скрипте [${mirror.join(', ')}]`,
      );
    }
  }
  for (const role of Object.keys(ROLE_NEW_CODES)) {
    if (!catalog[role]) problems.push(`«${role}» нет в каталоге`);
  }
  // Добавлять можно только то, что каталог роли действительно даёт: иначе
  // миграция выдала бы право, которого у роли в приложении нет.
  for (const [role, extra] of Object.entries(ROLE_EXTRA_CODES)) {
    const perms = catalog[role] || [];
    const missing = extra.filter((p) => !perms.includes(p));
    if (missing.length) {
      problems.push(
        `«${role}»: в каталоге нет ${missing.join(', ')} — решение D-1 ` +
          '(директор = владелец, полный доступ к финансам) ещё не внесено в ' +
          'role_catalog.dart',
      );
    }
  }
  if (problems.length) {
    fail(
      'Зеркало прав в скрипте расходится с role_catalog.dart:\n  ' +
        problems.join('\n  '),
    );
  }
  return catalog;
}

/// Сверяет ALL_MODULES и MODULES_V2 с clinic_types.dart (лежит рядом с
/// role_catalog.dart). Разошлись — остановка: шаг finance записал бы список
/// модулей не в той схеме, в которой его читают клиент и правила.
function checkModules() {
  const file = path.join(path.dirname(CATALOG_PATH), 'clinic_types.dart');
  if (!fs.existsSync(file)) fail(`Не найден ${file}`);
  const code = fs.readFileSync(file, 'utf8').replace(/\/\/[^\n]*/g, '');
  const consts = {};
  for (const m of code.matchAll(/const String (kMod\w+)\s*=\s*'([^']+)';/g)) {
    consts[m[1]] = m[2];
  }
  const cat = code.slice(code.indexOf('kModuleCatalog'));
  const order = [...cat.matchAll(/key:\s*(kMod\w+)/g)].map((m) => consts[m[1]]);
  const v2At = code.indexOf('kModulesAddedInV2');
  const v2Block = code.slice(code.indexOf('{', v2At), code.indexOf('};', v2At));
  const v2 = [...v2Block.matchAll(/(kMod\w+)/g)].map((m) => consts[m[1]]);
  const problems = [];
  if (order.join(',') !== ALL_MODULES.join(',')) {
    problems.push(
      `порядок kModuleCatalog: [${order.join(', ')}], в скрипте [${ALL_MODULES.join(', ')}]`,
    );
  }
  if ([...v2].sort().join(',') !== [...MODULES_V2].sort().join(',')) {
    problems.push(`kModulesAddedInV2: [${v2.join(', ')}], в скрипте [${MODULES_V2.join(', ')}]`);
  }
  if (v2.includes(FINANCE)) {
    problems.push('finance попал в kModulesAddedInV2 — у действующих клиник он включился бы сам');
  }
  if (problems.length) {
    fail('Списки модулей в скрипте расходятся с clinic_types.dart:\n  ' + problems.join('\n  '));
  }
}

// ── Firestore REST ──────────────────────────────────────────────────────────

async function api(method, url, body) {
  const res = await fetch(url, {
    method,
    headers: {
      Authorization: `Bearer ${TOKEN}`,
      'Content-Type': 'application/json',
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (res.status === 404 && method === 'GET') return null;
  const text = await res.text();
  if (!res.ok) {
    let msg = text;
    let code = '';
    try {
      const e = JSON.parse(text).error;
      msg = e.message || text;
      code = e.status || '';
    } catch (_) {
      /* текст как есть */
    }
    const err = new Error(`${method} ${res.status}${code ? ` ${code}` : ''}: ${msg}`);
    err.status = res.status;
    err.code = code;
    throw err;
  }
  return text ? JSON.parse(text) : {};
}

async function listCollection(coll) {
  const out = [];
  let token = '';
  do {
    const q = `pageSize=300${token ? `&pageToken=${encodeURIComponent(token)}` : ''}`;
    const page = await api('GET', `${BASE}/${coll}?${q}`);
    for (const d of (page && page.documents) || []) out.push(d);
    token = (page && page.nextPageToken) || '';
  } while (token);
  return out;
}

/// Чтение документа; [tx] — внутри транзакции (тогда сервер следит, чтобы
/// документ не изменился до её commit).
async function getDoc(docPath, tx) {
  const q = tx ? `?transaction=${encodeURIComponent(tx)}` : '';
  return api('GET', `${BASE}/${docPath}${q}`);
}

async function queryEq(coll, field, value, tx) {
  const body = {
    structuredQuery: {
      from: [{ collectionId: coll }],
      where: {
        fieldFilter: {
          field: { fieldPath: field },
          op: 'EQUAL',
          value: { stringValue: value },
        },
      },
    },
  };
  if (tx) body.transaction = tx;
  const rows = await api('POST', `${BASE}:runQuery`, body);
  return (rows || []).filter((r) => r.document).map((r) => r.document);
}

async function commit(writes, tx) {
  return api('POST', `${BASE}:commit`, tx ? { writes, transaction: tx } : { writes });
}

/// Транзакция чтения-записи. Всё, что прочитано с ней (документы и выборки),
/// сервер держит до commit: изменение прочитанного другим клиентом даёт
/// commit с ABORTED (409) — запись не проходит, а не ложится на устаревшее
/// чтение.
async function beginTransaction() {
  const r = await api('POST', `${BASE}:beginTransaction`, { options: { readWrite: {} } });
  if (!r || !r.transaction) throw new Error('beginTransaction: сервер не вернул транзакцию');
  return r.transaction;
}

/// Отпустить транзакцию, по которой ничего не пишем: иначе её замки держали
/// бы прочитанные смены до истечения срока, и касса клиники ждала бы.
async function rollback(tx) {
  try {
    await api('POST', `${BASE}:rollback`, { transaction: tx });
  } catch (_) {
    // Транзакция уже завершена (commit с конфликтом) или истекла сама —
    // замков она больше не держит.
  }
}

function docId(doc) {
  return doc.name.split('/').pop();
}

function docName(relPath) {
  return DOC_PREFIX + relPath;
}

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

function isNumberValue(v) {
  return v != null && ('integerValue' in v || 'doubleValue' in v);
}

const str = (s) => ({ stringValue: s });
const nul = () => ({ nullValue: null });
const strArr = (xs) => ({ arrayValue: { values: xs.map(str) } });
/// Число как Firestore-значение: целое — integerValue (как пишет клиент
/// Dart для int), иначе doubleValue.
const num = (n) => (Number.isInteger(n) ? { integerValue: String(n) } : { doubleValue: n });
const mapOf = (o) => ({ mapValue: { fields: o } });

/// Деньги без шума плавающей точки (0.1 + 0.2): сумма суммы копеек не
/// должна давать 0.30000000000000004 в документе.
function money(x) {
  return Math.round(x * 1e6) / 1e6;
}

/// «1 234,5» — сумма для вывода (без валюты).
function fmtMoney(x) {
  return x == null ? '—' : String(money(x));
}

/// Случайный id документа журнала (как col.doc() клиента: 20 символов).
function autoId() {
  const abc = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  let s = '';
  for (let i = 0; i < 20; i++) s += abc[Math.floor(Math.random() * abc.length)];
  return s;
}

/// Запись журнала аудита (коллекция audit) в той же форме, что logAudit
/// клиента: смена статуса миграцией видна в «Журнале» с автором-миграцией.
function auditWrite({ clinicId, module, entity, entityId, action, summary, changes }) {
  const fields = {
    clinic_id: clinicId == null ? nul() : str(clinicId),
    module: str(module),
    entity: str(entity),
    entity_id: str(entityId),
    action: str(action),
    summary: str(summary),
    created_by: str(MIGRATION_ACTOR),
    created_by_name: str(MIGRATION_ACTOR_NAME),
  };
  if (changes) fields.changes = mapOf(changes);
  return {
    update: { name: docName(`audit/${autoId()}`), fields },
    updateTransforms: [{ fieldPath: 'created_at', setToServerValue: 'REQUEST_TIME' }],
    currentDocument: { exists: false },
  };
}

// ── Вывод ───────────────────────────────────────────────────────────────────

function fail(msg) {
  console.error(`ОСТАНОВКА: ${msg}`);
  process.exit(2);
}

function head(title) {
  console.log(`\n== ${title} ==`);
}

/// «Сегодня» по Бишкеку (UTC+6 круглый год), YYYY-MM-DD — как поле day.
function bishkekToday() {
  return new Date(Date.now() + 6 * 3600 * 1000).toISOString().slice(0, 10);
}

const problems = [];
/// Сбои записи и конфликты — от них зависит код выхода (замечания для
/// человека — нет).
let writeErrors = 0;
/// Записи, которые шаг НАМЕРЕННО не сделал: данные расходятся так, что
/// записать «как посчитано» значило бы затереть верное (refunds). Тоже код
/// выхода 1: раньше такое расхождение печаталось строкой «проверьте», запись
/// всё равно шла, а скрипт завершался с 0 — и оператор, глядя на код, не
/// узнавал, что затёр верные части возврата.
let dataStops = 0;

/// Записывает пакет; конфликт условия (документ изменился после чтения) —
/// не ошибка данных, а повод перезапустить шаг: так и говорим.
/// [opts.tx] — commit транзакции; [opts.conflict] — что сказать оператору
/// при конфликте вместо общего «документ изменился».
async function commitOrReport(writes, what, opts = {}) {
  try {
    await commit(writes, opts.tx);
    return true;
  } catch (e) {
    // Условие записи не выполнено: FAILED_PRECONDITION — документ изменился
    // после чтения (updateTime), ALREADY_EXISTS — его уже завели (касса),
    // ABORTED — прочитанное в транзакции изменили до её commit.
    const conflict =
      e.code === 'FAILED_PRECONDITION' ||
      e.code === 'ALREADY_EXISTS' ||
      e.code === 'ABORTED' ||
      e.status === 409;
    const line = conflict
      ? `${what}: ${opts.conflict || 'документ изменился во время миграции — НЕ записано; запустите шаг ещё раз'}`
      : `${what}: ОШИБКА записи: ${e.message}`;
    console.log(`    ! ${line}`);
    problems.push(line);
    writeErrors++;
    return false;
  }
}

// ── Шаг staff: права сотрудников ───────────────────────────────────────────

async function stepStaff(staffDocs, catalog) {
  head('staff. Права сотрудников: только добавление новых прав роли');
  let touched = 0;
  let nothing = 0;
  let skipped = 0;
  const byRole = {};
  for (const doc of staffDocs) {
    const uid = docId(doc);
    const f = decodeFields(doc.fields);
    const role = typeof f.role === 'string' ? f.role.trim() : '';
    const clinic = typeof f.clinic_id === 'string' ? f.clinic_id : '—';
    const tag = `staff/${uid} [${role || 'без роли'} · ${clinic}${f.disabled === true ? ' · отключён' : ''}]`;

    if (f.is_platform_admin === true) {
      console.log(`  ${tag}: владелец платформы — права не из каталога, пропуск`);
      skipped++;
      continue;
    }
    if (!role) {
      console.log(`  ${tag}: роли нет — пропуск`);
      skipped++;
      continue;
    }
    if (!catalog[role]) {
      console.log(`  ${tag}: роль не из каталога — пропуск`);
      skipped++;
      continue;
    }
    const extra = ROLE_EXTRA_CODES[role] || [];
    const want = [...(ROLE_NEW_CODES[role] || []), ...extra];
    const perms = f.permissions;
    if (!Array.isArray(perms)) {
      // Добавить сюда только новые коды значило бы выдать сотруднику ТОЛЬКО
      // их: правила читают этот массив целиком. Это решение владельца
      // («Привести права к ролям»), а не миграции.
      console.log(
        `  ${tag}: массива permissions нет — НЕ трогаю; правила и сейчас ` +
          'отказывают ему во всём, нужна кнопка «Привести права к ролям»',
      );
      problems.push(`${tag}: нет массива permissions`);
      skipped++;
      continue;
    }
    const roleAll = catalog[role];
    const missingOld = roleAll.filter(
      (p) => !NEW_CODES.includes(p) && !extra.includes(p) && !perms.includes(p),
    );
    const extraPerms = perms.filter((p) => !roleAll.includes(p));
    const manual =
      missingOld.length || extraPerms.length
        ? ` · ручная настройка (не трогаю): нет ${missingOld.length} прав роли, ` +
          `сверх роли ${extraPerms.length}`
        : '';
    const add = want.filter((p) => !perms.includes(p));
    if (!add.length) {
      console.log(
        `  ${tag}: ${want.length ? 'новые права уже есть' : 'роли нечего добавлять'}${manual}`,
      );
      nothing++;
      continue;
    }
    console.log(`  ${tag}: + ${add.join(', ')}${manual}`);
    byRole[role] = (byRole[role] || 0) + 1;
    if (!EXECUTE) {
      touched++;
      continue;
    }
    const ok = await commitOrReport(
      [
        {
          update: {
            name: docName(`staff/${uid}`),
            fields: { updated_by: str(MIGRATION_ACTOR) },
          },
          updateMask: { fieldPaths: ['updated_by'] },
          // arrayUnion на сервере: ничего не удаляет и не теряет право,
          // выданное параллельно между чтением и записью.
          updateTransforms: [
            {
              fieldPath: 'permissions',
              appendMissingElements: { values: add.map(str) },
            },
            { fieldPath: 'updated_at', setToServerValue: 'REQUEST_TIME' },
          ],
          currentDocument: { exists: true },
        },
      ],
      tag,
    );
    if (ok) touched++;
  }
  console.log(
    `  Итого: ${EXECUTE ? 'дополнено' : 'будет дополнено'} ${touched}, ` +
      `без изменений ${nothing}, пропущено ${skipped}. По ролям: ` +
      (Object.entries(byRole)
        .map(([r, n]) => `${r} — ${n}`)
        .join(', ') || 'нет'),
  );
}

// ── Шаг registers: кассы ───────────────────────────────────────────────────

/// Клиники, которым нужна касса: все документы clinics, кроме
/// приостановленных (active == false), плюс клиники сотрудников без
/// документа — «наследие»: правила считают их активными со всеми модулями.
function activeClinics(clinicDocs, staffDocs) {
  const out = new Map();
  for (const d of clinicDocs) {
    const f = decodeFields(d.fields);
    out.set(docId(d), { exists: true, fields: f });
  }
  for (const d of staffDocs) {
    const c = decodeFields(d.fields).clinic_id;
    if (typeof c === 'string' && c && !out.has(c)) {
      out.set(c, { exists: false, fields: {} });
    }
  }
  return out;
}

function shiftOrderKey(s) {
  // Последняя закрытая — по closed_at (серверное время), без него — по дню.
  return `${s.f.closed_at || ''}|${s.f.day || ''}`;
}

async function stepRegisters(clinics) {
  const today = bishkekToday();
  head(`registers. Кассы cash_registers/{клиника}__main (сегодня по Бишкеку: ${today})`);
  for (const [clinicId, c] of clinics) {
    if (c.exists && c.fields.active === false) {
      console.log(`  ${clinicId}: приостановлена — касса не заводится`);
      continue;
    }
    // ЗАЧЕМ ТРАНЗАКЦИЯ. Раньше касса писалась с одним условием «кассы ещё
    // нет», а смены, по которым она посчитана, ничем не защищались. Кассир
    // закрывал сегодняшнюю смену (пересчёт 15000) между чтением смен и
    // записью кассы — правила это пускают, пока кассы нет, — и миграция
    // заводила кассу с замком на уже закрытой смене и прежним last_counted
    // 10000, печатая «Замечаний нет» и код 0. Следующее открытие с остатком
    // 10000 проходило без причины, и 5000 исчезали без документа. Теперь касса
    // и смены читаются в одной транзакции с записью: изменение смены в этом
    // окне даёт конфликт, касса не пишется, шаг её называет.
    // Проверка без --execute транзакцию не открывает: ей нечего защищать, а
    // замки на сменах работающей клиники ни к чему.
    const tx = EXECUTE ? await beginTransaction() : null;
    let committed = false;
    try {
      committed = await registerOne(clinicId, c, today, tx);
    } finally {
      if (tx && !committed) await rollback(tx);
    }
  }
}

/// Касса одной клиники. Возвращает true, если транзакция [tx] ушла в commit
/// (успешный или нет — второй раз её не отпускают).
async function registerOne(clinicId, c, today, tx) {
  const regPath = `cash_registers/${clinicId}__main`;
  const existing = await getDoc(regPath, tx);
  const shifts = (await queryEq('cash_shifts', 'clinic_id', clinicId, tx)).map(
    (d) => ({ id: docId(d), f: decodeFields(d.fields), raw: d.fields || {} }),
  );
  // Нет статуса — открыта: так читает CashShift.fromMap.
  const open = shifts.filter((s) => (s.f.status ?? 'open') === 'open');
  const todayOpen = open.filter((s) => s.f.day === today);
  const chosen = todayOpen.length === 1 ? todayOpen[0] : null;
  const outside = open.filter((s) => s !== chosen);
  const closed = shifts
    .filter((s) => s.f.status === 'closed')
    .sort((a, b) => (shiftOrderKey(a) < shiftOrderKey(b) ? 1 : -1));
  const last = closed[0] || null;
  // Пересчёт последней закрытой смены — подсказка остатка на начало и база
  // правила открытия. Он верен, только если после неё не осталось
  // незакрытых смен вне кассы: такую смену закроют позже, касса об этом не
  // узнает (замок её не держит), и окно открытия выдало бы устаревшую сумму
  // за «пересчитано при закрытии прошлой смены». Неизвестно — null, а не
  // старое число и не 0.
  const unknownCount = outside.length > 0;
  const lastCounted =
    !unknownCount && last && isNumberValue(last.raw.counted_amount)
      ? last.raw.counted_amount
      : nul();
  const lastClosedId = !unknownCount && last ? str(last.id) : nul();

  console.log(
    `  ${clinicId}${c.exists ? '' : ' (документа клиники нет — наследие)'}: ` +
      `смен ${shifts.length}, открытых ${open.length}, открытых сегодня ${todayOpen.length}`,
  );
  if (existing) {
    const ef = decodeFields(existing.fields);
    console.log(
      `    касса уже есть (open_shift_id = ${ef.open_shift_id ?? 'null'}) — не трогаю`,
    );
  } else {
    const countText = unknownCount
      ? 'null (пересчёт неизвестен: есть незакрытые смены вне кассы)'
      : 'nullValue' in lastCounted
        ? 'null (нет пересчёта)'
        : String(decode(lastCounted));
    console.log(
      `    ${EXECUTE ? 'завожу' : 'завёл бы'}: open_shift_id = ${chosen ? chosen.id : 'null'}` +
        (todayOpen.length > 1
          ? ` (открытых сегодня ${todayOpen.length} — какую считать текущей, решает человек)`
          : '') +
        `, last_closed_shift_id = ${'nullValue' in lastClosedId ? 'null' : lastClosedId.stringValue}` +
        `, last_counted = ${countText}`,
    );
  }
  for (const s of outside) {
    const line =
      `${clinicId}: открытая смена cash_shifts/${s.id} (день ${s.f.day || '—'}, ` +
      `открыта ${s.f.opened_at || '—'}) — ВНЕ КАССЫ: оплаты в ней после выкатки ` +
      'не пройдут, её нужно закрыть; остаток на начало новой смены кассир ' +
      'введёт сам (пересчёт неизвестен)';
    console.log(`    ! ${line}`);
    problems.push(line);
  }
  if (existing || !EXECUTE) return false;
  const ok = await commitOrReport(
    [
      {
        update: {
          name: docName(regPath),
          fields: {
            clinic_id: str(clinicId),
            name: str('Основная касса'),
            open_shift_id: chosen ? str(chosen.id) : nul(),
            last_counted: lastCounted,
            last_closed_shift_id: lastClosedId,
            updated_by: str(MIGRATION_ACTOR),
          },
        },
        updateTransforms: [
          { fieldPath: 'updated_at', setToServerValue: 'REQUEST_TIME' },
        ],
        // Кассу мог уже завести новый клиент — её не перезаписываем.
        currentDocument: { exists: false },
      },
    ],
    regPath,
    {
      tx,
      conflict:
        'касса НЕ заведена — во время миграции смену этой клиники открыли или ' +
        'закрыли (или кассу завела первая операция в кассе). Запустите шаг ' +
        'registers ещё раз: он прочитает смены заново; если касса уже есть, ' +
        'он скажет «касса уже есть» и не тронет её',
    },
  );
  if (ok) console.log('    записано');
  return true;
}

// ── Шаг finance: модуль «Финансы» ──────────────────────────────────────────

/// Сохранённый набор модулей так, как его читает клиент (Clinic.fromMap):
/// null — списка нет (шаблон профиля в клиенте, «все модули» в правилах).
function storedModules(f) {
  if (!Array.isArray(f.modules)) return null;
  const v = typeof f.modules_v === 'number' ? f.modules_v : 1;
  const listed = f.modules.map(String);
  return new Set(v >= 2 ? listed : [...listed, ...MODULES_V2]);
}

function financeWorks(stored) {
  return stored.has(FINANCE) && stored.has(PAYMENTS);
}

function fmt(set) {
  return [...set].join(', ');
}

async function stepFinance(clinicDocs) {
  head('finance. Модуль «Финансы и аналитика» (finance)');
  console.log('  Состояние всех клиник после выкатки (без записи):');
  for (const d of clinicDocs) {
    const f = decodeFields(d.fields);
    const stored = storedModules(f);
    const state =
      stored === null
        ? 'списка модулей нет — «Финансы» включены сразу (шаблон / «все модули»)'
        : financeWorks(stored)
          ? '«Финансы» включены'
          : stored.has(FINANCE)
            ? '«Финансы» выбраны, но не работают: выключена «Касса»'
            : '«Финансы» выключены — включает владелец в «Клиники»';
    console.log(
      `    ${docId(d)}${f.active === false ? ' (приостановлена)' : ''}: ${state}`,
    );
  }

  const target = `clinics/${FINANCE_CLINIC}`;
  console.log(`\n  Включение для ${target}:`);
  const doc = await getDoc(target);
  if (!doc) {
    console.log(
      '    документа нет — правила и клиент считают все модули включёнными, ' +
        '«Финансы» заработают с выкаткой. Ничего не пишу.',
    );
    return;
  }
  const f = decodeFields(doc.fields);
  if (f.modules !== undefined && !Array.isArray(f.modules)) {
    const line = `${target}: modules не список — правила такую клинику не пропускают; не трогаю`;
    console.log(`    ! ${line}`);
    problems.push(line);
    return;
  }
  const stored = storedModules(f);
  if (stored === null) {
    console.log(
      '    списка modules нет — клиент берёт шаблон профиля, правила — «все ' +
        'модули»: «Финансы» включены с выкаткой. Ничего не пишу.',
    );
    return;
  }
  const v = typeof f.modules_v === 'number' ? f.modules_v : 1;
  const listed = f.modules.map(String);
  const next = new Set([...stored, FINANCE]);
  // Порядок как у клиента (_modulesFields): известные ключи — канонически,
  // чужие (устаревший catalog, модули будущих версий) — следом, как были.
  const foreign = listed.filter((k) => !ALL_MODULES.includes(k));
  const ordered = [
    ...ALL_MODULES.filter((k) => next.has(k)),
    ...foreign.filter((k, i) => foreign.indexOf(k) === i),
  ];
  const newV = v > 2 ? v : 2;

  console.log(`    было:  modules_v = ${f.modules_v ?? '(нет — схема 1)'}; modules = [${listed.join(', ')}]`);
  if (v < 2) {
    console.log(`           клиент и правила читают как: [${fmt(stored)}]`);
  }
  if (v >= 2 && stored.has(FINANCE)) {
    console.log('    «Финансы» уже в списке — ничего не пишу.');
    return;
  }
  console.log(`    станет: modules_v = ${newV}; modules = [${ordered.join(', ')}]; modules_at = время сервера`);
  if (!next.has(PAYMENTS)) {
    const line = `${target}: «Касса» выключена — «Финансы» включатся, но работать не будут (требуют «Кассу»)`;
    console.log(`    ! ${line}`);
    problems.push(line);
  }
  if (!EXECUTE) return;
  const ok = await commitOrReport(
    [
      {
        update: {
          name: docName(target),
          fields: {
            modules: strArr(ordered),
            modules_v: { integerValue: String(newV) },
          },
        },
        updateMask: { fieldPaths: ['modules', 'modules_v'] },
        // Признак «состав записан сборкой, знающей modules_v» — его ждут
        // правила клиник при любой смене состава.
        updateTransforms: [
          { fieldPath: 'modules_at', setToServerValue: 'REQUEST_TIME' },
        ],
        // Документ не менялся с момента чтения — иначе правку владельца,
        // сделанную в эту секунду, затёрло бы чтение минутной давности.
        currentDocument: { updateTime: doc.updateTime },
      },
    ],
    target,
  );
  if (ok) console.log('    записано');
}

// ── Шаг invoices: paid_amount счетов (решение D-3) ─────────────────────────

/// Что осталось у клиники по платежу — Payment.retainedAmount клиента:
/// новая схема возвратов (refunded_amount числом) — total за вычетом
/// возвращённого; старый полный возврат (status refunded без суммы) — 0.
function retained(p) {
  const total = typeof p.total === 'number' ? p.total : 0;
  if (typeof p.refunded_amount === 'number') {
    return Math.max(0, total - p.refunded_amount);
  }
  if ((p.status ?? 'paid') === 'refunded') return 0;
  return total;
}

async function stepInvoices() {
  head('invoices. Счета: paid_amount = что осталось у клиники по платежам счёта');
  // Счёт читается ДО его платежей, и запись идёт с условием «счёт не
  // менялся с этого чтения». Платёж по счёту тем же пакетом правит счёт, так
  // что платёж, проведённый во время миграции, либо уже попал в выборку
  // платежей (он был до чтения счёта — значит, и до чтения платежей), либо
  // сдвинул время счёта, и запись не пройдёт. Недосчёта нет ни в каком
  // порядке событий.
  const invoices = await listCollection('invoices');
  let same = 0;
  let add = 0;
  let fix = 0;
  let reopen = 0;
  for (const doc of invoices) {
    const id = docId(doc);
    const f = decodeFields(doc.fields);
    const clinic = typeof f.clinic_id === 'string' ? f.clinic_id : null;
    const total = typeof f.total === 'number' ? f.total : null;
    const status = typeof f.status === 'string' ? f.status : 'open';
    const tag = `invoices/${id} [${clinic ?? '—'} · ${status}]`;
    const payments = (await queryEq('payments', 'invoice_id', id))
      .map((d) => ({ id: docId(d), f: decodeFields(d.fields) }))
      .filter((p) => p.f.clinic_id === clinic);
    const paid = money(payments.reduce((s, p) => s + retained(p.f), 0));
    const before = typeof f.paid_amount === 'number' ? f.paid_amount : null;
    const differs = before === null || Math.abs(before - paid) >= EPS;

    // Старый «оплачен, но долг вернулся»: правила принимают оплату только по
    // открытому счёту, и без переоткрытия остаток так и не собрать.
    const legacyReopen =
      status === 'paid' && total !== null && paid < total - EPS;
    const writeReopen = legacyReopen && REOPEN_LEGACY_PAID;

    const lines = [];
    if (differs) {
      lines.push(
        `paid_amount: ${before === null ? 'нет' : fmtMoney(before)} → ${fmtMoney(paid)} ` +
          `(платежей ${payments.length}, сумма счёта ${fmtMoney(total)})` +
          (before !== null ? ' — РАСХОЖДЕНИЕ: после выкатки счёт считали с нуля' : ''),
      );
    }
    if (legacyReopen) {
      const line =
        `${tag}: «оплачен», но по платежам осталось ${fmtMoney(paid)} из ` +
        `${fmtMoney(total)} (возврат до обновления) — ` +
        (REOPEN_LEGACY_PAID
          ? `${EXECUTE ? 'переоткрываю' : 'переоткрыл бы'} (status open, settle_payment_id null)`
          : 'долг не собрать, пока счёт не переоткрыт: запустите с --reopen-legacy-paid (решение владельца)');
      lines.push(line);
      if (!REOPEN_LEGACY_PAID) problems.push(line);
    }
    if (status === 'open' && total !== null && paid >= total - EPS) {
      lines.push(
        'оплачен полностью, но открыт (до обновления счёт не закрывался) — ' +
          'остаётся открытым: долг по арифметике 0, переплату и аннулирование правила не пропустят',
      );
    }
    if (status === 'cancelled' && paid >= EPS) {
      const line = `${tag}: аннулирован, но по нему принято ${fmtMoney(paid)} — проверьте`;
      lines.push(line);
      problems.push(line);
    }
    if (total !== null && paid > total + EPS) {
      const line = `${tag}: по платежам ${fmtMoney(paid)} больше суммы счёта ${fmtMoney(total)} — проверьте`;
      lines.push(line);
      problems.push(line);
    }
    if (!differs && !writeReopen) {
      same++;
      if (lines.length) console.log(`  ${tag}: ${lines.join('; ')}`);
      continue;
    }
    console.log(`  ${tag}:`);
    for (const l of lines) console.log(`    ${l}`);
    if (differs) {
      if (before === null) add++;
      else fix++;
    }
    if (writeReopen) reopen++;
    if (!EXECUTE) continue;

    const fields = { paid_amount: num(paid) };
    const mask = ['paid_amount'];
    if (writeReopen) {
      fields.status = str('open');
      fields.settle_payment_id = nul();
      mask.push('status', 'settle_payment_id');
    }
    const writes = [
      {
        update: { name: docName(`invoices/${id}`), fields },
        updateMask: { fieldPaths: mask },
        currentDocument: { updateTime: doc.updateTime },
      },
    ];
    if (writeReopen) {
      writes.push(
        auditWrite({
          clinicId: clinic,
          module: 'payments',
          entity: 'invoice',
          entityId: id,
          action: 'status_change',
          summary:
            `Счёт переоткрыт миграцией: по платежам осталось ${fmtMoney(paid)} из ` +
            `${fmtMoney(total)} сом (возврат до обновления) — долг снова ` +
            'принимается к оплате',
          changes: {
            status: str('open'),
            paid_amount: num(paid),
            settle_payment_id: nul(),
          },
        }),
      );
    }
    const ok = await commitOrReport(writes, tag);
    if (ok) console.log('    записано');
  }
  console.log(
    `  Итого счетов ${invoices.length}: совпадает ${same}, ` +
      `${EXECUTE ? 'добавлено' : 'будет добавлено'} поле ${add}, ` +
      `${EXECUTE ? 'исправлено' : 'будет исправлено'} ${fix}, ` +
      `${EXECUTE ? 'переоткрыто' : 'будет переоткрыто'} ${reopen}.`,
  );
}

// ── Шаг refunds: refunded_* по способам у платежей ─────────────────────────

const REFUND_PARTS = [
  ['refunded_cash', 'cash_amount'],
  ['refunded_card', 'card_amount'],
  ['refunded_transfer', 'transfer_amount'],
];

async function stepRefunds() {
  head('refunds. Платежи: возвращено по способам (refunded_cash/card/transfer)');
  // ПОРЯДОК ЧТЕНИЯ — ЗАЧЕМ. Раньше весь payment_refunds читался одним списком,
  // а платёж — после него, и запись шла с условием «платёж не менялся с
  // ЕГО чтения». Возврат, оформленный между списком и чтением платежа,
  // попадал в платёж, но не в список: скрипт считал части по старому
  // списку, печатал «refunded_amount 600, а по документам 100 — проверьте»
  // и ВСЁ РАВНО писал refunded_cash 500 → 0, завершаясь с кодом 0.
  // Следующий возврат наличными проходил правила по обнулённой части — из
  // ящика уходило больше, чем пациент внёс наличными.
  //
  // Теперь список служит только для того, чтобы найти платежи с возвратами.
  // По каждому: СНАЧАЛА платёж, ПОТОМ его возвраты (where payment_id), запись
  // с условием «платёж не менялся». Правила пишут возврат и части платежа
  // одним пакетом, поэтому в любом порядке событий: возврат до чтения
  // платежа — он и в платеже, и в выборке; между чтением платежа и выборкой —
  // refunded_amount не сходится с Σ amount, и шаг НЕ пишет; после выборки —
  // не пройдёт условие updateTime.
  const listed = (await listCollection('payment_refunds')).map((d) => ({
    id: docId(d),
    f: decodeFields(d.fields),
  }));
  if (!listed.length) {
    console.log('  Возвратов новой схемы нет — платежам нечего дописывать.');
    return;
  }
  const pids = [];
  for (const r of listed) {
    const pid = typeof r.f.payment_id === 'string' ? r.f.payment_id : '';
    if (!pid) {
      const line = `payment_refunds/${r.id}: без payment_id — пропуск, проверьте`;
      console.log(`  ! ${line}`);
      problems.push(line);
      continue;
    }
    if (!pids.includes(pid)) pids.push(pid);
  }
  let same = 0;
  let wrote = 0;
  let stopped = 0;
  for (const pid of pids) {
    const tag = `payments/${pid}`;
    const doc = await getDoc(`payments/${pid}`);
    if (!doc) {
      const line = `${tag}: платежа нет, а возвраты по нему есть — проверьте`;
      console.log(`  ! ${line}`);
      problems.push(line);
      continue;
    }
    const f = decodeFields(doc.fields);
    // Возвраты — ПОСЛЕ платежа (см. выше).
    const list = (await queryEq('payment_refunds', 'payment_id', pid)).map((d) => ({
      id: docId(d),
      f: decodeFields(d.fields),
    }));
    const own = list.filter((r) => r.f.clinic_id === f.clinic_id);
    if (own.length !== list.length) {
      const line = `${tag}: ${list.length - own.length} возврат(ов) другой клиники — не учитываю, проверьте`;
      console.log(`  ! ${line}`);
      problems.push(line);
    }
    const want = {};
    for (const [field, part] of REFUND_PARTS) {
      want[field] = money(
        own.reduce((s, r) => s + (typeof r.f[part] === 'number' ? r.f[part] : 0), 0),
      );
    }
    const amountSum = money(
      own.reduce((s, r) => s + (typeof r.f.amount === 'number' ? r.f.amount : 0), 0),
    );
    if (typeof f.refunded_amount !== 'number' || Math.abs(f.refunded_amount - amountSum) >= EPS) {
      // Не пишем НИЧЕГО: части, посчитанные по документам, которые не
      // сходятся с самим платежом, затёрли бы верное. Это либо возврат,
      // оформленный прямо сейчас (повторный запуск увидит его целиком), либо
      // данные, которые разбирает человек.
      const line =
        `${tag}: refunded_amount = ${f.refunded_amount ?? 'нет'}, а по документам ` +
        `возврата ${fmtMoney(amountSum)} — НЕ записано. Если в эту минуту ` +
        'оформляли возврат — запустите шаг ещё раз; если расхождение ' +
        'осталось — разберите платёж и его возвраты вручную';
      console.log(`  ! ${line}`);
      problems.push(line);
      dataStops++;
      stopped++;
      continue;
    }
    const diffs = REFUND_PARTS.filter(([field]) => {
      const have = f[field];
      return typeof have !== 'number' || Math.abs(have - want[field]) >= EPS;
    });
    if (!diffs.length) {
      same++;
      continue;
    }
    console.log(
      `  ${tag}: ` +
        diffs
          .map(([field]) => `${field}: ${f[field] ?? 'нет'} → ${fmtMoney(want[field])}`)
          .join(', '),
    );
    wrote++;
    if (!EXECUTE) continue;
    const fields = {};
    for (const [field] of REFUND_PARTS) fields[field] = num(want[field]);
    const ok = await commitOrReport(
      [
        {
          update: { name: docName(`payments/${pid}`), fields },
          updateMask: { fieldPaths: REFUND_PARTS.map(([field]) => field) },
          // Возврат, оформленный после чтения платежа, сдвинет его время —
          // запись не пройдёт, а не затрёт его части.
          currentDocument: { updateTime: doc.updateTime },
        },
      ],
      tag,
    );
    if (ok) console.log('    записано');
  }
  console.log(
    `  Итого платежей с возвратами ${pids.length}: совпадает ${same}, ` +
      `${EXECUTE ? 'дописано' : 'будет дописано'} ${wrote}, ` +
      `не записано из-за расхождения ${stopped}.`,
  );
}

// ── Шаг visits: «ждёт оплаты», а платёж есть (D4) ──────────────────────────

async function stepVisits() {
  head('visits. Приёмы «ждёт оплаты», по которым уже есть проведённый платёж');
  const visits = await queryEq('visits', 'status', 'awaiting_payment');
  let found = 0;
  let linked = 0;
  for (const doc of visits) {
    const id = docId(doc);
    const f = decodeFields(doc.fields);
    const clinic = typeof f.clinic_id === 'string' ? f.clinic_id : null;
    const paid = (await queryEq('payments', 'visit_id', id))
      .map((d) => ({ id: docId(d), f: decodeFields(d.fields), raw: d.fields || {} }))
      .filter((p) => p.f.clinic_id === clinic && (p.f.status ?? 'paid') === 'paid');
    if (!paid.length) continue;
    found++;
    const tag = `visits/${id} [${clinic ?? '—'} · день ${f.day || '—'}]`;
    const list = paid
      .map((p) => `payments/${p.id} (${fmtMoney(p.f.total)} сом, день ${p.f.day || '—'})`)
      .join(', ');
    if (paid.length > 1) {
      const line =
        `${tag}: ждёт оплаты, а проведённых платежей ${paid.length}: ${list} — ` +
        'возможно, деньги взяли дважды; НЕ привязываю, разберите в кассе (возврат лишнего)';
      console.log(`  ! ${line}`);
      problems.push(line);
      continue;
    }
    const p = paid[0];
    const action = LINK_VISITS
      ? EXECUTE
        ? 'привязываю'
        : 'привязал бы'
      : 'только отчёт (привязка — --link-visits)';
    console.log(`  ${tag}: ждёт оплаты, а платёж уже проведён: ${list} — ${action}`);
    if (!LINK_VISITS) {
      problems.push(`${tag}: ждёт оплаты при проведённом платеже payments/${p.id}`);
      continue;
    }
    linked++;
    if (!EXECUTE) continue;
    // Та же правка, что пропускают правила (visitStatusOk → visitPaymentOk):
    // status paid и payment_id платежа ЭТОГО приёма, своей клиники,
    // проведённого. Закреплённые поля приёма (день, талон, цена, пациент) не
    // трогаются. Момент оплаты — время платежа: деньги взяли тогда.
    const fields = {
      status: str('paid'),
      payment_id: str(p.id),
      updated_by: str(MIGRATION_ACTOR),
    };
    const mask = ['status', 'payment_id', 'updated_by'];
    const transforms = [{ fieldPath: 'updated_at', setToServerValue: 'REQUEST_TIME' }];
    if (p.raw.created_at && 'timestampValue' in p.raw.created_at) {
      fields.paid_at = p.raw.created_at;
      mask.push('paid_at');
    } else {
      transforms.push({ fieldPath: 'paid_at', setToServerValue: 'REQUEST_TIME' });
    }
    const ok = await commitOrReport(
      [
        {
          update: { name: docName(`visits/${id}`), fields },
          updateMask: { fieldPaths: mask },
          updateTransforms: transforms,
          currentDocument: { updateTime: doc.updateTime },
        },
        auditWrite({
          clinicId: clinic,
          module: 'visits',
          entity: 'visit',
          entityId: id,
          action: 'mark_paid',
          summary:
            `Приём отмечен оплаченным миграцией: привязан проведённый ранее ` +
            `платёж (${fmtMoney(p.f.total)} сом) — до обновления отметка не дошла`,
          changes: { status: str('paid'), payment_id: str(p.id) },
        }),
      ],
      tag,
    );
    if (ok) console.log('    записано');
  }
  console.log(
    `  Итого «ждёт оплаты» ${visits.length}: с проведённым платежом ${found}, ` +
      (LINK_VISITS
        ? `${EXECUTE ? 'привязано' : 'будет привязано'} ${linked}.`
        : 'привязка не запрашивалась.'),
  );
}

// ── Главное ─────────────────────────────────────────────────────────────────

async function main() {
  console.log(
    `Миграция «Финансы» · проект ${PROJECT} · ${EXECUTE ? 'ЗАПИСЬ' : 'ПРОВЕРКА (без записи; для записи --execute)'}` +
      ` · шаги: ${STEPS.join(', ')}${AFTER_DEPLOY ? ' · после выкатки' : ''}`,
  );
  const catalog = loadCatalog();
  checkModules();
  console.log(`Каталог ролей и модулей сверен: ${path.dirname(CATALOG_PATH)}`);

  const needStaff = STEPS.includes('staff') || STEPS.includes('registers');
  const staffDocs = needStaff ? await listCollection('staff') : [];
  const clinicDocs =
    STEPS.includes('registers') || STEPS.includes('finance')
      ? await listCollection('clinics')
      : [];
  if (needStaff) console.log(`Прочитано: сотрудников ${staffDocs.length}, клиник ${clinicDocs.length}`);

  // Порядок фиксирован (как в шапке), а не как перечислено в --steps.
  if (STEPS.includes('staff')) await stepStaff(staffDocs, catalog);
  if (STEPS.includes('registers')) {
    await stepRegisters(activeClinics(clinicDocs, staffDocs));
  }
  if (STEPS.includes('finance')) await stepFinance(clinicDocs);
  if (STEPS.includes('invoices')) await stepInvoices();
  if (STEPS.includes('refunds')) await stepRefunds();
  if (STEPS.includes('visits')) await stepVisits();

  head('Итог');
  if (problems.length) {
    console.log(`Требует внимания человека (${problems.length}):`);
    for (const p of problems) console.log(`  - ${p}`);
  } else {
    console.log('Замечаний нет.');
  }
  if (!EXECUTE) console.log('Это была проверка: ничего не записано.');
  if (writeErrors) {
    console.log(`Не записано из-за ошибок или конфликтов: ${writeErrors} — запустите шаг ещё раз.`);
  }
  if (dataStops) {
    console.log(
      `${EXECUTE ? 'Не записано' : 'Не будет записано'} из-за расхождения в данных: ` +
        `${dataStops} — см. «Требует внимания»; запустите шаг ещё раз, а если ` +
        'расхождение осталось — разберите вручную.',
    );
  }
  process.exitCode = writeErrors || dataStops ? 1 : 0;
}

main().catch((e) => {
  console.error(`ОШИБКА: ${e.message}`);
  process.exit(1);
});
