// Поддельный Firestore REST для проверки tool/migrate_finance_prod.js БЕЗ
// прода и без сети: подменяет global.fetch до запуска скрипта.
//
//   FAKE_DB=путь.json FAKE_COMMITS=путь.json TOKEN=fake \
//     node -r ./tool/migrate_finance_prod_fake.js tool/migrate_finance_prod.js …
//
// FAKE_DB — JSON { коллекция: [документы в форме REST: name, fields,
// updateTime], _hooks?: {...} }. Записи (commit) применяются к базе и по
// выходе сохраняются обратно в FAKE_DB — так повторный запуск видит
// результат первого (проверка идемпотентности). FAKE_COMMITS получает список
// всех тел commit этого запуска.
//
// _hooks.touchOnQuery: { "коллекция.поле=значение": "путь/документа" } —
// при таком запросе сдвинуть updateTime документа (имитация платежа,
// проведённого параллельно миграции).
//
// Транзакции (beginTransaction / чтение с transaction / commit с
// transaction / rollback) — как гарантия настоящего Firestore: commit
// транзакции отклоняется с ABORTED (409), если любой документ, прочитанный в
// ней, или результат любой выборки в ней изменился до commit. Настоящий
// сервер добивается этого замками, подделка — сверкой версий; для скрипта
// исход один: запись поверх устаревшего чтения не проходит.
// FAKE_TXLOG — путь, куда по выходе пишется { begun, committed,
// rolledBack, open }: open > 0 значит, что скрипт бросил транзакцию, не
// отпустив её (на проде её замки держали бы смены клиники).
//
// Сеть не трогается вовсе: любой адрес, кроме Firestore REST проекта, —
// ошибка.
'use strict';
const fs = require('fs');

const DB_PATH = process.env.FAKE_DB;
const COMMITS_PATH = process.env.FAKE_COMMITS;
const TXLOG_PATH = process.env.FAKE_TXLOG;
if (!DB_PATH) throw new Error('FAKE_DB не задан');
const PROJECT = process.env.PROJECT || 'cadmir-erp';
const PREFIX = `projects/${PROJECT}/databases/(default)/documents/`;
const BASE = `https://firestore.googleapis.com/v1/${PREFIX}`.replace(/\/$/, '');

const db = JSON.parse(fs.readFileSync(DB_PATH, 'utf8'));
const hooks = db._hooks || {};
delete db._hooks;
const commits = [];
let clock = Date.parse('2026-12-03T10:00:00Z');
function tick() {
  clock += 1000;
  return new Date(clock).toISOString().replace('Z', '000Z');
}

function json(o, status = 200) {
  return { ok: status < 300, status, text: async () => JSON.stringify(o) };
}
function err(status, code, message) {
  return json({ error: { code: status, status: code, message } }, status);
}

function find(rel) {
  const [coll, ...rest] = rel.split('/');
  const id = rest.join('/');
  const list = db[coll] || [];
  const i = list.findIndex((d) => d.name === PREFIX + `${coll}/${id}`);
  return { coll, list, i, doc: i >= 0 ? list[i] : null };
}

function sameValue(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}

function matches(doc, filter) {
  if (filter.compositeFilter) {
    return filter.compositeFilter.filters.every((f) => matches(doc, f));
  }
  const f = filter.fieldFilter;
  if (f.op !== 'EQUAL') throw new Error(`поддельный Firestore не умеет ${f.op}`);
  const v = (doc.fields || {})[f.field.fieldPath];
  return v !== undefined && sameValue(v, f.value);
}

function applyWrite(w, now) {
  const rel = w.update.name.slice(PREFIX.length);
  const { coll, list, i, doc } = find(rel);
  let fields;
  if (w.updateMask) {
    fields = { ...((doc && doc.fields) || {}) };
    for (const p of w.updateMask.fieldPaths) {
      if (p in w.update.fields) fields[p] = w.update.fields[p];
      else delete fields[p];
    }
  } else {
    fields = { ...w.update.fields };
  }
  for (const t of w.updateTransforms || []) {
    if (t.setToServerValue === 'REQUEST_TIME') {
      fields[t.fieldPath] = { timestampValue: now };
    } else if (t.appendMissingElements) {
      const cur = (fields[t.fieldPath] && fields[t.fieldPath].arrayValue &&
        fields[t.fieldPath].arrayValue.values) || [];
      const out = [...cur];
      for (const v of t.appendMissingElements.values) {
        if (!out.some((x) => sameValue(x, v))) out.push(v);
      }
      fields[t.fieldPath] = { arrayValue: { values: out } };
    } else {
      throw new Error(`поддельный Firestore не умеет преобразование ${JSON.stringify(t)}`);
    }
  }
  const next = { name: w.update.name, fields, updateTime: now };
  if (i >= 0) list[i] = next;
  else {
    db[coll] = list;
    list.push(next);
  }
}

function checkPrecondition(w) {
  const rel = w.update.name.slice(PREFIX.length);
  const { doc } = find(rel);
  const c = w.currentDocument;
  if (!c) return null;
  // Коды — как у настоящего Firestore: документ уже есть — ALREADY_EXISTS
  // (409), его нет — NOT_FOUND (404), изменился — FAILED_PRECONDITION (400).
  if ('exists' in c && Boolean(doc) !== c.exists) {
    return c.exists
      ? [404, 'NOT_FOUND', `${rel}: документа нет`]
      : [409, 'ALREADY_EXISTS', `${rel}: документ уже есть`];
  }
  if (c.updateTime && (!doc || doc.updateTime !== c.updateTime)) {
    return [400, 'FAILED_PRECONDITION', `${rel}: документ изменился`];
  }
  return null;
}

