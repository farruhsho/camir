#!/usr/bin/env node
/*
 * Резервная копия Firestore «Цадмир» без Blaze (docs/ibn_sina/PLAN.md §2.12).
 *
 * ЗАЧЕМ. До этого скрипта копий не было НИКАКИХ: ни экспорта, ни PITR, ни
 * скрипта (docs/ibn_sina/audit/architecture.md §7). Управляемый экспорт
 * (`gcloud firestore export`) и PITR требуют Blaze — решения нет. С приходом
 * второй живой клиники («Ибн Сина») потеря базы — потеря обеих. Этот скрипт —
 * замена без сервера: владелец читает базу по REST своим токеном gcloud и
 * получает ОДИН зашифрованный файл.
 *
 * КОМАНДЫ (из любой папки; ключ и копии — ВНЕ репозитория):
 *
 *   0) Один раз — ключ шифрования (отдельно от копий: потеря ключа = потеря
 *      всех копий; ключ рядом с копией = копия без шифрования):
 *        node tool/backup_firestore.js --new-key --key-file=E:/cadmir-key/backup.key
 *
 *   1) Сухой прогон (по умолчанию): считает документы count() и говорит,
 *      сколько чтений займёт копия и уложится ли она в предел. Документы НЕ
 *      читает, файл НЕ пишет:
 *        TOKEN="$(gcloud auth print-access-token)" node tool/backup_firestore.js \
 *          --key-file=E:/cadmir-key/backup.key --out=D:/cadmir-backups
 *
 *   2) Копия — то же с --execute.
 *
 *   3) Проверка восстановления — на ЛОКАЛЬНОМ эмуляторе Firestore, а не на
 *      стенде с настоящими данными (см. tool/restore_firestore.js, --emulator).
 *
 * КВОТА. Spark даёт 50 000 чтений в сутки на ВЕСЬ проект — вместе с работой
 * обеих клиник; каждый документ копии — одно чтение. Перерасход останавливает
 * обе клиники до сброса квоты (полночь по Тихоокеанскому = около 13:00–14:00
 * по Бишкеку), поэтому «просто прочитать всё» нельзя: скрипт СНАЧАЛА считает
 * документы (count() — одно чтение на 1000 записей индекса) и отказывается,
 * если копия выйдет за --max-reads (по умолчанию 20 000 — остальное остаётся
 * клиникам). Поднимать предел — только зная дневной расход по Usage в консоли:
 * расход клиник + копия должны остаться ниже ~35 000.
 *
 * СНИМОК. Все подсчёты и чтения идут с одним readTime — моментом, который
 * вернул сервер на первом count(). Поэтому копия — состояние базы на ОДИН
 * момент, а не смесь «касса до оплаты, платёж после»: без этого платёж,
 * проведённый, пока копия читает коллекции по очереди, мог попасть в копию
 * без своего визита. Тот же снимок позволяет строгую сверку: прочитано в
 * коллекции ровно столько, сколько дал count() на тот же момент, иначе файл
 * не пишется. readTime живёт час — копия, читающая дольше, упадёт с ошибкой
 * сервера, файла не будет.
 *
 * ТИПЫ. Документы хранятся в той форме, в какой их отдаёт REST (`fields` с
 * `integerValue`/`doubleValue`/`timestampValue`/`referenceValue`/…), а не
 * «как JS-объект»: иначе целое 5 и дробное 5.0 стали бы одним числом, большое
 * целое (больше 2^53) округлилось бы, а метка времени стала бы строкой.
 * Единственная ловушка JSON — отрицательный ноль: JSON.stringify(-0) даёт «0»,
 * поэтому -0 при разборе ответа сохраняется строкой "-0" и при восстановлении
 * уходит числом -0 (см. keepNegativeZero / toRequestJson).
 *
 * ФАЙЛ. CADMIR-FIRESTORE-BACKUP + строка-заголовок (JSON: манифест с числом
 * документов по коллекциям и SHA-256 содержимого, id ключа, IV) + AES-256-GCM
 * от gzip(NDJSON: одна строка — один документ) + 16 байт тега. Заголовок
 * открыт (по нему видно, что в копии, без ключа), но подписан: он входит в
 * AAD шифра, и правка хоть одной цифры в манифесте ломает проверку так же,
 * как правка шифротекста. Файл пишется как .part и переименовывается только
 * после записи на диск; затем перечитывается и расшифровывается заново —
 * «копия есть» говорится только про проверенный файл.
 *
 * ЧЕГО В КОПИИ НЕТ (говорится и в выводе, и в манифесте): вложенных коллекций
 * (приложение их не создаёт, правила `match /{document=**}` запрещают),
 * файлов Storage, учётных записей входа (Firebase Authentication), правил и
 * индексов (они в репозитории). createTime/updateTime документов в копии
 * есть, но восстановить их нельзя — сервер ставит свои.
 *
 * ТОКЕН — только из переменной TOKEN (OAuth учётной записи владельца, IAM:
 * правила Firestore к нему не применяются). Скрипт его никуда не пишет и не
 * печатает.
 *
 * В ВЫВОДЕ — только названия коллекций и числа: ни ФИО, ни телефонов, ни
 * идентификаторов документов.
 *
 * Параметры:
 *   --key-file=ПУТЬ   ОБЯЗАТЕЛЬНО. Ключ (32 байта, base64). Вне репозитория и
 *                     вне папки копий — иначе отказ.
 *   --new-key         создать ключ по --key-file и выйти (существующий файл
 *                     не перезаписывается никогда).
 *   --out=ПАПКА       папка для копии (должна существовать; не в репозитории).
 *   --max-reads=N     предел чтений за запуск, по умолчанию 20000.
 *   --execute         читать и записать копию (иначе — сухой прогон).
 *   --emulator=HOST:PORT  читать из ЛОКАЛЬНОГО эмулятора Firestore (только
 *                     localhost/127.0.0.1/[::1]; токен не нужен). Для
 *                     проверки самих скриптов на настоящем REST эмулятора.
 *   --verify=ФАЙЛ     проверить готовый файл копии без сети: расшифровка,
 *                     SHA-256, числа манифеста, копия проекта PROJECT. Так
 *                     tool/deploy.sh проверяет копию перед выкаткой.
 *   --max-age-hours=N  (с --verify) снимок не старше N часов.
 *   PROJECT=...       проект (по умолчанию cadmir-erp).
 *   TOKEN=...         "$(gcloud auth print-access-token)".
 *
 * Код выхода: 0 — копия записана и проверена (сухой прогон: копию снять
 * можно); 1 — сбой во время чтения, записи или проверки записанного файла,
 * файла копии нет; 2 — остановка до чтения документов (параметры, ключ,
 * папка, квота). --verify: 0 — файлу можно верить; 2 — нельзя (не
 * открылся этим ключом, испорчен, чужой проект, старше --max-age-hours).
 *
 * Полный круг «копия -> восстановление» на НАСТОЯЩЕМ эмуляторе Firestore:
 * node tool/backup_emulator_roundtrip_test.js (как запустить — в его начале).
 *
 * Восстановление и проверка копии: tool/restore_firestore.js.
 * Проверка без прода: node tool/backup_firestore_test.js (поддельный Firestore).
 */
