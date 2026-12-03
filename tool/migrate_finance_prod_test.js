#!/usr/bin/env node
// Проверка tool/migrate_finance_prod.js на ПОДДЕЛЬНОМ Firestore
// (tool/migrate_finance_prod_fake.js): сеть и прод не трогаются.
//
//   node tool/migrate_finance_prod_test.js        (из корня репозитория)
//
// Каждый сценарий — отдельный процесс скрипта с той же командной строкой,
// что у оператора. Код выхода 0 — все сценарии прошли.
'use strict';
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const ROOT = path.resolve(__dirname, '..');
const SCRIPT = path.join(__dirname, 'migrate_finance_prod.js');
const FAKE = path.join(__dirname, 'migrate_finance_prod_fake.js');
const P = 'projects/cadmir-erp/databases/(default)/documents/';
const TMP = fs.mkdtempSync(path.join(os.tmpdir(), 'cadmir-migrate-'));

const today = new Date(Date.now() + 6 * 3600e3).toISOString().slice(0, 10);
const yesterday = new Date(Date.now() + 6 * 3600e3 - 86400e3).toISOString().slice(0, 10);

// ── Каталог ролей: настоящий файл, с решением D-1 и без него ────────────────

const D1_CODES = ['payments.create', 'payments.refund', 'payments.discount'];

function catalogDir(name, withD1) {
  const dir = path.join(TMP, name);
  fs.mkdirSync(dir, { recursive: true });
  const src = fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8');
  const at = src.indexOf('roleDirector: <String>[');
  assert.ok(at > 0, 'в role_catalog.dart не найден список директора');
  const end = src.indexOf(']', at);
  let block = src.slice(at, end);
  for (const c of D1_CODES) block = block.split(`'${c}',`).join('');
  if (withD1) {
    block = block.replace(
      'roleDirector: <String>[',
      `roleDirector: <String>[\n    ${D1_CODES.map((c) => `'${c}',`).join(' ')}`,
    );
  }
  fs.writeFileSync(path.join(dir, 'role_catalog.dart'), src.slice(0, at) + block + src.slice(end));
  fs.copyFileSync(
    path.join(ROOT, 'lib/core/auth/clinic_types.dart'),
    path.join(dir, 'clinic_types.dart'),
  );
  return path.join(dir, 'role_catalog.dart');
}
const CATALOG = catalogDir('d1', true);
const CATALOG_NO_D1 = catalogDir('no-d1', false);

// ── Данные ──────────────────────────────────────────────────────────────────

const s = (v) => ({ stringValue: v });
const n = (v) => (Number.isInteger(v) ? { integerValue: String(v) } : { doubleValue: v });
const arr = (xs) => ({ arrayValue: { values: xs.map(s) } });
const ts = (v) => ({ timestampValue: v });
let seq = 0;
const doc = (rel, fields) => ({
  name: P + rel,
  fields,
  updateTime: `2026-12-01T00:00:${String(seq++ % 60).padStart(2, '0')}.000001Z`,
});

const directorOld = [
  'dashboard.view', 'patients.read', 'visits.read', 'analyses.read',
  'fibroscan.read', 'inventory.read', 'payments.read', 'services.read',
  'audit.read', 'followup.view', 'orders.read', 'encounters.read',
  'reports.view', 'attachments.read',
];
const cashierManual = [
  // Владелец снял кассиру возвраты руками — миграция не должна их вернуть.
  'payments.read', 'payments.create', 'services.read', 'patients.read',
  'visits.read', 'visits.update', 'orders.read',
];

function baseDb() {
  return {
    staff: [
      doc('staff/u-dir', { role: s('Директор'), clinic_id: s('default'), permissions: arr(directorOld), full_name: s('СЕКРЕТ ФИО') }),
      doc('staff/u-cash', { role: s('Кассир'), clinic_id: s('default'), permissions: arr(cashierManual), phone: s('+996555000111') }),
      doc('staff/u-doc', { role: s('Врач'), clinic_id: s('default'), permissions: arr(['patients.read']) }),
      doc('staff/u-plat', { role: s(''), clinic_id: s('default'), is_platform_admin: { booleanValue: true } }),
      doc('staff/u-noperm', { role: s('Ресепшен'), clinic_id: s('legacy') }),
    ],
    clinics: [
      doc('clinics/default', { name: s('Цадмир'), modules: arr(['dashboard', 'reception', 'patients', 'analyses', 'fibroscan', 'inventory', 'payments', 'audit', 'catalog']) }),
      doc('clinics/clean', { name: s('Чистая'), modules_v: n(2), modules: arr(['patients', 'reception', 'payments']) }),
      doc('clinics/off', { name: s('Стоп'), active: { booleanValue: false } }),
    ],
    cash_shifts: [
      // default: сегодняшняя открытая + вчерашняя незакрытая («сирота») +
      // закрытые: пересчёт последней закрытой НЕ должен попасть в кассу.
      doc('cash_shifts/sh-today', { clinic_id: s('default'), day: s(today), status: s('open'), opened_at: ts(`${today}T03:00:00Z`) }),
      doc('cash_shifts/sh-orphan', { clinic_id: s('default'), day: s(yesterday), status: s('open'), opening_amount: n(20000) }),
      doc('cash_shifts/sh-c1', { clinic_id: s('default'), day: s('2026-11-28'), status: s('closed'), counted_amount: n(1500.5), closed_at: ts('2026-11-28T12:00:00Z') }),
      doc('cash_shifts/sh-c2', { clinic_id: s('default'), day: s('2026-11-29'), status: s('closed'), counted_amount: n(20000), closed_at: ts('2026-11-29T12:00:00Z') }),
      // clean: сирот нет — пересчёт последней закрытой известен.
      doc('cash_shifts/cl-1', { clinic_id: s('clean'), day: s('2026-11-30'), status: s('closed'), counted_amount: n(7000), closed_at: ts('2026-11-30T12:00:00Z') }),
    ],
    cash_registers: [],
    invoices: [],
    payments: [],
    payment_refunds: [],
    visits: [],
    audit: [],
  };
}

