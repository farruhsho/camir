#!/usr/bin/env node
// Проверка tool/staff_rights_dry_run.js на ПОДДЕЛЬНОМ Firestore
// (tool/migrate_finance_prod_fake.js): сеть и прод не трогаются.
//
//   node tool/staff_rights_dry_run_test.js        (из корня репозитория)
//
// Каждый сценарий — отдельный процесс скрипта с той же командной строкой,
// что у владельца. Поверх подделки ставится перехватчик: он пишет журнал
// запросов (проверка «только GET») и умеет уронить чтение. Перехватчик
// отказывается работать, если подделка не подгрузилась: настоящий адрес
// Firestore не должен получить ни одного запроса даже с поддельным токеном.
//
// Главный сценарий — формы профилей прода из маскированного снимка
// 05.12.2026 09:22 UTC (ТЗ фазы 5, 1.6): ожидается код 0. ФИО, почты и
// полные uid снимка сюда не перенесены: uid — первые 6 знаков и выдуманный
// хвост, клиника «Ибн Сина» — выдуманный id.
'use strict';
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const ROOT = path.resolve(__dirname, '..');
const SCRIPT = path.join(__dirname, 'staff_rights_dry_run.js');
const FAKE = path.join(__dirname, 'migrate_finance_prod_fake.js');
const P = 'projects/cadmir-erp/databases/(default)/documents/';
const TMP = fs.mkdtempSync(path.join(os.tmpdir(), 'cadmir-dryrun-'));
const dry = require('./staff_rights_dry_run.js');

// ── Значения REST ───────────────────────────────────────────────────────────

const s = (v) => ({ stringValue: v });
const b = (v) => ({ booleanValue: v });
const arr = (xs) => ({ arrayValue: { values: xs.map(s) } });
const doc = (rel, fields) => ({ name: P + rel, fields, updateTime: '2026-12-05T09:00:00.000001Z' });

// ── Формы прода (снимок 05.12.2026, ТЗ 1.6) ─────────────────────────────────

/// 29 кодов Ресепшена Rr71jv — в порядке снимка (не каталога): множество
/// равно роли, порядок — нет.
const RECEPTION_STORED = [
  'analyses.read', 'analyses.write', 'attachments.read', 'attachments.write',
  'audit.read', 'catalog.manage', 'encounters.read', 'fibroscan.read',
  'fibroscan.write', 'followup.view', 'inventory.manage', 'inventory.read',
  'inventory.write_off', 'orders.read', 'orders.write', 'patients.create',
  'patients.read', 'patients.update', 'payments.create', 'payments.discount',
  'payments.read', 'payments.refund', 'reports.view', 'services.manage',
  'services.read', 'visits.create', 'visits.read', 'visits.update', 'kkm.manage',
];
/// OM22rc №2 (отключён): прежний Ресепшен + kkm.manage от миграции — 18.
const OM22_STORED = [
  'patients.read', 'patients.create', 'patients.update', 'visits.create',
  'visits.read', 'visits.update', 'analyses.read', 'analyses.write',
  'fibroscan.read', 'fibroscan.write', 'payments.read', 'payments.create',
  'payments.refund', 'services.read', 'services.manage', 'audit.read',
  'catalog.manage', 'kkm.manage',
];
/// rdqeee (отключён): старый набор до каталога, без clinics.manage — 21.
const RDQ_STORED = [
  'patients.read', 'patients.create', 'patients.update', 'visits.create',
  'visits.read', 'visits.update', 'dashboard.view', 'inventory.read',
  'inventory.manage', 'inventory.write_off', 'analyses.read', 'analyses.write',
  'fibroscan.read', 'fibroscan.write', 'payments.read', 'payments.create',
  'payments.refund', 'services.read', 'services.manage', 'audit.read',
  'catalog.manage',
];

const IBN = 'ibn_sina_fake_id';
/// Персональные поля — чтобы проверить, что в вывод они не попадают.
const SECRET = { full_name: s('СЕКРЕТ ФИО'), email: s('secret@example.kg'), phone: s('+996555000111') };

function enabledProd() {
  return {
    '4EjN6S': { ...SECRET, role: s('Супер-админ'), clinic_id: s('default'), is_superuser: b(true), is_platform_admin: b(true), disabled: b(false), permissions: arr(['clinics.manage']) },
    SQOkmA: { ...SECRET, role: s('Супер-админ'), clinic_id: s('default'), is_superuser: b(true), is_platform_admin: b(true), disabled: b(false), permissions: arr(['clinics.manage']) },
    Rr71jv: { ...SECRET, role: s('Ресепшен'), clinic_id: s('default'), is_superuser: b(false), is_platform_admin: b(false), disabled: b(false), permissions: arr(RECEPTION_STORED) },
    ofT5Vf: { ...SECRET, role: s('Супер-админ'), clinic_id: s(IBN), is_superuser: b(true), is_platform_admin: b(false), disabled: b(false), permissions: arr([]) },
  };
}
function disabledProd() {
  return {
    B6O9Zk: { ...SECRET, role: s('Супер-админ'), clinic_id: s('default'), is_superuser: b(true), disabled: b(true), permissions: arr([]) },
    // Два РАЗНЫХ документа с одинаковым началом uid (так в снимке).
    'OM22rc~1': { disabled: b(true) },
    'OM22rc~2': { ...SECRET, role: s('Ресепшен'), clinic_id: s('clinic-eye-test'), is_superuser: b(false), is_platform_admin: b(false), disabled: b(true), permissions: arr(OM22_STORED) },
    rdqeee: { ...SECRET, role: s('Супер-админ'), clinic_id: s('default'), is_superuser: b(true), is_platform_admin: b(true), disabled: b(true), permissions: arr(RDQ_STORED) },
  };
}

/// uid: первые 6 знаков — из снимка, хвост выдуман (полный uid в тест не
/// переносится). «~N» различает два документа OM22rc.
function uidOf(key) {
  const [u6, n] = key.split('~');
  return `${u6}${n === '2' ? 'Second' : 'FakeTail'}ForDryRunTest`.slice(0, 28);
}