'use strict';

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

const REPO_ROOT = path.resolve(__dirname, '..');
const MAGIC = Buffer.from('CADMIR-FIRESTORE-BACKUP\n', 'utf8');
const KEY_MAGIC = 'CADMIR-BACKUP-KEY v1';
const FORMAT = 'cadmir-firestore-backup';
const FORMAT_VERSION = 1;
const BACKUP_EXT = '.cadmir-backup';
const TAG_BYTES = 16;

const SPARK_DAILY_READS = 50000;
const SPARK_DAILY_WRITES = 20000;
const DEFAULT_MAX_READS = 20000;
const PAGE_SIZE = 300;
const QUOTA_RESET = 'около 13:00–14:00 по Бишкеку (полночь по Тихоокеанскому)';

/// Чего в копии нет — дословно в манифест и в вывод. Отсутствие говорится
/// словами: копия, о пробелах которой молчат, выглядит полной.
const NOT_INCLUDED = [
  'вложенных коллекций — приложение их не создаёт, правила (match /{document=**}) ' +
    'запрещают; созданные руками в консоли сюда не попадут',
  'файлов Firebase Storage (вложения пациентов)',
  'учётных записей входа (Firebase Authentication): документы staff есть, ' +
    'паролей и входов нет',
  'правил и индексов — они в репозитории (firestore.rules, firestore.indexes.json)',
];

// ── Ошибки и запуск ─────────────────────────────────────────────────────────

/// Остановка ДО чтения документов (до записи — в restore): код 2.
class Refusal extends Error {}
/// Сбой в процессе: код 1, копия не записана / восстановление не завершено.
class Failure extends Error {}

function runMain(fn) {
  fn().then(
    (code) => {
      process.exitCode = code || 0;
    },
    (e) => {
      if (e instanceof Refusal) {
        console.error(`ОСТАНОВКА: ${e.message}`);
        process.exitCode = 2;
      } else {
        console.error(`СБОЙ: ${e && e.message ? e.message : e}`);
        process.exitCode = 1;
      }
    },
  );
}

function parseArgs(argv, { flags = [], opts = [] }, usage) {
  const out = { flags: new Set(), opts: new Map() };
  for (const a of argv) {
    const m = /^--([a-z0-9-]+)(?:=([\s\S]*))?$/.exec(a);
    const name = m && m[1];
    const value = m && m[2];
    if (m && value === undefined && flags.includes(name)) {
      out.flags.add(name);
    } else if (m && value !== undefined && opts.includes(name)) {
      if (out.opts.has(name)) throw new Refusal(`--${name} указан дважды.\n${usage}`);
      out.opts.set(name, value);
    } else {
      throw new Refusal(`Неизвестный параметр: ${a}\n${usage}`);
    }
  }
  return out;
}

function positiveInt(raw, name) {
  if (!/^\d+$/.test(raw) || Number(raw) <= 0) {
    throw new Refusal(`--${name} — целое число больше нуля, а не «${raw}».`);
  }
  return Number(raw);
}

function checkProjectId(p, where) {
  if (!/^[a-z0-9][a-z0-9-]{4,}[a-z0-9]$/.test(p)) {
    throw new Refusal(`${where}: «${p}» не похоже на id проекта Firebase.`);
  }
  return p;
}

/// Адрес ЛОКАЛЬНОГО эмулятора Firestore (`--emulator=127.0.0.1:8080`).
///
/// Только локальная машина: эмулятор принимает «Bearer owner» без всяких
/// прав, и адрес вида `--emulator=evil.example:443` отправил бы копию с
/// медданными (или запись) неизвестно куда без токена владельца.
function checkEmulatorHost(raw) {
  if (!/^(localhost|127\.0\.0\.1|\[::1\]):\d{2,5}$/.test(raw || '')) {
    throw new Refusal(
      `--emulator=${raw}: только локальный эмулятор — localhost, 127.0.0.1 или [::1] с портом ` +
        '(например --emulator=127.0.0.1:8080).',
    );
  }
  return raw;
}

