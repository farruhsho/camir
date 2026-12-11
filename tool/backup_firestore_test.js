#!/usr/bin/env node
// Проверка tool/backup_firestore.js и tool/restore_firestore.js на ПОДДЕЛЬНОМ
// Firestore: сеть и прод не трогаются.
//
//   node tool/backup_firestore_test.js        (из любой папки)
//
// Файл в двух ролях. Запущенный — прогоняет сценарии: каждый сценарий —
// отдельный процесс скрипта с той же командной строкой, что у оператора.
// Подгруженный через `node -r tool/backup_firestore_test.js …` при заданном
// BACKUP_FAKE_DB — подменяет global.fetch поддельным Firestore REST (как
// tool/migrate_finance_prod_fake.js у миграции). Одним файлом — чтобы
// подделка и сценарии, которые на неё опираются, не разъезжались.
//
// Подделка нарочно строже настоящего сервера там, где строгость ловит
// дефект скрипта: целое приходит только строкой (как его отдаёт REST),
// дробное — только числом или NaN/Infinity (строка "-0" значит, что
// отрицательный ноль потерялся по дороге), readTime — только выданный
// сервером. И честна там, где честность ловит дефект: запись без условия
// «документа нет» ПЕРЕЗАПИСЫВАЕТ документ, как настоящий Firestore, — тест
// «существующее не перезаписывается» проверяет поведение скрипта, а не
// подделки. Чтения и записи считаются так, как их тарифицирует Firestore.
//
// Код выхода 0 — все сценарии прошли.
'use strict';
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

if (require.main !== module) {
  if (process.env.BACKUP_FAKE_DB) installFake();
  if (process.env.BACKUP_FAKE_CORRUPT_REREAD) corruptBackupReads();
} else {
  runTests();
}

// ── Поддельный Firestore ────────────────────────────────────────────────────

/// Порча чтения файла копии с диска: так выглядит битый сектор или флешка,
/// отдающая не то, что на неё записали. Скрипт копии обязан заметить это
/// при перечитывании и не оставить файл под именем копии.
function corruptBackupReads() {
  const real = fs.readFileSync;
  fs.readFileSync = function patched(file, ...rest) {
    const out = real.call(fs, file, ...rest);
    if (typeof file === 'string' && file.endsWith('.cadmir-backup') && Buffer.isBuffer(out)) {
      const b = Buffer.from(out);
      b[b.length - 100] ^= 0x01;
      return b;
    }
    return out;
  };
}

