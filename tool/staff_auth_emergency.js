#!/usr/bin/env node
/*
 * Аварийный скрипт ВЛАДЕЛЬЦА: отключить учётную запись входа сотрудника или
 * оборвать все его входы (фаза 5г, docs/ibn_sina/PHASE5_TZ.md: раздел 0
 * «Что ЗАБЛОКИРОВАНО без Blaze», 5.7 «Аварийный скрипт владельца»).
 *
 * ЗАЧЕМ. Приложение (без сервера, тариф Spark) не может ни отключить саму
 * учётную запись входа, ни оборвать вход на чужом компьютере: это умеет
 * только сервер. Блокировка в профиле закрывает каждый запрос к базе
 * правилами, «Завершить все сеансы» — входы до метки; а если пароль ушёл к
 * чужому, владелец проекта Firebase может сделать то, что делает сервер, —
 * через REST Identity Toolkit со своим токеном gcloud:
 *
 *   --disable  — отключить учётную запись (disableUser: true). Обновление
 *                токена после этого даёт auth/user-disabled: входы гаснут
 *                не позже чем через час (срок жизни токена), новый вход
 *                невозможен. Включить обратно — --enable.
 *   --revoke   — оборвать все входы (validSince = сейчас): токены
 *                обновления, выданные раньше, перестают работать; вход
 *                паролем по-прежнему возможен (смените пароль, если он
 *                утёк).
 *   --enable   — включить отключённую учётную запись обратно.
 *
 * ПО УМОЛЧАНИЮ — СУХОЙ ПРОГОН: скрипт только читает учётную запись
 * (accounts:lookup — чтение) и печатает, что отправил бы. Записывает
 * только с --execute.
 *
 * Профиль сотрудника в базе (staff/{uid}) скрипт НЕ трогает: блокировку с
 * причиной ставьте в приложении (журнал клиники пишет её только оно).
 *
 * ЗАПУСК (запускает только владелец, из корня репозитория):
 *
 *   TOKEN="$(gcloud auth print-access-token)" node tool/staff_auth_emergency.js --uid=UID --disable
 *   TOKEN="$(gcloud auth print-access-token)" node tool/staff_auth_emergency.js --uid=UID --disable --execute
 *
 * Параметры:
 *   --uid=UID           учётная запись (uid сотрудника; в карточке — «UID»)
 *   --disable | --revoke | --enable   ровно одно действие
 *   --execute           записать (без него — сухой прогон)
 *   --emulator=ХОСТ:ПОРТ  эмулятор Auth (токен не нужен, прод не трогается)
 *   PROJECT=...         проект Firebase (по умолчанию cadmir-erp)
 *   TOKEN=...           OAuth-токен gcloud владельца проекта
 *
 * Код выхода: 0 — сделано (или сухой прогон прошёл); 1 — не сделано
 * (ошибка параметров, нет токена, ответ сервера с ошибкой).
 *
 * ЧЕСТНО О ПРОВЕРКЕ. На проде скрипт НЕ запускался ни разу. Его запросы
 * проверены тестом tool/staff_auth_emergency_test.js на поддельном ответе
 * (сеть не трогается). Поведение Auth после отключения (обновление токена
 * — auth/user-disabled) проверено на эмуляторе при подготовке ТЗ
 * (scratch/auth-sessions/probe_run1.log, P6), а не этим скриптом на проде.
 *
 * В выводе нет почты и ФИО: учётная запись названа первыми 6 знаками uid.
 */
'use strict';

const EXIT_OK = 0;
const EXIT_FAIL = 1;

const USAGE =
  'Запуск (только владелец):\n' +
  '  TOKEN="$(gcloud auth print-access-token)" node tool/staff_auth_emergency.js ' +
  '--uid=UID --disable|--revoke|--enable [--execute]\n' +
  'Без --execute — сухой прогон (только чтение). --emulator=ХОСТ:ПОРТ — эмулятор Auth.';

const ACTIONS = ['disable', 'revoke', 'enable'];

function uid6(uid) {
  return String(uid).slice(0, 6);
}

/// Разбор параметров. Ошибка — { error }.
function parseArgs(argv) {
  const out = { uid: null, action: null, execute: false, emulator: null };
  const actions = [];
  for (const a of argv) {
    if (a.startsWith('--uid=')) out.uid = a.slice('--uid='.length).trim();
    else if (a === '--execute') out.execute = true;
    else if (a.startsWith('--emulator=')) out.emulator = a.slice('--emulator='.length).trim();
    else if (ACTIONS.includes(a.replace(/^--/, '')) && a.startsWith('--')) actions.push(a.slice(2));
    else return { error: `неизвестный параметр: ${a}` };
  }
  if (!out.uid) return { error: 'не задан --uid=UID' };
  if (!/^[A-Za-z0-9_-]{6,128}$/.test(out.uid)) return { error: 'uid — буквы, цифры, «_» и «-», от 6 знаков' };
  if (actions.length !== 1) return { error: 'нужно ровно одно действие: --disable, --revoke или --enable' };
  out.action = actions[0];
  return out;
}