/// Боевые проекты: cadmir-erp и проект по умолчанию из .firebaserc — если
/// боевой проект когда-нибудь сменится, запрет восстановления в него пойдёт
/// следом сам, а не останется на старом имени.
function productionProjects() {
  const set = new Set(['cadmir-erp']);
  try {
    const rc = JSON.parse(fs.readFileSync(path.join(REPO_ROOT, '.firebaserc'), 'utf8'));
    if (rc && rc.projects && typeof rc.projects.default === 'string') {
      set.add(rc.projects.default);
    }
  } catch (_) {
    // .firebaserc нет (скрипт скопирован отдельно) — остаётся cadmir-erp.
  }
  return set;
}

// ── Пути: ключ не должен оказаться ни в git, ни рядом с копиями ────────────

/// Абсолютный путь с раскрытыми ссылками и короткими именами (C:\PROGRA~1)
/// для той части, что уже существует: иначе «вне репозитория» проверялось бы
/// по написанию пути, а не по месту на диске.
function canonical(p) {
  let cur = path.resolve(p);
  const rest = [];
  while (!fs.existsSync(cur)) {
    const parent = path.dirname(cur);
    if (parent === cur) break;
    rest.unshift(path.basename(cur));
    cur = parent;
  }
  let real = cur;
  try {
    real = fs.realpathSync.native(cur);
  } catch (_) {
    // Нет доступа к realpath — сравниваем по resolve.
  }
  return path.join(real, ...rest);
}

/// [child] лежит в [dir] (или совпадает с ним). path.relative на Windows
/// сравнивает без учёта регистра — C:\Project и c:\project одно место.
function isInside(child, dir) {
  const rel = path.relative(canonical(dir), canonical(child));
  if (rel === '') return true;
  return rel.split(path.sep)[0] !== '..' && !path.isAbsolute(rel);
}

/// Рабочая копия git, в которой лежит [p], или null. Сначала — репозиторий
/// самого скрипта (на случай выгрузки без .git), потом любая папка с .git
/// выше по дереву: worktree, основной репозиторий, чужой проект.
function gitTreeOf(p) {
  if (isInside(p, REPO_ROOT)) return REPO_ROOT;
  let cur = canonical(p);
  for (;;) {
    if (fs.existsSync(path.join(cur, '.git'))) return cur;
    const parent = path.dirname(cur);
    if (parent === cur) return null;
    cur = parent;
  }
}

function refuseKeyInGit(keyFile) {
  const tree = gitTreeOf(keyFile);
  if (tree) {
    throw new Refusal(
      `Ключ ${keyFile} — внутри рабочей копии git (${tree}). Один «git add .» — и ` +
        'ключ уходит в историю репозитория навсегда, а с ним открываются ВСЕ ' +
        'копии с медданными. Держите ключ вне репозитория (флешка владельца, ' +
        'менеджер паролей) и укажите путь к нему.',
    );
  }
}

// ── Ключ ────────────────────────────────────────────────────────────────────

/// Короткий отпечаток ключа: по нему восстановление говорит «ключ не тот»
/// словами, до попытки расшифровать. Ничего о ключе не выдаёт (SHA-256 от
/// 256 случайных бит).
function keyId(key) {
  return crypto.createHash('sha256').update(key).digest('hex').slice(0, 16);
}

function readKeyFile(p) {
  let text;
  try {
    text = fs.readFileSync(p, 'utf8');
  } catch (e) {
    throw new Refusal(
      `Не прочитан ключ ${p} (${e.code || e.message}). Нового ключа ещё нет — ` +
        'создайте: node tool/backup_firestore.js --new-key --key-file=ПУТЬ',
    );
  }
  const lines = text
    .split(/\r?\n/)
    .map((s) => s.trim())
    .filter(Boolean);
  if (lines.length !== 2 || lines[0] !== KEY_MAGIC) {
    throw new Refusal(`${p} — не ключ копии (первая строка должна быть «${KEY_MAGIC}»).`);
  }
  const key = Buffer.from(lines[1], 'base64');
  if (key.length !== 32 || key.toString('base64') !== lines[1]) {
    throw new Refusal(`Ключ ${p} повреждён: нужно ровно 32 байта в base64.`);
  }
  return key;
}

/// Ключ и копии — в разных местах, в обе стороны: ключ не в папке копий И
/// папка копий не в папке ключа. Первая версия проверяла только первое, и
/// пара «ключ E:/cadmir/backup.key, копии E:/cadmir/backups» проходила —
/// хотя кто унёс E:/cadmir, унёс и копии, и ключ к ним.
function refuseKeyNearBackups(keyFile, outDir) {
  if (isInside(keyFile, outDir)) {
    throw new Refusal(
      `Ключ ${keyFile} — в папке копий ${outDir}. Ключ рядом с копией = копия без ` +
        'шифрования: кто унёс папку, прочтёт всё.',
    );
  }
  const keyDir = path.dirname(path.resolve(keyFile));
  if (isInside(outDir, keyDir)) {
    throw new Refusal(
      `Папка копий ${outDir} — внутри папки ключа ${keyDir}. Ключ рядом с копией = копия ` +
        'без шифрования: кто унёс папку ключа, унёс и копии. Держите их в разных местах.',
    );
  }
}

function createKey(keyFile, outDir) {
  refuseKeyInGit(keyFile);
  if (outDir) refuseKeyNearBackups(keyFile, outDir);
  if (fs.existsSync(keyFile)) {
    throw new Refusal(
      `${keyFile} уже есть — не перезаписываю. Новый ключ на месте старого = ` +
        'все копии, сделанные старым, больше не открыть.',
    );
  }
  const dir = path.dirname(path.resolve(keyFile));
  if (!fs.existsSync(dir)) throw new Refusal(`Папки ${dir} нет — создайте её сами.`);
  const key = crypto.randomBytes(32);
  fs.writeFileSync(keyFile, `${KEY_MAGIC}\n${key.toString('base64')}\n`, {
    flag: 'wx',
    mode: 0o600,
  });
  console.log(`Ключ создан: ${path.resolve(keyFile)} (id ${keyId(key)}).`);
  console.log(
    'Храните его ОТДЕЛЬНО от копий и сделайте вторую копию ключа в другом месте:\n' +
      '  • потеря ключа = потеря всех копий (расшифровать нечем);\n' +
      '  • ключ рядом с копиями = копии без шифрования.',
  );
}