function staffDocs(profiles) {
  return Object.entries(profiles).map(([k, f]) => doc(`staff/${uidOf(k)}`, f));
}

/// Модули клиник — из того же снимка (не персональные данные). Ни у одной
/// нет «Лабораторного процесса»: у обеих живых клиник кнопки записи анализа
/// без статуса до 5а решались не правами.
const MODULES_DEFAULT = [
  'patients', 'reception', 'payments', 'payroll', 'encounters', 'analyses',
  'attachments', 'messaging', 'inventory', 'service_costing', 'fibroscan',
  'fibrosis_indices', 'therapy', 'dashboard', 'reports', 'finance', 'audit', 'catalog',
];
const MODULES_IBN = [
  'patients', 'reception', 'payments', 'debts', 'encounters', 'analyses',
  'dashboard', 'reports', 'finance', 'audit',
];
/// Клиника с «Лабораторным процессом» — выдуманная, для сравнения.
const LAB = 'lab_fake_id';

function prodDb({ profiles = { ...enabledProd(), ...disabledProd() }, settings = ['default', IBN], withLab = false } = {}) {
  return {
    staff: staffDocs(profiles),
    clinics: [
      doc(`clinics/${IBN}`, { name: s('Ибн Сина'), active: b(true), modules: arr(MODULES_IBN) }),
      doc('clinics/clinic-b', { name: s('Клиника Б (тест)'), active: b(false) }),
      doc('clinics/clinic-eye-test', { name: s('Глазная клиника (тест)'), active: b(false) }),
      doc('clinics/default', { name: s('Цадмир (основная)'), active: b(true), modules: arr(MODULES_DEFAULT) }),
      ...(withLab
        ? [doc(`clinics/${LAB}`, { name: s('Лаборатория (выдумана)'), active: b(true), modules: arr([...MODULES_IBN, 'orders', 'lab_workflow']) })]
        : []),
    ],
    clinic_settings: settings.map((id) => doc(`clinic_settings/${id}`, { clinic_id: s(id) })),
  };
}

// ── Запуск ──────────────────────────────────────────────────────────────────

let caseNo = 0;
const HOOK = path.join(TMP, 'hook.js');
fs.writeFileSync(
  HOOK,
  `'use strict';
const fs = require('fs');
const orig = global.fetch;
// Подделка обязана стоять раньше: без неё запрос ушёл бы на настоящий адрес.
if (typeof orig !== 'function' || !String(orig).includes('поддельный Firestore')) {
  throw new Error('перехватчик: поддельный Firestore не подгружен — запуск остановлен');
}
const reqs = [];
const FAIL = process.env.FAIL_URL || '';
global.fetch = async (url, init = {}) => {
  const u = decodeURIComponent(url);
  reqs.push({ m: init.method || 'GET', u, body: init.body === undefined ? null : String(init.body) });
  if (FAIL && u.includes(FAIL)) {
    return { ok: false, status: 403, text: async () => JSON.stringify({ error: { code: 403, status: 'PERMISSION_DENIED', message: 'Missing or insufficient permissions.' } }) };
  }
  return orig(url, init);
};
process.on('exit', () => fs.writeFileSync(process.env.REQ_LOG, JSON.stringify(reqs)));
`,
);

function run(db, args = [], { env = {}, catalog = null } = {}) {
  const n = ++caseNo;
  const dbPath = path.join(TMP, `db-${n}.json`);
  const commitsPath = path.join(TMP, `commits-${n}.json`);
  const reqPath = path.join(TMP, `req-${n}.json`);
  fs.writeFileSync(dbPath, JSON.stringify(db));
  const r = spawnSync(
    process.execPath,
    ['-r', FAKE, '-r', HOOK, SCRIPT, ...args, ...(catalog ? [`--catalog=${catalog}`] : [])],
    {
      cwd: ROOT,
      env: {
        ...process.env,
        PROJECT: 'cadmir-erp',
        TOKEN: 'fake',
        FAKE_DB: dbPath,
        FAKE_COMMITS: commitsPath,
        REQ_LOG: reqPath,
        FAIL_URL: '',
        ...env,
      },
      encoding: 'utf8',
    },
  );
  const reqs = fs.existsSync(reqPath) ? JSON.parse(fs.readFileSync(reqPath, 'utf8')) : [];
  const commits = fs.existsSync(commitsPath) ? JSON.parse(fs.readFileSync(commitsPath, 'utf8')) : [];
  return { code: r.status, out: r.stdout, err: r.stderr, reqs, commits };
}

/// Строки вывода про профиль [u6] — от его заголовка до следующего.
function block(out, u6) {
  const lines = out.split('\n');
  const i = lines.findIndex((l) => l.startsWith(u6));
  assert.ok(i >= 0, `в выводе нет профиля ${u6}:\n${out}`);
  const rest = lines.slice(i + 1);
  const j = rest.findIndex((l) => !l.startsWith(' ') || !l.trim());
  return [lines[i], ...(j < 0 ? rest : rest.slice(0, j))].join('\n');
}

function assertReadOnly(r) {
  assert.ok(r.reqs.length > 0, 'запросов не было вовсе');
  for (const q of r.reqs) {
    assert.strictEqual(q.m, 'GET', `не GET: ${q.m} ${q.u}`);
    assert.strictEqual(q.body, null, `GET с телом: ${q.u}`);
  }
  assert.deepStrictEqual(r.commits, [], 'запись в базу');
}

function assertNoPersonalData(r) {
  const all = r.out + r.err;
  for (const secret of ['СЕКРЕТ', 'secret@example.kg', '+996555000111', 'FakeTail', 'Second']) {
    assert.ok(!all.includes(secret), `в выводе персональные данные или полный uid: ${secret}`);
  }
}