/// Тело запроса accounts:update для действия. [nowSec] — «сейчас» в целых
/// секундах (validSince у --revoke).
function updateBody(args, nowSec) {
  switch (args.action) {
    case 'disable':
      return { localId: args.uid, disableUser: true };
    case 'enable':
      return { localId: args.uid, disableUser: false };
    case 'revoke':
      return { localId: args.uid, validSince: String(nowSec) };
    default:
      throw new Error(`неизвестное действие ${args.action}`);
  }
}

/// Адрес метода Identity Toolkit (прод или эмулятор).
function endpoint(args, project, method) {
  const base = args.emulator
    ? `http://${args.emulator}/identitytoolkit.googleapis.com/v1`
    : 'https://identitytoolkit.googleapis.com/v1';
  return `${base}/projects/${project}/accounts:${method}`;
}

function headers(args, token, project) {
  return {
    Authorization: `Bearer ${args.emulator ? 'owner' : token}`,
    'Content-Type': 'application/json',
    // Токен пользователя gcloud: квота и права — проекта, а не gcloud.
    'x-goog-user-project': project,
  };
}

function describe(user) {
  if (!user) return 'учётной записи с таким uid нет';
  const parts = [
    user.disabled ? 'ОТКЛЮЧЕНА' : 'включена',
    user.validSince ? `входы до ${new Date(Number(user.validSince) * 1000).toISOString()} оборваны` : 'входы не обрывались',
    user.lastLoginAt ? `последний вход ${new Date(Number(user.lastLoginAt)).toISOString()}` : 'входов не было',
  ];
  return parts.join('; ');
}

/// Прогон. Всё внешнее — аргументами (тест подменяет fetch и время).
async function run({ argv, env, fetchImpl, nowMs = Date.now(), log = console.log }) {
  const args = parseArgs(argv);
  if (args.error) {
    log(`ОШИБКА: ${args.error}\n${USAGE}`);
    return EXIT_FAIL;
  }
  const project = (env.PROJECT || 'cadmir-erp').trim();
  const token = (env.TOKEN || '').trim();
  if (!args.emulator && !token) {
    log(`ОШИБКА: нет токена — задайте TOKEN="$(gcloud auth print-access-token)".\n${USAGE}`);
    return EXIT_FAIL;
  }
  const where = args.emulator ? `эмулятор Auth ${args.emulator}` : `ПРОД, проект ${project}`;
  log(`Учётная запись ${uid6(args.uid)}… — ${where}.`);

  async function call(method, body) {
    const res = await fetchImpl(endpoint(args, project, method), {
      method: 'POST',
      headers: headers(args, token, project),
      body: JSON.stringify(body),
    });
    const text = await res.text();
    let json = null;
    try {
      json = text ? JSON.parse(text) : {};
    } catch (_) {
      json = null;
    }
    if (!res.ok) {
      const msg = json && json.error && json.error.message ? json.error.message : text.slice(0, 300);
      throw new Error(`accounts:${method} — ответ ${res.status}: ${msg}`);
    }
    return json || {};
  }

  try {
    const found = await call('lookup', { localId: [args.uid] });
    const user = Array.isArray(found.users) && found.users.length ? found.users[0] : null;
    log(`Сейчас: ${describe(user)}.`);
    if (!user) return EXIT_FAIL;
    const body = updateBody(args, Math.floor(nowMs / 1000));
    const what = {
      disable: 'отключить учётную запись входа',
      enable: 'включить учётную запись входа обратно',
      revoke: 'оборвать все входы (validSince = сейчас)',
    }[args.action];
    if (!args.execute) {
      log(`СУХОЙ ПРОГОН: ничего не записано. С --execute будет: ${what}.`);
      log(`Запрос: accounts:update ${JSON.stringify({ ...body, localId: `${uid6(args.uid)}…` })}`);
      return EXIT_OK;
    }
    await call('update', body);
    const after = await call('lookup', { localId: [args.uid] });
    const u2 = Array.isArray(after.users) && after.users.length ? after.users[0] : null;
    log(`СДЕЛАНО: ${what}. Теперь: ${describe(u2)}.`);
    if (args.action !== 'enable') {
      log('Профиль сотрудника в приложении не тронут: заблокируйте его там с причиной (журнал клиники).');
    }
    return EXIT_OK;
  } catch (e) {
    log(`НЕ СДЕЛАНО: ${e.message}`);
    return EXIT_FAIL;
  }
}

if (require.main === module) {
  run({ argv: process.argv.slice(2), env: process.env, fetchImpl: fetch }).then(
    (code) => process.exit(code),
    (e) => {
      console.log(`НЕ СДЕЛАНО: ${e && e.message ? e.message : e}`);
      process.exit(EXIT_FAIL);
    },
  );
}

module.exports = { parseArgs, updateBody, endpoint, run, EXIT_OK, EXIT_FAIL };