// ── Транзакции ──────────────────────────────────────────────────────────────

const txs = new Map();
let txSeq = 0;
const txStat = { begun: 0, committed: 0, rolledBack: 0 };

function liveTx(id) {
  const t = txs.get(id);
  return t && !t.done ? t : null;
}

function runQuery(q) {
  const coll = q.from[0].collectionId;
  return (db[coll] || []).filter((d) => !q.where || matches(d, q.where));
}

/// Отпечаток выборки: какие документы и в каких версиях. Новый документ,
/// исчезнувший документ или изменённый — другой отпечаток.
function querySig(rows) {
  return rows
    .map((d) => `${d.name}@${d.updateTime}`)
    .sort()
    .join('|');
}

/// Изменилось ли прочитанное в транзакции с момента чтения.
function txStale(t) {
  for (const [rel, ver] of t.reads) {
    const { doc } = find(rel);
    if ((doc ? doc.updateTime : null) !== ver) return `${rel} изменился`;
  }
  for (const q of t.queries) {
    if (querySig(runQuery(q.query)) !== q.sig) {
      return `выборка ${q.query.from[0].collectionId} изменилась`;
    }
  }
  return null;
}

function txParam(u) {
  const m = /[?&]transaction=([^&]*)/.exec(u);
  return m ? m[1] : null;
}

global.fetch = async (url, init = {}) => {
  const u = decodeURIComponent(url);
  if (!u.startsWith(BASE)) throw new Error(`поддельный Firestore: чужой адрес ${u}`);
  const method = init.method || 'GET';
  if (u.endsWith(':beginTransaction')) {
    const id = Buffer.from(`fake-tx-${++txSeq}`).toString('base64');
    txs.set(id, { reads: new Map(), queries: [], done: false });
    txStat.begun++;
    return json({ transaction: id });
  }
  if (u.endsWith(':rollback')) {
    const t = liveTx(JSON.parse(init.body).transaction);
    if (!t) return err(400, 'INVALID_ARGUMENT', 'транзакции нет или она уже завершена');
    t.done = true;
    txStat.rolledBack++;
    return json({});
  }
  if (u.endsWith(':runQuery')) {
    const body = JSON.parse(init.body);
    const q = body.structuredQuery;
    const coll = q.from[0].collectionId;
    let t = null;
    if (body.transaction) {
      t = liveTx(body.transaction);
      if (!t) return err(400, 'INVALID_ARGUMENT', 'транзакции нет или она уже завершена');
    }
    const rows = runQuery(q);
    if (t) t.queries.push({ query: q, sig: querySig(rows) });
    const f = q.where && q.where.fieldFilter;
    if (f) {
      const key = `${coll}.${f.field.fieldPath}=${f.value.stringValue}`;
      const target = (hooks.touchOnQuery || {})[key];
      if (target) {
        const hit = find(target);
        if (hit.doc) hit.doc.updateTime = tick();
      }
    }
    return json([...rows.map((d) => ({ document: d })), { readTime: 'x' }]);
  }
  if (u.endsWith(':commit')) {
    const body = JSON.parse(init.body);
    commits.push(body);
    if (body.transaction) {
      const t = liveTx(body.transaction);
      if (!t) return err(400, 'INVALID_ARGUMENT', 'транзакции нет или она уже завершена');
      t.done = true;
      const stale = txStale(t);
      if (stale) return err(409, 'ABORTED', `Transaction aborted: ${stale}`);
      txStat.committed++;
    }
    for (const w of body.writes) {
      const bad = checkPrecondition(w);
      if (bad) return err(...bad);
    }
    const now = tick();
    for (const w of body.writes) applyWrite(w, now);
    return json({ writeResults: body.writes.map(() => ({})), commitTime: now });
  }
  if (method !== 'GET') return err(400, 'INVALID_ARGUMENT', `не поддержано: ${method} ${u}`);
  const rel = u.slice(BASE.length + 1).split('?')[0];
  if (!rel.includes('/')) {
    const all = db[rel] || [];
    const qs = new URLSearchParams(u.split('?')[1] || '');
    const size = Number(qs.get('pageSize') || all.length || 1);
    const from = Number(qs.get('pageToken') || 0);
    const page = all.slice(from, from + size);
    const next = from + size < all.length ? String(from + size) : undefined;
    return json({ documents: page, ...(next ? { nextPageToken: next } : {}) });
  }
  const { doc } = find(rel);
  const txId = txParam(u);
  if (txId) {
    const t = liveTx(txId);
    if (!t) return err(400, 'INVALID_ARGUMENT', 'транзакции нет или она уже завершена');
    t.reads.set(rel, doc ? doc.updateTime : null);
  }
  return doc ? json(doc) : err(404, 'NOT_FOUND', 'not found');
};

process.on('exit', () => {
  fs.writeFileSync(DB_PATH, JSON.stringify(db, null, 1));
  if (COMMITS_PATH) fs.writeFileSync(COMMITS_PATH, JSON.stringify(commits, null, 1));
  if (TXLOG_PATH) {
    const open = [...txs.values()].filter((t) => !t.done).length;
    fs.writeFileSync(TXLOG_PATH, JSON.stringify({ ...txStat, open }));
  }
});
