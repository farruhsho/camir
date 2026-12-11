#!/usr/bin/env node
// Полный круг «копия -> файл -> восстановление» на НАСТОЯЩЕМ эмуляторе
// Firestore (сверка 09.12, §3 «Копия»). tool/backup_firestore_test.js
// проверяет скрипты на поддельном Firestore; здесь — тот же REST, что у
// боевой базы, и настоящий файл копии: эмулятор засевается документами всех
// типов значений (вложенные map, массивы, метки времени, большие целые,
// ссылки, -0, NaN, id с кириллицей и пробелами, коллекция больше страницы
// чтения), копия снимается скриптом копии, проверяется --verify,
// восстанавливается скриптом восстановления в ЧИСТЫЙ проект того же
// эмулятора и сравнивается с исходником документ в документ.
//
// Данные — выдуманные: ни одного настоящего пациента.
//
// Запуск (эмулятор — только локальный; порт не 8080, чтобы не мешать
// эмулятору тестов правил):
//   (firebase-tools 15 требует Java 21+; jdk-17 эмулятор не запустит)
//   export JAVA_HOME="$HOME/.jdks/jdk-21.0.12.1+1"; export PATH="$JAVA_HOME/bin:$PATH"
//   firebase emulators:exec --only firestore --project demo-backup-test \
//     --config tool/backup_emulator.firebase.json \
//     "node tool/backup_emulator_roundtrip_test.js"
// или эмулятор уже запущен:
//   FIRESTORE_EMULATOR_HOST=127.0.0.1:8085 node tool/backup_emulator_roundtrip_test.js
//
// Проекты demo-*: эмулятор не связан ни с каким настоящим проектом, а скрипт
// восстановления сам отказывает в боевых именах. Адрес — только localhost
// (checkEmulatorHost): на прод этот тест не смотрит никогда.
//
// Что круг НЕ проверяет и что копия НЕ содержит: учётные записи входа
// (Firebase Authentication) — в копии их нет, после потери проекта их
// заводят заново (документы staff восстанавливаются, пароли и входы — нет);
// файлы Storage; createTime/updateTime (сервер ставит свои).
//
// Код выхода 0 — круг сошёлся.
'use strict';
const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { checkEmulatorHost, Refusal } = require('./backup_firestore.js');

const BACKUP = path.join(__dirname, 'backup_firestore.js');
const RESTORE = path.join(__dirname, 'restore_firestore.js');

function emulatorHost() {
  const raw = process.env.FIRESTORE_EMULATOR_HOST || '';
  if (!raw) {
    console.error(
      'Нет FIRESTORE_EMULATOR_HOST — запустите через firebase emulators:exec (см. начало файла).',
    );
    process.exit(2);
  }
  try {
    return checkEmulatorHost(raw);
  } catch (e) {
    console.error(e instanceof Refusal ? e.message : String(e));
    process.exit(2);
  }
}

const HOST = emulatorHost();
// Свои проекты на каждый запуск — цель восстановления гарантированно пуста.
const RUN = crypto.randomBytes(3).toString('hex');
const SRC = `demo-bk-src-${RUN}`;
const DST = `demo-bk-dst-${RUN}`;
const P = (proj) => `projects/${proj}/databases/(default)/documents`;
const base = (proj) => `http://${HOST}/v1/${P(proj)}`;