// ── Файл копии ──────────────────────────────────────────────────────────────

function sha256(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

/// Собирает файл: MAGIC + заголовок + шифротекст + тег. Заголовок — AAD:
/// подписан, но не зашифрован.
function sealBackup(plaintext, key, manifest) {
  const iv = crypto.randomBytes(12);
  const header = {
    ...manifest,
    cipher: 'aes-256-gcm',
    compression: 'gzip',
    key_id: keyId(key),
    iv: iv.toString('base64'),
  };
  const aad = Buffer.concat([MAGIC, Buffer.from(`${JSON.stringify(header)}\n`, 'utf8')]);
  const cipher = crypto.createCipheriv('aes-256-gcm', key, iv);
  cipher.setAAD(aad);
  const body = Buffer.concat([cipher.update(zlib.gzipSync(plaintext)), cipher.final()]);
  return Buffer.concat([aad, body, cipher.getAuthTag()]);
}

/// Разбирает файл копии: проверка подлинности (GCM), SHA-256 содержимого,
/// число документов по коллекциям. Любое расхождение — Refusal: из копии,
/// которой нельзя верить, не восстанавливают ничего, даже «то, что сошлось».
function openBackup(buf, key) {
  if (buf.length < MAGIC.length || !buf.subarray(0, MAGIC.length).equals(MAGIC)) {
    throw new Refusal('Это не файл копии «Цадмир» (нет подписи в начале).');
  }
  const nl = buf.indexOf(0x0a, MAGIC.length);
  if (nl < 0) throw new Refusal('Файл копии обрезан: нет заголовка.');
  let header;
  try {
    header = JSON.parse(buf.subarray(MAGIC.length, nl).toString('utf8'));
  } catch (_) {
    throw new Refusal('Заголовок копии повреждён (не JSON).');
  }
  if (!header || header.format !== FORMAT || header.version !== FORMAT_VERSION) {
    throw new Refusal(
      `Формат копии не тот: ${header && header.format} v${header && header.version}, ` +
        `скрипт понимает ${FORMAT} v${FORMAT_VERSION}.`,
    );
  }
  if (header.cipher !== 'aes-256-gcm' || header.compression !== 'gzip') {
    throw new Refusal(`Неизвестное шифрование/сжатие копии: ${header.cipher}/${header.compression}.`);
  }
  if (buf.length < nl + 1 + TAG_BYTES) throw new Refusal('Файл копии обрезан: нет тега подлинности.');
  if (header.key_id !== keyId(key)) {
    throw new Refusal(
      `Ключ не тот: копия сделана ключом id ${header.key_id}, указан ключ id ${keyId(key)}. ` +
        'Ничего не расшифровано и не восстановлено.',
    );
  }
  const aad = buf.subarray(0, nl + 1);
  const body = buf.subarray(nl + 1, buf.length - TAG_BYTES);
  const tag = buf.subarray(buf.length - TAG_BYTES);
  let packed;
  try {
    const decipher = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(header.iv, 'base64'));
    decipher.setAAD(aad);
    decipher.setAuthTag(tag);
    packed = Buffer.concat([decipher.update(body), decipher.final()]);
  } catch (_) {
    throw new Refusal(
      'Копия повреждена или подменена: проверка подлинности AES-GCM не прошла ' +
        '(изменён заголовок, шифротекст или тег — либо ключ не тот). Ничего не восстановлено.',
    );
  }
  let plaintext;
  try {
    plaintext = zlib.gunzipSync(packed);
  } catch (_) {
    throw new Refusal('Содержимое копии не распаковывается — копия испорчена при создании.');
  }
  if (sha256(plaintext) !== header.plaintext_sha256 || plaintext.length !== header.plaintext_bytes) {
    throw new Refusal('SHA-256 содержимого не совпал с манифестом — копии верить нельзя.');
  }
  const docs = [];
  const counts = {};
  const text = plaintext.toString('utf8');
  for (const line of text.split('\n')) {
    if (!line) continue;
    const d = JSON.parse(line);
    const seg = typeof d.path === 'string' ? d.path.split('/') : [];
    if (seg.length !== 2 || !seg[0] || !seg[1]) {
      throw new Refusal('В копии документ с неверным путём — копии верить нельзя.');
    }
    counts[seg[0]] = (counts[seg[0]] || 0) + 1;
    docs.push(d);
  }
  const want = header.collections || {};
  const names = new Set([...Object.keys(want), ...Object.keys(counts)]);
  for (const c of names) {
    if ((want[c] || 0) !== (counts[c] || 0)) {
      throw new Refusal(
        `В копии коллекция ${c}: по манифесту ${want[c] || 0}, по содержимому ${counts[c] || 0}.`,
      );
    }
  }
  if (docs.length !== header.total_documents) {
    throw new Refusal(`В копии ${docs.length} документов, а по манифесту ${header.total_documents}.`);
  }
  return { header, docs, counts };
}

// ── Firestore REST ──────────────────────────────────────────────────────────

/// JSON.parse теряет знак нуля только при обратной записи (JSON.stringify(-0)
/// = «0»). Сохраняем -0 строкой: Firestore сам отдаёт «NaN»/«Infinity»
/// строками, а "-0" он строкой не отдаёт никогда — неоднозначности нет.
function keepNegativeZero(_k, v) {
  return typeof v === 'number' && Object.is(v, -0) ? '-0' : v;
}