// ── Запуск ──────────────────────────────────────────────────────────────────

let caseNo = 0;
/// [hook] — путь к модулю, который подгружается ПОСЛЕ подделки и
/// оборачивает её fetch: так сотрудник «проводит» операцию ровно в окне
/// между чтением и записью миграции (см. raceHook).
function run(dbOrPath, args, { catalog = CATALOG, hook = null } = {}) {
  const dbPath =
    typeof dbOrPath === 'string' ? dbOrPath : path.join(TMP, `db-${++caseNo}.json`);
  if (typeof dbOrPath !== 'string') fs.writeFileSync(dbPath, JSON.stringify(dbOrPath));
  const commitsPath = path.join(TMP, `commits-${++caseNo}.json`);
  const txlogPath = path.join(TMP, `txlog-${caseNo}.json`);
  const r = spawnSync(
    process.execPath,
    ['-r', FAKE, ...(hook ? ['-r', hook] : []), SCRIPT, ...args, `--catalog=${catalog}`],
    {
      cwd: ROOT,
      env: {
        ...process.env,
        TOKEN: 'fake',
        FAKE_DB: dbPath,
        FAKE_COMMITS: commitsPath,
        FAKE_TXLOG: txlogPath,
      },
      encoding: 'utf8',
    },
  );
  const commits = fs.existsSync(commitsPath)
    ? JSON.parse(fs.readFileSync(commitsPath, 'utf8'))
    : [];
  const tx = fs.existsSync(txlogPath) ? JSON.parse(fs.readFileSync(txlogPath, 'utf8')) : null;
  const after = JSON.parse(fs.readFileSync(dbPath, 'utf8'));
  return { code: r.status, out: r.stdout, err: r.stderr, commits, db: after, dbPath, tx };
}

