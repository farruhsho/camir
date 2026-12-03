#!/usr/bin/env node
/*
 * Восстановление Firestore из копии tool/backup_firestore.js
 * (docs/ibn_sina/PLAN.md §2.12, §2.14 п. 6).
 *
 * ЗАЧЕМ ТАК СТРОГО. Копия, которую ни разу не восстанавливали, — не копия, а
 * надежда на неё; поэтому проверка восстановления — часть фазы 0. Но тот же
 * скрипт, запущенный не туда, пишет тысячи документов в боевую базу клиник,
 * где медицинские и денежные записи не удаляются (правила `allow delete: if
 * false`) — вычистить их потом нечем. Отсюда:
 *
 *   • цель указывается ЯВНО (--project), значения по умолчанию нет;
 *   • боевой проект (cadmir-erp и проект по умолчанию из .firebaserc) —
 *     только с --i-know-this-is-production И только если КАЖДАЯ коллекция,
 *     в которую пишем, пуста. Это сценарий «база потеряна», а не «докинуть
 *     недостающее»: в живую базу поверх работы клиник копия не льётся;
 *   • существующий документ не перезаписывается НИКОГДА: каждая запись идёт с
 *     условием «документа нет» (currentDocument.exists=false). В цели с
 *     данными совпавшие id пропускаются и называются числом;
 *   • по умолчанию — сухой прогон: копия расшифровывается и проверяется
 *     целиком (GCM, SHA-256, числа манифеста), цель считается count(),
 *     печатается план. Запись — только с --execute;
 *   • предел записей --max-writes (по умолчанию 15000): Spark даёт 20 000
 *     записей в сутки на проект. Большую базу восстанавливают частями по
 *     --collections, по части в сутки — это надо знать ДО аварии;
 *   • после записи — сверка count() по каждой коллекции: «в цели до» +
 *     «записано» должно совпасть с «в цели после».
 *
 * ГДЕ ПРОВЕРЯТЬ ВОССТАНОВЛЕНИЕ — НА ЛОКАЛЬНОМ ЭМУЛЯТОРЕ, а не на стенде.
 * В копии НАСТОЯЩИЕ медданные (ФИО, телефоны, диагнозы, платежи). Стенд по
 * плану (PLAN.md §2.14 п. 6–7) — проект с полосой «данные ненастоящие», где
 * учат персонал «Ибн Сина»; залитые туда настоящие пациенты остались бы в
 * нём навсегда (те же правила: медицинские записи не удаляются) и попали бы
 * на глаза обучаемым. Отдельного стенда сейчас нет вовсе (решение по
 * умолчанию). Поэтому проверка — в эмулятор на ПК владельца: данные живут в
 * памяти процесса и исчезают, когда эмулятор остановлен (без
 * --export-on-exit).
 *
 *   firebase emulators:start --only firestore --project cadmir-restore-check
 *   (в другом окне)
 *   node tool/restore_firestore.js --emulator=127.0.0.1:8080 \
 *     --in=D:/cadmir-backups/cadmir-erp_2026-12-03T08-00-00Z.cadmir-backup \
 *     --key-file=E:/cadmir-key/backup.key --project=cadmir-restore-check
 *   … проверили сухой прогон — то же с --execute; затем остановить эмулятор.
 *
 * Сухой прогон сам по себе тоже проверка копии: он расшифровывает и сверяет
 * её целиком (GCM, SHA-256, числа манифеста), ничего не записывая.
 *
 * Ссылки на документы (referenceValue) при восстановлении в ДРУГОЙ проект
 * переписываются на него: ссылка на документ боевой базы из проверочной — это
 * указатель наружу, а не «тот же документ». Число переписанных — в выводе.
 *
 * Чего восстановить нельзя (сказано и в выводе): createTime/updateTime
 * документов (сервер ставит свои; поля created_at/updated_at — обычные
 * поля, они сохраняются как были), вложенные коллекции, файлы Storage,
 * учётные записи входа (Firebase Authentication) — их заводят заново.
 *
 * Параметры:
 *   --in=ФАЙЛ                     ОБЯЗАТЕЛЬНО, файл копии
 *   --key-file=ПУТЬ               ОБЯЗАТЕЛЬНО, ключ (вне репозитория)
 *   --project=ID                  ОБЯЗАТЕЛЬНО, куда восстанавливать
 *   --collections=a,b             только эти коллекции
 *   --clinic=ID                   только документы клиники ID (clinic_id,
 *                                 документ clinics/ID, id вида «ID__…»);
 *                                 документы без клиники называются числом
 *   --max-writes=N                предел записей, по умолчанию 15000
 *   --execute                     записывать (иначе — сухой прогон)
 *   --i-know-this-is-production   разрешить боевой проект (пустые коллекции)
 *   --emulator=HOST:PORT          писать в ЛОКАЛЬНЫЙ эмулятор Firestore
 *                                 (localhost/127.0.0.1/[::1]); токен не нужен,
 *                                 боевые имена проектов запрещены
 *   TOKEN=...                     "$(gcloud auth print-access-token)"
 *
 * Код выхода: 0 — всё записано и сверено (сухой прогон: восстановить можно);
 * 1 — записано не всё или сверка не сошлась; 2 — остановка до любой записи.
 *
 * В выводе — только названия коллекций и числа.
 * Проверка без сети: node tool/backup_firestore_test.js.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const {
  SPARK_DAILY_WRITES,
  QUOTA_RESET,
  NOT_INCLUDED,
  Refusal,
  runMain,
  parseArgs,
  positiveInt,
  checkProjectId,
  checkEmulatorHost,
  productionProjects,
  isInside,
  gitTreeOf,
  refuseKeyInGit,
  keyId,
  readKeyFile,
  openBackup,
  toRequestJson,
  makeClient,
  countCollection,
  sleep,
  table,
} = require('./backup_firestore.js');

const DEFAULT_MAX_WRITES = 15000;
const BATCH_MAX_WRITES = 200;
const BATCH_MAX_BYTES = 4 * 1024 * 1024;
const MAX_ATTEMPTS = 5;
const ALREADY_EXISTS = 6;
/// Коды gRPC, при которых запись не прошла, но пройдёт при повторе:
/// DEADLINE_EXCEEDED, RESOURCE_EXHAUSTED, ABORTED, INTERNAL, UNAVAILABLE.
const TRANSIENT_CODES = new Set([4, 8, 10, 13, 14]);
const CODE_NAMES = {
  3: 'INVALID_ARGUMENT',
  5: 'NOT_FOUND',
  6: 'ALREADY_EXISTS',
  7: 'PERMISSION_DENIED',
  9: 'FAILED_PRECONDITION',
};

const USAGE =
  'Запуск:\n' +
  '  TOKEN="$(gcloud auth print-access-token)" node tool/restore_firestore.js ' +
  '--in=ФАЙЛ --key-file=КЛЮЧ --project=ПРОЕКТ [--collections=a,b] [--clinic=ID] ' +
  '[--max-writes=15000] [--execute]\n' +
  '  проверка восстановления — в локальный эмулятор: --emulator=127.0.0.1:8080 ' +
  '--project=cadmir-restore-check (токен не нужен)\n' +
  '  боевой проект — только пустые коллекции и --i-know-this-is-production';

// ── Ссылки ──────────────────────────────────────────────────────────────────

/// Копия значения с переписанными ссылками. Форма значения сохраняется
/// буквально: {arrayValue: {}} остаётся пустым массивом, а не {values: []}.
function rewriteValue(v, from, to, stat) {
  if (!v || typeof v !== 'object') return v;
  if (typeof v.referenceValue === 'string') {
    const r = v.referenceValue;
    if (from !== to && r.startsWith(from)) {
      stat.rewritten++;
      return { referenceValue: to + r.slice(from.length) };
    }
    if (!r.startsWith(to)) stat.foreign++;
    return v;
  }
  if (v.arrayValue && Array.isArray(v.arrayValue.values)) {
    return { arrayValue: { values: v.arrayValue.values.map((x) => rewriteValue(x, from, to, stat)) } };
  }
  if (v.mapValue && v.mapValue.fields) {
    return { mapValue: { fields: rewriteFields(v.mapValue.fields, from, to, stat) } };
  }
  return v;
}

function rewriteFields(fields, from, to, stat) {
  const out = {};
  for (const [k, v] of Object.entries(fields || {})) out[k] = rewriteValue(v, from, to, stat);
  return out;
}

// ── Клиника ─────────────────────────────────────────────────────────────────

/// 'yes' | 'other' | 'none'. clinic_id решает первым; документ clinics/ID —
/// сама клиника; id вида «ID__…» (касса, счётчики) — по префиксу ИЗВЕСТНОЙ
/// клиники из копии. Остальное «не отнесено» — называется числом, а не
/// молча выбрасывается и не молча восстанавливается.
function clinicOf(doc, clinic, knownClinics) {
  const [coll, id] = doc.path.split('/');
  const c = doc.fields && doc.fields.clinic_id;
  if (c && typeof c.stringValue === 'string') return c.stringValue === clinic ? 'yes' : 'other';
  if (coll === 'clinics') return id === clinic ? 'yes' : 'other';
  const at = id.indexOf('__');
  if (at > 0 && knownClinics.has(id.slice(0, at))) {
    return id.slice(0, at) === clinic ? 'yes' : 'other';
  }
  return 'none';
}

// ── Запись ──────────────────────────────────────────────────────────────────

function chunks(items) {
  const out = [];
  let cur = [];
  let bytes = 0;
  for (const w of items) {
    const size = Buffer.byteLength(toRequestJson(w.write));
    if (cur.length && (cur.length >= BATCH_MAX_WRITES || bytes + size > BATCH_MAX_BYTES)) {
      out.push(cur);
      cur = [];
      bytes = 0;
    }
    cur.push(w);
    bytes += size;
  }
  if (cur.length) out.push(cur);
  return out;
}

/// Пишет batchWrite'ами с условием «документа нет». Временный сбой ответа
/// (5xx/429/обрыв) не значит, что записи не легли: такие записи помечаются
/// sentBefore, и их ALREADY_EXISTS на повторе — это НАША запись прошлой
/// попытки, а не чужой документ (иначе удачное восстановление после
/// оборванного ответа выглядело бы как «ничего не записано, всё уже было»).
/// Отказ по отдельной записи (статус в ответе) — запись точно не легла.
async function writeAll(client, items, stats) {
  let pending = items;
  for (let attempt = 1; pending.length && attempt <= MAX_ATTEMPTS; attempt++) {
    if (attempt > 1) await sleep(250 * 2 ** (attempt - 2));
    const next = [];
    for (const chunk of chunks(pending)) {
      let res;
      try {
        res = await client.once('POST', `${client.base}:batchWrite`, {
          writes: chunk.map((w) => w.write),
        });
      } catch (e) {
        if (!e.transient) {
          return `запись остановлена: ${e.status || ''} ${e.code || ''}`.trim();
        }
        for (const w of chunk) {
          w.sentBefore = true;
          next.push(w);
        }
        continue;
      }
      const st = (res && res.status) || [];
      chunk.forEach((w, i) => {
        const s = stats[w.coll];
        const code = (st[i] && st[i].code) || 0;
        if (code === 0) {
          s.created++;
        } else if (code === ALREADY_EXISTS) {
          if (w.sentBefore) {
            s.created++;
            s.confirmedByRetry++;
          } else {
            s.existing++;
          }
        } else if (TRANSIENT_CODES.has(code)) {
          next.push(w);
        } else {
          const name = CODE_NAMES[code] || `код ${code}`;
          s.failed[name] = (s.failed[name] || 0) + 1;
        }
      });
    }
    pending = next;
  }
  for (const w of pending) {
    const s = stats[w.coll];
    const name = `не прошли за ${MAX_ATTEMPTS} попыток`;
    s.failed[name] = (s.failed[name] || 0) + 1;
  }
  return null;
}

function failedCount(s) {
  return Object.values(s.failed).reduce((a, b) => a + b, 0);
}

// ── Главное ─────────────────────────────────────────────────────────────────

async function main() {
  const args = parseArgs(
    process.argv.slice(2),
    {
      flags: ['execute', 'i-know-this-is-production'],
      opts: ['in', 'key-file', 'project', 'collections', 'clinic', 'max-writes', 'emulator'],
    },
    USAGE,
  );
  for (const req of ['in', 'key-file', 'project']) {
    if (!args.opts.get(req)) throw new Refusal(`Не указан --${req}.\n${USAGE}`);
  }
  const EXECUTE = args.flags.has('execute');
  const PROD_ACK = args.flags.has('i-know-this-is-production');

  // Цель — первой, до чтения файла и до сети: отказ «не туда» не должен
  // зависеть от того, цела ли копия.
  const TARGET = checkProjectId(args.opts.get('project'), '--project');
  const EMULATOR = args.opts.has('emulator') ? checkEmulatorHost(args.opts.get('emulator')) : null;
  const isProd = productionProjects().has(TARGET);
  if (EMULATOR && (isProd || PROD_ACK)) {
    // В эмулятор с именем боевого проекта писать безвредно, но та же
    // командная строка без --emulator ушла бы в бой. Имя проверки — своё.
    throw new Refusal(
      `--emulator с боевым именем проекта (${TARGET}) или с --i-know-this-is-production — ` +
        'путаница, которую лучше не заводить: та же команда без --emulator писала бы в бой. ' +
        'Для проверки возьмите отдельное имя: --project=cadmir-restore-check. Ничего не ' +
        'прочитано и не записано.',
    );
  }
  if (isProd && !PROD_ACK) {
    throw new Refusal(
      `Цель ${TARGET} — БОЕВОЙ проект, в нём работают клиники. Проверка восстановления — ` +
        'в локальный эмулятор (--emulator=127.0.0.1:8080 --project=cadmir-restore-check). ' +
        'В бой копию льют, только если база потеряна: тогда --i-know-this-is-production, и ' +
        'каждая коллекция, в которую пишем, обязана быть пустой. Ничего не прочитано и не записано.',
    );
  }
  if (!isProd && PROD_ACK) {
    throw new Refusal(
      `--i-know-this-is-production относится только к боевому проекту, а цель — ${TARGET}. ` +
        'Уберите флаг: вне боя он не нужен, а лишний флаг прячет опечатку в --project.',
    );
  }
  const maxWrites = args.opts.has('max-writes')
    ? positiveInt(args.opts.get('max-writes'), 'max-writes')
    : DEFAULT_MAX_WRITES;
  if (maxWrites > SPARK_DAILY_WRITES) {
    throw new Refusal(
      `--max-writes=${maxWrites} больше суточной квоты Spark (${SPARK_DAILY_WRITES} записей на ` +
        'проект) — восстановление упало бы посреди коллекции.',
    );
  }
  const TOKEN = (process.env.TOKEN || '').trim();
  if (!TOKEN && !EMULATOR) {
    throw new Refusal('Нет токена: задайте TOKEN="$(gcloud auth print-access-token)".');
  }

  const inFile = args.opts.get('in');
  const keyFile = args.opts.get('key-file');
  refuseKeyInGit(keyFile);
  if (!fs.existsSync(inFile)) throw new Refusal(`Файла копии ${inFile} нет.`);
  const key = readKeyFile(keyFile);
  const { header, docs } = openBackup(fs.readFileSync(inFile), key);

  console.log(
    `Восстановление Firestore — цель: проект ${TARGET}${isProd ? ' (БОЕВОЙ)' : ''}` +
      `${EMULATOR ? ` на ЛОКАЛЬНОМ эмуляторе ${EMULATOR}` : ''}\n` +
      (EXECUTE ? 'Режим: ЗАПИСЬ (--execute).' : 'Режим: сухой прогон — ничего не пишется.') +
      `\nКопия: проект ${header.project}, снимок на ${header.read_time}, документов ` +
      `${header.total_documents}; ключ id ${keyId(key)}; подлинность (AES-GCM), SHA-256 и числа ` +
      'манифеста сверены.',
  );
  if (isInside(keyFile, path.dirname(path.resolve(inFile)))) {
    console.log(
      'ВНИМАНИЕ: ключ лежит в одной папке с копией — кто унесёт папку, прочтёт копию. ' +
        'Храните ключ отдельно.',
    );
  }
  const inTree = gitTreeOf(inFile);
  if (inTree) {
    console.log(`ВНИМАНИЕ: файл копии лежит в рабочей копии git (${inTree}) — уберите его оттуда.`);
  }

  // ── Отбор ────────────────────────────────────────────────────────────────
  let selected = docs;
  const inBackup = header.collections || {};
  if (args.opts.has('collections')) {
    const want = args.opts
      .get('collections')
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean);
    if (!want.length) throw new Refusal('Пустой --collections.');
    const missing = want.filter((c) => !(c in inBackup));
    if (missing.length) throw new Refusal(`В копии нет коллекций: ${missing.join(', ')}.`);
    const set = new Set(want);
    selected = selected.filter((d) => set.has(d.path.split('/')[0]));
  }
  const unassigned = {};
  if (args.opts.has('clinic')) {
    const clinic = args.opts.get('clinic');
    const known = new Set(
      docs.filter((d) => d.path.startsWith('clinics/')).map((d) => d.path.split('/')[1]),
    );
    if (!known.has(clinic)) {
      throw new Refusal(`В копии нет клиники «${clinic}» (документа clinics/${clinic}).`);
    }
    selected = selected.filter((d) => {
      const r = clinicOf(d, clinic, known);
      if (r === 'none') {
        const c = d.path.split('/')[0];
        unassigned[c] = (unassigned[c] || 0) + 1;
      }
      return r === 'yes';
    });
  }

  const from = `projects/${header.project}/databases/(default)/documents/`;
  const to = `projects/${TARGET}/databases/(default)/documents/`;
  const refStat = { rewritten: 0, foreign: 0 };
  const byColl = {};
  for (const d of selected) {
    const coll = d.path.split('/')[0];
    (byColl[coll] = byColl[coll] || []).push({
      coll,
      sentBefore: false,
      write: {
        update: { name: to + d.path, fields: rewriteFields(d.fields, from, to, refStat) },
        currentDocument: { exists: false },
      },
    });
  }
  const colls = Object.keys(byColl).sort();
  const planned = selected.length;
  if (!planned) throw new Refusal('По выбранным условиям в копии нет ни одного документа — писать нечего.');
  if (planned > maxWrites) {
    throw new Refusal(
      `к записи ${planned} документов — больше предела --max-writes=${maxWrites}. Spark даёт ` +
        `${SPARK_DAILY_WRITES} записей в сутки на проект${isProd ? ' — вместе с работой клиник' : ''}; ` +
        `сброс ${QUOTA_RESET}. Восстанавливайте частями: --collections=… по части в сутки. ` +
        'Ничего не записано.',
    );
  }

  // ── Цель ─────────────────────────────────────────────────────────────────
  const client = makeClient(TARGET, TOKEN, EMULATOR);
  const before = {};
  for (const c of colls) before[c] = (await countCollection(client, c, null, null)).n;
  const busy = colls.filter((c) => before[c] > 0);
  if (isProd && busy.length) {
    throw new Refusal(
      `в боевом проекте ${TARGET} уже есть документы: ` +
        `${busy.map((c) => `${c} — ${before[c]}`).join(', ')}. В живую базу поверх работы клиник ` +
        'копия не льётся; в боевой проект — только в пустые коллекции (база потеряна). ' +
        'Ничего не записано.',
    );
  }

  console.log(
    `\n${table(
      colls.map((c) => [c, inBackup[c], byColl[c].length, before[c]]),
      ['коллекция', 'в копии', 'к записи', 'уже в цели'],
    )}`,
  );
  if (Object.keys(unassigned).length) {
    console.log(
      `\nНе отнесены ни к одной клинике и НЕ восстанавливаются (--clinic): ${Object.entries(unassigned)
        .map(([c, n]) => `${c} — ${n}`)
        .join(', ')}.`,
    );
  }
  if (refStat.rewritten) {
    console.log(`Ссылок на документы переписано с ${header.project} на ${TARGET}: ${refStat.rewritten}.`);
  }
  if (refStat.foreign) {
    console.log(`Ссылок на документы других проектов (оставлены как есть): ${refStat.foreign}.`);
  }
  console.log(
    `Записей всего: ${planned} из предела --max-writes=${maxWrites} (Spark — ${SPARK_DAILY_WRITES} ` +
      'записей в сутки на проект).',
  );
  if (busy.length) {
    console.log(
      `ВНИМАНИЕ: в цели уже есть документы (${busy.join(', ')}). Документы с теми же id НЕ ` +
        'перезаписываются (условие «документа нет»), остальные добавятся. Чистая проверка ' +
        'восстановления — в пустой проект.',
    );
  }
  console.log(
    '\nНе восстанавливается: createTime/updateTime документов (сервер ставит свои; поля ' +
      'created_at/updated_at сохраняются как были). В копии нет и восстановить нельзя:',
  );
  for (const s of NOT_INCLUDED) console.log(`  • ${s};`);

  if (!EXECUTE) {
    console.log('\nСухой прогон: ничего не записано. Запись — то же с --execute.');
    return 0;
  }

  // ── Запись и сверка ──────────────────────────────────────────────────────
  const stats = {};
  for (const c of colls) stats[c] = { created: 0, existing: 0, confirmedByRetry: 0, failed: {} };
  const stopped = await writeAll(client, colls.flatMap((c) => byColl[c]), stats);

  const after = {};
  let verified = true;
  for (const c of colls) {
    after[c] = (await countCollection(client, c, null, null)).n;
    if (after[c] !== before[c] + stats[c].created) verified = false;
  }
  console.log(
    `\n${table(
      colls.map((c) => [
        c,
        stats[c].created,
        stats[c].existing,
        failedCount(stats[c]),
        before[c],
        after[c],
        after[c] === before[c] + stats[c].created ? 'сходится' : 'НЕ сходится',
      ]),
      ['коллекция', 'записано', 'уже были', 'сбой', 'до', 'после', 'сверка count()'],
    )}`,
  );
  const created = colls.reduce((s, c) => s + stats[c].created, 0);
  const existing = colls.reduce((s, c) => s + stats[c].existing, 0);
  const retried = colls.reduce((s, c) => s + stats[c].confirmedByRetry, 0);
  const failures = {};
  for (const c of colls) {
    for (const [k, n] of Object.entries(stats[c].failed)) failures[k] = (failures[k] || 0) + n;
  }
  if (retried) {
    console.log(
      `Подтверждено повтором: ${retried} (ответ сервера оборвался, запись легла с первой попытки).`,
    );
  }
  if (existing) {
    console.log(
      `Уже были в цели и НЕ перезаписаны: ${existing}. Их содержимое может отличаться от копии.`,
    );
  }
  if (Object.keys(failures).length) {
    console.log(
      `Не записаны: ${Object.entries(failures)
        .map(([k, n]) => `${k} — ${n}`)
        .join(', ')}.`,
    );
  }
  if (stopped) console.log(`ОСТАНОВЛЕНО: ${stopped}. Восстановление НЕ завершено.`);
  if (!verified) {
    console.log(
      'Сверка count() НЕ сошлась: в цели не столько документов, сколько «было + записано». ' +
        'Кто-то писал в цель во время восстановления — или запись легла не вся.',
    );
  }
  const ok = !stopped && verified && created === planned;
  console.log(
    ok
      ? `\nИтог: записано ${created} из ${planned}, сверка count() сошлась по всем коллекциям.`
      : `\nИтог: записано ${created} из ${planned} — восстановление НЕ полное (см. выше).`,
  );
  return ok ? 0 : 1;
}

module.exports = { rewriteFields, clinicOf };

if (require.main === module) runMain(main);