async function rest(method, url, body) {
  const res = await fetch(url, {
    method,
    headers: { Authorization: 'Bearer owner', 'Content-Type': 'application/json' },
    // -0 строкой "-0" уходит буквальным -0 (JSON.stringify сам его не пишет).
    body:
      body === undefined
        ? undefined
        : JSON.stringify(body).replace(/([{,])"(doubleValue|latitude|longitude)":"-0"/g, '$1"$2":-0'),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${url} -> ${res.status}: ${text.slice(0, 300)}`);
  return text ? JSON.parse(text, (_k, v) => (typeof v === 'number' && Object.is(v, -0) ? '-0' : v)) : {};
}

// ── Данные ──────────────────────────────────────────────────────────────────

const s = (v) => ({ stringValue: v });
const i = (v) => ({ integerValue: String(v) });
const d = (v) => ({ doubleValue: v });
const ts = (v) => ({ timestampValue: v });
const arr = (...values) => ({ arrayValue: { values } });
const map = (fields) => ({ mapValue: { fields } });

function seed(proj) {
  const ref = (rel) => ({ referenceValue: `${P(proj)}/${rel}` });
  const docs = [];
  const add = (rel, fields) => docs.push({ rel, fields });
  add('clinics/demo_a', {
    name: s('Демо-клиника А'),
    modules: arr(s('lab_workflow'), s('orders')),
    settings: map({ session_hours: i(14), currency: s('KGS'), flags: map({ print_logo: { booleanValue: true } }) }),
    paid_until: ts('2027-01-01T00:00:00Z'),
  });
  add('clinics/demo_b', { name: s('Демо-клиника Б'), modules: { arrayValue: {} }, settings: { mapValue: {} } });
  add('patients/Пациент 1 (демо)', {
    clinic_id: s('demo_a'),
    full_name: s('Тестов Тест Тестович'),
    card_no: i('9007199254740993'),
    balance: d(1500.5),
    whole_double: d(1500),
    neg_zero: d('-0'),
    nan: d('NaN'),
    inf: d('Infinity'),
    nothing: { nullValue: null },
    born: ts('1980-05-17T03:04:05.123456Z'),
    clinic: ref('clinics/demo_a'),
    foreign: { referenceValue: 'projects/other-demo/databases/(default)/documents/x/y' },
    geo: { geoPointValue: { latitude: 42.87, longitude: 74.59 } },
    blob: { bytesValue: 'AAEC/w==' },
    'поле с точкой.и пробелом': s('эмодзи 🩺, слэш \\ и\nперевод строки'),
  });
  add('patients/p2', { clinic_id: s('demo_b'), full_name: s('Демо Второй') });
  add('patients/p-empty', {});
  add('analyses/a1', {
    clinic_id: s('demo_a'),
    patient: ref('patients/p2'),
    results: arr(
      map({ code: s('ALT'), value: d(41.2), unit: s('Ед/л'), at: ts('2026-12-01T10:00:00Z') }),
      map({ code: s('AST'), value: i(38), flags: arr(s('H'), { nullValue: null }) }),
    ),
    revision: map({
      n: i(2),
      reason: s('опечатка'),
      history: arr(map({ n: i(1), at: ts('2026-11-30T09:15:30.5Z'), by: ref('staff/s1') })),
    }),
  });
  add('staff/s1', { clinic_id: s('demo_a'), role: s('lab'), permissions: arr(s('analyses.approve')) });
  add('counters/demo_a__card', { value: i(17) });
  // Больше страницы чтения скрипта копии (300): проверяется постраничное чтение.
  for (let n = 0; n < 340; n++) {
    add(`visits/v${String(n).padStart(4, '0')}`, {
      clinic_id: s(n % 2 ? 'demo_b' : 'demo_a'),
      amount: i(n * 100),
      paid: d(n + 0.25),
      created_at: ts(`2026-12-0${1 + (n % 9)}T0${n % 10}:00:00Z`),
      lines: arr(map({ service: s(`svc-${n % 7}`), qty: i(1 + (n % 3)) })),
    });
  }
  return docs;
}

async function writeAll(proj, docs) {
  for (let k = 0; k < docs.length; k += 200) {
    const writes = docs.slice(k, k + 200).map((x) => ({
      update: { name: `${P(proj)}/${x.rel}`, fields: x.fields },
      currentDocument: { exists: false },
    }));
    const r = await rest('POST', `${base(proj)}:batchWrite`, { writes });
    for (const st of r.status || []) {
      assert.ok(!st.code, `засев ${proj}: ${JSON.stringify(st)}`);
    }
  }
}

async function readAll(proj) {
  const { collectionIds = [] } = await rest('POST', `${base(proj)}:listCollectionIds`, { pageSize: 300 });
  const out = new Map();
  for (const coll of collectionIds) {
    const rows = await rest('POST', `${base(proj)}:runQuery`, {
      structuredQuery: { from: [{ collectionId: coll }] },
    });
    for (const r of rows) {
      if (!r.document) continue;
      out.set(r.document.name.slice(P(proj).length + 1), r.document.fields || {});
    }
  }
  return out;
}

/// Сравнимый вид значения: ключи map по порядку (сервер не обязан их
/// хранить), ссылки на исходный проект — на проект цели.
function canon(v, from, to) {
  if (Array.isArray(v)) return v.map((x) => canon(x, from, to));
  if (v && typeof v === 'object') {
    const o = {};
    for (const k of Object.keys(v).sort()) {
      o[k] =
        k === 'referenceValue' && typeof v[k] === 'string' && v[k].startsWith(`${P(from)}/`)
          ? `${P(to)}/${v[k].slice(P(from).length + 1)}`
          : canon(v[k], from, to);
    }
    return o;
  }
  return v;
}

function node(script, args, env) {
  const r = spawnSync(process.execPath, [script, ...args], {
    env: { ...process.env, TOKEN: '', ...env },
    encoding: 'utf8',
  });
  return { code: r.status, out: r.stdout, all: `${r.stdout}\n${r.stderr}` };
}

async function main() {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'cadmir-roundtrip-'));
  try {
    const keyDir = path.join(tmp, 'key');
    const outDir = path.join(tmp, 'backups');
    fs.mkdirSync(keyDir);
    fs.mkdirSync(outDir);
    const key = path.join(keyDir, 'backup.key');

    const docs = seed(SRC);
    await writeAll(SRC, docs);
    const src = await readAll(SRC);
    assert.strictEqual(src.size, docs.length, 'засев: не все документы на месте');
    assert.strictEqual((await readAll(DST)).size, 0, 'цель не пуста');
    console.log(`Засеяно ${docs.length} документов в ${SRC} (эмулятор ${HOST}).`);

    let r = node(BACKUP, ['--new-key', `--key-file=${key}`]);
    assert.strictEqual(r.code, 0, r.all);

    r = node(BACKUP, [`--key-file=${key}`, `--out=${outDir}`, '--execute', `--emulator=${HOST}`], { PROJECT: SRC });
    assert.strictEqual(r.code, 0, r.all);
    const files = fs.readdirSync(outDir);
    assert.strictEqual(files.length, 1, files.join(', '));
    const file = path.join(outDir, files[0]);
    assert.match(r.out, /учётных записей входа \(Firebase Authentication\)/);
    // В файле — ни одной строки данных открытым текстом (шифр AES-GCM).
    const raw = fs.readFileSync(file);
    assert.ok(!raw.includes(Buffer.from('Тестов Тест')), 'ФИО в файле копии открытым текстом');
    assert.ok(!raw.includes(Buffer.from('опечатка')), 'данные в файле копии открытым текстом');
    console.log(`Копия: ${files[0]}`);

    r = node(BACKUP, [`--key-file=${key}`, `--verify=${file}`, '--max-age-hours=1'], { PROJECT: SRC });
    assert.strictEqual(r.code, 0, r.all);
    assert.match(r.out, new RegExp(`документов ${docs.length}`));

    r = node(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${DST}`, `--emulator=${HOST}`]);
    assert.strictEqual(r.code, 0, `сухой прогон: ${r.all}`);
    assert.strictEqual((await readAll(DST)).size, 0, 'сухой прогон что-то записал');

    r = node(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${DST}`, '--execute', `--emulator=${HOST}`]);
    assert.strictEqual(r.code, 0, `восстановление: ${r.all}`);
    assert.match(r.out, /сверка count\(\) сошлась по всем коллекциям/);

    const dst = await readAll(DST);
    assert.deepStrictEqual([...dst.keys()].sort(), [...src.keys()].sort(), 'набор документов разошёлся');
    for (const [rel, fields] of src) {
      assert.deepStrictEqual(canon(dst.get(rel), DST, DST), canon(fields, SRC, DST), `${rel}: поля разошлись`);
    }
    // Точечно — то, что теряется при «копии через JS-объект».
    const p1 = dst.get('patients/Пациент 1 (демо)');
    assert.strictEqual(p1.card_no.integerValue, '9007199254740993');
    assert.ok('doubleValue' in p1.whole_double, 'дробное 1500 стало целым');
    // -0 здесь не проверяется отдельно: эмулятор сам хранит его как 0 (уже
    // при засеве), а сравнение выше идёт с тем, что эмулятор отдал из
    // исходника. Сохранение -0 скриптами проверяет backup_firestore_test.js.
    assert.strictEqual(p1.nan.doubleValue, 'NaN');
    assert.strictEqual(p1.clinic.referenceValue, `${P(DST)}/clinics/demo_a`);
    assert.strictEqual(p1.foreign.referenceValue, 'projects/other-demo/databases/(default)/documents/x/y');

    // Исходник не тронут восстановлением.
    const srcAfter = await readAll(SRC);
    for (const [rel, fields] of src) {
      assert.deepStrictEqual(canon(srcAfter.get(rel), SRC, SRC), canon(fields, SRC, SRC), `исходник ${rel}`);
    }

    // Повтор в ту же цель: существующее не перезаписывается (код 1 — «записано не всё»).
    await rest('PATCH', `${base(DST)}/patients/p2`, { fields: { marker: s('правка после восстановления') } });
    r = node(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${DST}`, '--execute', `--emulator=${HOST}`]);
    assert.strictEqual(r.code, 1, r.all);
    assert.match(r.out, new RegExp(`Уже были в цели и НЕ перезаписаны: ${docs.length}`));
    assert.deepStrictEqual((await readAll(DST)).get('patients/p2'), { marker: s('правка после восстановления') });

    console.log(
      `Круг сошёлся: ${docs.length} документов в ${new Set([...src.keys()].map((k) => k.split('/')[0])).size} ` +
        'коллекциях — копия, --verify, восстановление в чистый проект, сравнение документ в документ.\n' +
        'Учётных записей входа (Firebase Authentication) в копии нет — их заводят заново.',
    );
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
    for (const proj of [SRC, DST]) {
      try {
        await fetch(`http://${HOST}/emulator/v1/${P(proj)}`, { method: 'DELETE' });
      } catch (_) {
        /* эмулятор уже остановлен */
      }
    }
  }
}

main().then(
  () => {
    process.exitCode = 0;
  },
  (e) => {
    console.error(`FAIL  ${e && e.stack ? e.stack : e}`);
    process.exitCode = 1;
  },
);