/// Модуль-перехватчик: при первом запросе, для которого [trigger] (выражение
/// JS над `u` — адрес, `m` — метод, `b` — тело) истинно, СНАЧАЛА проводит
/// [cashierWrites] отдельным commit (как сотрудник с другого компьютера,
/// записью, которую пропускают правила), а потом пропускает сам запрос
/// миграции. Сбой операции сотрудника — сбой теста, а не тихий пропуск.
let hookNo = 0;
function raceHook(trigger, cashierWrites) {
  const file = path.join(TMP, `hook-${++hookNo}.js`);
  fs.writeFileSync(
    file,
    `'use strict';
const BASE = ${JSON.stringify(`https://firestore.googleapis.com/v1/${P}`.replace(/\/$/, ''))};
const orig = global.fetch;
let done = false;
global.fetch = async (url, init = {}) => {
  const u = decodeURIComponent(url);
  const m = init.method || 'GET';
  const b = typeof init.body === 'string' ? init.body : '';
  if (!done && (${trigger})) {
    done = true;
    const r = await orig(BASE + ':commit', {
      method: 'POST',
      body: JSON.stringify({ writes: ${JSON.stringify(cashierWrites)} }),
    });
    if (!r.ok) throw new Error('операция сотрудника не прошла: ' + (await r.text()));
    process.stderr.write('[сотрудник] операция проведена в окне миграции\\n');
  }
  return orig(url, init);
};
`,
  );
  return file;
}

/// Commit миграции — без записей сотрудника из raceHook.
function migrationCommits(r, cashierMark) {
  return r.commits.filter((c) => !c.writes.some((w) => w.update.name.includes(cashierMark)));
}

function fieldsOf(db, rel) {
  const [coll] = rel.split('/');
  const d = (db[coll] || []).find((x) => x.name === P + rel);
  return d ? d.fields : null;
}

const cases = [];
function test(name, fn) {
  cases.push({ name, fn });
}

// ── Сценарии ────────────────────────────────────────────────────────────────

test('без --steps скрипт ничего не делает и печатает обе команды', () => {
  const r = run(baseDb(), ['--execute']);
  assert.strictEqual(r.code, 2);
  assert.match(r.err, /Не указаны шаги/);
  assert.match(r.err, /--steps=staff/);
  assert.match(r.err, /--after-deploy --steps=registers,finance,invoices,refunds,visits/);
  assert.strictEqual(r.commits.length, 0);
});

test('шаги после выкатки без --after-deploy — остановка (D5)', () => {
  for (const step of ['registers', 'finance', 'invoices', 'refunds', 'visits']) {
    const r = run(baseDb(), [`--steps=staff,${step}`, '--execute']);
    assert.strictEqual(r.code, 2, step);
    assert.match(r.err, /только ПОСЛЕ выкатки/, step);
    assert.strictEqual(r.commits.length, 0, step);
  }
});

test('неизвестный шаг и флаг не от того шага — остановка', () => {
  assert.strictEqual(run(baseDb(), ['--steps=all']).code, 2);
  assert.strictEqual(run(baseDb(), ['--steps=staff', '--link-visits']).code, 2);
  assert.strictEqual(run(baseDb(), ['--steps=staff', '--reopen-legacy-paid']).code, 2);
});

test('staff: проверка без --execute ничего не пишет', () => {
  const r = run(baseDb(), ['--steps=staff']);
  assert.strictEqual(r.code, 0, r.err);
  assert.strictEqual(r.commits.length, 0);
  assert.match(r.out, /staff\/u-dir .*\+ .*payments\.create, payments\.refund, payments\.discount/);
});

test('staff: директору — финансовые права и D-1; кассиру ручная настройка не стирается; повтор — без записей', () => {
  const r = run(baseDb(), ['--steps=staff', '--execute']);
  assert.strictEqual(r.code, 0, r.err);
  const dir = fieldsOf(r.db, 'staff/u-dir').permissions.arrayValue.values.map((v) => v.stringValue);
  for (const c of [...directorOld, 'finance.view', 'finance.export', 'cash.adjust',
    'cash.override', 'payroll.manage', 'kkm.manage', ...D1_CODES]) {
    assert.ok(dir.includes(c), `директору не хватает ${c}`);
  }
  const cash = fieldsOf(r.db, 'staff/u-cash').permissions.arrayValue.values.map((v) => v.stringValue);
  assert.ok(cash.includes('kkm.manage'));
  // payments.refund снят владельцем — миграция его НЕ возвращает.
  assert.ok(!cash.includes('payments.refund'));
  assert.ok(!cash.includes('payments.discount'));
  // Записи — только arrayUnion (ничего не удаляется).
  for (const c of r.commits) {
    for (const w of c.writes) {
      assert.deepStrictEqual(w.updateMask.fieldPaths, ['updated_by']);
      assert.ok(w.updateTransforms.some((t) => t.appendMissingElements));
    }
  }
  // Без массива permissions — не трогаем, а называем.
  assert.strictEqual(fieldsOf(r.db, 'staff/u-noperm').permissions, undefined);
  assert.match(r.out, /u-noperm.*массива permissions нет/);
  const again = run(r.dbPath, ['--steps=staff', '--execute']);
  assert.strictEqual(again.code, 0, again.err);
  assert.strictEqual(again.commits.length, 0, 'повторный запуск что-то записал');
});

test('staff: каталог без решения D-1 — остановка, а не молчаливый пропуск', () => {
  const r = run(baseDb(), ['--steps=staff', '--execute'], { catalog: CATALOG_NO_D1 });
  assert.strictEqual(r.code, 2);
  assert.match(r.err, /решение D-1/);
  assert.strictEqual(r.commits.length, 0);
});

test('registers: сирота вне кассы — пересчёт неизвестен (null), без сирот — последний пересчёт (D1)', () => {
  const r = run(baseDb(), ['--after-deploy', '--steps=registers', '--execute']);
  assert.strictEqual(r.code, 0, r.err);
  const def = fieldsOf(r.db, 'cash_registers/default__main');
  assert.deepStrictEqual(def.open_shift_id, s('sh-today'));
  assert.deepStrictEqual(def.last_counted, { nullValue: null });
  assert.deepStrictEqual(def.last_closed_shift_id, { nullValue: null });
  assert.match(r.out, /пересчёт неизвестен: есть незакрытые смены вне кассы/);
  assert.match(r.out, /sh-orphan.*ВНЕ КАССЫ/);
  const clean = fieldsOf(r.db, 'cash_registers/clean__main');
  assert.deepStrictEqual(clean.open_shift_id, { nullValue: null });
  assert.deepStrictEqual(clean.last_counted, n(7000));
  assert.deepStrictEqual(clean.last_closed_shift_id, s('cl-1'));
  assert.strictEqual(fieldsOf(r.db, 'cash_registers/off__main'), null);
  for (const c of r.commits) {
    assert.deepStrictEqual(c.writes[0].currentDocument, { exists: false });
    // Касса пишется в той транзакции, в которой прочитаны смены (RV-MIG-4).
    assert.ok(c.transaction, 'касса записана вне транзакции');
  }
  // Каждая транзакция завершена: commit или rollback. Кассы — default,
  // clean и legacy (клиника сотрудника без документа); приостановленная
  // клиника транзакцию не открывает вовсе.
  assert.deepStrictEqual(r.tx, { begun: 3, committed: 3, rolledBack: 0, open: 0 });
  const again = run(r.dbPath, ['--after-deploy', '--steps=registers', '--execute']);
  assert.strictEqual(again.commits.length, 0, 'повторный запуск что-то записал');
  assert.match(again.out, /касса уже есть/);
  // Касса уже есть — транзакция отпущена, замков на сменах не осталось.
  assert.deepStrictEqual(again.tx, { begun: 3, committed: 0, rolledBack: 3, open: 0 });
  // Проверка без --execute транзакций не открывает.
  const dry = run(baseDb(), ['--after-deploy', '--steps=registers']);
  assert.strictEqual(dry.code, 0, dry.err);
  assert.strictEqual(dry.tx.begun, 0);
});

/// Касса «Цадмир»: вчера закрыта смена с пересчётом 10000, сегодня открыта
/// новая — сирот нет, пересчёт известен.
function registerRaceDb() {
  const db = baseDb();
  db.clinics = [doc('clinics/default', { name: s('Цадмир') })];
  db.staff = [];
  db.cash_shifts = [
    doc('cash_shifts/sh-prev', { clinic_id: s('default'), day: s(yesterday), status: s('closed'), counted_amount: n(10000), closed_at: ts(`${yesterday}T12:00:00Z`) }),
    doc('cash_shifts/sh-today', { clinic_id: s('default'), day: s(today), status: s('open'), opening_amount: n(10000), opened_at: ts(`${today}T03:00:00Z`) }),
  ];
  return db;
}

test('registers: смену закрыли между чтением смен и записью кассы — касса НЕ записана, код 1; повтор считает заново (RV-MIG-4)', () => {
  // Кассир новым клиентом закрывает сегодняшнюю смену с пересчётом 15000,
  // пока кассы нет (правила это пускают), — ровно перед записью кассы.
  const hook = raceHook(
    `m === 'POST' && u.endsWith(':commit') && b.includes('cash_registers/default__main')`,
    [
      {
        update: {
          name: `${P}cash_shifts/sh-today`,
          fields: { status: s('closed'), counted_amount: n(15000), closed_at: ts(`${today}T12:00:00Z`) },
        },
        updateMask: { fieldPaths: ['status', 'counted_amount', 'closed_at'] },
      },
    ],
  );
  const r = run(registerRaceDb(), ['--after-deploy', '--steps=registers', '--execute'], { hook });
  assert.match(r.err, /операция проведена в окне миграции/);
  assert.strictEqual(r.code, 1, r.out + r.err);
  // Раньше здесь лежала касса с замком на закрытой sh-today и last_counted
  // 10000 — и «Замечаний нет», код 0.
  assert.strictEqual(fieldsOf(r.db, 'cash_registers/default__main'), null);
  assert.match(r.out, /cash_registers\/default__main: касса НЕ заведена/);
  assert.match(r.out, /Не записано из-за ошибок или конфликтов: 1/);
  assert.strictEqual(r.tx.open, 0);
  // Смена кассира — как он её закрыл.
  assert.deepStrictEqual(fieldsOf(r.db, 'cash_shifts/sh-today').counted_amount, n(15000));

  const again = run(r.dbPath, ['--after-deploy', '--steps=registers', '--execute']);
  assert.strictEqual(again.code, 0, again.out + again.err);
  const reg = fieldsOf(again.db, 'cash_registers/default__main');
  assert.deepStrictEqual(reg.open_shift_id, { nullValue: null });
  assert.deepStrictEqual(reg.last_counted, n(15000));
  assert.deepStrictEqual(reg.last_closed_shift_id, s('sh-today'));
});

test('registers: без помех касса заводится по сменам — замок на открытой, пересчёт последней закрытой (зеркало RV-MIG-4)', () => {
  const r = run(registerRaceDb(), ['--after-deploy', '--steps=registers', '--execute']);
  assert.strictEqual(r.code, 0, r.out + r.err);
  const reg = fieldsOf(r.db, 'cash_registers/default__main');
  assert.deepStrictEqual(reg.open_shift_id, s('sh-today'));
  assert.deepStrictEqual(reg.last_counted, n(10000));
  assert.deepStrictEqual(reg.last_closed_shift_id, s('sh-prev'));
  assert.match(r.out, /Замечаний нет/);
  assert.deepStrictEqual(r.tx, { begun: 1, committed: 1, rolledBack: 0, open: 0 });
});

test('finance: модуль включается клинике default, повтор — без записей', () => {
  const r = run(baseDb(), ['--after-deploy', '--steps=finance', '--execute']);
  assert.strictEqual(r.code, 0, r.err);
  const f = fieldsOf(r.db, 'clinics/default');
  const mods = f.modules.arrayValue.values.map((v) => v.stringValue);
  assert.ok(mods.includes('finance'));
  assert.ok(mods.includes('payroll'), 'модули v2 старой схемы потерялись');
  assert.deepStrictEqual(f.modules_v, n(2));
  const again = run(r.dbPath, ['--after-deploy', '--steps=finance', '--execute']);
  assert.strictEqual(again.commits.length, 0);
});

function invoicesDb() {
  const db = baseDb();
  db.invoices = [
    // Нет поля: две оплаты, одна с частичным возвратом новой схемы, одна
    // старая полностью возвращённая — 1000 + (800 − 300) + 0 = 1500.
    doc('invoices/inv-add', { clinic_id: s('default'), total: n(5000), status: s('open'), patient_name: s('СЕКРЕТ ФИО') }),
    // Поле есть, но после выкатки посчитано с нуля: 200 вместо 1200.
    doc('invoices/inv-fix', { clinic_id: s('default'), total: n(3000), status: s('open'), paid_amount: n(200) }),
    // Совпадает — не трогаем.
    doc('invoices/inv-same', { clinic_id: s('default'), total: n(1000), status: s('paid'), paid_amount: n(1000), settle_payment_id: s('p-same') }),
    // Старый «оплачен, но долг вернулся»: оплачен 2000, возвращено 500.
    doc('invoices/inv-legacy', { clinic_id: s('default'), total: n(2000), status: s('paid'), settle_payment_id: s('p-leg') }),
    // Аннулирован без оплат: поле 0.
    doc('invoices/inv-cancel', { clinic_id: s('default'), total: n(700), status: s('cancelled') }),
  ];
  db.payments = [
    doc('payments/p-a1', { clinic_id: s('default'), invoice_id: s('inv-add'), total: n(1000), status: s('paid') }),
    doc('payments/p-a2', { clinic_id: s('default'), invoice_id: s('inv-add'), total: n(800), status: s('paid'), refunded_amount: n(300) }),
    doc('payments/p-a3', { clinic_id: s('default'), invoice_id: s('inv-add'), total: n(400), status: s('refunded') }),
    // Чужая клиника с тем же invoice_id — не считается.
    doc('payments/p-alien', { clinic_id: s('other'), invoice_id: s('inv-add'), total: n(99999), status: s('paid') }),
    doc('payments/p-f1', { clinic_id: s('default'), invoice_id: s('inv-fix'), total: n(1000), status: s('paid') }),
    doc('payments/p-f2', { clinic_id: s('default'), invoice_id: s('inv-fix'), total: n(200), status: s('paid') }),
    doc('payments/p-same', { clinic_id: s('default'), invoice_id: s('inv-same'), total: n(1000), status: s('paid') }),
    doc('payments/p-leg', { clinic_id: s('default'), invoice_id: s('inv-legacy'), total: n(2000), status: s('paid'), refunded_amount: n(500) }),
  ];
  return db;
}

test('invoices: paid_amount по формуле A1; расхождение исправлено; проверка без записи', () => {
  const dry = run(invoicesDb(), ['--after-deploy', '--steps=invoices']);
  assert.strictEqual(dry.code, 0, dry.err);
  assert.strictEqual(dry.commits.length, 0);
  assert.match(dry.out, /inv-fix.*\n.*paid_amount: 200 → 1200.*РАСХОЖДЕНИЕ/);

  const r = run(invoicesDb(), ['--after-deploy', '--steps=invoices', '--execute']);
  assert.strictEqual(r.code, 0, r.err);
  assert.deepStrictEqual(fieldsOf(r.db, 'invoices/inv-add').paid_amount, n(1500));
  assert.deepStrictEqual(fieldsOf(r.db, 'invoices/inv-fix').paid_amount, n(1200));
  assert.deepStrictEqual(fieldsOf(r.db, 'invoices/inv-cancel').paid_amount, n(0));
  assert.deepStrictEqual(fieldsOf(r.db, 'invoices/inv-legacy').paid_amount, n(1500));
  // Без флага статус старого счёта не меняется — только называется.
  assert.deepStrictEqual(fieldsOf(r.db, 'invoices/inv-legacy').status, s('paid'));
  assert.match(r.out, /inv-legacy.*--reopen-legacy-paid/);
  // Совпадающий счёт не трогается вовсе.
  const touched = r.commits.flatMap((c) => c.writes.map((w) => w.update.name));
  assert.ok(!touched.includes(P + 'invoices/inv-same'));
  // Каждая запись счёта — только paid_amount и с условием «не менялся».
  for (const c of r.commits) {
    const w = c.writes[0];
    assert.deepStrictEqual(w.updateMask.fieldPaths, ['paid_amount']);
    assert.ok(w.currentDocument.updateTime);
  }
  // Повтор — без записей.
  const again = run(r.dbPath, ['--after-deploy', '--steps=invoices', '--execute']);
  assert.strictEqual(again.commits.length, 0, 'повторный запуск что-то записал');
});

test('invoices: --reopen-legacy-paid переоткрывает старый счёт и пишет журнал', () => {
  const r = run(invoicesDb(), [
    '--after-deploy', '--steps=invoices', '--execute', '--reopen-legacy-paid',
  ]);
  assert.strictEqual(r.code, 0, r.err);
  const f = fieldsOf(r.db, 'invoices/inv-legacy');
  assert.deepStrictEqual(f.status, s('open'));
  assert.deepStrictEqual(f.settle_payment_id, { nullValue: null });
  assert.deepStrictEqual(f.paid_amount, n(1500));
  const audit = r.db.audit.map((d) => d.fields);
  assert.strictEqual(audit.length, 1);
  assert.deepStrictEqual(audit[0].entity_id, s('inv-legacy'));
  assert.deepStrictEqual(audit[0].action, s('status_change'));
  assert.ok(audit[0].created_at.timestampValue);
  // Полностью оплаченный «paid» счёт не переоткрывается.
  assert.deepStrictEqual(fieldsOf(r.db, 'invoices/inv-same').status, s('paid'));
});

test('invoices: платёж во время миграции — запись не проходит (условие), код выхода 1', () => {
  const db = invoicesDb();
  db._hooks = { touchOnQuery: { 'payments.invoice_id=inv-add': 'invoices/inv-add' } };
  const r = run(db, ['--after-deploy', '--steps=invoices', '--execute']);
  assert.strictEqual(r.code, 1);
  assert.match(r.out, /inv-add.*изменился во время миграции/);
  assert.strictEqual(fieldsOf(r.db, 'invoices/inv-add').paid_amount, undefined);
});

test('refunds: части возвратов новой схемы дописываются в платёж; без возвратов — ничего', () => {
  const none = run(baseDb(), ['--after-deploy', '--steps=refunds', '--execute']);
  assert.strictEqual(none.code, 0, none.err);
  assert.strictEqual(none.commits.length, 0);
  assert.match(none.out, /Возвратов новой схемы нет/);

  const db = baseDb();
  db.payments = [
    doc('payments/p-mix', { clinic_id: s('default'), total: n(1000), status: s('paid'), cash_amount: n(400), card_amount: n(600), refunded_amount: n(800) }),
    doc('payments/p-ok', { clinic_id: s('default'), total: n(500), status: s('paid'), refunded_amount: n(100), refunded_cash: n(100), refunded_card: n(0), refunded_transfer: n(0) }),
  ];
  db.payment_refunds = [
    doc('payment_refunds/r1', { clinic_id: s('default'), payment_id: s('p-mix'), amount: n(400), cash_amount: n(400) }),
    doc('payment_refunds/r2', { clinic_id: s('default'), payment_id: s('p-mix'), amount: n(400), cash_amount: n(0), card_amount: n(400) }),
    doc('payment_refunds/r3', { clinic_id: s('default'), payment_id: s('p-ok'), amount: n(100), cash_amount: n(100) }),
  ];
  const r = run(db, ['--after-deploy', '--steps=refunds', '--execute']);
  assert.strictEqual(r.code, 0, r.err);
  const f = fieldsOf(r.db, 'payments/p-mix');
  assert.deepStrictEqual(f.refunded_cash, n(400));
  assert.deepStrictEqual(f.refunded_card, n(400));
  assert.deepStrictEqual(f.refunded_transfer, n(0));
  assert.strictEqual(r.commits.length, 1, 'совпадающий платёж переписан');
  assert.match(r.out, /совпадает 1, дописано 1, не записано из-за расхождения 0/);
  const again = run(r.dbPath, ['--after-deploy', '--steps=refunds', '--execute']);
  assert.strictEqual(again.commits.length, 0);
  assert.strictEqual(again.code, 0, again.out);
});

// ── refunds: гонка с возвратом (RV-MIG-1) ───────────────────────────────────

/// Платёж 1000 сом: наличные 500 + карта 500. Возврат r1 картой 100 уже
/// проведён новым клиентом — правила записали части. [parts] — какими
/// части лежат в платеже (null — частей нет вовсе).
function refundRaceDb(parts = { cash: 0, card: 100, transfer: 0 }) {
  const db = baseDb();
  const p = {
    clinic_id: s('default'), total: n(1000), status: s('paid'), method: s('mixed'),
    cash_amount: n(500), card_amount: n(500), refunded_amount: n(100),
  };
  if (parts) {
    p.refunded_cash = n(parts.cash);
    p.refunded_card = n(parts.card);
    p.refunded_transfer = n(parts.transfer);
  }
  db.payments = [doc('payments/p-race', p)];
  db.payment_refunds = [
    doc('payment_refunds/r1', { clinic_id: s('default'), payment_id: s('p-race'), amount: n(100), cash_amount: n(0), card_amount: n(100), transfer_amount: n(0) }),
  ];
  return db;
}

/// Возврат r2 наличными 500 — пакет, который пропускают правила: документ
/// возврата + части платежа.
const CASHIER_REFUND_R2 = [
  {
    update: {
      name: `${P}payment_refunds/r2`,
      fields: { clinic_id: s('default'), payment_id: s('p-race'), amount: n(500), cash_amount: n(500), card_amount: n(0), transfer_amount: n(0) },
    },
    currentDocument: { exists: false },
  },
  {
    update: {
      name: `${P}payments/p-race`,
      fields: { refunded_amount: n(600), refunded_cash: n(500), refunded_card: n(100), refunded_transfer: n(0) },
    },
    updateMask: { fieldPaths: ['refunded_amount', 'refunded_cash', 'refunded_card', 'refunded_transfer'] },
  },
];

function assertCashierParts(db) {
  const f = fieldsOf(db, 'payments/p-race');
  assert.deepStrictEqual(f.refunded_amount, n(600));
  assert.deepStrictEqual(f.refunded_cash, n(500), 'наличная часть возврата затёрта');
  assert.deepStrictEqual(f.refunded_card, n(100));
  assert.deepStrictEqual(f.refunded_transfer, n(0));
}

test('refunds: возврат между списком и чтением платежа — части не затёрты, «совпадает» (сценарий RV-MIG-1)', () => {
  // Ровно сценарий находки: раньше скрипт писал refunded_cash 500 → 0 и
  // завершался с кодом 0.
  const hook = raceHook(`m === 'GET' && u.endsWith('/payments/p-race')`, CASHIER_REFUND_R2);
  const r = run(refundRaceDb(), ['--after-deploy', '--steps=refunds', '--execute'], { hook });
  assert.match(r.err, /операция проведена в окне миграции/);
  assert.strictEqual(r.code, 0, r.out + r.err);
  assertCashierParts(r.db);
  assert.strictEqual(migrationCommits(r, 'payment_refunds/').length, 0, 'миграция что-то записала');
  assert.match(r.out, /совпадает 1, дописано 0, не записано из-за расхождения 0/);
});

test('refunds: возврат между чтением платежа и выборкой его возвратов — НЕ записано, назван, код 1', () => {
  const hook = raceHook(
    `u.endsWith(':runQuery') && b.includes('"payment_refunds"') && b.includes('p-race')`,
    CASHIER_REFUND_R2,
  );
  const r = run(refundRaceDb(), ['--after-deploy', '--steps=refunds', '--execute'], { hook });
  assert.match(r.err, /операция проведена в окне миграции/);
  assert.strictEqual(r.code, 1, r.out + r.err);
  assertCashierParts(r.db);
  assert.strictEqual(migrationCommits(r, 'payment_refunds/').length, 0, 'миграция что-то записала');
  assert.match(r.out, /payments\/p-race: refunded_amount = 100, а по документам возврата 600 — НЕ записано/);
  assert.match(r.out, /Не записано из-за расхождения в данных: 1/);
  // Повтор, когда возврат уже целиком на месте, — «совпадает» и код 0.
  const again = run(r.dbPath, ['--after-deploy', '--steps=refunds', '--execute']);
  assert.strictEqual(again.code, 0, again.out);
  assert.strictEqual(again.commits.length, 0);
});

test('refunds: возврат после выборки, до записи — условие «платёж не менялся» не пускает, код 1', () => {
  // Частей в платеже нет — шагу есть что дописывать (card 100).
  const hook = raceHook(
    `m === 'POST' && u.endsWith(':commit') && b.includes('payments/p-race')`,
    CASHIER_REFUND_R2,
  );
  const r = run(refundRaceDb(null), ['--after-deploy', '--steps=refunds', '--execute'], { hook });
  assert.match(r.err, /операция проведена в окне миграции/);
  assert.strictEqual(r.code, 1, r.out + r.err);
  assertCashierParts(r.db);
  assert.match(r.out, /payments\/p-race: документ изменился во время миграции — НЕ записано/);
});

test('refunds: refunded_amount не сходится с документами возврата — не пишет ни при проверке, ни при записи, код 1', () => {
  const db = refundRaceDb(null);
  // По платежу числится 300, а документов возврата — на 100.
  db.payments[0].fields.refunded_amount = n(300);
  for (const args of [['--after-deploy', '--steps=refunds'], ['--after-deploy', '--steps=refunds', '--execute']]) {
    const r = run(JSON.parse(JSON.stringify(db)), args);
    assert.strictEqual(r.code, 1, r.out);
    assert.strictEqual(r.commits.length, 0, 'при расхождении что-то записано');
    assert.match(r.out, /refunded_amount = 300, а по документам возврата 100 — НЕ записано/);
    assert.strictEqual(fieldsOf(r.db, 'payments/p-race').refunded_cash, undefined);
  }
});

test('refunds: без помех недостающие части дописываются (зеркало RV-MIG-1)', () => {
  const r = run(refundRaceDb(null), ['--after-deploy', '--steps=refunds', '--execute']);
  assert.strictEqual(r.code, 0, r.out + r.err);
  const f = fieldsOf(r.db, 'payments/p-race');
  assert.deepStrictEqual(f.refunded_cash, n(0));
  assert.deepStrictEqual(f.refunded_card, n(100));
  assert.deepStrictEqual(f.refunded_transfer, n(0));
  assert.ok(r.commits[0].writes[0].currentDocument.updateTime);
});

function visitsDb() {
  const db = baseDb();
  db.visits = [
    doc('visits/v-stuck', { clinic_id: s('default'), status: s('awaiting_payment'), day: s('2026-11-20'), service_price: n(1500), patient_name: s('СЕКРЕТ ФИО') }),
    doc('visits/v-double', { clinic_id: s('default'), status: s('awaiting_payment'), day: s('2026-11-21'), service_price: n(900) }),
    doc('visits/v-refunded', { clinic_id: s('default'), status: s('awaiting_payment'), day: s('2026-11-22'), service_price: n(500) }),
    doc('visits/v-clean', { clinic_id: s('default'), status: s('awaiting_payment'), day: s(today), service_price: n(500) }),
  ];
  db.payments = [
    doc('payments/pv-1', { clinic_id: s('default'), visit_id: s('v-stuck'), total: n(1500), status: s('paid'), day: s('2026-11-20'), created_at: ts('2026-11-20T05:00:00Z') }),
    doc('payments/pv-d1', { clinic_id: s('default'), visit_id: s('v-double'), total: n(900), status: s('paid') }),
    doc('payments/pv-d2', { clinic_id: s('default'), visit_id: s('v-double'), total: n(900), status: s('paid') }),
    doc('payments/pv-r', { clinic_id: s('default'), visit_id: s('v-refunded'), total: n(500), status: s('refunded') }),
  ];
  return db;
}

test('visits: по умолчанию только отчёт; --execute без --link-visits не пишет', () => {
  const r = run(visitsDb(), ['--after-deploy', '--steps=visits', '--execute']);
  assert.strictEqual(r.code, 0, r.err);
  assert.strictEqual(r.commits.length, 0);
  assert.match(r.out, /v-stuck.*payments\/pv-1.*только отчёт/);
  assert.match(r.out, /v-double.*проведённых платежей 2/);
  assert.doesNotMatch(r.out, /v-refunded|v-clean/);
});

test('visits: --link-visits привязывает единственный платёж так, как пускают правила', () => {
  const r = run(visitsDb(), ['--after-deploy', '--steps=visits', '--execute', '--link-visits']);
  assert.strictEqual(r.code, 0, r.err);
  const v = fieldsOf(r.db, 'visits/v-stuck');
  assert.deepStrictEqual(v.status, s('paid'));
  assert.deepStrictEqual(v.payment_id, s('pv-1'));
  assert.deepStrictEqual(v.paid_at, ts('2026-11-20T05:00:00Z'));
  // Закреплённые поля приёма не тронуты.
  assert.deepStrictEqual(v.day, s('2026-11-20'));
  assert.deepStrictEqual(v.service_price, n(1500));
  // Два платежа — не привязываем.
  assert.deepStrictEqual(fieldsOf(r.db, 'visits/v-double').status, s('awaiting_payment'));
  const w = r.commits[0].writes[0];
  assert.deepStrictEqual(
    [...w.updateMask.fieldPaths].sort(),
    ['paid_at', 'payment_id', 'status', 'updated_by'],
  );
  assert.ok(w.currentDocument.updateTime);
  assert.strictEqual(r.db.audit.length, 1);
  const again = run(r.dbPath, ['--after-deploy', '--steps=visits', '--execute', '--link-visits']);
  assert.strictEqual(again.commits.length, 0);
});

test('в выводе нет ФИО и телефонов', () => {
  const db = invoicesDb();
  db.visits = visitsDb().visits;
  const r = run(db, [
    '--after-deploy', '--steps=staff,registers,finance,invoices,refunds,visits',
  ]);
  assert.strictEqual(r.code, 0, r.err);
  assert.doesNotMatch(r.out + r.err, /СЕКРЕТ|\+996/);
});

// ── Прогон ──────────────────────────────────────────────────────────────────

let failed = 0;
for (const c of cases) {
  try {
    c.fn();
    console.log(`ok    ${c.name}`);
  } catch (e) {
    failed++;
    console.log(`FAIL  ${c.name}\n      ${String(e.message).split('\n').join('\n      ')}`);
  }
}
fs.rmSync(TMP, { recursive: true, force: true });
console.log(`\n${cases.length - failed} из ${cases.length} сценариев прошли`);
process.exitCode = failed ? 1 : 0;