const cases = [];
function test(name, fn) {
  cases.push({ name, fn });
}

// ── Сценарии: прод ──────────────────────────────────────────────────────────

test('четыре работающих профиля прода — код 0, кнопки не меняются', () => {
  const r = run(prodDb({ profiles: enabledProd() }));
  assert.strictEqual(r.code, 0, r.out + r.err);
  for (const u6 of ['4EjN6S', 'SQOkmA', 'Rr71jv', 'ofT5Vf']) {
    const bl = block(r.out, u6);
    assert.match(bl, /кнопки после 5а: без изменений/, bl);
    assert.doesNotMatch(bl, /база откажет/, bl);
  }
  // Что именно видит каждый — до и после одинаково.
  assert.match(block(r.out, 'Rr71jv'), /клиент сегодня: {2}вход есть; 29 кодов; явных нет\n {2}клиент после 5а: вход есть; 29 кодов; явных нет/);
  assert.match(block(r.out, '4EjN6S'), /после 5а: вход есть; супер-флаг: все коды, кроме явных; явных нет; clinics\.manage/);
  assert.match(block(r.out, 'ofT5Vf'), /после 5а: вход есть; супер-флаг: все коды, кроме явных; явных нет\n/);
  assert.match(r.out, /signature_png: нет ни у одного профиля/);
  assert.match(r.out, /temp_until: нет ни у кого/);
  assert.match(r.out, /Явные коды утверждения у суперов и владельцев: нет/);
  assert.match(r.out, /sessions_valid_after не целым числом: нет/);
  assert.match(r.out, /sessions_valid_after в будущем: нет/);
  assert.match(r.out, /«Цадмир \(основная\)» \[default\] — есть/);
  assert.match(r.out, /«Ибн Сина» \[ibn_sina_fake_id\] — есть/);
  assert.match(r.out, /Код выхода 0/);
  assertReadOnly(r);
  assertNoPersonalData(r);
  // staff, clinics и clinic_settings двух активных клиник — 4 запроса.
  assert.strictEqual(r.reqs.length, 4, JSON.stringify(r.reqs.map((q) => q.u)));
  assert.match(r.out, /запросов 4 \(все GET\), документов 10/);
});

test('весь снимок (с отключёнными) — код 0; расхождение OM22rc·2 названо, но не считается', () => {
  const r = run(prodDb());
  assert.strictEqual(r.code, 0, r.out + r.err);
  assert.match(r.out, /Сотрудников в staff: 8; включённых: 4/);
  // Два документа с одинаковым началом uid различимы.
  assert.match(r.out, /^OM22rc·1 /m);
  assert.match(r.out, /^OM22rc·2 /m);
  const om = block(r.out, 'OM22rc·2');
  assert.match(om, /ОТКЛЮЧЁН/);
  assert.match(om, /клиент после 5а: входа нет \(отключён\)/);
  // ТЗ 1.6: «−11, то есть ровно то, чего правила и так не дают» — если
  // профиль включат обратно. На код выхода не влияет.
  const minus11 =
    '−attachments.read, −attachments.write, −encounters.read, −followup.view, ' +
    '−inventory.manage, −inventory.read, −inventory.write_off, −orders.read, ' +
    '−orders.write, −payments.discount, −reports.view';
  assert.ok(om.includes(`если включить — КНОПКИ МЕНЯЮТСЯ: ${minus11}`), om);
  assert.ok(r.out.includes(`Расхождения у ОТКЛЮЧЁННЫХ (войти не могут; на код выхода не влияют):\n  OM22rc·2: ${minus11}`), r.out);
  // rdqeee (владелец, 21 старый код): clinics.manage выводится из флага,
  // поэтому и «если включить» ничего не меняется (ТЗ 1.6, 4.0 п. 1).
  assert.match(block(r.out, 'rdqeee'), /если включить — кнопки после 5а: без изменений/);
  assert.match(r.out, /Нет поля permissions: OM22rc·1 \(отключён\)/);
  assert.match(r.out, /Код выхода 0/);
  assertReadOnly(r);
  assertNoPersonalData(r);
});

// ── Сценарии: находки ───────────────────────────────────────────────────────

test('включённый Ресепшен с 18 кодами вместо 29 — код 2, названо −11', () => {
  const p = enabledProd();
  p.Rr71jv.permissions = arr(OM22_STORED);
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  const bl = block(r.out, 'Rr71jv');
  assert.match(bl, /КНОПКИ МЕНЯЮТСЯ: −attachments\.read, −attachments\.write, −encounters\.read, −followup\.view, −inventory\.manage, −inventory\.read, −inventory\.write_off, −orders\.read, −orders\.write, −payments\.discount, −reports\.view$/m);
  // Сегодня клиент показывает эти кнопки, а база откажет — сведения.
  assert.match(bl, /клиент СЕГОДНЯ показывает то, что база откажет: attachments\.read/);
  assert.match(r.out, /Находки:\n {2}Rr71jv: кнопки меняются/);
  assert.match(r.out, /Код выхода 2: НЕ выкатывать/);
  assertNoPersonalData(r);
});

test('та же форма после выкатки 5а (--after-5a) — индивидуальные права законны, код 0', () => {
  const p = enabledProd();
  p.Rr71jv.permissions = arr(OM22_STORED);
  const r = run(prodDb({ profiles: p }), ['--after-5a']);
  assert.strictEqual(r.code, 0, r.out + r.err);
  assert.match(r.out, /права из ПРОФИЛЯ/);
  assert.match(block(r.out, 'Rr71jv'), /кнопки после 5а: без изменений/);
});