function installFake() {
  const DB_PATH = process.env.BACKUP_FAKE_DB;
  const LOG_PATH = process.env.BACKUP_FAKE_LOG;
  const TOKEN = process.env.TOKEN || '';
  const state = JSON.parse(fs.readFileSync(DB_PATH, 'utf8'), keepNegZero);
  const projects = state.projects;
  const faults = state._faults || {};
  const log = { requests: [], reads: {}, writes: {} };
  // Настоящий Firestore или ЛОКАЛЬНЫЙ эмулятор (--emulator): у эмулятора
  // тот же REST, а вместо токена владельца — «Bearer owner».
  const HOST_RE = /^(https:\/\/firestore\.googleapis\.com|http:\/\/(?:127\.0\.0\.1|localhost|\[::1\]):\d+)\/v1\/(.*)$/;
  const READ_TIME = '2026-12-03T08:00:00.123456Z';
  const NOW = '2026-12-03T09:00:00.000001Z';
  const issued = new Set();

  // Своя копия, а не из проверяемого скрипта: дефект там не должен
  // симметрично спрятаться здесь.
  function keepNegZero(_k, v) {
    return typeof v === 'number' && Object.is(v, -0) ? '-0' : v;
  }
  // Внутри подделки -0 хранится строкой "-0" (как его хранит скрипт), а в
  // ответ уходит буквальным -0 — как его отдаёт настоящий Firestore и как
  // JSON.stringify сам не пишет.
  const rawJson = (o) =>
    JSON.stringify(o).replace(/([{,])"(doubleValue|latitude|longitude)":"-0"/g, '$1"$2":-0');
  const respond = (o, status = 200) => ({ ok: status < 300, status, text: async () => rawJson(o) });
  const error = (status, code, message) => respond({ error: { code: status, status: code, message } }, status);
  const prefix = (p) => `projects/${p}/databases/(default)/documents/`;
  const bill = (kind, p, n) => {
    log[kind][p] = (log[kind][p] || 0) + n;
  };
  const sorted = (list) => list.slice().sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));

  function badValue(v) {
    if (!v || typeof v !== 'object') return 'значение не объект';
    if ('integerValue' in v && typeof v.integerValue !== 'string') return 'integerValue не строкой';
    if ('doubleValue' in v) {
      const d = v.doubleValue;
      // "-0" здесь — буквальный -0 после разбора (keepNegZero); строку "-0"
      // в самом теле запроса ловит проверка сырого тела в batchWrite.
      if (typeof d === 'string' && !['NaN', 'Infinity', '-Infinity', '-0'].includes(d)) {
        return `doubleValue строкой «${d}»`;
      }
    }
    if (v.arrayValue && v.arrayValue.values) {
      for (const x of v.arrayValue.values) {
        const b = badValue(x);
        if (b) return b;
      }
    }
    if (v.mapValue && v.mapValue.fields) {
      for (const x of Object.values(v.mapValue.fields)) {
        const b = badValue(x);
        if (b) return b;
      }
    }
    return null;
  }

  global.fetch = async (url, init = {}) => {
    const hm = typeof url === 'string' ? HOST_RE.exec(url) : null;
    if (!hm) {
      throw new Error(`поддельный Firestore: чужой адрес ${url}`);
    }
    const emulator = hm[1].startsWith('http://');
    const method = init.method || 'GET';
    const [pathPart, query = ''] = hm[2].split('?');
    const p = decodeURIComponent(pathPart);
    const m = /^projects\/([^/]+)\/databases\/\(default\)\/documents(.*)$/.exec(p);
    const entry = { method, project: m && m[1], op: '?', coll: null, readTime: null, emulator };
    log.requests.push(entry);
    if (!m) return error(404, 'NOT_FOUND', 'неизвестный путь');
    const [, project, rest] = m;
    const auth = (init.headers || {}).Authorization;
    if (auth !== `Bearer ${emulator ? 'owner' : TOKEN}`) {
      return error(401, 'UNAUTHENTICATED', 'нет токена');
    }
    const db = projects[project];
    if (!db) return error(403, 'PERMISSION_DENIED', 'нет доступа к проекту');
    const raw = typeof init.body === 'string' ? init.body : '';
    const body = raw ? JSON.parse(raw, keepNegZero) : null;
    const checkReadTime = (rt) => {
      entry.readTime = rt || null;
      return rt && !issued.has(rt) ? error(400, 'INVALID_ARGUMENT', 'readTime не выдавался') : null;
    };

    if (rest === ':listCollectionIds' && method === 'POST') {
      entry.op = 'listCollectionIds';
      const bad = checkReadTime(body.readTime);
      if (bad) return bad;
      bill('reads', project, 1);
      const ids = Object.keys(db)
        .filter((c) => db[c].length)
        .sort();
      const size = body.pageSize || 100;
      const from = Number(body.pageToken || 0);
      return respond({
        collectionIds: ids.slice(from, from + size),
        ...(from + size < ids.length ? { nextPageToken: String(from + size) } : {}),
      });
    }
    if (rest === ':runAggregationQuery' && method === 'POST') {
      const q = body.structuredAggregationQuery;
      const coll = q.structuredQuery.from[0].collectionId;
      entry.op = 'count';
      entry.coll = coll;
      const bad = checkReadTime(body.readTime);
      if (bad) return bad;
      const n = (db[coll] || []).length;
      bill('reads', project, Math.max(1, Math.ceil(n / 1000)));
      const rt = body.readTime || READ_TIME;
      issued.add(rt);
      return respond([
        { result: { aggregateFields: { [q.aggregations[0].alias]: { integerValue: String(n) } } }, readTime: rt },
      ]);
    }
    if (rest === ':batchWrite' && method === 'POST') {
      entry.op = 'batchWrite';
      if (/[{,]"(doubleValue|latitude|longitude)":"-0"/.test(raw)) {
        return error(400, 'INVALID_ARGUMENT', 'число строкой «-0»');
      }
      if (faults.batchWriteHttpError && !faults.batchWriteHttpErrorDone) {
        // Постоянная ошибка пакета (не временная): повтор её не вылечит.
        faults.batchWriteHttpErrorDone = true;
        const f = faults.batchWriteHttpError;
        return error(f.status, f.code, 'пакет отклонён');
      }
      const status = [];
      for (const w of body.writes) {
        const name = w.update.name;
        if (!name.startsWith(prefix(project))) {
          status.push({ code: 3, message: 'документ другого проекта' });
          continue;
        }
        const bad = Object.values(w.update.fields || {})
          .map(badValue)
          .find(Boolean);
        if (bad) {
          status.push({ code: 3, message: bad });
          continue;
        }
        const coll = name.slice(prefix(project).length).split('/')[0];
        const list = (db[coll] = db[coll] || []);
        const i = list.findIndex((d) => d.name === name);
        const cd = w.currentDocument;
        if (cd && cd.exists === false && i >= 0) {
          status.push({ code: 6, message: 'Document already exists' });
          continue;
        }
        if (cd && cd.exists === true && i < 0) {
          status.push({ code: 5, message: 'No document to update' });
          continue;
        }
        if (faults.batchWriteSilentDrop > 0) {
          // Сервер ответил «записано», а документа нет: так выглядит любая
          // потеря записи, которую скрипт сам не видит. Её обязана поймать
          // сверка count() после записи.
          faults.batchWriteSilentDrop--;
          status.push({});
          continue;
        }
        const next = { name, fields: w.update.fields || {}, createTime: NOW, updateTime: NOW };
        if (i >= 0) list[i] = next;
        else list.push(next);
        bill('writes', project, 1);
        status.push({});
      }
      if (faults.batchWriteLostResponse > 0) {
        // Записи легли, ответ потерян: так выглядит обрыв связи после commit.
        faults.batchWriteLostResponse--;
        return error(503, 'UNAVAILABLE', 'ответ потерян');
      }
      return respond({ writeResults: body.writes.map(() => ({})), status });
    }
    if (rest === ':runQuery' && method === 'POST') {
      // Чтение документов коллекции страницами (runQuery по __name__ с
      // курсором) — так копия читает и настоящий Firestore, и эмулятор.
      const q = body.structuredQuery || {};
      const coll = q.from && q.from[0] && q.from[0].collectionId;
      entry.op = 'list';
      entry.coll = coll;
      const bad = checkReadTime(body.readTime);
      if (bad) return bad;
      const byName =
        q.orderBy && q.orderBy.length === 1 && q.orderBy[0].field.fieldPath === '__name__' &&
        q.orderBy[0].direction === 'ASCENDING';
      if (!coll || !byName || !q.limit) {
        return error(400, 'INVALID_ARGUMENT', 'подделка понимает только запрос по __name__ с limit');
      }
      if (faults.appendOnFirstList && !faults.appended) {
        // Документ, появившийся «после снимка», который подделка (без
        // версий) всё равно отдаёт: скрипт обязан заметить расхождение с
        // count() и не писать файл.
        faults.appended = true;
        db[faults.appendOnFirstList.coll].push(faults.appendOnFirstList.doc);
      }
      let all = sorted(db[coll] || []);
      if (faults.listExtra && faults.listExtra.coll === coll) {
        // База «выросла» после подсчёта: чтение отдаёт больше, чем count().
        const extra = Array.from({ length: faults.listExtra.n }, (_, i) => ({
          name: `${prefix(project)}${coll}/zz-extra-${String(i).padStart(5, '0')}`,
          fields: {},
          createTime: NOW,
          updateTime: NOW,
        }));
        all = all.concat(extra);
      }
      const after = q.startAt && q.startAt.values && q.startAt.values[0].referenceValue;
      if (after && q.startAt.before !== false) {
        return error(400, 'INVALID_ARGUMENT', 'курсор подделки — только «после» (before: false)');
      }
      const rest2 = after ? all.filter((d) => d.name > after) : all;
      const page = rest2.slice(0, q.limit);
      bill('reads', project, Math.max(1, page.length));
      const rt = body.readTime || NOW;
      return respond(page.length ? page.map((d) => ({ document: d, readTime: rt })) : [{ readTime: rt }]);
    }
    return error(400, 'INVALID_ARGUMENT', `не поддержано: ${method} ${rest}`);
  };

  process.on('exit', () => {
    fs.writeFileSync(DB_PATH, JSON.stringify(state));
    if (LOG_PATH) fs.writeFileSync(LOG_PATH, JSON.stringify(log));
  });
}

// ── Сценарии ────────────────────────────────────────────────────────────────