/// Тело запроса: -0, сохранённый строкой, уходит числом. Шаблон привязан к
/// «{» или «,» перед ключом — внутри строковых значений кавычки экранированы,
/// и совпасть там он не может.
///
/// Числа в форме REST бывают в трёх местах: doubleValue и широта/долгота
/// geoPointValue (integerValue — всегда строка). Первая версия возвращала -0
/// только у doubleValue, и точка с широтой -0 уходила строкой "-0". Имя поля
/// документа совпасть здесь не может: значение поля в REST — всегда объект
/// ({"latitude":{"stringValue":…}}), а не голая строка.
function toRequestJson(body) {
  return JSON.stringify(body).replace(
    /([{,])"(doubleValue|latitude|longitude)":"-0"/g,
    '$1"$2":-0',
  );
}

const TRANSIENT_HTTP = new Set([429, 500, 502, 503, 504]);

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

/// [emulator] — «host:port» локального эмулятора (checkEmulatorHost) или
/// null. Эмулятор говорит тем же REST, а «Bearer owner» у него — доступ в
/// обход правил (как у владельца по IAM на настоящем проекте).
function makeClient(project, token, emulator = null) {
  const prefix = `projects/${project}/databases/(default)/documents`;
  const base = emulator
    ? `http://${emulator}/v1/${prefix}`
    : `https://firestore.googleapis.com/v1/${prefix}`;
  if (emulator) token = 'owner';

  async function once(method, url, body) {
    let res;
    try {
      res = await fetch(url, {
        method,
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: body === undefined ? undefined : toRequestJson(body),
      });
    } catch (e) {
      const err = new Error(`${method}: нет связи с Firestore (${(e && (e.code || e.message)) || e})`);
      err.transient = true;
      throw err;
    }
    const text = await res.text();
    if (!res.ok) {
      let code = '';
      let msg = '';
      try {
        const e = JSON.parse(text).error;
        code = e.status || '';
        msg = e.message || '';
      } catch (_) {
        /* тело не JSON */
      }
      const hint =
        res.status === 401 || res.status === 403
          ? ' — токен истёк или у учётной записи нет доступа к проекту ' +
            `${project}: TOKEN="$(gcloud auth print-access-token)" под владельцем`
          : '';
      const err = new Error(
        `${method} ${res.status}${code ? ` ${code}` : ''}${msg ? `: ${msg.slice(0, 300)}` : ''}${hint}`,
      );
      err.status = res.status;
      err.code = code;
      err.transient = TRANSIENT_HTTP.has(res.status);
      throw err;
    }
    return text ? JSON.parse(text, keepNegativeZero) : {};
  }

  /// Чтения повторяются при временном сбое (они идемпотентны). Запись
  /// (batchWrite) повторяет сам restore: ему надо знать, какие записи уже
  /// уходили на сервер.
  async function call(method, url, body) {
    for (let attempt = 1; ; attempt++) {
      try {
        return await once(method, url, body);
      } catch (e) {
        if (!e.transient || attempt >= 4) throw e;
        await sleep(250 * 2 ** (attempt - 1));
      }
    }
  }

  return { project, prefix: `${prefix}/`, base, call, once };
}

/// Счётчик чтений. На подсчёте (count) только копит, на чтении документов —
/// останавливает: если база выросла между подсчётом и чтением, копия не
/// должна молча доесть квоту клиник.
class ReadBudget {
  constructor(limit) {
    this.limit = limit;
    this.spent = 0;
    this.enforce = false;
  }
  spend(n) {
    this.spent += n;
    if (this.enforce && this.spent > this.limit) {
      throw new Failure(
        `чтений уже ${this.spent} — больше предела --max-reads=${this.limit} (база выросла ` +
          'во время копии?). Остановлено, файл НЕ записан. Квоту клиник копия больше не ест.',
      );
    }
  }
}

async function listCollectionIds(client, readTime, budget) {
  const ids = [];
  let token = '';
  do {
    const body = { pageSize: PAGE_SIZE };
    if (token) body.pageToken = token;
    if (readTime) body.readTime = readTime;
    const r = await client.call('POST', `${client.base}:listCollectionIds`, body);
    budget.spend(1);
    for (const id of (r && r.collectionIds) || []) ids.push(id);
    token = (r && r.nextPageToken) || '';
  } while (token);
  return [...new Set(ids)].sort();
}

/// count() на сервере: одно чтение на 1000 записей индекса (минимум одно).
async function countCollection(client, coll, readTime, budget) {
  const body = {
    structuredAggregationQuery: {
      structuredQuery: { from: [{ collectionId: coll }] },
      aggregations: [{ alias: 'n', count: {} }],
    },
  };
  if (readTime) body.readTime = readTime;
  const rows = (await client.call('POST', `${client.base}:runAggregationQuery`, body)) || [];
  const row = rows.find((r) => r && r.result);
  const v = row && row.result.aggregateFields && row.result.aggregateFields.n;
  if (!v || !('integerValue' in v)) {
    throw new Failure(`count() по ${coll}: сервер не вернул число — подсчёту верить нельзя.`);
  }
  const n = Number(v.integerValue);
  if (budget) budget.spend(Math.max(1, Math.ceil(n / 1000)));
  const withTime = rows.find((r) => r && r.readTime);
  return { n, readTime: withTime ? withTime.readTime : null };
}

/// Документы коллекции на момент [readTime]: runQuery по `__name__`
/// страницами по PAGE_SIZE, курсор — имя последнего документа страницы.
///
/// Почему не GET documents.list (так было в первой версии). Проверка на
/// настоящем REST эмулятора Firestore показала: GET с readTime в строке
/// запроса эмулятор отклоняет («Only timestamps past epoch are supported»),
/// а readTime в ТЕЛЕ POST (runQuery, runAggregationQuery, listCollectionIds)
/// принимает — и снимок держит: документ, записанный после момента снимка,
/// в выдачу не попадает. Один способ передать момент снимка во всех
/// запросах — и копию целиком можно проверить на эмуляторе, а не только на
/// подделке. Тарификация та же: документ — одно чтение, пустой ответ — одно
/// (на него и заложена «+1» в оценке).
async function readCollection(client, coll, readTime, budget) {
  const docs = [];
  let last = null;
  for (;;) {
    const structuredQuery = {
      from: [{ collectionId: coll }],
      orderBy: [{ field: { fieldPath: '__name__' }, direction: 'ASCENDING' }],
      limit: PAGE_SIZE,
    };
    if (last) structuredQuery.startAt = { values: [{ referenceValue: last }], before: false };
    const rows = (await client.call('POST', `${client.base}:runQuery`, { structuredQuery, readTime })) || [];
    const got = rows.filter((r) => r && r.document).map((r) => r.document);
    // Пустая страница тоже стоит одно чтение.
    budget.spend(Math.max(1, got.length));
    for (const d of got) docs.push(d);
    if (got.length < PAGE_SIZE) break;
    last = got[got.length - 1].name;
  }
  return docs;
}

// ── Вывод ───────────────────────────────────────────────────────────────────

function table(rows, head) {
  const w = Math.max(head[0].length, ...rows.map((r) => String(r[0]).length));
  const fmt = (r) =>
    `  ${String(r[0]).padEnd(w)}  ${r
      .slice(1)
      .map((x, i) => String(x).padStart(Math.max(10, head[i + 1].length)))
      .join('  ')}`;
  return [fmt(head), ...rows.map(fmt)].join('\n');
}

function printNotIncluded() {
  console.log('\nВ копии НЕТ (и восстановить из неё нельзя):');
  for (const s of NOT_INCLUDED) console.log(`  • ${s};`);
}

// ── Копия ───────────────────────────────────────────────────────────────────

const USAGE =
  'Запуск (ключ и папка копий — ВНЕ репозитория):\n' +
  '  ключ, один раз:   node tool/backup_firestore.js --new-key --key-file=ПУТЬ\n' +
  '  сухой прогон:     TOKEN="$(gcloud auth print-access-token)" node tool/backup_firestore.js ' +
  '--key-file=ПУТЬ --out=ПАПКА [--max-reads=20000]\n' +
  '  копия:            то же с --execute\n' +
  '  проверка файла:   node tool/backup_firestore.js --key-file=ПУТЬ --verify=ФАЙЛ ' +
  '[--max-age-hours=N]';

/// Проверка готового файла копии без сети: расшифровка (GCM), SHA-256 и
/// числа манифеста — тем же openBackup, что и у восстановления; копия того
/// проекта (PROJECT); с --max-age-hours — снимок не старше N часов. Так
/// tool/deploy.sh проверяет копию, снятую только что, и копию, на которую
/// оператор сослался (BACKUP_DONE): «копия есть» — только про файл, который
/// открывается этим ключом и снят недавно.
function verifyBackup(file, keyFile, maxAgeHours) {
  refuseKeyInGit(keyFile);
  const key = readKeyFile(keyFile);
  const PROJECT = checkProjectId(process.env.PROJECT || 'cadmir-erp', 'PROJECT');
  let buf;
  try {
    buf = fs.readFileSync(file);
  } catch (e) {
    throw new Refusal(`Файл копии ${file} не прочитан (${e.code || e.message}).`);
  }
  let opened;
  try {
    opened = openBackup(buf, key);
  } catch (e) {
    // Тексты openBackup написаны для восстановления — причина та же, итог свой.
    throw new Refusal(`${file} не прошёл проверку: ${e.message} Копии, которой можно верить, нет.`);
  }
  const h = opened.header;
  if (h.project !== PROJECT) {
    throw new Refusal(`${file} — копия проекта ${h.project}, а нужна ${PROJECT}.`);
  }
  const taken = Date.parse(h.read_time);
  if (!Number.isFinite(taken)) {
    throw new Refusal(`${file}: в манифесте нет момента снимка (read_time).`);
  }
  const ageHours = (Date.now() - taken) / 3600000;
  if (maxAgeHours !== null) {
    if (ageHours < -5 / 60) {
      throw new Refusal(`${file}: момент снимка ${h.read_time} — в будущем. Часы ПК сбиты?`);
    }
    if (ageHours > maxAgeHours) {
      throw new Refusal(
        `${file}: снимок на ${h.read_time} — ${ageHours.toFixed(1)} ч назад, больше ` +
          `--max-age-hours=${maxAgeHours}. Снимите свежую копию.`,
      );
    }
  }
  console.log(
    `Копия проверена: ${path.resolve(file)}\n` +
      `  проект ${h.project}, снимок на ${h.read_time} (${Math.max(0, ageHours).toFixed(1)} ч назад), ` +
      `документов ${h.total_documents}, ключ id ${h.key_id}\n` +
      '  расшифрована, SHA-256 содержимого и числа документов по коллекциям совпали с манифестом.',
  );
  console.log(
    table(
      Object.keys(opened.counts)
        .sort()
        .map((c) => [c, opened.counts[c]]),
      ['коллекция', 'документов'],
    ),
  );
  printNotIncluded();
  return 0;
}

async function main() {
  const args = parseArgs(
    process.argv.slice(2),
    {
      flags: ['execute', 'new-key'],
      opts: ['key-file', 'out', 'max-reads', 'emulator', 'verify', 'max-age-hours'],
    },
    USAGE,
  );
  const keyFile = args.opts.get('key-file');
  const outDir = args.opts.get('out');
  if (!keyFile) throw new Refusal(`Не указан --key-file.\n${USAGE}`);

  if (args.opts.has('verify')) {
    for (const other of ['execute', 'new-key']) {
      if (args.flags.has(other)) {
        throw new Refusal(`--verify — отдельная команда: без --${other}.\n${USAGE}`);
      }
    }
    for (const other of ['out', 'max-reads', 'emulator']) {
      if (args.opts.has(other)) {
        throw new Refusal(`--verify — отдельная команда: без --${other}.\n${USAGE}`);
      }
    }
    const maxAge = args.opts.has('max-age-hours')
      ? positiveInt(args.opts.get('max-age-hours'), 'max-age-hours')
      : null;
    return verifyBackup(args.opts.get('verify'), keyFile, maxAge);
  }
  if (args.opts.has('max-age-hours')) {
    throw new Refusal(`--max-age-hours — только вместе с --verify.\n${USAGE}`);
  }

  if (args.flags.has('new-key')) {
    if (args.flags.has('execute') || args.opts.has('max-reads')) {
      throw new Refusal(`--new-key — отдельная команда: только создаёт ключ.\n${USAGE}`);
    }
    createKey(keyFile, outDir);
    return 0;
  }

  const EXECUTE = args.flags.has('execute');
  const maxReads = args.opts.has('max-reads')
    ? positiveInt(args.opts.get('max-reads'), 'max-reads')
    : DEFAULT_MAX_READS;
  if (maxReads > SPARK_DAILY_READS) {
    throw new Refusal(
      `--max-reads=${maxReads} больше всей суточной квоты Spark (${SPARK_DAILY_READS}) — ` +
        'такая копия остановила бы клиники при любом раскладе.',
    );
  }
  if (!outDir) throw new Refusal(`Не указана папка копий --out.\n${USAGE}`);
  if (!fs.existsSync(outDir) || !fs.statSync(outDir).isDirectory()) {
    throw new Refusal(`Папки копий ${outDir} нет — создайте её сами (лучше на внешнем диске).`);
  }
  const outTree = gitTreeOf(outDir);
  if (outTree) {
    throw new Refusal(
      `Папка копий ${outDir} — внутри рабочей копии git (${outTree}). Копия с медданными ` +
        'в репозитории уходит в историю одним «git add .». Укажите папку вне репозитория.',
    );
  }
  refuseKeyInGit(keyFile);
  refuseKeyNearBackups(keyFile, outDir);
  const key = readKeyFile(keyFile);
  const PROJECT = checkProjectId(process.env.PROJECT || 'cadmir-erp', 'PROJECT');
  const EMULATOR = args.opts.has('emulator') ? checkEmulatorHost(args.opts.get('emulator')) : null;
  const TOKEN = (process.env.TOKEN || '').trim();
  if (!TOKEN && !EMULATOR) {
    throw new Refusal('Нет токена: задайте TOKEN="$(gcloud auth print-access-token)".');
  }

  const client = makeClient(PROJECT, TOKEN, EMULATOR);
  const budget = new ReadBudget(maxReads);

  console.log(
    `Резервная копия Firestore — проект ${PROJECT}` +
      (EMULATOR ? ` на ЛОКАЛЬНОМ эмуляторе ${EMULATOR}` : ''),
  );
  console.log(
    EXECUTE
      ? 'Режим: ЗАПИСЬ КОПИИ (--execute).'
      : 'Режим: сухой прогон — только подсчёт count(); документы не читаются, файл не пишется.',
  );

  // Снимок: момент первого count() на сервере. Список коллекций — второй
  // раз уже на этот момент, чтобы коллекция, появившаяся между запросами,
  // не оказалась вне снимка.
  const first = await listCollectionIds(client, null, budget);
  if (!first.length) {
    throw new Refusal(
      `В проекте ${PROJECT} не найдено ни одной коллекции. Пустую копию не пишу: ` +
        'проверьте PROJECT и доступ учётной записи.',
    );
  }
  const probe = await countCollection(client, first[0], null, budget);
  if (!probe.readTime) throw new Failure('Сервер не вернул момент снимка (readTime).');
  const readTime = probe.readTime;
  const ids = await listCollectionIds(client, readTime, budget);
  const counts = {};
  for (const id of ids) {
    counts[id] =
      id === first[0] ? probe.n : (await countCollection(client, id, readTime, budget)).n;
  }
  console.log(`Снимок базы на ${readTime} (все подсчёты и чтения — на этот момент).\n`);

  const total = ids.reduce((s, id) => s + counts[id], 0);
  console.log(
    table(
      [...ids.map((id) => [id, counts[id]]), ['ВСЕГО', total]],
      ['коллекция', 'документов'],
    ),
  );

  // Оценка сверху: документ — одно чтение, пустая коллекция — одно, плюс
  // одна возможная пустая последняя страница на коллекцию.
  const preflight = budget.spent;
  const listReads = ids.reduce((s, id) => s + (counts[id] === 0 ? 1 : counts[id] + 1), 0);
  const estimate = preflight + listReads;
  console.log(
    `\nЧтения (квота Spark — ${SPARK_DAILY_READS} в сутки на ВЕСЬ проект, вместе с работой клиник; ` +
      `сброс ${QUOTA_RESET}):\n` +
      `  подсчёт уже потратил   ≈ ${preflight}\n` +
      `  чтение документов      ≈ ${listReads}\n` +
      `  всего за запуск        ≈ ${estimate} из предела --max-reads=${maxReads}`,
  );
  if (estimate > maxReads) {
    throw new Refusal(
      `копия прочитала бы ≈ ${estimate} документов — больше предела --max-reads=${maxReads}. ` +
        `Квота Spark — ${SPARK_DAILY_READS} чтений в сутки на весь проект ${PROJECT}, и её же ` +
        'тратят обе клиники: перерасход остановит их до сброса квоты ' +
        `(${QUOTA_RESET}). Документы НЕ читались, файл не записан. Что делать: снять копию в ` +
        'день, когда клиники не работают, подняв --max-reads по дневному расходу из Usage в ' +
        'консоли (расход клиник + копия — ниже ~35000), или перейти на Blaze (управляемый экспорт).',
    );
  }
  if (!EXECUTE) {
    console.log('\nСухой прогон: документы не читались, файл не записан. Копия — то же с --execute.');
    printNotIncluded();
    return 0;
  }

  budget.enforce = true;
  const lines = [];
  const got = {};
  for (const id of ids) {
    const docs = await readCollection(client, id, readTime, budget);
    if (docs.length !== counts[id]) {
      throw new Failure(
        `${id}: count() на ${readTime} дал ${counts[id]}, прочитано ${docs.length}. Копия ` +
          'была бы неполной или лишней — файл НЕ записан.',
      );
    }
    for (const d of docs) {
      const rel = typeof d.name === 'string' && d.name.startsWith(client.prefix)
        ? d.name.slice(client.prefix.length)
        : null;
      const seg = rel ? rel.split('/') : [];
      if (seg.length !== 2 || seg[0] !== id) {
        throw new Failure(`${id}: сервер вернул документ с чужим путём — файл НЕ записан.`);
      }
      lines.push(
        JSON.stringify({
          path: rel,
          fields: d.fields || {},
          createTime: d.createTime,
          updateTime: d.updateTime,
        }),
      );
    }
    got[id] = docs.length;
  }

  const plaintext = Buffer.from(lines.length ? `${lines.join('\n')}\n` : '', 'utf8');
  const manifest = {
    format: FORMAT,
    version: FORMAT_VERSION,
    project: PROJECT,
    database: '(default)',
    read_time: readTime,
    created_at: new Date().toISOString(),
    tool: 'tool/backup_firestore.js',
    total_documents: lines.length,
    collections: got,
    plaintext_sha256: sha256(plaintext),
    plaintext_bytes: plaintext.length,
    not_included: NOT_INCLUDED,
  };
  const sealed = sealBackup(plaintext, key, manifest);

  const stamp = readTime.replace(/\.\d+Z$/, 'Z').replace(/:/g, '-');
  const outPath = path.join(path.resolve(outDir), `${PROJECT}_${stamp}${BACKUP_EXT}`);
  const partPath = `${outPath}.part`;
  if (fs.existsSync(outPath)) throw new Failure(`${outPath} уже есть — не перезаписываю.`);
  // .part и переименование: оборванная запись (диск полон, флешку
  // выдернули) не оставляет под именем копии половину файла. Недописанный
  // .part убирается сразу, чтобы в папке копий не копился шифрованный мусор
  // (следующий запуск ему не мешает: у него другой момент снимка в имени).
  // .part, оставшийся после выключения питания, скрипт не трогает — его
  // удаляют руками.
  const fd = fs.openSync(partPath, 'wx', 0o600);
  try {
    try {
      fs.writeSync(fd, sealed);
      fs.fsyncSync(fd);
    } finally {
      fs.closeSync(fd);
    }
    fs.renameSync(partPath, outPath);
  } catch (e) {
    fs.rmSync(partPath, { force: true });
    throw new Failure(`копия не записана на диск (${e.code || e.message}); файла нет.`);
  }

  // «Копия есть» — только про файл, который прочитан с диска и расшифрован.
  //
  // Сбой этой проверки — СБОЙ (код 1, файла копии нет), а не остановка.
  // Первая версия звала openBackup без обёртки: его Refusal давал код 2
  // («остановка до чтения документов») с текстом восстановления «Ничего не
  // восстановлено», а непроверенный, возможно битый файл оставался под
  // именем готовой копии. Теперь он удаляется: копии, которой нельзя верить,
  // под именем копии быть не должно.
  try {
    const check = openBackup(fs.readFileSync(outPath), key);
    if (check.header.plaintext_sha256 !== manifest.plaintext_sha256) {
      throw new Error('SHA-256 перечитанного файла не совпал с записанным');
    }
  } catch (e) {
    let gone = true;
    try {
      fs.rmSync(outPath, { force: true });
    } catch (_) {
      gone = false;
    }
    // Тексты openBackup написаны для восстановления («ничего не
    // восстановлено») — здесь они сбили бы с толку, поэтому причина своя.
    const why =
      e instanceof Refusal
        ? 'файл не расшифровался или не сошёлся с манифестом'
        : e.code || e.message;
    throw new Failure(
      `записанный файл не прошёл проверку перечитыванием с диска (${why}). Копии НЕТ: ` +
        (gone
          ? 'файл удалён. '
          : `удалить файл ${outPath} не удалось — удалите его сами, ему верить нельзя. `) +
        'Проверьте диск и запустите копию ещё раз.',
    );
  }
  console.log(
    `\nЗаписано: ${outPath}\n` +
      `  размер ${sealed.length} байт, документов ${lines.length}, прочитано ≈ ${budget.spent} ` +
      `чтений (предел ${maxReads})\n` +
      `  ключ id ${keyId(key)}; SHA-256 содержимого ${manifest.plaintext_sha256}\n` +
      '  проверено: файл перечитан с диска и расшифрован, SHA-256 и число документов совпали.\n' +
      'Унесите копию с этого ПК (внешний диск, облако владельца) — отдельно от ключа.',
  );
  printNotIncluded();
  return 0;
}

module.exports = {
  REPO_ROOT,
  SPARK_DAILY_WRITES,
  QUOTA_RESET,
  NOT_INCLUDED,
  Refusal,
  Failure,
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
  keepNegativeZero,
  toRequestJson,
  makeClient,
  countCollection,
  sleep,
  table,
  TRANSIENT_HTTP,
};

if (require.main === module) runMain(main);