test('супер с явным кодом утверждения — до 5а код 2 и предупреждение об откате', () => {
  const p = enabledProd();
  p.ofT5Vf.permissions = arr(['analyses.approve']);
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  assert.match(block(r.out, 'ofT5Vf'), /КНОПКИ МЕНЯЮТСЯ: \+analyses\.approve/);
  assert.match(r.out, /ofT5Vf \(включён\): analyses\.approve/);
  assert.match(r.out, /клиент до 5а НЕ выкатывать/);
  // После 5а это законная выдача: код 0, но предупреждение об откате остаётся.
  const after = run(prodDb({ profiles: p }), ['--after-5a']);
  assert.strictEqual(after.code, 0, after.out + after.err);
  assert.match(after.out, /клиент до 5а НЕ выкатывать/);
});

test('temp_until у отключённого — код 2 (записан в обход)', () => {
  const p = { ...enabledProd(), ...disabledProd() };
  p.B6O9Zk.temp_until = { mapValue: { fields: { 'payments.create': { timestampValue: '2100-01-01T00:00:00Z' } } } };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  assert.match(r.out, /temp_until: B6O9Zk/);
  assert.match(r.out, /B6O9Zk: temp_until есть/);
});

test('--after-5e: законная карта temp_until — код 0, карта в обход — код 2', () => {
  const soon = new Date(Date.now() + 3 * 86400 * 1000).toISOString();
  const past = new Date(Date.now() - 86400 * 1000).toISOString();
  const p = { ...enabledProd(), ...disabledProd() };
  p.B6O9Zk.temp_until = { mapValue: { fields: {
    'payments.create': { timestampValue: soon },
    'payments.refund': { timestampValue: past },
  } } };
  const ok = run(prodDb({ profiles: p }), ['--after-5e']);
  assert.strictEqual(ok.code, 0, ok.out + ok.err);
  assert.match(block(ok.out, 'B6O9Zk'), /temp_until: действуют payments\.create до/);
  assert.match(block(ok.out, 'B6O9Zk'), /истекли \(права не дают\): payments\.refund/);
  // Без флага (до 5е) та же карта — находка.
  assert.strictEqual(run(prodDb({ profiles: p }), ['--after-5a']).code, 2);
  for (const [fields, why] of [
    [{ 'staff.manage': { timestampValue: soon } }, /staff\.manage временным не бывает/],
    [{ 'payments.create': { timestampValue: '2100-01-01T00:00:00Z' } }, /дальше 31 дня/],
    [{ 'payments.create': { stringValue: soon } }, /не отметка времени/],
    [{ 'no.such': { timestampValue: soon } }, /вне мастер-списка/],
  ]) {
    p.B6O9Zk.temp_until = { mapValue: { fields } };
    const r = run(prodDb({ profiles: p }), ['--after-5e']);
    assert.strictEqual(r.code, 2, r.out + r.err);
    assert.match(r.out, why);
  }
});

test('sessions_valid_after: не целое — код 2 с типом, целое — код 0', () => {
  const kinds = [
    [{ timestampValue: '2026-12-05T00:00:00Z' }, 'Timestamp'],
    [{ doubleValue: 1764900000.5 }, 'дробное'],
    [{ stringValue: '1764900000' }, 'строка'],
    [{ nullValue: null }, 'null'],
  ];
  for (const [v, word] of kinds) {
    const p = enabledProd();
    p.Rr71jv.sessions_valid_after = v;
    const r = run(prodDb({ profiles: p }));
    assert.strictEqual(r.code, 2, `${word}: ${r.out}`);
    assert.match(r.out, new RegExp(`sessions_valid_after не целым числом: Rr71jv \\(${word}\\)`));
  }
  const p = enabledProd();
  p.Rr71jv.sessions_valid_after = { integerValue: '1764900000' };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 0, r.out + r.err);
});

// Ревью безопасности 5а: до 5а (и до правки правил 5а) супер или владелец
// ставили ДРУГОМУ sessions_valid_after = 2100 правкой профиля. Правила 5а
// этот ключ больше не пропускают, но метка, заложенная ДО выкатки, с 5г
// запирала бы сотрудника навсегда: метка только растёт и не удаляется, а
// новая не может быть позже «сейчас». Прогон перед 5а обязан её назвать.
// Прошедшая целая метка (тест выше) — не находка.
test('sessions_valid_after позже «сейчас» (2100) — код 2, у включённого и у отключённого', () => {
  for (const key of ['Rr71jv', 'B6O9Zk']) {
    const p = { ...enabledProd(), ...disabledProd() };
    p[key].sessions_valid_after = { integerValue: '4102444800' };
    const r = run(prodDb({ profiles: p }));
    assert.strictEqual(r.code, 2, `${key}: ${r.out}${r.err}`);
    assert.ok(r.out.includes(`sessions_valid_after в будущем: ${key} (01.01.2100)`), r.out);
    assert.match(block(r.out, key), /sessions_valid_after в будущем \(01\.01\.2100\)/);
  }
  // Минуту вперёд по часам этого компьютера — не находка: часы владельца
  // могут спешить, а такая метка запирает в худшем случае на минуты.
  const p = enabledProd();
  p.Rr71jv.sessions_valid_after = { integerValue: String(Math.floor(Date.now() / 1000) + 60) };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 0, r.out + r.err);
});

test('включённый врач без поля permissions — теряет всё, код 2', () => {
  const p = enabledProd();
  p.DocNo1 = { role: s('Врач'), clinic_id: s('default'), disabled: b(false) };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  const bl = block(r.out, 'DocNo1');
  assert.match(bl, /поля permissions нет/);
  // Все 13 кодов врача пропадают: запасного пути «права по роли» нет (ТЗ 3.6).
  assert.match(bl, /клиент сегодня: {2}вход есть; 13 кодов[^\n]*\n {2}клиент после 5а: вход есть; 0 кодов/);
  assert.match(bl, /КНОПКИ МЕНЯЮТСЯ: −analyses\.read, −attachments\.read, [^\n]*−visits\.read, −анализ без статуса: «Изменить»\/«Погасить»\/форма$/m);
  assert.match(r.out, /Нет поля permissions: DocNo1 \(включён\)/);
});