function runTests() {
  const ROOT = path.resolve(__dirname, '..');
  const BACKUP = path.join(__dirname, 'backup_firestore.js');
  const RESTORE = path.join(__dirname, 'restore_firestore.js');
  const TMP = fs.mkdtempSync(path.join(os.tmpdir(), 'cadmir-backup-test-'));
  const TOKEN = 'ya29.fake-SECRET-TOKEN-0123456789';
  const PROD = 'cadmir-erp';
  const STAND = 'cadmir-stand';
  const CHECK = 'cadmir-restore-check';
  const EMU = '127.0.0.1:8080';
  const P = (proj) => `projects/${proj}/databases/(default)/documents/`;

  // ── Данные: все типы значений Firestore ───────────────────────────────────

  const s = (v) => ({ stringValue: v });
  function doc(proj, rel, fields) {
    const d = {
      name: P(proj) + rel,
      createTime: '2026-11-01T00:00:00.000001Z',
      updateTime: '2026-11-02T00:00:00.000002Z',
    };
    if (fields) d.fields = fields;
    return d;
  }
  function data(proj) {
    const ref = (rel) => ({ referenceValue: P(proj) + rel });
    return {
      patients: [
        doc(proj, 'patients/p1', {
          clinic_id: s('default'),
          full_name: s('СЕКРЕТ ФИО Пациента'),
          phone: s('+996555123456'),
          // Больше 2^53: через число JS стало бы …992.
          card_no: { integerValue: '9007199254740993' },
          zero: { integerValue: '0' },
          neg: { integerValue: '-42' },
          balance: { doubleValue: 1500.5 },
          // Целое по значению, но ДРОБНОЕ по типу — не должно стать integerValue.
          whole_double: { doubleValue: 1500 },
          noise: { doubleValue: 0.30000000000000004 },
          huge: { doubleValue: 1.7976931348623157e308 },
          neg_zero: { doubleValue: '-0' },
          nan: { doubleValue: 'NaN' },
          minus_inf: { doubleValue: '-Infinity' },
          flag: { booleanValue: false },
          nothing: { nullValue: null },
          born: { timestampValue: '1980-05-17T03:04:05.123456Z' },
          clinic_ref: ref('clinics/default'),
          foreign_ref: { referenceValue: 'projects/other-proj/databases/(default)/documents/x/y' },
          geo: { geoPointValue: { latitude: 42.8746, longitude: 74.5698 } },
          // -0 бывает и в точке: широта/долгота — числа, как doubleValue.
          geo_neg_zero: { geoPointValue: { latitude: '-0', longitude: '-0' } },
          blob: { bytesValue: 'AAEC/w==' },
          mixed: {
            arrayValue: {
              values: [
                s('а'),
                { integerValue: '1' },
                { doubleValue: 1 },
                { nullValue: null },
                ref('patients/p-empty'),
                { mapValue: { fields: { x: s('y') } } },
              ],
            },
          },
          empty_arr: { arrayValue: {} },
          empty_map: { mapValue: {} },
          nested: {
            mapValue: {
              fields: {
                'a.b': s('точка в имени поля'),
                поле: {
                  mapValue: {
                    fields: {
                      deep: { arrayValue: { values: [{ timestampValue: '2026-12-01T10:00:00Z' }, ref('staff/u1')] } },
                    },
                  },
                },
              },
            },
          },
          'кавычка"и`обратная': s('эмодзи 🩺 и \\ слэш\nперевод строки'),
        }),
        doc(proj, 'patients/Пациент №2 (копия)', { clinic_id: s('ibn_sina'), full_name: s('СЕКРЕТ Второй') }),
        doc(proj, 'patients/p-empty'),
      ],
      visits: Array.from({ length: 650 }, (_, i) =>
        doc(proj, `visits/v${String(i).padStart(4, '0')}`, {
          clinic_id: s(i % 2 ? 'ibn_sina' : 'default'),
          amount: { integerValue: String(i * 100) },
          paid: { doubleValue: i + 0.5 },
        }),
      ),
      clinics: [
        doc(proj, 'clinics/default', { name: s('Цадмир (основная)') }),
        doc(proj, 'clinics/ibn_sina', { name: s('Ибн Сина') }),
      ],
      staff: [
        doc(proj, 'staff/u1', { clinic_id: s('default'), phone: s('+996555000111'), full_name: s('СЕКРЕТ Сотрудник') }),
        doc(proj, 'staff/u2', { clinic_id: s('ibn_sina') }),
      ],
      counters: [
        doc(proj, 'counters/default__card', { value: { integerValue: '17' } }),
        doc(proj, 'counters/ibn_sina__card', { value: { integerValue: '3' } }),
      ],
      audit: [doc(proj, 'audit/a1', { clinic_id: { nullValue: null }, action: s('login') })],
    };
  }
  const TOTAL = 3 + 650 + 2 + 2 + 2 + 1;
  const baseDb = () => ({ projects: { [PROD]: data(PROD), [STAND]: {} } });

  // ── Запуск ────────────────────────────────────────────────────────────────

  let seq = 0;
  function run(script, args, { db, env = {} } = {}) {
    const n = ++seq;
    const dbPath = typeof db === 'string' ? db : path.join(TMP, `db-${n}.json`);
    if (typeof db !== 'string') fs.writeFileSync(dbPath, JSON.stringify(db || baseDb()));
    const logPath = path.join(TMP, `log-${n}.json`);
    const childEnv = { ...process.env, TOKEN, BACKUP_FAKE_DB: dbPath, BACKUP_FAKE_LOG: logPath, ...env };
    if (!('PROJECT' in env)) delete childEnv.PROJECT;
    const r = spawnSync(process.execPath, ['-r', __filename, script, ...args], {
      cwd: ROOT,
      env: childEnv,
      encoding: 'utf8',
    });
    const log = fs.existsSync(logPath)
      ? JSON.parse(fs.readFileSync(logPath, 'utf8'))
      : { requests: [], reads: {}, writes: {} };
    return {
      code: r.status,
      out: r.stdout,
      err: r.stderr,
      all: `${r.stdout}\n${r.stderr}`,
      db: JSON.parse(fs.readFileSync(dbPath, 'utf8')),
      dbPath,
      log,
    };
  }
  const ops = (r, op) => r.log.requests.filter((x) => x.op === op);

  function mkdir(name) {
    const d = path.join(TMP, name);
    fs.mkdirSync(d, { recursive: true });
    return d;
  }
  function newKey(name) {
    const file = path.join(mkdir(`keys-${name}`), 'backup.key');
    const r = run(BACKUP, ['--new-key', `--key-file=${file}`]);
    assert.strictEqual(r.code, 0, r.all);
    assert.strictEqual(r.log.requests.length, 0, 'создание ключа не ходит в сеть');
    return file;
  }
  /// Копия базы baseDb() — путь к файлу копии и к базе подделки.
  function makeBackup(name, { db } = {}) {
    const key = newKey(name);
    const out = mkdir(`out-${name}`);
    const r = run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--execute'], { db });
    assert.strictEqual(r.code, 0, r.all);
    const files = fs.readdirSync(out);
    assert.deepStrictEqual(files.length, 1, files.join(', '));
    return { key, out, file: path.join(out, files[0]), r };
  }
  /// Ожидаемые поля после восстановления — те же байты JSON, только ссылки
  /// на документы указывают на проект цели.
  function expected(fields, from, to) {
    let t = JSON.stringify(fields || {});
    if (from !== to) {
      t = t.split(`"referenceValue":"${P(from)}`).join(`"referenceValue":"${P(to)}`);
    }
    return t;
  }
  function assertRestored(dbAfter, from, to, only) {
    const src = data(from);
    let n = 0;
    for (const [coll, docs] of Object.entries(src)) {
      for (const d of docs) {
        const rel = d.name.slice(P(from).length);
        if (only && !only(coll, rel, d)) continue;
        const got = (dbAfter.projects[to][coll] || []).find((x) => x.name === P(to) + rel);
        assert.ok(got, `${to}: нет ${rel}`);
        assert.strictEqual(JSON.stringify(got.fields || {}), expected(d.fields, from, to), `${rel}: поля`);
        n++;
      }
    }
    return n;
  }
  const countIn = (dbAfter, proj) =>
    Object.values(dbAfter.projects[proj] || {}).reduce((a, l) => a + l.length, 0);

  /// Путь ключа ВНУТРИ репозитория — его скрипт обязан отказаться создать.
  /// Если защита сломана, файл всё же появится: убрать его сразу, иначе
  /// он останется в рабочей копии (и следующий прогон упадёт не там).
  const IN_REPO_KEY = path.join(ROOT, 'tool', '__backup_test_must_not_exist.key');
  function assertNotCreated(file) {
    if (fs.existsSync(file)) {
      fs.rmSync(file);
      assert.fail(`создан ${file} (удалён тестом)`);
    }
  }
  if (fs.existsSync(IN_REPO_KEY)) fs.rmSync(IN_REPO_KEY);

  const cases = [];
  const test = (name, fn) => cases.push({ name, fn });

  test('новый ключ: создаётся вне репозитория, не перезаписывается, в репозитории — отказ без файла', () => {
    const key = newKey('nk');
    const before = fs.readFileSync(key, 'utf8');
    assert.match(before, /^CADMIR-BACKUP-KEY v1\n[A-Za-z0-9+/]{43}=\n$/);
    const again = run(BACKUP, ['--new-key', `--key-file=${key}`]);
    assert.strictEqual(again.code, 2, again.all);
    assert.match(again.err, /не перезаписываю/);
    assert.strictEqual(fs.readFileSync(key, 'utf8'), before);
    const r = run(BACKUP, ['--new-key', `--key-file=${IN_REPO_KEY}`]);
    assertNotCreated(IN_REPO_KEY);
    assert.strictEqual(r.code, 2, r.all);
    assert.match(r.err, /внутри рабочей копии git/);
    const out = mkdir('out-nk');
    const nearOut = run(BACKUP, ['--new-key', `--key-file=${path.join(out, 'k.key')}`, `--out=${out}`]);
    assert.strictEqual(nearOut.code, 2, nearOut.all);
    assert.ok(!fs.existsSync(path.join(out, 'k.key')));
  });

  test('копия: по умолчанию сухой прогон — только count(), документы не читаются, файла нет', () => {
    const key = newKey('dry');
    const out = mkdir('out-dry');
    const r = run(BACKUP, [`--key-file=${key}`, `--out=${out}`]);
    assert.strictEqual(r.code, 0, r.all);
    assert.match(r.out, /Сухой прогон/);
    assert.match(r.out, /visits\s+650/);
    assert.match(r.out, new RegExp(`ВСЕГО\\s+${TOTAL}`));
    assert.match(r.out, /В копии НЕТ/);
    assert.strictEqual(ops(r, 'list').length, 0, 'сухой прогон читал документы');
    assert.strictEqual(ops(r, 'batchWrite').length, 0);
    assert.deepStrictEqual(fs.readdirSync(out), []);
  });

  test('копия: выход за --max-reads — отказ словами до чтения документов, файла нет', () => {
    const key = newKey('quota');
    const out = mkdir('out-quota');
    for (const extra of [['--execute'], []]) {
      const r = run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--max-reads=100', ...extra]);
      assert.strictEqual(r.code, 2, r.all);
      assert.match(r.err, /больше предела --max-reads=100/);
      assert.match(r.err, /Квота Spark — 50000 чтений в сутки/);
      assert.match(r.err, /остановит их до сброса квоты/);
      assert.match(r.err, /Документы НЕ читались/);
      assert.strictEqual(ops(r, 'list').length, 0, 'документы читались при отказе по квоте');
      assert.deepStrictEqual(fs.readdirSync(out), []);
    }
    const huge = run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--max-reads=60000']);
    assert.strictEqual(huge.code, 2, huge.all);
    assert.strictEqual(huge.log.requests.length, 0);
  });

  test('копия: ключ в репозитории, ключ в папке копий, папка копий в репозитории — отказ, сеть не тронута', () => {
    const key = newKey('paths');
    const out = mkdir('out-paths');
    const a = run(BACKUP, [`--key-file=${IN_REPO_KEY}`, `--out=${out}`, '--execute']);
    assertNotCreated(IN_REPO_KEY);
    assert.strictEqual(a.code, 2, a.all);
    assert.match(a.err, /внутри рабочей копии git/);
    const nearKey = path.join(out, 'backup.key');
    fs.copyFileSync(key, nearKey);
    const b = run(BACKUP, [`--key-file=${nearKey}`, `--out=${out}`, '--execute']);
    assert.strictEqual(b.code, 2, b.all);
    assert.match(b.err, /в папке копий/);
    fs.rmSync(nearKey);
    // Обратная вложенность: папка копий ВНУТРИ папки ключа — тоже рядом.
    const keyHome = mkdir('keyhome');
    const homeKey = path.join(keyHome, 'backup.key');
    fs.copyFileSync(key, homeKey);
    const homeOut = path.join(keyHome, 'backups');
    fs.mkdirSync(homeOut);
    const d = run(BACKUP, [`--key-file=${homeKey}`, `--out=${homeOut}`, '--execute']);
    assert.strictEqual(d.code, 2, d.all);
    assert.match(d.err, /внутри папки ключа/);
    assert.deepStrictEqual(fs.readdirSync(homeOut), []);
    const dk = run(BACKUP, ['--new-key', `--key-file=${path.join(keyHome, 'k2.key')}`, `--out=${homeOut}`]);
    assert.strictEqual(dk.code, 2, dk.all);
    assert.ok(!fs.existsSync(path.join(keyHome, 'k2.key')), 'ключ создан рядом с копиями');
    const c = run(BACKUP, [`--key-file=${key}`, `--out=${path.join(ROOT, 'tool')}`, '--execute']);
    for (const f of fs.readdirSync(path.join(ROOT, 'tool'))) {
      if (f.endsWith('.cadmir-backup') || f.endsWith('.part')) assertNotCreated(path.join(ROOT, 'tool', f));
    }
    assert.strictEqual(c.code, 2, c.all);
    assert.match(c.err, /Папка копий .* внутри рабочей копии git/);
    for (const r of [a, b, c, d, dk]) assert.strictEqual(r.log.requests.length, 0, 'отказ ходил в сеть');
    assert.deepStrictEqual(fs.readdirSync(out), []);
  });

  test('копия → стенд: все типы байт в байт, ссылки на стенд, один снимок, оценка чтений сверху', () => {
    const { key, file, r: b } = makeBackup('rt');
    assert.ok(file.endsWith('.cadmir-backup'));
    assert.ok(!fs.existsSync(`${file}.part`));
    assert.match(b.out, /проверено: файл перечитан с диска и расшифрован/);
    assert.strictEqual(ops(b, 'batchWrite').length, 0, 'копия писала в базу');
    // Один снимок: все чтения документов и все подсчёты после первого — на
    // момент, выданный сервером первым count().
    const lists = ops(b, 'list');
    assert.strictEqual(lists.filter((x) => x.coll === 'visits').length, 3, 'visits: 650 по 300 — три страницы');
    const rts = new Set(lists.map((x) => x.readTime));
    assert.strictEqual(rts.size, 1);
    const rt = [...rts][0];
    assert.ok(rt);
    assert.ok(ops(b, 'count').slice(1).every((x) => x.readTime === rt), 'подсчёт не на момент снимка');
    assert.strictEqual(ops(b, 'listCollectionIds').pop().readTime, rt);
    const est = Number(/всего за запуск\s+≈ (\d+)/.exec(b.out)[1]);
    assert.ok(b.log.reads[PROD] <= est, `прочитано ${b.log.reads[PROD]} > оценки ${est}`);

    const dry = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`], { db: b.dbPath });
    assert.strictEqual(dry.code, 0, dry.all);
    assert.match(dry.out, /Сухой прогон: ничего не записано/);
    assert.strictEqual(ops(dry, 'batchWrite').length, 0);
    assert.strictEqual(countIn(dry.db, STAND), 0);

    const wet = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--execute'], {
      db: b.dbPath,
    });
    assert.strictEqual(wet.code, 0, wet.all);
    assert.strictEqual(assertRestored(wet.db, PROD, STAND), TOTAL);
    assert.strictEqual(countIn(wet.db, STAND), TOTAL);
    assert.strictEqual(wet.log.writes[STAND], TOTAL);
    assert.match(wet.out, /Ссылок на документы переписано с cadmir-erp на cadmir-stand: 3/);
    assert.match(wet.out, /других проектов \(оставлены как есть\): 1/);
    assert.match(wet.out, /сверка count\(\) сошлась по всем коллекциям/);
    const p1 = wet.db.projects[STAND].patients.find((x) => x.name.endsWith('/p1')).fields;
    assert.strictEqual(p1.card_no.integerValue, '9007199254740993');
    assert.deepStrictEqual(p1.whole_double, { doubleValue: 1500 });
    assert.strictEqual(p1.neg_zero.doubleValue, '-0');
    assert.deepStrictEqual(p1.geo_neg_zero, { geoPointValue: { latitude: '-0', longitude: '-0' } });
    assert.strictEqual(p1.clinic_ref.referenceValue, `${P(STAND)}clinics/default`);
    // Боевая база восстановлением на стенд не тронута.
    assert.strictEqual(wet.log.writes[PROD], undefined);
    assert.strictEqual(assertRestored(wet.db, PROD, PROD), TOTAL);

    // Повтор в тот же стенд: существующее не перезаписывается.
    const db2 = wet.db;
    const marked = db2.projects[STAND].patients.find((x) => x.name.endsWith('/p1'));
    marked.fields = { marker: s('правка на стенде') };
    fs.writeFileSync(b.dbPath, JSON.stringify(db2));
    const again = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--execute'], {
      db: b.dbPath,
    });
    assert.strictEqual(again.code, 1, again.all);
    assert.match(again.out, new RegExp(`Уже были в цели и НЕ перезаписаны: ${TOTAL}`));
    const kept = again.db.projects[STAND].patients.find((x) => x.name.endsWith('/p1'));
    assert.deepStrictEqual(kept.fields, { marker: s('правка на стенде') });
    assert.strictEqual(again.log.writes[STAND], undefined);
  });

  test('боевой проект: без флага — отказ без сети; с флагом в непустой — отказ без записи; в пустой — байт в байт', () => {
    const { key, file } = makeBackup('prod');
    const noFlag = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${PROD}`, '--execute']);
    assert.strictEqual(noFlag.code, 2, noFlag.all);
    assert.match(noFlag.err, /БОЕВОЙ проект/);
    assert.strictEqual(noFlag.log.requests.length, 0, 'отказ по боевому проекту ходил в сеть');

    const busy = run(RESTORE, [
      `--in=${file}`, `--key-file=${key}`, `--project=${PROD}`, '--execute', '--i-know-this-is-production',
    ]);
    assert.strictEqual(busy.code, 2, busy.all);
    assert.match(busy.err, /в боевом проекте cadmir-erp уже есть документы/);
    assert.strictEqual(ops(busy, 'batchWrite').length, 0);
    assert.ok(busy.log.requests.every((x) => x.op === 'count'));

    const wrongFlag = run(RESTORE, [
      `--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--i-know-this-is-production',
    ]);
    assert.strictEqual(wrongFlag.code, 2, wrongFlag.all);
    assert.strictEqual(wrongFlag.log.requests.length, 0);

    const lost = run(
      RESTORE,
      [`--in=${file}`, `--key-file=${key}`, `--project=${PROD}`, '--execute', '--i-know-this-is-production'],
      { db: { projects: { [PROD]: {} } } },
    );
    assert.strictEqual(lost.code, 0, lost.all);
    assert.strictEqual(assertRestored(lost.db, PROD, PROD), TOTAL);
    assert.doesNotMatch(lost.out, /переписано/);
  });

  test('не тот ключ — отказ; подставленный id ключа в заголовке — отказ проверкой GCM; сеть не тронута', () => {
    const { file } = makeBackup('wk');
    const other = newKey('wk-other');
    const r = run(RESTORE, [`--in=${file}`, `--key-file=${other}`, `--project=${STAND}`]);
    assert.strictEqual(r.code, 2, r.all);
    assert.match(r.err, /Ключ не тот/);
    assert.strictEqual(r.log.requests.length, 0);

    const forgedKey = path.join(mkdir('keys-wk-probe'), 'k.key');
    const otherId = /id ([0-9a-f]{16})\)/.exec(run(BACKUP, ['--new-key', `--key-file=${forgedKey}`]).out);
    assert.ok(otherId);
    const buf = fs.readFileSync(file);
    const nl = buf.indexOf(0x0a, 'CADMIR-FIRESTORE-BACKUP\n'.length);
    const header = JSON.parse(buf.subarray(24, nl).toString('utf8'));
    const forged = Buffer.concat([
      buf.subarray(0, 24),
      Buffer.from(JSON.stringify({ ...header, key_id: otherId[1] })),
      buf.subarray(nl),
    ]);
    const forgedFile = path.join(mkdir('forged'), 'forged.cadmir-backup');
    fs.writeFileSync(forgedFile, forged);
    const g = run(RESTORE, [`--in=${forgedFile}`, `--key-file=${forgedKey}`, `--project=${STAND}`]);
    assert.strictEqual(g.code, 2, g.all);
    assert.match(g.err, /проверка подлинности AES-GCM не прошла/);
    assert.strictEqual(g.log.requests.length, 0);
  });

  test('подмена копии: байт шифротекста, число в манифесте, обрезанный файл — отказ, ничего не записано', () => {
    const { key, file } = makeBackup('tamper');
    const buf = fs.readFileSync(file);
    const dir = mkdir('tampered');
    const variants = {
      body: (() => {
        const b = Buffer.from(buf);
        b[b.length - 200] ^= 0x01;
        return b;
      })(),
      manifest: Buffer.from(buf.toString('latin1').replace('"visits":650', '"visits":651'), 'latin1'),
      truncated: buf.subarray(0, buf.length - 7),
      tag: (() => {
        const b = Buffer.from(buf);
        b[b.length - 1] ^= 0x80;
        return b;
      })(),
    };
    assert.notDeepStrictEqual(variants.manifest, buf, 'подмена манифеста не удалась');
    for (const [name, bytes] of Object.entries(variants)) {
      const f = path.join(dir, `${name}.cadmir-backup`);
      fs.writeFileSync(f, bytes);
      const r = run(RESTORE, [`--in=${f}`, `--key-file=${key}`, `--project=${STAND}`, '--execute']);
      assert.strictEqual(r.code, 2, `${name}: ${r.all}`);
      assert.match(r.err, /повреждена или подменена/, name);
      assert.strictEqual(r.log.requests.length, 0, `${name}: ходил в сеть`);
      assert.strictEqual(countIn(r.db, STAND), 0, name);
    }
  });

  test('предел записей: больше --max-writes — отказ до записи; больше квоты Spark — отказ', () => {
    const { key, file } = makeBackup('mw');
    const r = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--execute', '--max-writes=10']);
    assert.strictEqual(r.code, 2, r.all);
    assert.match(r.err, /больше предела --max-writes=10/);
    assert.match(r.err, /частями/);
    assert.strictEqual(r.log.requests.length, 0);
    const big = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--max-writes=20001']);
    assert.strictEqual(big.code, 2, big.all);
  });

  test('ответ на пакет записи потерян: повтор не принимает свои записи за чужие, сверка сходится', () => {
    const { key, file, r: b } = makeBackup('lost');
    const db = JSON.parse(fs.readFileSync(b.dbPath, 'utf8'));
    db._faults = { batchWriteLostResponse: 1 };
    const r = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--execute'], { db });
    assert.strictEqual(r.code, 0, r.all);
    assert.match(r.out, /Подтверждено повтором: 200/);
    assert.doesNotMatch(r.out, /Уже были в цели/);
    assert.strictEqual(assertRestored(r.db, PROD, STAND), TOTAL);
  });

  test('--clinic: только документы клиники; без клиники — названы числом и не восстанавливаются', () => {
    const { key, file } = makeBackup('clinic');
    const r = run(RESTORE, [
      `--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--execute', '--clinic=ibn_sina',
    ]);
    assert.strictEqual(r.code, 0, r.all);
    assert.match(r.out, /Не отнесены ни к одной клинике и НЕ восстанавливаются \(--clinic\): audit — 1, patients — 1/);
    const mine = (coll, rel, d) => {
      const id = rel.split('/')[1];
      const c = d.fields && d.fields.clinic_id && d.fields.clinic_id.stringValue;
      return c === 'ibn_sina' || rel === 'clinics/ibn_sina' || id.startsWith('ibn_sina__');
    };
    const n = assertRestored(r.db, PROD, STAND, mine);
    assert.strictEqual(n, 1 + 325 + 1 + 1 + 1);
    assert.strictEqual(countIn(r.db, STAND), n);
    const none = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--clinic=nope']);
    assert.strictEqual(none.code, 2, none.all);
  });

  test('чтение разошлось с count() на момент снимка — файл не пишется, код 1', () => {
    const key = newKey('drift');
    const out = mkdir('out-drift');
    const db = baseDb();
    db._faults = { appendOnFirstList: { coll: 'visits', doc: doc(PROD, 'visits/v9999', { amount: { integerValue: '1' } }) } };
    const r = run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--execute'], { db });
    assert.strictEqual(r.code, 1, r.all);
    assert.match(r.err, /visits: count\(\) на .* дал 650, прочитано 651/);
    assert.deepStrictEqual(fs.readdirSync(out), []);
  });

  test('в выводе нет ФИО, телефонов, id документов и токена; токена нет и в файле копии', () => {
    const { key, out, file, r: b } = makeBackup('pii');
    const dry = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`], { db: b.dbPath });
    const wet = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--execute', '--clinic=default'], {
      db: b.dbPath,
    });
    assert.strictEqual(wet.code, 0, wet.all);
    for (const r of [b, dry, wet]) {
      assert.doesNotMatch(r.all, /СЕКРЕТ|\+996|Пациент №2|v0001|default__card/);
      assert.ok(!r.all.includes(TOKEN), 'токен в выводе');
    }
    for (const f of fs.readdirSync(out)) {
      const bytes = fs.readFileSync(path.join(out, f));
      assert.ok(!bytes.includes(Buffer.from(TOKEN)), 'токен в файле копии');
      assert.ok(!bytes.includes(Buffer.from('СЕКРЕТ')), 'открытый текст в файле копии');
      assert.ok(!bytes.includes(Buffer.from('9007199254740993')), 'открытый текст в файле копии');
    }
  });

  test('параметры: неизвестный, без токена, без обязательных путей — отказ без сети', () => {
    const key = newKey('args');
    const out = mkdir('out-args');
    const checks = [
      run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--bogus']),
      run(BACKUP, [`--key-file=${key}`, `--out=${out}`], { env: { TOKEN: '' } }),
      run(BACKUP, [`--out=${out}`]),
      run(BACKUP, [`--key-file=${key}`]),
      run(BACKUP, [`--key-file=${key}`, `--out=${path.join(TMP, 'нет-такой-папки')}`]),
      run(BACKUP, ['--new-key', `--key-file=${path.join(TMP, 'k2.key')}`, '--execute']),
      run(RESTORE, [`--key-file=${key}`, `--project=${STAND}`]),
      run(RESTORE, [`--in=${key}`, `--key-file=${key}`]),
      run(RESTORE, [`--in=${key}`, `--key-file=${key}`, `--project=${STAND}`], { env: { TOKEN: '' } }),
      run(RESTORE, [`--in=${key}`, `--key-file=${key}`, '--project=Not_A_Project']),
    ];
    checks.forEach((r, i) => {
      assert.strictEqual(r.code, 2, `#${i}: ${r.all}`);
      assert.match(r.err, /ОСТАНОВКА/, `#${i}`);
      assert.strictEqual(r.log.requests.length, 0, `#${i}: ходил в сеть`);
    });
    assert.ok(!fs.existsSync(path.join(TMP, 'k2.key')));
  });

  // Сценарии ниже добавлены интеграцией фазы 0: проверка поломкой показала,
  // что без них набор оставался зелёным при выключенных защитах (сверка
  // count() после записи, предел чтений во время чтения, пустота КАЖДОЙ
  // коллекции боевой цели, остановка на постоянной ошибке пакета, ключ в
  // git при восстановлении, перечитывание записанного файла).

  test('восстановление: сервер ответил «записано», а документа нет — сверка count() ловит, код 1', () => {
    const { key, file, r: b } = makeBackup('drop');
    const db = JSON.parse(fs.readFileSync(b.dbPath, 'utf8'));
    db._faults = { batchWriteSilentDrop: 1 };
    const r = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--execute'], { db });
    assert.strictEqual(r.code, 1, r.all);
    assert.match(r.out, /НЕ сходится/);
    assert.match(r.out, /Сверка count\(\) НЕ сошлась/);
    assert.match(r.out, /восстановление НЕ полное/);
    assert.strictEqual(countIn(r.db, STAND), TOTAL - 1);
  });

  test('копия: база выросла во время чтения — предел чтений останавливает чтение, файла нет', () => {
    const key = newKey('grow');
    const out = mkdir('out-grow');
    const dry = run(BACKUP, [`--key-file=${key}`, `--out=${out}`]);
    assert.strictEqual(dry.code, 0, dry.all);
    const est = Number(/всего за запуск\s+≈ (\d+)/.exec(dry.out)[1]);
    const db = baseDb();
    db._faults = { listExtra: { coll: 'visits', n: 1000 } };
    const r = run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--execute', `--max-reads=${est}`], { db });
    assert.strictEqual(r.code, 1, r.all);
    assert.match(r.err, /чтений уже \d+ — больше предела --max-reads=/);
    assert.deepStrictEqual(fs.readdirSync(out), []);
    // Остановилось на первой странице сверх предела, а не дочитало всё.
    assert.ok(r.log.reads[PROD] <= est + 300, `прочитано ${r.log.reads[PROD]} при пределе ${est}`);
  });

  test('боевой проект: пустая ПЕРВАЯ коллекция не делает пустой всю цель — отказ без записи', () => {
    const { key, file } = makeBackup('prod-later');
    // audit — первая по алфавиту и пустая; документ есть только в visits.
    const db = { projects: { [PROD]: { visits: [doc(PROD, 'visits/live', { amount: { integerValue: '1' } })] } } };
    const r = run(
      RESTORE,
      [`--in=${file}`, `--key-file=${key}`, `--project=${PROD}`, '--execute', '--i-know-this-is-production'],
      { db },
    );
    assert.strictEqual(r.code, 2, r.all);
    assert.match(r.err, /уже есть документы: visits — 1/);
    assert.strictEqual(ops(r, 'batchWrite').length, 0);
    assert.strictEqual(countIn(r.db, PROD), 1);
  });

  test('восстановление: постоянная ошибка пакета — остановка, следующие пакеты не пишутся, код 1', () => {
    const { key, file, r: b } = makeBackup('hard');
    const db = JSON.parse(fs.readFileSync(b.dbPath, 'utf8'));
    db._faults = { batchWriteHttpError: { status: 400, code: 'INVALID_ARGUMENT' } };
    const r = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, `--project=${STAND}`, '--execute'], { db });
    assert.strictEqual(r.code, 1, r.all);
    assert.match(r.out, /ОСТАНОВЛЕНО: запись остановлена: 400 INVALID_ARGUMENT/);
    assert.strictEqual(ops(r, 'batchWrite').length, 1, 'после постоянной ошибки писались ещё пакеты');
    assert.strictEqual(countIn(r.db, STAND), 0);
  });

  test('восстановление: ключ в репозитории — отказ без сети', () => {
    const { key, file } = makeBackup('rk');
    fs.copyFileSync(key, IN_REPO_KEY);
    try {
      const r = run(RESTORE, [`--in=${file}`, `--key-file=${IN_REPO_KEY}`, `--project=${STAND}`, '--execute']);
      assert.strictEqual(r.code, 2, r.all);
      assert.match(r.err, /внутри рабочей копии git/);
      assert.strictEqual(r.log.requests.length, 0);
    } finally {
      fs.rmSync(IN_REPO_KEY, { force: true });
    }
  });

  test('копия: записанный файл не прошёл перечитывание — код 1, файла копии нет', () => {
    const key = newKey('reread');
    const out = mkdir('out-reread');
    const r = run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--execute'], {
      env: { BACKUP_FAKE_CORRUPT_REREAD: '1' },
    });
    assert.strictEqual(r.code, 1, r.all);
    assert.match(r.err, /СБОЙ: записанный файл не прошёл проверку перечитыванием/);
    assert.match(r.err, /Копии НЕТ: файл удалён/);
    assert.doesNotMatch(r.all, /Ничего не восстановлено/);
    assert.deepStrictEqual(fs.readdirSync(out), []);
  });

  test('локальный эмулятор: копия и восстановление без токена; боевое имя и чужой адрес — отказ без сети', () => {
    const key = newKey('emu');
    const out = mkdir('out-emu');
    const db = { projects: { [PROD]: data(PROD), [CHECK]: {} } };
    const b = run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--execute', `--emulator=${EMU}`], {
      db,
      env: { TOKEN: '' },
    });
    assert.strictEqual(b.code, 0, b.all);
    assert.ok(b.log.requests.length && b.log.requests.every((x) => x.emulator), 'копия ходила мимо эмулятора');
    const file = path.join(out, fs.readdirSync(out)[0]);
    const r = run(
      RESTORE,
      [`--in=${file}`, `--key-file=${key}`, `--project=${CHECK}`, '--execute', `--emulator=${EMU}`],
      { db: b.dbPath, env: { TOKEN: '' } },
    );
    assert.strictEqual(r.code, 0, r.all);
    assert.ok(r.log.requests.every((x) => x.emulator), 'восстановление ходило мимо эмулятора');
    assert.match(r.out, /на ЛОКАЛЬНОМ эмуляторе 127\.0\.0\.1:8080/);
    assert.strictEqual(assertRestored(r.db, PROD, CHECK), TOTAL);
    for (const bad of [
      [`--project=${PROD}`, `--emulator=${EMU}`],
      [`--project=${PROD}`, `--emulator=${EMU}`, '--i-know-this-is-production'],
      [`--project=${CHECK}`, '--emulator=evil.example:443'],
      [`--project=${CHECK}`, '--emulator=127.0.0.1'],
    ]) {
      const x = run(RESTORE, [`--in=${file}`, `--key-file=${key}`, '--execute', ...bad], {
        db: b.dbPath,
        env: { TOKEN: '' },
      });
      assert.strictEqual(x.code, 2, `${bad.join(' ')}: ${x.all}`);
      assert.strictEqual(x.log.requests.length, 0, `${bad.join(' ')}: ходил в сеть`);
    }
    const y = run(BACKUP, [`--key-file=${key}`, `--out=${out}`, '--emulator=10.0.0.5:8080'], { env: { TOKEN: '' } });
    assert.strictEqual(y.code, 2, y.all);
    assert.strictEqual(y.log.requests.length, 0);
  });

  test('--verify: проверка готового файла без сети — ключ, порча, проект, возраст снимка', () => {
    const { key, file } = makeBackup('verify');
    // Снимок подделки — 03.12.2026 08:00 UTC: возраст считается от часов ПК.
    const ageH = (Date.now() - Date.parse('2026-12-03T08:00:00.123456Z')) / 3600000;
    const ok = run(BACKUP, [`--key-file=${key}`, `--verify=${file}`], { env: { TOKEN: '' } });
    assert.strictEqual(ok.code, 0, ok.all);
    assert.strictEqual(ok.log.requests.length, 0, 'проверка ходила в сеть');
    assert.match(ok.out, /Копия проверена/);
    assert.match(ok.out, new RegExp(`документов ${TOTAL}`));
    assert.match(ok.out, /учётных записей входа \(Firebase Authentication\)/);
    assert.ok(!ok.all.includes('СЕКРЕТ'), 'в выводе проверки — данные пациентов');

    if (ageH > 0) {
      const fresh = run(BACKUP, [`--key-file=${key}`, `--verify=${file}`, `--max-age-hours=${Math.ceil(ageH) + 1}`]);
      assert.strictEqual(fresh.code, 0, fresh.all);
      const stale = run(BACKUP, [`--key-file=${key}`, `--verify=${file}`, '--max-age-hours=1']);
      assert.strictEqual(stale.code, 2, stale.all);
      assert.match(stale.err, /Снимите свежую копию/);
    }

    const other = newKey('verify-other');
    const wrongKey = run(BACKUP, [`--key-file=${other}`, `--verify=${file}`]);
    assert.strictEqual(wrongKey.code, 2, wrongKey.all);
    assert.match(wrongKey.err, /Ключ не тот/);

    const broken = path.join(mkdir('verify-broken'), 'x.cadmir-backup');
    const b = fs.readFileSync(file);
    b[b.length - 50] ^= 0x01;
    fs.writeFileSync(broken, b);
    const bad = run(BACKUP, [`--key-file=${key}`, `--verify=${broken}`]);
    assert.strictEqual(bad.code, 2, bad.all);
    assert.match(bad.err, /не прошёл проверку/);

    const missing = run(BACKUP, [`--key-file=${key}`, `--verify=${path.join(TMP, 'нет.cadmir-backup')}`]);
    assert.strictEqual(missing.code, 2, missing.all);

    const proj = run(BACKUP, [`--key-file=${key}`, `--verify=${file}`], { env: { PROJECT: STAND } });
    assert.strictEqual(proj.code, 2, proj.all);
    assert.match(proj.err, /копия проекта cadmir-erp, а нужна cadmir-stand/);

    for (const extra of [['--execute'], ['--new-key'], [`--out=${TMP}`], [`--emulator=${EMU}`], ['--max-reads=5']]) {
      const x = run(BACKUP, [`--key-file=${key}`, `--verify=${file}`, ...extra]);
      assert.strictEqual(x.code, 2, `${extra}: ${x.all}`);
      assert.strictEqual(x.log.requests.length, 0);
    }
    const ageAlone = run(BACKUP, [`--key-file=${key}`, `--out=${TMP}`, '--max-age-hours=3']);
    assert.strictEqual(ageAlone.code, 2, ageAlone.all);
    assert.strictEqual(ageAlone.log.requests.length, 0);
  });

  // ── Прогон ────────────────────────────────────────────────────────────────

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
}
