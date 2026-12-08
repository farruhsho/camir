#!/usr/bin/env node
// Проверка tool/staff_auth_emergency.js на ПОДДЕЛЬНОМ fetch: сеть и прод
// не трогаются (поддельный fetch падает, если адрес не тот, что ожидался).
//
//   node tool/staff_auth_emergency_test.js        (из корня репозитория)
'use strict';
const assert = require('assert');
const em = require('./staff_auth_emergency.js');

const UID = 'abcdef1234567890';

function fakeFetch(users, { failUpdate = false } = {}) {
  const calls = [];
  const state = { ...users };
  const fn = async (url, init) => {
    const body = JSON.parse(init.body);
    calls.push({ url, headers: init.headers, body, method: init.method });
    const ok = (obj) => ({ ok: true, status: 200, text: async () => JSON.stringify(obj) });
    if (url.endsWith('accounts:lookup')) {
      const u = state[body.localId[0]];
      return ok(u ? { users: [{ localId: body.localId[0], ...u }] } : {});
    }
    if (url.endsWith('accounts:update')) {
      if (failUpdate) {
        return { ok: false, status: 403, text: async () => JSON.stringify({ error: { message: 'PERMISSION_DENIED' } }) };
      }
      const u = state[body.localId];
      if (body.disableUser !== undefined) u.disabled = body.disableUser;
      if (body.validSince !== undefined) u.validSince = body.validSince;
      return ok({ localId: body.localId });
    }
    throw new Error(`неожиданный адрес ${url}`);
  };
  return { fn, calls, state };
}

async function runWith(argv, { env = { TOKEN: 't0k' }, users, failUpdate } = {}) {
  const f = fakeFetch(users || { [UID]: { disabled: false, lastLoginAt: '1765000000000' } }, { failUpdate });
  const lines = [];
  const code = await em.run({ argv, env, fetchImpl: f.fn, nowMs: 1765200000123, log: (s) => lines.push(s) });
  return { code, calls: f.calls, out: lines.join('\n'), state: f.state };
}

const tests = [];
const test = (name, fn) => tests.push({ name, fn });

test('разбор: ровно одно действие и uid обязательны', () => {
  assert.ok(em.parseArgs([]).error);
  assert.ok(em.parseArgs(['--uid=' + UID]).error);
  assert.ok(em.parseArgs(['--uid=' + UID, '--disable', '--revoke']).error);
  assert.ok(em.parseArgs(['--uid=' + UID, '--delete']).error);
  assert.ok(em.parseArgs(['--uid=a/b', '--disable']).error);
  const a = em.parseArgs(['--uid=' + UID, '--revoke']);
  assert.strictEqual(a.action, 'revoke');
  assert.strictEqual(a.execute, false, 'по умолчанию — сухой прогон');
});

test('тела запросов', () => {
  const a = (action) => ({ uid: UID, action });
  assert.deepStrictEqual(em.updateBody(a('disable'), 5), { localId: UID, disableUser: true });
  assert.deepStrictEqual(em.updateBody(a('enable'), 5), { localId: UID, disableUser: false });
  assert.deepStrictEqual(em.updateBody(a('revoke'), 1765200000), { localId: UID, validSince: '1765200000' });
});

test('сухой прогон: только чтение, код 0', async () => {
  const r = await runWith(['--uid=' + UID, '--disable']);
  assert.strictEqual(r.code, em.EXIT_OK);
  assert.strictEqual(r.calls.length, 1);
  assert.ok(r.calls[0].url.endsWith('accounts:lookup'));
  assert.ok(r.calls.every((c) => !c.url.endsWith('accounts:update')));
  assert.ok(r.out.includes('СУХОЙ ПРОГОН'));
  assert.ok(!r.out.includes(UID), 'полный uid в выводе не печатается');
  assert.strictEqual(r.state[UID].disabled, false);
});

test('--execute --disable: update с disableUser, заголовки владельца', async () => {
  const r = await runWith(['--uid=' + UID, '--disable', '--execute']);
  assert.strictEqual(r.code, em.EXIT_OK);
  const upd = r.calls.filter((c) => c.url.endsWith('accounts:update'));
  assert.strictEqual(upd.length, 1);
  assert.deepStrictEqual(upd[0].body, { localId: UID, disableUser: true });
  assert.strictEqual(upd[0].headers.Authorization, 'Bearer t0k');
  assert.strictEqual(upd[0].headers['x-goog-user-project'], 'cadmir-erp');
  assert.ok(upd[0].url.startsWith('https://identitytoolkit.googleapis.com/v1/projects/cadmir-erp/'));
  assert.strictEqual(r.state[UID].disabled, true);
  assert.ok(r.out.includes('ОТКЛЮЧЕНА'));
});

test('--execute --revoke: validSince = секунды «сейчас»', async () => {
  const r = await runWith(['--uid=' + UID, '--revoke', '--execute']);
  assert.strictEqual(r.code, em.EXIT_OK);
  const upd = r.calls.find((c) => c.url.endsWith('accounts:update'));
  assert.strictEqual(upd.body.validSince, '1765200000');
});

test('без токена и не эмулятор — отказ без запросов', async () => {
  const r = await runWith(['--uid=' + UID, '--disable', '--execute'], { env: {} });
  assert.strictEqual(r.code, em.EXIT_FAIL);
  assert.strictEqual(r.calls.length, 0);
});

test('эмулятор: адрес эмулятора, токен не нужен', async () => {
  const r = await runWith(['--uid=' + UID, '--disable', '--execute', '--emulator=127.0.0.1:9099'], { env: { PROJECT: 'demo-x' } });
  assert.strictEqual(r.code, em.EXIT_OK);
  assert.ok(r.calls.every((c) => c.url.startsWith('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/demo-x/')));
});

test('нет такой учётной записи — код 1, без записи', async () => {
  const r = await runWith(['--uid=zzzzzz999', '--disable', '--execute']);
  assert.strictEqual(r.code, em.EXIT_FAIL);
  assert.ok(r.calls.every((c) => !c.url.endsWith('accounts:update')));
});

test('ошибка сервера — код 1, «НЕ СДЕЛАНО»', async () => {
  const r = await runWith(['--uid=' + UID, '--disable', '--execute'], { failUpdate: true });
  assert.strictEqual(r.code, em.EXIT_FAIL);
  assert.ok(r.out.includes('НЕ СДЕЛАНО'));
  assert.ok(r.out.includes('PERMISSION_DENIED'));
});

(async () => {
  let failed = 0;
  for (const t of tests) {
    try {
      await t.fn();
      console.log(`ok  ${t.name}`);
    } catch (e) {
      failed++;
      console.log(`FAIL ${t.name}\n  ${e && e.stack ? e.stack : e}`);
    }
  }
  console.log(`${tests.length - failed}/${tests.length} прошло`);
  process.exit(failed ? 1 : 0);
})();