test('без роли, но с правами — до 5а не входил, после войдёт: код 2', () => {
  const p = enabledProd();
  p.NoRole = { role: s(''), clinic_id: s('default'), disabled: b(false), permissions: arr(['patients.read']) };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  assert.match(block(r.out, 'NoRole'), /КНОПКИ МЕНЯЮТСЯ: вход: нет \(нет роли\) → есть; \+patients\.read/);
});

test('staff.manage в списке не-супера — смена кнопок, база (с 5д) согласна; clinics.manage не-владельца клиент не берёт', () => {
  const p = enabledProd();
  p.Cash01 = {
    role: s('Кассир'),
    clinic_id: s('default'),
    disabled: b(false),
    permissions: arr([...dry.parseCatalog(fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8')).roles['Кассир'], 'clinics.manage', 'staff.manage']),
  };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  const bl = block(r.out, 'Cash01');
  // Пункт «Сотрудники» открывается по can('staff.manage'). До 5д правила
  // давали сотрудников только суперу и владельцу — была находка «кнопка,
  // которой база откажет». С 5д staff.manage — код мастер-списка, правила
  // проверяют его по списку (hasFixedPerm): база согласна, но смена кнопок
  // — по-прежнему находка (откуда код у кассира — решает человек).
  assert.match(bl, /КНОПКИ МЕНЯЮТСЯ: \+staff\.manage$/m);
  assert.doesNotMatch(bl, /база откажет: staff\.manage/);
  assert.doesNotMatch(r.out, /Cash01: кнопка, которой база откажет: staff\.manage$/m);
  // clinics.manage из списка у не-владельца клиент 5а не берёт
  // (profilePermissions, ТЗ 4.0 п. 1) — «Клиник» у кассира нет и после 5а.
  assert.doesNotMatch(bl, /clinics\.manage/);
});

test('role не строкой у включённого — находка (до 5а вход падал ошибкой)', () => {
  const p = enabledProd();
  p.Rr71jv.role = { integerValue: '5' };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  const bl = block(r.out, 'Rr71jv');
  assert.match(bl, /клиент сегодня: {2}входа нет \(поле role не строка — вход падает ошибкой\)/);
  assert.match(bl, /клиент после 5а: вход есть; 29 кодов/);
  assert.match(r.out, /Rr71jv: role или clinic_id не строка: до 5а вход падает ошибкой/);
});

test('permissions не список или с не-строками у включённого — код 2', () => {
  const p = enabledProd();
  p.Rr71jv.permissions = s('patients.read');
  let r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out);
  assert.match(r.out, /Rr71jv: permissions не список \(строка\)/);
  const q = enabledProd();
  q.Rr71jv.permissions = { arrayValue: { values: [...RECEPTION_STORED.map(s), { integerValue: '7' }] } };
  r = run(prodDb({ profiles: q }));
  assert.strictEqual(r.code, 2, r.out);
  assert.match(r.out, /Rr71jv: в permissions есть элементы не-строки/);
});

// ── Сценарии: сведения, которые кода не меняют ──────────────────────────────

test('signature_png и отсутствие clinic_settings — сведения, код 0', () => {
  const p = enabledProd();
  p.Rr71jv.signature_png = s('iVBORw0KGgo=');
  p.ofT5Vf.signature_png = s('');
  const r = run(prodDb({ profiles: p, settings: ['default'] }));
  assert.strictEqual(r.code, 0, r.out + r.err);
  assert.match(r.out, /signature_png: Rr71jv, ofT5Vf \(пустое\)/);
  assert.match(r.out, /«Ибн Сина» \[ibn_sina_fake_id\] — НЕТ документа настроек/);
  assert.ok(!r.out.includes('iVBORw0KGgo'), 'содержимое факсимиле в выводе');
});

test('разрешение владельцу на медданные (5ж) — сведения в строке клиники, код 0', () => {
  const db = prodDb();
  const soon = new Date(Date.now() + 86400 * 1000).toISOString();
  db.clinic_settings = [
    doc('clinic_settings/default', { clinic_id: s('default') }),
    doc(`clinic_settings/${IBN}`, { clinic_id: s(IBN), platform_medical_read_until: { timestampValue: soon } }),
  ];
  const r = run(db);
  assert.strictEqual(r.code, 0, r.out + r.err);
  assert.match(r.out, /«Ибн Сина» \[ibn_sina_fake_id\] — есть; разрешение на медданные ОТКРЫТО до /);
  assert.match(r.out, /\[default\] — есть; разрешения на медданные владельцу нет \(поля нет\)/);
});

test('medGrantText: нет документа, null, истекло, не Timestamp', () => {
  const now = Math.floor(Date.parse('2026-12-09T00:00:00Z') / 1000);
  assert.strictEqual(dry.medGrantText(false, now), '');
  assert.strictEqual(dry.medGrantText(true, now), '');
  assert.match(dry.medGrantText({ grant: null }, now), /закрыто/);
  assert.match(dry.medGrantText({ grant: '2026-12-01T00:00:00Z' }, now), /истекло/);
  assert.match(dry.medGrantText({ grant: '2026-12-10T00:00:00Z' }, now), /ОТКРЫТО до/);
  assert.match(dry.medGrantText({ grant: 5 }, now), /не Timestamp/);
});

test('клиника сотрудника без документа clinics — проверяются и её настройки', () => {
  const p = enabledProd();
  p.Legacy = { role: s('Ресепшен'), clinic_id: s('legacy'), disabled: b(false), permissions: arr(RECEPTION_STORED) };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 0, r.out + r.err);
  assert.match(r.out, /\[legacy\] \(документа clinics нет\) — НЕТ документа настроек/);
  assert.ok(r.reqs.some((q) => q.u.endsWith('clinic_settings/legacy')));
});

/// Каждая роль каталога одним включённым профилем с сохранёнными правами
/// роли, в клинике [clinic]. Возвращает профили и тег → роль.
function everyRole(clinic) {
  const cat = dry.parseCatalog(fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8'));
  const p = {};
  const roleOf = {};
  let i = 0;
  for (const [role, codes] of Object.entries(cat.roles)) {
    const tag = `Role${String(i++).padStart(2, '0')}`;
    roleOf[tag] = role;
    p[tag] = {
      role: s(role),
      clinic_id: s(clinic),
      disabled: b(false),
      is_superuser: b(role === 'Супер-админ'),
      permissions: arr(codes),
    };
  }
  assert.ok(Object.keys(p).length >= 12, 'ролей в каталоге меньше 12');
  return { p, roleOf, cat };
}

test('каждая роль каталога «как роль», клиника с процессом — кнопки не меняются, код 0', () => {
  // Зеркало формул проверяется на всём каталоге, а не на четырёх профилях:
  // если «сегодня» читает роль не так, как auth_repository, совпадение
  // «список = роль» дало бы разницу.
  const { p } = everyRole(LAB);
  const r = run(prodDb({ profiles: p, withLab: true, settings: ['default', IBN, LAB] }));
  assert.strictEqual(r.code, 0, r.out + r.err);
  // Явные коды заведующего лабораторией видны и до, и после.
  assert.match(r.out, /явные: analyses\.approve, analyses\.verify, lab\.refs\.approve/);
  assert.doesNotMatch(r.out, /анализ без статуса/);
});

test('каждая роль каталога «как роль», «Цадмир» — меняются ровно Директор, Врач и Руководитель (просмотр) (кнопки анализа без статуса)', () => {
  // ТЗ 5.1: actionsByRole уходит, «Изменить»/«Погасить» у записи без
  // статуса — только с analyses.write. Первая версия прогона сравнивала
  // одни коды и давала здесь код 0 — «ни у кого ничего не меняется».
  const { p, roleOf } = everyRole('default');
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  const found = r.out.split('Находки:\n')[1].split('\nКод выхода')[0].trim().split('\n').map((l) => l.trim());
  const changed = found.map((l) => roleOf[l.split(':')[0]]).sort();
  // Фаза 5д: «Руководитель (просмотр)» читает анализы без ввода — как
  // Директор, до 5а кнопки у записи без статуса у него были бы, после — нет.
  // Сотрудников с этой ролью до 5д нет (роль никому не назначается сама).
  assert.deepStrictEqual(changed, ['Врач', 'Директор', 'Руководитель (просмотр)'], r.out);
  for (const l of found) {
    assert.match(l, /: кнопки меняются: −анализ без статуса: «Изменить»\/«Погасить»\/форма$/, l);
  }
  // До 5а эти кнопки — те, которым база откажет (правка без analyses.write).
  const dir = Object.keys(roleOf).find((t) => roleOf[t] === 'Директор');
  assert.match(block(r.out, dir), /клиент СЕГОДНЯ показывает то, что база откажет: анализ без статуса/);
  // У Лаборанта, Ресепшена и супера кнопки остаются.
  for (const role of ['Лаборант', 'Ресепшен', 'Супер-админ']) {
    const t = Object.keys(roleOf).find((x) => roleOf[x] === role);
    assert.match(block(r.out, t), /кнопки после 5а: без изменений/, role);
  }
});

test('Директор «Цадмир» с ввода результатов галочкой — кнопки анализа остаются, код 0', () => {
  // Зеркальная сторона: правило «после 5а — по analyses.write», а не «по
  // роли Директор». Галочка сверх роли до 5а кнопки и так давала (решали
  // правила), после 5а — тоже, но уже по праву.
  const p = enabledProd();
  const cat = dry.parseCatalog(fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8'));
  p.Dir001 = { role: s('Директор'), clinic_id: s('default'), disabled: b(false), permissions: arr([...cat.roles['Директор'], 'analyses.write']) };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  // Галочка analyses.write сверх роли — смена кнопки ввода (+analyses.write),
  // а «Изменить»/«Погасить» у записи без статуса были и остаются.
  const bl = block(r.out, 'Dir001');
  assert.match(bl, /КНОПКИ МЕНЯЮТСЯ: \+analyses\.write$/m, bl);
  assert.doesNotMatch(bl, /анализ без статуса/, bl);
  const q = enabledProd();
  q.Dir002 = { role: s('Директор'), clinic_id: s(LAB), disabled: b(false), permissions: arr(cat.roles['Директор']) };
  const r2 = run(prodDb({ profiles: q, withLab: true, settings: ['default', IBN, LAB] }));
  assert.strictEqual(r2.code, 0, r2.out + r2.err);
  assert.match(block(r2.out, 'Dir002'), /кнопки после 5а: без изменений/);
});

test('код вне каталога в списке — находка, но не «смена кнопок»', () => {
  const p = enabledProd();
  p.Rr71jv.permissions = arr([...RECEPTION_STORED, 'reports.legacy', 'reports.legacy']);
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 2, r.out + r.err);
  const bl = block(r.out, 'Rr71jv');
  // Кнопки по такому коду в приложении нет — «КНОПКИ МЕНЯЮТСЯ» было бы
  // неправдой (первая версия прогона так и писала).
  assert.match(bl, /кнопки после 5а: без изменений/, bl);
  assert.match(bl, /коды вне каталога \(кнопок по ним нет, правила их не проверяют\): reports\.legacy$/m, bl);
  assert.match(r.out, /Rr71jv: коды вне каталога в permissions: reports\.legacy — после 5а они права клиента/);
  // У отключённого — сведения, код не меняется.
  const q = { ...enabledProd(), ...disabledProd() };
  q['OM22rc~2'].permissions = arr([...OM22_STORED, 'reports.legacy']);
  const r2 = run(prodDb({ profiles: q }));
  assert.strictEqual(r2.code, 0, r2.out + r2.err);
  assert.match(r2.out, /OM22rc·2: коды вне каталога reports\.legacy/);
});

test('больше 300 профилей — читаются все страницы', () => {
  const p = enabledProd();
  for (let i = 0; i < 301; i++) p[`Off${String(i).padStart(3, '0')}`] = { disabled: b(true) };
  const r = run(prodDb({ profiles: p }));
  assert.strictEqual(r.code, 0, r.out + r.err);
  assert.match(r.out, /Сотрудников в staff: 305; включённых: 4/);
  assert.strictEqual(r.reqs.filter((q) => /\/staff\?/.test(q.u)).length, 2);
});

// ── Сценарии: прогон не состоялся (код 1) ───────────────────────────────────

test('без токена — код 1, ни одного запроса', () => {
  const r = run(prodDb(), [], { env: { TOKEN: '' } });
  assert.strictEqual(r.code, 1, r.out + r.err);
  assert.match(r.err, /нет токена/);
  assert.match(r.err, /не «0» и не «2»/);
  assert.strictEqual(r.reqs.length, 0);
});

test('--execute и незнакомый параметр — отказ, ни одного запроса', () => {
  let r = run(prodDb(), ['--execute']);
  assert.strictEqual(r.code, 1, r.out + r.err);
  assert.match(r.err, /нет --execute/);
  assert.strictEqual(r.reqs.length, 0);
  r = run(prodDb(), ['--steps=staff']);
  assert.strictEqual(r.code, 1, r.out + r.err);
  assert.match(r.err, /неизвестный параметр/);
  assert.strictEqual(r.reqs.length, 0);
});

test('сбой чтения clinic_settings — код 1, а не «настроек нет»', () => {
  const r = run(prodDb(), [], { env: { FAIL_URL: 'clinic_settings/' } });
  assert.strictEqual(r.code, 1, r.out + r.err);
  assert.match(r.err, /сбой чтения — GET 403: Missing or insufficient permissions/);
  assert.doesNotMatch(r.out, /Код выхода 0/);
});

test('пустая коллекция staff — код 1 (не тот проект — это не «0»)', () => {
  const db = prodDb();
  db.staff = [];
  const r = run(db);
  assert.strictEqual(r.code, 1, r.out + r.err);
  assert.match(r.out, /ни одного профиля/);
});

test('каталог не разобран — код 1 до любого чтения', () => {
  const dir = path.join(TMP, 'broken-catalog');
  fs.mkdirSync(dir, { recursive: true });
  const src = fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8');
  fs.writeFileSync(path.join(dir, 'role_catalog.dart'), src.replace('kRolePermissions =', 'kRolePerms ='));
  fs.copyFileSync(path.join(ROOT, 'lib/core/auth/ui_only_permissions.dart'), path.join(dir, 'ui_only_permissions.dart'));
  const r = run(prodDb(), [], { catalog: path.join(dir, 'role_catalog.dart') });
  assert.strictEqual(r.code, 1, r.out + r.err);
  assert.match(r.err, /не найден kRolePermissions/);
  assert.strictEqual(r.reqs.length, 0);
});

test('перехватчик без подделки останавливает запуск — к настоящему адресу ни шагу', () => {
  // Страховка самой проверки: если путь к подделке сломается, скрипт не
  // должен пойти в сеть даже с поддельным токеном.
  const reqPath = path.join(TMP, 'req-nofake.json');
  const r = spawnSync(process.execPath, ['-r', HOOK, SCRIPT], {
    cwd: ROOT,
    env: { ...process.env, PROJECT: 'cadmir-erp', TOKEN: 'fake', REQ_LOG: reqPath },
    encoding: 'utf8',
  });
  assert.notStrictEqual(r.status, 0);
  assert.match(r.stderr, /поддельный Firestore не подгружен/);
  assert.ok(!fs.existsSync(reqPath), 'перехватчик успел что-то запросить');
});

// ── Чистые функции ──────────────────────────────────────────────────────────

test('разбор каталога: 14 ролей, 41 код, 3 явных; «только интерфейс» — 3', () => {
  // Фаза 5д: + «Руководитель (просмотр)», «Управляющий клиникой»;
  // + staff.manage, settings.manage.
  const cat = dry.parseCatalog(fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8'));
  assert.deepStrictEqual(cat.problems, []);
  assert.strictEqual(Object.keys(cat.roles).length, 14);
  assert.strictEqual(cat.assignable.length, 41);
  assert.deepStrictEqual([...cat.explicit].sort(), ['analyses.approve', 'analyses.verify', 'lab.refs.approve']);
  assert.deepStrictEqual(cat.roles['Супер-админ'], []);
  const ui = dry.parseUiOnly(fs.readFileSync(path.join(ROOT, 'lib/core/auth/ui_only_permissions.dart'), 'utf8'));
  assert.deepStrictEqual([...ui].sort(), ['finance.export', 'followup.view', 'reports.view']);
});

test('формулы: владелец получает clinics.manage по флагу; поля нет — пусто', () => {
  const cat = dry.parseCatalog(fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8'));
  const plat = { role: 'Супер-админ', clinic_id: 'default', is_superuser: true, is_platform_admin: true, permissions: [] };
  assert.ok(dry.clientToday(plat, cat).perms.has('clinics.manage'));
  assert.ok(dry.clientAfter5a(plat).perms.has('clinics.manage'));
  const noField = { role: 'Ресепшен', clinic_id: 'default' };
  assert.strictEqual(dry.clientToday(noField, cat).perms.size, 29);
  assert.strictEqual(dry.clientAfter5a(noField).perms.size, 0);
  assert.ok(dry.clientAfter5a(noField).login, 'с ролью вход есть и без прав');
  // Супер без явного кода: can() даёт всё, кроме явных и clinics.manage.
  const sup = dry.clientAfter5a({ role: 'Супер-админ', clinic_id: 'x', is_superuser: true, permissions: [] });
  const vis = dry.visibleCodes(sup, new Set(['payments.create', 'analyses.approve', 'clinics.manage']), cat.explicit);
  assert.deepStrictEqual([...vis], ['payments.create']);
  // role не строка: до 5а вход падает (Dart: as String?), после — пустая роль.
  assert.strictEqual(dry.clientToday({ role: 5, clinic_id: 'x' }, cat).login, false);
  assert.strictEqual(dry.clientAfter5a({ role: 5, clinic_id: 'x' }).why, 'ни роли, ни прав');
});

test('разбор каталога: код мастер-списка, потерянный разбором ролей, — остановка', () => {
  // Сверка «мастер-список = объединение ролей»: без неё разбор, потерявший
  // код роли, тихо считал бы «клиент сегодня» без него.
  const src = fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8').replace(/\r\n/g, '\n');
  // Код — в конец ИМЕННО kAssignablePermissions (такой же хвост
  // «'kkm.manage',\n];» есть и у kFinancePermissions выше).
  const at = src.indexOf('kAssignablePermissions =');
  const end = src.indexOf('\n];', at);
  assert.ok(at > 0 && end > at, 'не найден kAssignablePermissions');
  const broken = `${src.slice(0, end)}\n  'zzz.lost',${src.slice(end)}`;
  assert.strictEqual(dry.parseCatalog(broken).assignable, undefined, 'разбор с проблемой не отдаёт каталог');
  const cat = dry.parseCatalog(broken);
  assert.deepStrictEqual(cat.problems, ['код zzz.lost мастер-списка не найден ни в одной роли — разбор ролей неполон']);
});

test('rowActionsApply: процесс только у клиники с lab_workflow в списке', () => {
  assert.strictEqual(dry.rowActionsApply(undefined), true, 'нет документа — процесса нет');
  assert.strictEqual(dry.rowActionsApply({ name: 'x' }), true, 'нет списка — шаблон, процесса нет');
  assert.strictEqual(dry.rowActionsApply({ modules: MODULES_DEFAULT }), true);
  assert.strictEqual(dry.rowActionsApply({ modules: [...MODULES_IBN, 'lab_workflow'] }), false);
  assert.strictEqual(dry.rowActionsApply({ modules: ['patients'] }), false, 'нет «Лаборатории» — нет экрана');
  // Формулы до и после 5а.
  const cat = dry.parseCatalog(fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8'));
  const uni = new Set([dry.ROW_ACTIONS]);
  const reader = { login: true, isSuper: false, perms: new Set(['analyses.read']) };
  assert.deepStrictEqual([...dry.visibleCodes(reader, uni, cat.explicit, 'today')], [dry.ROW_ACTIONS]);
  assert.deepStrictEqual([...dry.visibleCodes(reader, uni, cat.explicit, 'after')], []);
  const sup = { login: true, isSuper: true, perms: new Set() };
  assert.deepStrictEqual([...dry.visibleCodes(sup, uni, cat.explicit, 'after')], [dry.ROW_ACTIONS]);
});

test('profilePermissions — зеркало staff_profile.dart', () => {
  // Не-строки и повторы не считаются; clinics.manage у не-владельца
  // отбрасывается, владельцу добавляется по флагу.
  const list = (d) => [...dry.profilePermissions(d)].sort();
  assert.deepStrictEqual(list({ permissions: ['b.x', 7, 'a.y', 'b.x', 'clinics.manage'] }), ['a.y', 'b.x']);
  assert.deepStrictEqual(list({ permissions: [], is_platform_admin: true }), ['clinics.manage']);
  assert.deepStrictEqual(list({ permissions: 'a.y' }), []);
  assert.deepStrictEqual(list({}), []);
  // Не-владелец с одним clinics.manage и без роли не входит: список пуст.
  assert.strictEqual(dry.clientAfter5a({ clinic_id: 'x', permissions: ['clinics.manage'] }).login, false);
});

test('общая таблица формулы «после 5а» — та же, что у клиента (test/p5a_rights_formula_cases.json)', () => {
  // Совпадение с клиентом раньше держал только комментарий «зеркало
  // staff_profile.dart» — и тест выше, ожидания которого написаны здесь же,
  // рукой. Поправь клиент — прогон продолжал бы считать по старой формуле и
  // отвечать «0» там, где кнопки у человека на деле пропадут. Эту таблицу
  // читает и Dart (test/p5a_rights_formula_parity_test.dart): разошлась
  // любая сторона — краснеет её тест.
  const table = JSON.parse(fs.readFileSync(path.join(ROOT, 'test/p5a_rights_formula_cases.json'), 'utf8'));
  const cat = dry.parseCatalog(fs.readFileSync(path.join(ROOT, 'lib/core/auth/role_catalog.dart'), 'utf8'));
  const universe = new Set(table.universe);
  assert.ok(table.universe.some((c) => cat.explicit.has(c)), 'в universe нет явного кода');
  assert.ok(universe.has('clinics.manage'), 'в universe нет clinics.manage');
  assert.ok(table.cases.length >= 10, `таблица подозрительно мала: ${table.cases.length}`);
  for (const c of table.cases) {
    const u = dry.clientAfter5a(c.profile);
    assert.strictEqual(u.login, c.login, `${c.name}: вход (${u.why || 'пускает'})`);
    if (!u.login) continue;
    assert.strictEqual(u.isSuper, c.isSuper, `${c.name}: супер-флаг`);
    assert.deepStrictEqual([...u.perms].sort(), c.permissions, `${c.name}: права`);
    assert.deepStrictEqual([...dry.visibleCodes(u, universe, cat.explicit, 'after')].sort(), c.visible, `${c.name}: кнопки`);
  }
});

// ── Прогон ──────────────────────────────────────────────────────────────────

let failed = 0;
for (const c of cases) {
  try {
    c.fn();
    console.log(`ok   ${c.name}`);
  } catch (e) {
    failed++;
    console.log(`FAIL ${c.name}\n${e.stack || e}`);
  }
}
fs.rmSync(TMP, { recursive: true, force: true });
console.log(`\n${cases.length - failed} из ${cases.length} прошли`);
process.exit(failed ? 1 : 0);
