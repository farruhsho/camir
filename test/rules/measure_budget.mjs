// Замер запаса до предела в 1000 выражений на денежных путях правил.
//
// ЗАЧЕМ. Правила Firestore вычисляют не больше 1000 выражений на документ
// запроса, и самые длинные пути — оплата приёма, возврат по счёту, погашение
// счёта — однажды уже упирались в этот предел: сотрудник со всеми правами
// получал отказ «Unable to evaluate the expression as the maximum of 1000
// expressions». Эмулятор показывает только «прошло / не прошло», поэтому
// запас меряется НАБИВКОЙ: в оператор allow, который пропускает документ,
// перед условием вставляется N условий `1 == 1` сбалансированным деревом
// `&&`, и ищется наибольшее N, при котором пакет ещё проходит. Это та же
// единица, что в docs/finance/PLAN.md §2.10 («единица — условие `1 == 1` в
// балансном дереве `&&`»); раньше замер делали руками, и цифры в документах
// нельзя было ни повторить, ни перепроверить после правки.
//
// Фикстуры — самый дорогой документ клиники (как действующие клиники в
// проде): старый список модулей без modules_v, срок оплаты, флаг активности
// — ровно gt-v1paid из rules.test.js. Вариант клиники (VARIANTS) добавляет к
// нему поля, которые меняют путь: модуль «Несколько услуг в посещении»
// (lab_reception) для посещений из строк, флаги кассы фазы 1 «Ибн Сина»
// (cash_override_allowed, register_priced_when_cash_closed), модуль
// «Лабораторный процесс» (lab_workflow, фаза 2) для утверждения норм и
// результата по версии. Без варианта — документ ровно как в замере фазы 0,
// чтобы цифры можно было сравнить.
//
// Запуск (нужен JDK в PATH, см. .claude/skills/cadmir-way/references/checks.md):
//   cd test/rules
//   npx firebase emulators:exec --only firestore --project cadmir-rules-test \
//     "node measure_budget.mjs ../../firestore.rules"
// Можно передать несколько файлов правил — каждый будет измерен по очереди
// (так сравнивают «до» и «после» правки). Итог — таблица в stdout.
//
// В npm test НЕ входит: замер долгий (десятки перезагрузок правил), а
// проверку «пути проходят» и так делают тесты «Пределы правил» в
// rules.test.js.
//
// С фазы 5а здесь же пути staff («Сотрудники: …», вариант клиники
// 'staff'; порог ТЗ 4.8 — не ниже 20): MEASURE_ONLY='^Сотрудники: '. На
// правилах до 5а их якорей нет — «пути нет в этих правилах».
//
// С фазы 5б пути staff пишут пакет «профиль + запись журнала» (staffChange,
// staffCreate), и добавлены запись журнала (audit, с session_id и без),
// журнал доступа с session_id, запись документа клиники с журналом и
// настройки клиники: MEASURE_ONLY='^(Сотрудники|Журнал|Клиники|Настройки)'.
// Токен у всех путей — с auth_time = сейчас − 60 с (ТЗ 4.9, «Замер»).
//
// С фазы 5в — запись входа (login_events, исходы 'ok' и 'blocked'), своя
// ветка последнего входа, фото и факсимиле (staff_media: сам и супер,
// создание и правка), заведение с приглашением и телефоном, отметка «письмо
// ушло»: MEASURE_ONLY='^(Сотрудники|Журнал|Клиники|Настройки|Входы|Медиа)'.
//
// С фазы 5г (ТЗ 4.4, 4.9 «Замер») — СОСТОЯНИЯ, а не только пути:
//   MEASURE_SVA — метка сеансов sessions_valid_after во ВСЕХ профилях
//     (сейчас − 3600 с, вход токена — позже неё). По умолчанию — ЗАДАНА: после
//     первого «Завершить все сеансы» метка лежит в профиле навсегда, и это
//     худший реалистичный случай. MEASURE_SVA=0 — профили без метки (как до 5г).
//   MEASURE_MAXH — срок сеанса session_max_hours во ВСЕХ документах клиник
//     (например, 14 — ответ владельца на вопрос 1 для «Ибн Сина»). Не задан —
//     срока нет.
// Новые пути: «завершить все сеансы» администратором (супер, владелец), своя
// метка «выйти на всех устройствах», разблокировка со свежей меткой, срок
// сеанса клиники владельцем.
//
// С фазы 5д (ТЗ 4.5, 4.8, 4.9 «Замер») — ветка staff.manage (управляющий:
// коды, тяжёлый профиль, блокировка, своя разблокировка, роли, сеансы,
// заведение), роли сотрудника role_ids у супера, роли клиники (roles) и
// настройки клиники с обязательным журналом (супер, владелец, держатель
// settings.manage): MEASURE_ONLY='^(Сотрудники|Журнал|Клиники|Настройки|Роли)'.
//
// С фазы 5е (ТЗ 4.6, 4.8, 4.9 «Замер») — узкая ветка временных прав staff
// (супер: 5 кодов, явный analyses.approve, тяжёлый профиль; управляющий:
// 2 кода, +1 к четырём на тяжёлом профиле, отзыв чужого; владелец — в чужой
// клинике) и СОСТОЯНИЕ:
//   MEASURE_TEMP=1 — «все права пути временные»: у каждого сотрудника
//     денежных и лабораторных путей (uid gt_*) постоянный список прав пуст,
//     а те же коды лежат в карте temp_until со сроком через 7 дней (третья
//     ветка permAs, explicitWorkingAs, tempNow). Без переменной — карт нет
//     («полей нет»).
//
// С фазы 5ж (ТЗ 4.7, 4.9 «Замер») — ЧТЕНИЕ медданных: владелец платформы
// читает карту и список карт чужой клиники по разрешению (gt-med:
// clinic_settings.platform_medical_read_until), журнал клиники без
// разрешения запросом с module in (gt-nomed) и с разрешением без фильтра;
// Ресепшен — свою карту и свой журнал (путь сотрудника: sameClinic()
// отвечает раньше ветки владельца). Запись разрешения супером — правкой и
// созданием документа настроек: MEASURE_ONLY='^(Медданные|Настройки)'.
// Ревью 5ж: закрытие разрешения супером — у оплаченной клиники (ветка
// разрешения, medGrantOk) и при истёкшей оплате (gt-medunpaid, та же ветка,
// medCloseOk);
// чтение владельца теперь смотрит и активность клиники (platformMedRead).

import { readFileSync } from 'node:fs';
import { initializeTestEnvironment } from '@firebase/rules-unit-testing';
import {
  doc,
  setDoc,
  updateDoc,
  serverTimestamp,
  Timestamp,
  writeBatch,
  setLogLevel,
  arrayUnion,
  collection,
  getDocs,
  getDoc,
  query,
  where,
  orderBy,
  limit,
} from 'firebase/firestore';

setLogLevel('silent');

const PROJECT = 'cadmir-rules-test';
const C = 'gt-v1paid';
const DAY_MS = 864e5;
const tsIn = (days) => Timestamp.fromDate(new Date(Date.now() + days * DAY_MS));
const dayKey = (offsetDays = 0) => {
  const d = new Date();
  d.setUTCDate(d.getUTCDate() + offsetDays);
  return d.toISOString().slice(0, 10);
};

// Наборы прав — как в rules.test.js (а те — из role_catalog.dart).
const ROLE_RECEPTION = [
  'patients.read', 'patients.create', 'patients.update', 'visits.create',
  'visits.read', 'visits.update', 'inventory.read', 'inventory.manage',
  'inventory.write_off', 'analyses.read', 'analyses.write', 'fibroscan.read',
  'fibroscan.write', 'payments.read', 'payments.create', 'payments.refund',
  'payments.discount', 'services.read', 'services.manage', 'audit.read',
  'followup.view', 'orders.read', 'orders.write', 'encounters.read',
  'reports.view', 'attachments.read', 'attachments.write', 'catalog.manage',
  'kkm.manage',
];
const ROLE_ADMINISTRATOR = [
  'patients.read', 'patients.create', 'patients.update', 'visits.create',
  'visits.read', 'visits.update', 'services.read', 'orders.read',
  'orders.write', 'attachments.read', 'attachments.write', 'payments.read',
  'payments.create', 'payments.refund', 'payments.discount', 'cash.override',
  'kkm.manage', 'reports.view',
];
const V1_MODULES = [
  'dashboard', 'reception', 'patients', 'analyses', 'fibroscan', 'inventory',
  'payments', 'audit', 'catalog',
];
// «Заведующий лабораторией» (фаза 2 «Ибн Сина») — как ROLE_LAB_HEAD в
// rules.test.js; фаза 3 добавила явные analyses.verify / analyses.approve.
const ROLE_LAB_HEAD = [
  'analyses.read', 'analyses.write', 'patients.read', 'visits.read',
  'catalog.manage', 'lab.refs.approve', 'inventory.read', 'inventory.write_off',
  'analyses.verify', 'analyses.approve', 'orders.read', 'orders.write',
];
// Год и время взятия для путей фазы 3 (номер исследования, бланк).
const YEAR = new Date().getUTCFullYear();
// Лаборант — ровно roleLabTech из role_catalog.dart. Печать бланка
// «Цадмир» меряется им: у Ресепшена есть patients.create, и в правилах до
// фазы 3 его шаг счётчика бланков шёл веткой регистратуры — замер мерил бы
// не тот оператор.
const ROLE_LAB_TECH = [
  'analyses.read', 'analyses.write', 'patients.read', 'visits.read',
  'inventory.read', 'inventory.write_off', 'orders.read', 'orders.write',
  'attachments.read', 'attachments.write',
];
// Кассир — ровно roleCashier из role_catalog.dart (фаза 4б): возврат строки
// посещения делает он, а orders.write у него нет — отмена назначений
// возвращённой строки идёт веткой возврата, а не веткой лаборатории.
const ROLE_CASHIER = [
  'payments.read', 'payments.create', 'payments.refund', 'services.read',
  'patients.read', 'visits.read', 'visits.update', 'orders.read', 'kkm.manage',
];
const COLLECTED = Timestamp.fromDate(new Date(Date.now() - 3600e3));

// Фаза 5а «Ибн Сина»: пути staff (ТЗ 4.8, 4.9 «Замер»). До 5а путей staff
// здесь не было, и их мерил скрипт сборщика правил из scratch — а scratch не
// хранилище: следующий перемер (5б) остался бы без инструмента и без
// возможности повторить цифры budget.md «Фаза 5а: перемер». Профили — те
// же, что в том скрипте: супер и владелец платформы в оплаченной клинике
// (gt-v1paid — её документ и есть «самый дорогой»), Ресепшен, «тяжёлый
// профиль» со ВСЕМИ кодами мастер-списка, супер и Ресепшен клиники с
// истёкшей оплатой (ветка «только просмотр»), Ресепшен другой клиники.
// Мастер-список читается из role_catalog.dart, как в rules.test.js: зашитый
// здесь список отстал бы от каталога молча.
const ALL_CODES = (() => {
  const src = readFileSync('../../lib/core/auth/role_catalog.dart', 'utf8')
    .replace(/\r\n/g, '\n');
  const at = src.indexOf('const List<String> kAssignablePermissions');
  const body = src.slice(at, src.indexOf('];', at));
  const codes = [...body.matchAll(/'([^']+)'/g)].map((m) => m[1]);
  if (at < 0 || codes.length < 30) throw new Error('мастер-список role_catalog.dart не разобран');
  return codes;
})();
const LATE = 'gt-late';
const OTHER = 'gt-other';
// Фаза 5ж: клиника с разрешением владельцу на медданные и клиника без
// документа настроек (разрешения нет).
const MED_ON = 'gt-med';
const MED_OFF = 'gt-nomed';
// Ревью 5ж: клиника с открытым разрешением и ИСТЁКШЕЙ оплатой («только
// просмотр») — супер закрывает разрешение узкой веткой закрытия.
const MED_UNPAID = 'gt-medunpaid';
// Фаза 5д: управляющий клиникой (PHASE5_TZ 3.5) — мастер-список без явных
// кодов утверждения и без cash.adjust/cash.override.
const MGR_CODES = ALL_CODES.filter((c) => !['lab.refs.approve', 'analyses.verify',
  'analyses.approve', 'cash.adjust', 'cash.override'].includes(c));
// Фаза 5е: временные коды тяжёлых профилей (5 и 4 ключа).
const TEMP4 = {
  'payments.create': tsIn(5), 'patients.create': tsIn(5), 'kkm.manage': tsIn(5),
  'services.manage': tsIn(5),
};
const TEMP5 = { ...TEMP4, 'cash.adjust': tsIn(5) };
const staffProfile = (clinic, role, permissions, extra = {}) => ({
  clinic_id: clinic, role, full_name: `${role} ${clinic}`, email: 'x@clinic.kg',
  permissions, is_superuser: role === 'Супер-админ', disabled: false,
  created_at: Timestamp.now(), created_by: 'seed', ...extra,
});
const STAFF_5A = {
  st_super: staffProfile(C, 'Супер-админ', [], { is_platform_admin: false }),
  // Второй супер той же клиники (решение владельца 07.12.2026: правка
  // ДРУГОГО супера идёт обеими половинами новых «или» ветки супера).
  st_super2: staffProfile(C, 'Супер-админ', [], { is_platform_admin: false }),
  st_owner: staffProfile(C, 'Супер-админ', ['clinics.manage'], { is_platform_admin: true }),
  st_rec: staffProfile(C, 'Ресепшен', ROLE_RECEPTION),
  st_heavy: staffProfile(C, 'Ресепшен', ALL_CODES),
  st_lateSuper: staffProfile(LATE, 'Супер-админ', [], { is_platform_admin: false }),
  st_lateRec: staffProfile(LATE, 'Ресепшен', ROLE_RECEPTION),
  st_otherRec: staffProfile(OTHER, 'Ресепшен', ROLE_RECEPTION),
  // Фаза 5б: заблокирован супером — цель разблокировки.
  st_blocked: staffProfile(C, 'Ресепшен', ROLE_RECEPTION, {
    disabled: true, disabled_kind: 'blocked', blocked_reason: 'проверка',
    blocked_at: Timestamp.now(), blocked_by: 'st_super', blocked_by_name: 'Супер-админ gt-v1paid',
    blocked_by_super: true,
  }),
  // Фаза 5в: врач с фото и факсимиле в staff_media — правка своей подписи
  // и фото поверх подписи супером.
  st_doc: staffProfile(C, 'Врач', ['patients.read', 'analyses.read']),
  // Фаза 5д: управляющий клиникой — мастер-список без явных кодов и cash.*
  // (с staff.manage и settings.manage, роль «Управляющий клиникой»); его
  // двойник в другой клинике — заводит там настройки; заблокированный
  // управляющим — цель «своей» разблокировки.
  st_mgr: staffProfile(C, 'Управляющий клиникой', MGR_CODES),
  st_mgrOther: staffProfile(OTHER, 'Управляющий клиникой', MGR_CODES),
  // Фаза 5е: тяжёлый профиль (все коды мастер-списка) с 5 временными и с 4
  // временными — цели узкой ветки временных прав.
  st_heavyT: staffProfile(C, 'Ресепшен', ALL_CODES, { temp_until: TEMP5 }),
  st_heavy4: staffProfile(C, 'Ресепшен', ALL_CODES, { temp_until: TEMP4 }),
  // Фаза 5ж: супер клиники без документа настроек — создаёт его вместе с
  // разрешением владельцу.
  st_superMedOff: staffProfile(MED_OFF, 'Супер-админ', [], { is_platform_admin: false }),
  st_superUnpaid: staffProfile(MED_UNPAID, 'Супер-админ', [], { is_platform_admin: false }),
  st_blkMgr: staffProfile(C, 'Кассир', ROLE_CASHIER, {
    disabled: true, disabled_kind: 'blocked', blocked_reason: 'проверка',
    blocked_at: Timestamp.now(), blocked_by: 'st_mgr', blocked_by_name: 'Управляющий клиникой gt-v1paid',
    blocked_by_super: false,
  }),
};
async function seedStaff(db) {
  await setDoc(doc(db, 'clinics', LATE), {
    name: 'Просрочена', active: true, modules: V1_MODULES, paid_until: tsIn(-10),
  });
  await setDoc(doc(db, 'clinics', OTHER), {
    name: 'Другая', active: true, modules: V1_MODULES, paid_until: tsIn(30),
  });
  for (const [u, d] of Object.entries(STAFF_5A)) await setDoc(doc(db, 'staff', u), d);
  // Фаза 5в: фото и факсимиле врача (правка — сам и супер).
  await setDoc(doc(db, 'staff_media', 'st_doc'), {
    clinic_id: C, photo_png: MEDIA_PNG, signature_png: MEDIA_PNG, updated_by: 'st_doc',
    updated_at: Timestamp.now(),
  });
  // Ревью 5д: зеркало исполнителя — путь «Сотрудники: зеркало …».
  await setDoc(doc(db, 'specialists', 'st_rec'), {
    clinic_id: C, full_name: STAFF_5A.st_rec.full_name, role: STAFF_5A.st_rec.role,
    disabled: false, updated_at: Timestamp.now(),
  });
  // Фаза 5д: роль клиники — путь «Роли: управляющий правит».
  await setDoc(doc(db, 'roles', `${C}__seed_role`), {
    clinic_id: C, key: 'seed_role', name: 'Роль', permissions: ROLE_CASHIER, base_role: 'Кассир',
    archived: false, change_id: 'seed', created_by: 'seed', created_at: Timestamp.now(),
  });
  // Фаза 5б: реквизиты клиники — путь «Настройки: супер правит реквизиты».
  await setDoc(doc(db, 'clinic_settings', C), {
    clinic_id: C, legal_name: 'ОсОО «Клиника»', inn: '01234567890123',
    phones: ['+996 555 000 000'], created_by: 'seed', created_at: Timestamp.now(),
    updated_by: 'seed', updated_at: Timestamp.now(),
  });
  // Фаза 5ж: медданные — карта и журнал своей клиники, клиники с
  // разрешением владельцу (gt-med, документ настроек тяжёлый: с логотипом)
  // и клиники без документа настроек (gt-nomed).
  for (const cid of [MED_ON, MED_OFF]) {
    await setDoc(doc(db, 'clinics', cid), {
      name: cid, active: true, modules: V1_MODULES, paid_until: tsIn(30),
    });
  }
  await setDoc(doc(db, 'clinics', MED_UNPAID), {
    name: MED_UNPAID, active: true, modules: V1_MODULES, paid_until: tsIn(-30),
  });
  await setDoc(doc(db, 'clinic_settings', MED_UNPAID), {
    clinic_id: MED_UNPAID, legal_name: 'ОсОО «Ибн Сина»', logo_png: 'A'.repeat(200000),
    platform_medical_read_until: tsIn(5), created_by: 'seed', created_at: Timestamp.now(),
    updated_by: 'seed', updated_at: Timestamp.now(),
  });
  await setDoc(doc(db, 'clinic_settings', MED_ON), {
    clinic_id: MED_ON, legal_name: 'ОсОО «Ибн Сина»', logo_png: 'A'.repeat(200000),
    platform_medical_read_until: tsIn(5), created_by: 'seed', created_at: Timestamp.now(),
    updated_by: 'seed', updated_at: Timestamp.now(),
  });
  for (const cid of [C, MED_ON, MED_OFF]) {
    await setDoc(doc(db, 'patients', `pat-${cid}`), {
      clinic_id: cid, full_name: 'Петров', mrn: '77', created_by: 'seed',
    });
    for (const m of ['staff', 'roles', 'clinics', 'clinic_settings', 'analyses', 'patients']) {
      await setDoc(doc(db, 'audit', `au-seed-${cid}-${m}`), {
        clinic_id: cid, module: m, entity: m, entity_id: 'e', action: 'update',
        created_by: 'seed', created_at: Timestamp.now(),
      });
    }
  }
}
const AUDIT_ALWAYS = ['staff', 'roles', 'clinics', 'clinic_settings'];
const staffStamp = (who) => ({ updated_by: who, updated_at: serverTimestamp() });
// Фаза 5в: картинка фото/подписи (base64, размер на цену не влияет — size()
// одно выражение) и запись входа ровно как у клиента.
const MEDIA_PNG = 'iVBORw0KGgo'.repeat(100);
const loginEvent = (uid, outcome) => ({
  uid, clinic_id: STAFF_5A[uid].clinic_id, auth_time: AUTH_TIME, at: serverTimestamp(), outcome,
  user_agent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0 Safari/537.36',
  build_id: '2026-12-08T10:00:00Z-abc1234', platform: 'web',
});

// Фаза 5б «Ибн Сина» (PHASE5_TZ 4.2): каждая запись ЧУЖОГО профиля и каждое
// создание — пакетом «профиль + запись журнала»: change_id профиля — id
// записи audit этого же пакета, «было/стало» ключей прав — пары {from, to}
// из профиля до записи. Пакет тот же, что пишет клиент 5б; на правилах до 5б
// он тоже проходит (журнал там не требуется, но и не мешает), поэтому один
// набор путей мерит и «до», и «после».
//
// Токен — с auth_time = сейчас − 60 с (ТЗ 4.9, «Замер»): session_id записи
// журнала сверяется с ним. Остальным путям клейм ничего не стоит.
const AUTH_TIME = Math.floor(Date.now() / 1000) - 60;
// Фаза 5г: состояние замера (см. заголовок файла).
const SVA_ON = process.env.MEASURE_SVA !== '0';
const SEED_MARK = AUTH_TIME - 3600;
const MAXH = process.env.MEASURE_MAXH ? Number(process.env.MEASURE_MAXH) : null;
// Фаза 5е: «все права пути временные» (см. заголовок файла).
const TEMP_ALL = process.env.MEASURE_TEMP === '1';
/** Профиль, как он лежит в базе замера (с меткой, если состояние её задаёт). */
const storedStaff = (id) => ({
  ...STAFF_5A[id], ...(SVA_ON ? { sessions_valid_after: SEED_MARK } : {}),
});
/** Свежая метка сеансов (5г): «сейчас» в целых секундах и автор. */
const freshMark = (who) => ({
  sessions_valid_after: Math.floor(Date.now() / 1000) - 1, sessions_valid_after_by: who,
});
const PAIR_KEYS = ['permissions', 'is_superuser', 'is_platform_admin', 'disabled', 'role_ids',
  'clinic_id', 'salary_percent', 'sessions_valid_after', 'disabled_kind'];
const pairsOf = (prev, data) => Object.fromEntries(PAIR_KEYS.filter((k) => k in data)
  .map((k) => [k, { from: prev?.[k] ?? null, to: data[k] }]));
const staffChange = (db, who, id, data, { reason, sessionId = false } = {}) => {
  const prev = storedStaff(id);
  const b = writeBatch(db);
  const au = `au-${id}-${who}`;
  b.update(doc(db, 'staff', id), { ...data, change_id: au });
  b.set(doc(db, 'audit', au), {
    clinic_id: data.clinic_id ?? prev.clinic_id, module: 'staff', entity: 'staff', entity_id: id,
    action: 'update', summary: 'Правка сотрудника', changes: pairsOf(prev, data),
    ...(reason ? { reason } : {}), created_by: who, created_by_name: STAFF_5A[who].full_name,
    created_at: serverTimestamp(), section: '/staff',
    ...(sessionId ? { session_id: `${who}__${AUTH_TIME}` } : {}),
  });
  return b.commit();
};
const staffCreate = (db, who, id, data) => {
  const b = writeBatch(db);
  const au = `au-${id}-${who}`;
  b.set(doc(db, 'staff', id), { ...data, change_id: au });
  b.set(doc(db, 'audit', au), {
    clinic_id: data.clinic_id, module: 'staff', entity: 'staff', entity_id: id,
    action: 'create', summary: 'Новый сотрудник', changes: pairsOf({}, data),
    created_by: who, created_by_name: STAFF_5A[who].full_name, created_at: serverTimestamp(),
    section: '/staff',
  });
  return b.commit();
};
// Блокировка (5б): вид, причина, кто и когда — пишутся вместе с disabled.
const blockOf = (who, kind = 'blocked') => ({
  disabled: true, disabled_kind: kind, blocked_reason: 'нарушение порядка работы',
  blocked_at: serverTimestamp(), blocked_by: who, blocked_by_name: STAFF_5A[who].full_name,
  blocked_by_super: STAFF_5A[who].is_superuser === true,
});
// Запись клиники владельцем (5б, ТЗ 3.4): ключи состава, оплаты, активности и
// флагов кассы — с записью журнала клиники в том же пакете.
const clinicChange = (db, who, cid, data) => {
  const b = writeBatch(db);
  const au = `au-clinic-${cid}-${who}`;
  b.update(doc(db, 'clinics', cid), { ...data, change_id: au });
  b.set(doc(db, 'audit', au), {
    clinic_id: cid, module: 'clinics', entity: 'clinic', entity_id: cid, action: 'update',
    summary: 'Правка клиники', created_by: who, created_by_name: STAFF_5A[who].full_name,
    created_at: serverTimestamp(), section: '/clinics',
  });
  return b.commit();
};

// Фаза 5е (ТЗ 4.6): карта временных прав — целиком, пакетом с журналом,
// пара «было/стало» карты (как писатель клиента).
const staffTemp = (db, who, id, map) => {
  const prev = storedStaff(id);
  const b = writeBatch(db);
  const au = `au-temp-${id}-${who}`;
  b.update(doc(db, 'staff', id), { temp_until: map, change_id: au, ...staffStamp(who) });
  b.set(doc(db, 'audit', au), {
    clinic_id: prev.clinic_id, module: 'staff', entity: 'staff', entity_id: id, action: 'update',
    summary: 'Временные права', changes: { temp_until: { from: prev.temp_until ?? null, to: map } },
    created_by: who, created_by_name: STAFF_5A[who].full_name, created_at: serverTimestamp(),
    section: '/staff', session_id: `${who}__${AUTH_TIME}`,
  });
  return b.commit();
};
const withoutKey = (m, k) => Object.fromEntries(Object.entries(m).filter(([x]) => x !== k));

// Фаза 5д (ТЗ 3.4, 4.5): настройки клиники — с записью журнала настроек
// того же пакета (module 'clinic_settings'); роль клиники — с записью журнала
// ролей (module 'roles').
const settingsDoc = (who, cid) => ({
  clinic_id: cid, legal_name: 'ОсОО «Клиника»', inn: '01234567890123', address: 'Бишкек',
  phones: ['+996 555 000 000'], short_code: 'GT', created_by: who, created_at: serverTimestamp(),
  updated_by: who, updated_at: serverTimestamp(),
});
const settingsChange = (db, who, cid, data, create = false) => {
  const b = writeBatch(db);
  const au = `au-settings-${cid}-${who}`;
  if (create) b.set(doc(db, 'clinic_settings', cid), { ...data, change_id: au });
  else b.update(doc(db, 'clinic_settings', cid), { ...data, change_id: au });
  b.set(doc(db, 'audit', au), {
    clinic_id: cid, module: 'clinic_settings', entity: 'clinic_settings', entity_id: cid,
    action: create ? 'create' : 'update', summary: 'Реквизиты клиники',
    created_by: who, created_by_name: STAFF_5A[who].full_name, created_at: serverTimestamp(),
    section: '/clinic-settings', session_id: `${who}__${AUTH_TIME}`,
  });
  return b.commit();
};
const roleChange = (db, who, rid, data, create = false) => {
  const b = writeBatch(db);
  const au = `au-role-${rid}-${who}`;
  if (create) b.set(doc(db, 'roles', rid), { ...data, change_id: au });
  else b.update(doc(db, 'roles', rid), { ...data, change_id: au });
  b.set(doc(db, 'audit', au), {
    clinic_id: C, module: 'roles', entity: 'role', entity_id: rid,
    action: create ? 'create' : 'update', summary: 'Роль клиники',
    created_by: who, created_by_name: STAFF_5A[who].full_name, created_at: serverTimestamp(),
    section: '/staff/roles',
  });
  return b.commit();
};

const REG = `${C}__main`;
const SH = `${C}-sh`;
const inShift = { register_id: REG, shift_id: SH };

const visit = (over = {}) => ({
  clinic_id: C, mrn: '77', patient_name: 'Петров', status: 'awaiting_payment',
  day: dayKey(), queue_number: 3, created_by: 'gt_reg_v1paid',
  service_price: 1000, ...over,
});

// Строки посещения из нескольких услуг (фаза 1 «Ибн Сина», visits.items):
// n строк по 100 сом, цена — сумма. Платёж за такое посещение — одна строка
// чека на строку посещения.
const visitItems = (n) => Array.from({ length: n }, (_, i) => ({
  service_id: `svc-${i}`, name: `Анализ ${i + 1}`, price: 100, qty: 1,
  analysis_type_ids: [`at-${i}`],
}));
const itemsVisit = (n) => visit({
  items: visitItems(n), service_price: 100 * n,
  service_name: n === 1 ? 'Анализ 1' : `Анализ 1 +${n - 1}`,
});
const payLines = (n) => visitItems(n).map((it) => ({
  service_id: it.service_id, service: it.name, price: it.price, qty: it.qty,
  discount: 0,
}));

// Поля, которые вариант добавляет к документу клиники.
const VARIANTS = {
  base: {},
  // Фаза 5а: пути staff. Документ клиники — как base; профили и ещё две
  // клиники (просроченная, другая) заводит seedStaff.
  staff: {},
  // Модуль «Несколько услуг в посещении» в том же старом списке: правило
  // записи посещения со строками спрашивает его у клиники.
  items: { modules: [...V1_MODULES, 'lab_reception'] },
  // Флаг владельца «исключение без смены разрешено» задан явно.
  ovTrue: { cash_override_allowed: true },
  // Флаг «платная запись при закрытой кассе».
  pricedClosed: { register_priced_when_cash_closed: true },
  // «Лабораторный процесс» (фаза 2) в том же старом списке — самый дорогой
  // документ клиники; у «Ибн Сина» список версии 2, он дешевле.
  lab: { modules: [...V1_MODULES, 'lab_workflow'] },
  // Фаза 3: посещение из строк и назначения тем же пакетом — оба модуля.
  labItems: { modules: [...V1_MODULES, 'lab_reception', 'lab_workflow'] },
  // Фаза 4б: документ клиники ВЕРСИИ 2 (как у «Ибн Сина»: modules_v: 2,
  // список читается буквально) — те же модули явно, плюс «Долги» и
  // «Назначения». Самый дорогой документ (старый список) мерится рядом.
  labItemsV2: {
    modules_v: 2,
    modules: [...V1_MODULES, 'debts', 'orders', 'lab_reception', 'lab_workflow'],
  },
};

// Шаблон бланка и его утверждённая версия (фаза 2) — без единиц и норм.
const labType = () => ({
  clinic_id: C, name: 'Коагулограмма', result_type: 'panel', options: [],
  active: true, code: 'COAG', components: [{ code: 'PT', name: 'Протромбиновое время' }],
});
const labVersion = (typeId, n, uid) => ({
  clinic_id: C, analysis_type_id: typeId, version: n,
  snapshot: { name: 'Коагулограмма', result_type: 'panel' },
  ref_source: 'Инструкция к набору реагентов, лот 0001',
  ref_source_kind: 'reagent_insert', change_note: '', approved_by: uid,
  approved_by_name: 'Заведующий лабораторией', approved_at: serverTimestamp(),
});
// Шаблон бланка в самом тяжёлом для правил виде: все поля шаблона у
// предела (20 разделов по 100 знаков, 4 подписи, 12 ключей шапки,
// 80 показателей) — так правило templateFieldsOk проверяет всё сразу.
const fullTemplate = () => ({
  ...labType(), code: 'X'.repeat(20), paper_title: 'X'.repeat(200),
  material: 'X'.repeat(100), sections: Array(20).fill('X'.repeat(100)),
  header_fields: Array(12).fill('material'), signers: Array(4).fill('X'.repeat(60)),
  components: Array.from({ length: 80 }, (_, i) => ({
    code: `C${i}`, name: `Показатель ${i}`, section: 'X'.repeat(100), order: i,
    value_type: 'number',
  })),
});
const labResult = (over = {}) => ({
  clinic_id: C, patient_id: 'pat-m', patient_name: 'Петров',
  analysis_type_name: 'Коагулограмма', result: '', date: dayKey(),
  created_by: 'gt_rec_v1paid', created_at: serverTimestamp(), ...over,
});

// Результат лаборатории (фаза 3) по назначению ord-col-m — в статусе status.
const labRes = (status, over = {}) => ({
  clinic_id: C, patient_id: 'pat-m', patient_name: 'Петров',
  analysis_type_name: 'Коагулограмма', analysis_type_id: 'at-m', template_version: 1,
  date: dayKey(), results: [{ code: 'PT', value: 12 }], status,
  order_id: 'ord-col-m', visit_id: 'vis-paid-m', study_no: 7, study_year: YEAR,
  collected_at: COLLECTED, created_by: 'gt_rec_v1paid', created_at: Timestamp.now(),
  ...over,
});
// Запись о выдаче бланка лаборатории №n (фаза 3) по утверждённому an-appr-m.
const issueDoc = (n) => ({
  clinic_id: C, number: `${YEAR}-${String(n).padStart(6, '0')}`, seq: n, year: YEAR,
  kind: 'issue', analysis_id: 'an-appr-m', patient_id: 'pat-m', revision: 1,
  format: 'pdf', layout_version: 1,
  snapshot: { patient: { name: 'Петров' }, values: [{ code: 'PT', value: 12 }] },
  issued_by: 'gt_rec_v1paid', issued_by_name: 'Ресепшен', issued_at: serverTimestamp(),
});
// Посещение из n строк и его назначения ОДНИМ пакетом (фаза 3, P1).
const visitWithOrders = (n, vid) => (db) => {
  const b = writeBatch(db);
  b.set(doc(db, 'visits', vid), {
    ...itemsVisit(n), patient_id: 'pat-o', queue_number: 21, register_id: REG,
    created_at: serverTimestamp(),
  });
  for (let i = 0; i < n; i++) {
    b.set(doc(db, 'orders', `${vid}-o${i}`), {
      clinic_id: C, status: 'ordered', patient_id: 'pat-o', patient_name: 'Петров',
      visit_id: vid, analysis_type_id: `at-${i}`, analysis_type_name: `Анализ ${i + 1}`,
      service_id: `svc-${i}`, kind: 'analysis', day: dayKey(),
      created_by: 'gt_rec_v1paid', created_at: serverTimestamp(),
    });
  }
  return b.commit();
};

async function seed(db, variant = 'base') {
  await setDoc(doc(db, 'clinics', C), {
    name: 'Старый список, оплачена', active: true, modules: V1_MODULES,
    paid_until: tsIn(30), ...VARIANTS[variant],
  });
  // full_name — пути фазы 3 сверяют подписи (исполнитель, взял материал,
  // выдал бланк) с профилем.
  await setDoc(doc(db, 'staff', 'gt_rec_v1paid'), {
    clinic_id: C, role: 'Ресепшен', permissions: ROLE_RECEPTION, full_name: 'Ресепшен',
  });
  await setDoc(doc(db, 'staff', 'gt_lab_v1paid'), {
    clinic_id: C, role: 'Лаборант', permissions: ROLE_LAB_TECH, full_name: 'Лаборант',
  });
  await setDoc(doc(db, 'staff', 'gt_adm_v1paid'), {
    clinic_id: C, role: 'Администратор', permissions: ROLE_ADMINISTRATOR,
  });
  // full_name — то же, что пишет версия: правила сверяют approved_by_name с
  // профилем (интеграция фазы 2).
  await setDoc(doc(db, 'staff', 'gt_head_v1paid'), {
    clinic_id: C, role: 'Заведующий лабораторией', permissions: ROLE_LAB_HEAD,
    full_name: 'Заведующий лабораторией',
  });
  // Черновик шаблона (утверждение v1) и вид с утверждённой v1 (результат).
  await setDoc(doc(db, 'analysis_types', 'at-d'), labType());
  await setDoc(doc(db, 'analysis_types', 'at-m'), {
    ...labType(), current_version: 1, current_version_id: 'at-m__v1',
  });
  await setDoc(doc(db, 'analysis_type_versions', 'at-m__v1'), {
    ...labVersion('at-m', 1, 'x'), approved_at: Timestamp.now(),
  });
  await setDoc(doc(db, 'cash_shifts', SH), {
    clinic_id: C, register_id: REG, day: dayKey(), opening_amount: 0,
    status: 'open', opened_by: 'x',
  });
  await setDoc(doc(db, 'cash_registers', REG), {
    clinic_id: C, name: 'Основная касса', open_shift_id: SH,
    last_counted: null, last_closed_shift_id: null,
  });
  await setDoc(doc(db, 'visits', 'vis-m'), visit());
  await setDoc(doc(db, 'visits', 'vis2-m'), visit());
  await setDoc(doc(db, 'visits', 'vis-i1-m'), itemsVisit(1));
  await setDoc(doc(db, 'visits', 'vis-i40-m'), itemsVisit(40));
  await setDoc(doc(db, 'invoices', 'inv-m'), {
    clinic_id: C, status: 'open', total: 900, items: [], day: dayKey(),
    created_by: 'x',
  });
  await setDoc(doc(db, 'invoices', 'inv2-m'), {
    clinic_id: C, status: 'paid', total: 3000, items: [], day: dayKey(),
    created_by: 'x', paid_amount: 3000, settle_payment_id: 'pay-inv2-m',
  });
  // Фаза 3: оплаченный приём, назначения, результаты в статусах процесса,
  // выдача бланка №1 (для дубликата) и настройки клиники («четыре глаза»
  // выключены — путь утверждения своего результата читает их).
  await setDoc(doc(db, 'visits', 'vis-paid-m'), visit({
    status: 'paid', payment_id: 'pay-paid-m', patient_id: 'pat-m',
  }));
  await setDoc(doc(db, 'payments', 'pay-paid-m'), {
    clinic_id: C, visit_id: 'vis-paid-m', status: 'paid', total: 1000,
  });
  const ord = (over = {}) => ({
    clinic_id: C, status: 'ordered', patient_id: 'pat-m', patient_name: 'Петров',
    kind: 'analysis', analysis_type_id: 'at-m', analysis_type_name: 'Коагулограмма',
    day: dayKey(), visit_id: 'vis-paid-m', ...over,
  });
  await setDoc(doc(db, 'orders', 'ord-m'), ord());
  await setDoc(doc(db, 'orders', 'ord-col-m'), ord({
    status: 'collected', study_no: 7, study_year: YEAR, collected_at: COLLECTED,
    collected_by: 'gt_rec_v1paid', collected_by_name: 'Ресепшен',
  }));
  const signed = (uid, name, k) => ({
    [`${k}_by`]: uid, [`${k}_by_name`]: name, [`${k}_at`]: Timestamp.now(),
  });
  await setDoc(doc(db, 'analyses', 'an-draft-m'), labRes('draft'));
  await setDoc(doc(db, 'analyses', 'an-done-m'), labRes('done',
    signed('gt_rec_v1paid', 'Ресепшен', 'performed')));
  await setDoc(doc(db, 'analyses', 'an-done-h-m'), labRes('done',
    signed('gt_head_v1paid', 'Заведующий лабораторией', 'performed')));
  await setDoc(doc(db, 'analyses', 'an-appr-m'), labRes('approved', {
    ...signed('gt_rec_v1paid', 'Ресепшен', 'performed'),
    ...signed('gt_head_v1paid', 'Заведующий лабораторией', 'verified'),
    ...signed('gt_head_v1paid', 'Заведующий лабораторией', 'approved'),
  }));
  await setDoc(doc(db, 'analyses', 'an-old-m'), labResult({ result: '40' }));
  await setDoc(doc(db, 'counters', `${C}__docs-${YEAR}`), { seq: 1 });
  await setDoc(doc(db, 'document_issues', `${C}__docs-${YEAR}__1`), {
    ...issueDoc(1), issued_at: Timestamp.now(),
  });
  await setDoc(doc(db, 'clinic_settings', C), {
    clinic_id: C, four_eyes: false, updated_by: 'x', updated_at: Timestamp.now(),
  });
  await setDoc(doc(db, 'payments', 'pay-inv2-m'), {
    clinic_id: C, patient_name: 'Петров', total: 3000, invoice_id: 'inv2-m',
    items: [{ service: 'Оплата долга', price: 3000, qty: 1 }],
    method: 'mixed', splits: { cash: 1000, card: 1500, transfer: 500 },
    status: 'paid', day: dayKey(), created_by: 'gt_rec_v1paid', ...inShift,
  });
  // Фаза 4а: утверждённый результат, на котором замок назначения (для
  // редакции), и заменённый результат с выданным бланком + утверждённая
  // редакция (для выдачи взамен).
  const approvedSigns = {
    ...signed('gt_rec_v1paid', 'Ресепшен', 'performed'),
    ...signed('gt_head_v1paid', 'Заведующий лабораторией', 'verified'),
    ...signed('gt_head_v1paid', 'Заведующий лабораторией', 'approved'),
  };
  await setDoc(doc(db, 'orders', 'ord-res-m'), ord({
    status: 'resulted', study_no: 8, study_year: YEAR, collected_at: COLLECTED,
    collected_by: 'gt_rec_v1paid', collected_by_name: 'Ресепшен', result_id: 'an-appr2-m',
  }));
  // value_editors — как пишет клиент фазы 3: редакция переносит их в свои
  // (ревью фазы 4а, revisionOf).
  await setDoc(doc(db, 'analyses', 'an-appr2-m'), labRes('approved', {
    order_id: 'ord-res-m', study_no: 8, voided: false, ...approvedSigns,
    value_editors: ['gt_rec_v1paid'],
  }));
  await setDoc(doc(db, 'orders', 'ord-res2-m'), ord({
    status: 'resulted', study_no: 9, study_year: YEAR, collected_at: COLLECTED,
    collected_by: 'gt_rec_v1paid', collected_by_name: 'Ресепшен', result_id: 'an-rev-m',
  }));
  await setDoc(doc(db, 'analyses', 'an-old-iss-m'), labRes('approved', {
    order_id: 'ord-res2-m', study_no: 9, ...approvedSigns, superseded_by_id: 'an-rev-m',
    superseded_at: Timestamp.now(), superseded_by: 'gt_rec_v1paid',
  }));
  // Ревью фазы 4а: выдачу взамен решает выданный предшественник.
  await setDoc(doc(db, 'analyses', 'an-rev-m'), labRes('approved', {
    order_id: 'ord-res2-m', study_no: 9, ...approvedSigns, supersedes_id: 'an-old-iss-m',
    revision: 2, correction_reason: 'Ошибка ввода значения',
    issued_ancestor_id: 'an-old-iss-m',
  }));
  // Ревью фазы 4а: выданный утверждённый погашен — результат заново по
  // назначению несёт его как выданного предшественника.
  await setDoc(doc(db, 'orders', 'ord-void-m'), ord({
    status: 'resulted', study_no: 10, study_year: YEAR, collected_at: COLLECTED,
    collected_by: 'gt_rec_v1paid', collected_by_name: 'Ресепшен', result_id: 'an-void-m',
  }));
  await setDoc(doc(db, 'analyses', 'an-void-m'), labRes('approved', {
    order_id: 'ord-void-m', study_no: 10, ...approvedSigns, voided: true,
    void_reason: 'Чужая пробирка', voided_by: 'gt_head_v1paid', voided_at: Timestamp.now(),
  }));
  await setDoc(doc(db, 'lab_issue_markers', 'an-void-m'), {
    clinic_id: C, analysis_id: 'an-void-m', issue_id: `${C}__docs-${YEAR}__901`,
    number: `${YEAR}-000901`, created_by: 'gt_rec_v1paid', created_at: Timestamp.now(),
  });
  // Интеграция фазы 4а: черновик редакции (гасит только держатель
  // analyses.approve).
  await setDoc(doc(db, 'analyses', 'an-revd-m'), labRes('draft', {
    order_id: 'ord-res2-m', study_no: 9, supersedes_id: 'an-x-m', revision: 2,
    correction_reason: 'Ошибка ввода значения',
  }));
  await setDoc(doc(db, 'lab_issue_markers', 'an-old-iss-m'), {
    clinic_id: C, analysis_id: 'an-old-iss-m', issue_id: `${C}__docs-${YEAR}__900`,
    number: `${YEAR}-000900`, created_by: 'gt_rec_v1paid', created_at: Timestamp.now(),
  });
  // Решение владельца D3: ВЫДАННЫЕ (маркер есть) утверждённый результат и
  // утверждённая редакция — гасятся только как «результат не этого
  // пациента». Свои назначения правило гашения не читает; маркеры — свои,
  // чтобы пути выдачи (issueLab, replaceLab) мерились на прежних фикстурах.
  await setDoc(doc(db, 'analyses', 'an-iss-m'), labRes('approved', {
    order_id: 'ord-iss-m', study_no: 11, ...approvedSigns, voided: false,
    value_editors: ['gt_rec_v1paid'],
  }));
  await setDoc(doc(db, 'analyses', 'an-revi-m'), labRes('approved', {
    order_id: 'ord-revi-m', study_no: 12, ...approvedSigns, voided: false,
    supersedes_id: 'an-x2-m', revision: 2, correction_reason: 'Ошибка ввода значения',
    issued_ancestor_id: 'an-x2-m', value_editors: ['gt_rec_v1paid', 'gt_head_v1paid'],
  }));
  for (const [aid, n] of [['an-iss-m', 911], ['an-revi-m', 912]]) {
    await setDoc(doc(db, 'lab_issue_markers', aid), {
      clinic_id: C, analysis_id: aid, issue_id: `${C}__docs-${YEAR}__${n}`,
      number: `${YEAR}-000${n}`, created_by: 'gt_rec_v1paid', created_at: Timestamp.now(),
    });
  }
  // Ревью D3: дубликат заменённого бланка проходит ряд редакций за его
  // результатом (reprintResultOk) — самый длинный ряд, который правило
  // пропускает: три редакции после результата бланка, конец действует.
  const chainId = (i) => `an-ch${i}-m`;
  for (let i = 0; i <= 3; i += 1) {
    await setDoc(doc(db, 'analyses', chainId(i)), labRes('approved', {
      order_id: 'ord-ch-m', study_no: 13, ...approvedSigns, voided: false,
      ...(i > 0 ? {
        supersedes_id: chainId(i - 1), revision: i + 1,
        correction_reason: 'Ошибка ввода значения', issued_ancestor_id: chainId(0),
      } : {}),
      ...(i < 3 ? {
        superseded_by_id: chainId(i + 1), superseded_at: Timestamp.now(),
        superseded_by: 'gt_rec_v1paid',
      } : {}),
    }));
  }
  await setDoc(doc(db, 'document_issues', `${C}__docs-${YEAR}__913`), {
    ...issueDoc(913), analysis_id: chainId(0), issued_at: Timestamp.now(),
  });
  // Окончательная интеграция D3 (ревью правил): САМЫЙ ТЯЖЁЛЫЙ разрешённый
  // вариант того же пути — дубликат №2 (лишнее exists прежнего дубликата в
  // dupInOrder) ряда из трёх редакций, у каждой из которых ключ void_kind без
  // гашения (рождены с ним до запрета ключа при создании): wrongPatientVoided
  // тогда вычисляет и вторую половину. Первая версия мерила только №1 ряда
  // без ключа (38) и называла его самым тяжёлым — этот вариант 30.
  const heavyId = (i) => `an-cx${i}-m`;
  for (let i = 0; i <= 3; i += 1) {
    await setDoc(doc(db, 'analyses', heavyId(i)), labRes('approved', {
      order_id: 'ord-cx-m', study_no: 14, ...approvedSigns, voided: false,
      void_kind: 'wrong_patient',
      ...(i > 0 ? {
        supersedes_id: heavyId(i - 1), revision: i + 1,
        correction_reason: 'Ошибка ввода значения', issued_ancestor_id: heavyId(0),
      } : {}),
      ...(i < 3 ? {
        superseded_by_id: heavyId(i + 1), superseded_at: Timestamp.now(),
        superseded_by: 'gt_rec_v1paid',
      } : {}),
    }));
  }
  await setDoc(doc(db, 'document_issues', `${C}__docs-${YEAR}__914`), {
    ...issueDoc(914), analysis_id: heavyId(0), issued_at: Timestamp.now(),
  });
  await setDoc(doc(db, 'document_issues', `${C}__docs-${YEAR}__914__dup1`), {
    clinic_id: C, number: `${YEAR}-000914`, kind: 'reprint',
    ref_issue_id: `${C}__docs-${YEAR}__914`, analysis_id: heavyId(0), patient_id: 'pat-m',
    format: 'pdf', layout_version: 1, issued_by: 'gt_rec_v1paid',
    issued_by_name: 'Ресепшен', issued_at: Timestamp.now(),
  });
  // Фаза 4б: кассир; оплаченный приём «Цадмир» со смешанным чеком на три
  // способа (возврат целиком); посещение из двух строк, оплаченное
  // смешанным чеком, и два назначения второй строки (возврат строки);
  // посещение из 10 строк «ждёт оплаты» (частичная оплата).
  await setDoc(doc(db, 'staff', 'gt_cash_v1paid'), {
    clinic_id: C, role: 'Кассир', permissions: ROLE_CASHIER, full_name: 'Кассир',
  });
  await setDoc(doc(db, 'visits', 'vis-whole-m'), visit({
    status: 'paid', payment_id: 'pay-whole-m', patient_id: 'pat-w',
  }));
  await setDoc(doc(db, 'payments', 'pay-whole-m'), {
    clinic_id: C, patient_id: 'pat-w', patient_name: 'Петров', mrn: '77',
    visit_id: 'vis-whole-m', items: [{ service: 'Приём', price: 1000, qty: 1 }],
    total: 1000, method: 'mixed', splits: { cash: 400, card: 300, transfer: 300 },
    cash_amount: 400, card_amount: 300, transfer_amount: 300, status: 'paid',
    day: dayKey(), created_by: 'gt_rec_v1paid', created_at: Timestamp.now(), ...inShift,
  });
  await setDoc(doc(db, 'visits', 'vis-lines-m'), {
    ...itemsVisit(2), patient_id: 'pat-l', status: 'paid', payment_id: 'pay-lines-m',
  });
  await setDoc(doc(db, 'payments', 'pay-lines-m'), {
    clinic_id: C, patient_id: 'pat-l', patient_name: 'Петров', mrn: '77',
    visit_id: 'vis-lines-m', items: payLines(2), total: 200, gross_total: 200,
    method: 'mixed', splits: { cash: 100, card: 100 },
    cash_amount: 100, card_amount: 100, transfer_amount: 0, status: 'paid',
    day: dayKey(), created_by: 'gt_rec_v1paid', created_at: Timestamp.now(), ...inShift,
  });
  for (const o of ['ord-line-a', 'ord-line-b']) {
    await setDoc(doc(db, 'orders', o), ord({
      visit_id: 'vis-lines-m', patient_id: 'pat-l', service_id: 'svc-1',
    }));
  }
  await setDoc(doc(db, 'visits', 'vis-part-m'), { ...itemsVisit(10), patient_id: 'pat-p' });
  // Перепроверка фазы 4б: остаток частичной оплаты — долг на карту, и карта
  // приёма обязана быть документом patients ЭТОЙ клиники (partialCovers).
  // Без документа карты путь отказывает целиком, и замер писал бы «без
  // набивки отказ» вместо запаса.
  await setDoc(doc(db, 'patients', 'pat-p'), {
    clinic_id: C, full_name: 'Петров', mrn: '77', created_by: 'x',
  });
  if (variant === 'staff') await seedStaff(db);
}

// Правила фазы 4а и дальше: выдача бланка пишет ещё и маркер результата
// (lab_issue_markers, Q3). Ставится на каждый файл правил перед замером —
// пакет такой, какой шлёт клиент той же версии.
let PHASE4 = false;
const markerOf = (anId, n) => ({
  clinic_id: C, analysis_id: anId, issue_id: `${C}__docs-${YEAR}__${n}`,
  number: `${YEAR}-${String(n).padStart(6, '0')}`, created_by: 'gt_rec_v1paid',
  created_at: serverTimestamp(),
});

// Оплата посещения из n строк: платёж с одной строкой чека на строку
// посещения (как пишет клиент) + приём awaiting_payment → paid.
const payItemsVisit = (n, vid) => (db) => {
  const b = writeBatch(db);
  b.set(doc(db, 'payments', `pay-${vid}`), {
    clinic_id: C, patient_name: 'Петров', mrn: '77', visit_id: vid,
    items: payLines(n), total: 100 * n, gross_total: 100 * n,
    method: 'mixed', splits: { cash: 50 * n, card: 50 * n },
    cash_amount: 50 * n, card_amount: 50 * n, transfer_amount: 0,
    status: 'paid', day: dayKey(-1), created_by: 'gt_rec_v1paid',
    created_at: serverTimestamp(), ...inShift,
  });
  b.update(doc(db, 'visits', vid), { status: 'paid', payment_id: `pay-${vid}` });
  return b.commit();
};

// Пути — ровно пакеты тестов «Пределы правил» из rules.test.js. Каждый путь
// — [uid, функция пакета]: запрос делает сотрудник роли из каталога.
// Редакция «Готово» с комментарием (+ поля сверх, например шапка).
function reviseLabDoneWith(db, extra) {
    const b = writeBatch(db);
    b.set(doc(db, 'analyses', 'an-rev2-m'), {
      ...labRes('done', { order_id: 'ord-res-m', study_no: 8 }), voided: false,
      value_editors: ['gt_rec_v1paid'], created_at: serverTimestamp(),
      performed_by: 'gt_rec_v1paid', performed_by_name: 'Ресепшен',
      performed_at: serverTimestamp(),
      lab_comment: 'Гемолиз, повторный забор не нужен',
      lab_comment_by: 'gt_rec_v1paid', lab_comment_at: serverTimestamp(),
      supersedes_id: 'an-appr2-m', revision: 2,
      correction_reason: 'Ошибка ввода значения',
      ...extra,
    });
    b.update(doc(db, 'analyses', 'an-appr2-m'), {
      superseded_by_id: 'an-rev2-m', superseded_at: serverTimestamp(),
      superseded_by: 'gt_rec_v1paid',
    });
    b.update(doc(db, 'orders', 'ord-res-m'), {
      result_id: 'an-rev2-m', updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
    });
    return b.commit();
}

const PATHS = {
  // Оплата приёма: платёж (права, модуль, скидка, замок кассы, смена,
  // ссылка на приём) + приём (маршрут, права, модуль, платёж через
  // getAfter). День −1 — самый длинный вариант сверки дня со сменой.
  visitPayment: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-vis-m'), {
      clinic_id: C, patient_name: 'Петров', mrn: '77', visit_id: 'vis-m',
      items: [{ service: 'Приём', price: 1000, qty: 1 }],
      total: 900, gross_total: 1000, discount_reason: 'пенсионеру',
      method: 'mixed', splits: { cash: 400, card: 500 },
      cash_amount: 400, card_amount: 500, transfer_amount: 0,
      status: 'paid', day: dayKey(-1), created_by: 'gt_rec_v1paid',
      created_at: serverTimestamp(), ...inShift,
    });
    b.update(doc(db, 'visits', 'vis-m'), { status: 'paid', payment_id: 'pay-vis-m' });
    return b.commit();
  },
  // Возврат по счёту: возврат + платёж + счёт с переоткрытием, смешанный
  // чек, день на границе суток.
  refundByInvoice: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payment_refunds', 'rf-inv2-m'), {
      clinic_id: C, payment_id: 'pay-inv2-m', invoice_id: 'inv2-m', amount: 600,
      cash_amount: 300, card_amount: 200, transfer_amount: 100,
      reason: 'Часть курса не оказана', refund_day: dayKey(-1),
      created_by: 'gt_rec_v1paid', created_at: serverTimestamp(), ...inShift,
    });
    b.update(doc(db, 'payments', 'pay-inv2-m'), {
      refunded_amount: 600, last_refund_id: 'rf-inv2-m',
      refunded_cash: 300, refunded_card: 200, refunded_transfer: 100,
      refunded_by: 'gt_rec_v1paid', refunded_at: serverTimestamp(),
      updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
    });
    b.update(doc(db, 'invoices', 'inv2-m'), {
      paid_amount: 2400, last_refund_id: 'rf-inv2-m',
      status: 'open', settle_payment_id: null,
    });
    return b.commit();
  },
  // Оплата посещения из 1 и из 40 строк (фаза 1 «Ибн Сина»).
  visitPayItems1: payItemsVisit(1, 'vis-i1-m'),
  visitPayItems40: payItemsVisit(40, 'vis-i40-m'),
  // Самый тяжёлый платёж окна оплаты K5 (фаза 4б; замер верификатора
  // группы D, перенесён сюда при интеграции): 40 строк, у каждой скидка,
  // основание, три способа, день −1.
  visitPayK5: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-k5'), {
      clinic_id: C, patient_name: 'Петров', mrn: '77', visit_id: 'vis-i40-m',
      items: payLines(40).map((l) => ({ ...l, discount: 10 })), total: 3600,
      gross_total: 4000, discount_reason: 'пенсионеру',
      method: 'mixed', splits: { cash: 1200, card: 1200, transfer: 1200 },
      cash_amount: 1200, card_amount: 1200, transfer_amount: 1200,
      status: 'paid', day: dayKey(-1), created_by: 'gt_rec_v1paid',
      created_at: serverTimestamp(), ...inShift,
    });
    b.update(doc(db, 'visits', 'vis-i40-m'), { status: 'paid', payment_id: 'pay-k5' });
    return b.commit();
  },
  // Исключение «без смены»: самый длинный путь платежа из тестов «Пределы
  // правил» — скидка (право), исключение (право), смешанная разбивка на
  // три способа, ссылка на приём, день −3. Делает администратор
  // (cash.override). Флаг клиники cash_override_allowed проверяется в
  // самом конце overrideOk — здесь он и стоит выражений.
  visitPayOverride: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-vis2-m'), {
      clinic_id: C, patient_name: 'Петров', mrn: '77', visit_id: 'vis2-m',
      items: [{ service: 'Приём', price: 1000, qty: 1 }],
      total: 900, gross_total: 1000, discount_reason: 'пенсионеру',
      method: 'mixed', splits: { cash: 400, card: 300, transfer: 200 },
      cash_amount: 400, card_amount: 300, transfer_amount: 200,
      status: 'paid', day: dayKey(-3), created_by: 'gt_adm_v1paid',
      created_at: serverTimestamp(), register_id: REG,
      override_reason: 'Касса закрыта на пересчёт, пациент уходит',
    });
    b.update(doc(db, 'visits', 'vis2-m'), { status: 'paid', payment_id: 'pay-vis2-m' });
    return b.commit();
  },
  // Запись платного посещения при открытой кассе: старая форма (одна
  // услуга) и посещение из 40 строк.
  visitCreate: (db) => setDoc(doc(db, 'visits', 'vis-new-m'), visit({
    service_id: 'svc-x', service_name: 'Приём', service_price: 1500,
    queue_number: 11, register_id: REG, created_at: serverTimestamp(),
  })),
  visitCreateItems40: (db) => setDoc(doc(db, 'visits', 'vis-new40-m'), {
    ...itemsVisit(40), queue_number: 12, register_id: REG,
    created_at: serverTimestamp(),
  }),
  // Запись платного посещения исключением с причиной (администратор).
  visitCreateOverride: (db) => setDoc(doc(db, 'visits', 'vis-newov-m'), visit({
    service_id: 'svc-x', service_name: 'Приём', service_price: 1500,
    queue_number: 13, created_by: 'gt_adm_v1paid', created_at: serverTimestamp(),
    register_id: `${C}__none`,
    override_reason: 'Касса закрыта, пациент по записи',
  })),
  // Запись платного посещения при закрытой кассе по флагу клиники
  // register_priced_when_cash_closed (без исключения и без причины).
  visitCreatePricedClosed: (db) => setDoc(doc(db, 'visits', 'vis-newpc-m'), visit({
    service_id: 'svc-x', service_name: 'Приём', service_price: 1500,
    queue_number: 14, created_at: serverTimestamp(),
  })),
  // Возврат по счёту ИСКЛЮЧЕНИЕМ «без смены» (администратор, причина):
  // тот же пакет, что refundByInvoice, но документ возврата без shift_id.
  // Флаг клиники cash_override_allowed — в конце overrideOk. Добавлен при
  // интеграции фазы 1: проверка показала потерю запаса на этом пути, а в
  // таблице его не было.
  refundByInvoiceOverride: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payment_refunds', 'rf-inv2-m'), {
      clinic_id: C, payment_id: 'pay-inv2-m', invoice_id: 'inv2-m', amount: 600,
      cash_amount: 300, card_amount: 200, transfer_amount: 100,
      reason: 'Часть курса не оказана', refund_day: dayKey(-1),
      created_by: 'gt_adm_v1paid', created_at: serverTimestamp(),
      register_id: REG, override_reason: 'Касса закрыта на пересчёт, возврат срочный',
    });
    b.update(doc(db, 'payments', 'pay-inv2-m'), {
      refunded_amount: 600, last_refund_id: 'rf-inv2-m',
      refunded_cash: 300, refunded_card: 200, refunded_transfer: 100,
      refunded_by: 'gt_adm_v1paid', refunded_at: serverTimestamp(),
      updated_by: 'gt_adm_v1paid', updated_at: serverTimestamp(),
    });
    b.update(doc(db, 'invoices', 'inv2-m'), {
      paid_amount: 2400, last_refund_id: 'rf-inv2-m',
      status: 'open', settle_payment_id: null,
    });
    return b.commit();
  },
  // Погашение счёта ИСКЛЮЧЕНИЕМ «без смены» (администратор, причина).
  invoicePaydownOverride: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-inv-m'), {
      clinic_id: C, patient_name: 'Петров', invoice_id: 'inv-m',
      items: [{ service: 'Оплата долга', price: 900, qty: 1 }], total: 900,
      method: 'card', status: 'paid', day: dayKey(-1),
      created_by: 'gt_adm_v1paid', created_at: serverTimestamp(),
      register_id: REG, override_reason: 'Касса закрыта на пересчёт, пациент уходит',
    });
    b.update(doc(db, 'invoices', 'inv-m'), {
      paid_amount: 900, last_payment_id: 'pay-inv-m',
      status: 'paid', settle_payment_id: 'pay-inv-m',
      settled_by: 'gt_adm_v1paid', settled_at: serverTimestamp(),
    });
    return b.commit();
  },
  // Результат анализа старой формы («Цадмир»: без вида и версии).
  analysisCreate: (db) => setDoc(doc(db, 'analyses', 'an-m1'), labResult({ result: '40' })),
  // Результат по утверждённой версии норм (фаза 2): правило читает версию.
  analysisCreateVersion: (db) => setDoc(doc(db, 'analyses', 'an-m2'),
    labResult({ analysis_type_id: 'at-m', template_version: 1 })),
  // Шаблон бланка (фаза 2): создание и сохранение правки всех полей.
  templateCreate: (db) => setDoc(doc(db, 'analysis_types', 'at-new-m'), {
    ...fullTemplate(), created_by: 'gt_rec_v1paid', created_at: serverTimestamp(),
  }),
  templateSave: (db) => updateDoc(doc(db, 'analysis_types', 'at-d'), {
    ...fullTemplate(), updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
  }),
  // Утверждение норм (фаза 2): версия v1 + перевод вида одним пакетом.
  approveNorms: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'analysis_type_versions', 'at-d__v1'), labVersion('at-d', 1, 'gt_head_v1paid'));
    b.update(doc(db, 'analysis_types', 'at-d'), {
      current_version: 1, current_version_id: 'at-d__v1',
      updated_by: 'gt_head_v1paid', updated_at: serverTimestamp(),
    });
    return b.commit();
  },
  // ── Фаза 3 «Ибн Сина» ──
  // Регистрация: посещение из строк + назначения тем же пакетом.
  visitCreateOrders2: visitWithOrders(2, 'vis-ord2-m'),
  visitCreateOrders40: visitWithOrders(40, 'vis-ord40-m'),
  // Взятие материала: счётчик исследований + назначение с номером.
  labCollect: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'counters', `${C}__lab-${YEAR}`), { seq: 1, last_order_id: 'ord-m' });
    b.update(doc(db, 'orders', 'ord-m'), {
      status: 'collected', study_no: 1, study_year: YEAR, collected_by: 'gt_rec_v1paid',
      collected_by_name: 'Ресепшен', collected_at: serverTimestamp(),
    });
    return b.commit();
  },
  // «Цадмир»: материал взят прежним маршрутом (без номера).
  oldCollect: (db) => updateDoc(doc(db, 'orders', 'ord-m'), { status: 'collected' }),
  // Результат лаборатории: черновик по назначению; черновик → выполнен.
  // С фазы 4а (Q2) черновик тем же пакетом занимает замок назначения
  // result_id — ровно пакет клиента (planOrderStep, create). До фазы 4а
  // правила этот пакет тоже пропускали (result_id при «в работу» не
  // проверялся), так что «до» и «после» мерят один пакет.
  analysisCreateLab: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'analyses', 'an-new-m'), {
      ...labRes('draft'), voided: false, value_editors: ['gt_rec_v1paid'],
      created_at: serverTimestamp(),
    });
    b.update(doc(db, 'orders', 'ord-col-m'), {
      status: 'in_progress', result_id: 'an-new-m', clinic_id: C,
      updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
    });
    return b.commit();
  },
  // Фаза 4а (Q1): редакция утверждённого — новая редакция, пометка
  // «заменён» на утверждённом и замок назначения одним пакетом.
  reviseLab: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'analyses', 'an-rev2-m'), {
      ...labRes('draft', { order_id: 'ord-res-m', study_no: 8 }), voided: false,
      value_editors: ['gt_rec_v1paid'], created_at: serverTimestamp(),
      supersedes_id: 'an-appr2-m', revision: 2,
      correction_reason: 'Ошибка ввода значения',
    });
    b.update(doc(db, 'analyses', 'an-appr2-m'), {
      superseded_by_id: 'an-rev2-m', superseded_at: serverTimestamp(),
      superseded_by: 'gt_rec_v1paid',
    });
    b.update(doc(db, 'orders', 'ord-res-m'), {
      result_id: 'an-rev2-m', updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
    });
    return b.commit();
  },
  // Ревью фазы 4а: результат заново после погашенного ВЫДАННОГО — замок на
  // погашенном, правило читает его и его маркер (самый тяжёлый вариант
  // создания результата не редакцией).
  reenterLab: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'analyses', 'an-re-m'), {
      ...labRes('draft', { order_id: 'ord-void-m', study_no: 10 }), voided: false,
      value_editors: ['gt_rec_v1paid'], created_at: serverTimestamp(),
      issued_ancestor_id: 'an-void-m',
    });
    b.update(doc(db, 'orders', 'ord-void-m'), {
      result_id: 'an-re-m', updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
    });
    return b.commit();
  },
  // Интеграция фазы 4а: редакция сразу «Готово» с комментарием
  // лаборатории — самый тяжёлый документ редакции (подпись исполнителя и
  // подпись комментария). Первая версия правил фазы 4а отказывала ему по
  // пределу 1000 выражений; замер первой таблицы мерил только черновик.
  reviseLabDone: (db) => reviseLabDoneWith(db, {}),
  // Сверка 09.12.2026: редакция копирует шапку бланка (header) — самый
  // узкий путь лаборатории с полной шапкой из пяти полей (labHeaderOk).
  reviseLabDoneHeader: (db) => reviseLabDoneWith(db, {
    header: {
      referred_by: 'Терапевт Асанова А. А.', institution: 'ЦСМ № 3',
      registered_at: '05.12.2026', method: 'фотометрия',
      analyzer: 'Mindray BS-240',
    },
  }),
  // Интеграция фазы 4а: гашение черновика редакции (заведующий,
  // analyses.approve) и гашение записи «Цадмир» прежней формы — ветка
  // гашения получила различитель редакции.
  voidRevision: (db) => updateDoc(doc(db, 'analyses', 'an-revd-m'), {
    voided: true, void_reason: 'Редакция начата по ошибке', voided_by: 'gt_head_v1paid',
    voided_at: serverTimestamp(),
  }),
  voidOld: (db) => updateDoc(doc(db, 'analyses', 'an-old-m'), {
    voided: true, void_reason: 'Ошибочная запись', voided_by: 'gt_rec_v1paid',
    voided_at: serverTimestamp(),
  }),
  // Фаза 4а (Q4): выдача взамен — шаг счётчика, запись kind 'replacement'
  // со ссылкой на бланк заменённого (из его маркера) и маркер редакции.
  replaceLab: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'counters', `${C}__docs-${YEAR}`), { seq: 2 });
    b.set(doc(db, 'document_issues', `${C}__docs-${YEAR}__2`), {
      ...issueDoc(2), analysis_id: 'an-rev-m', kind: 'replacement', revision: 2,
      replaces_issue_id: `${C}__docs-${YEAR}__900`, replaces_number: `${YEAR}-000900`,
    });
    b.set(doc(db, 'lab_issue_markers', 'an-rev-m'), markerOf('an-rev-m', 2));
    return b.commit();
  },
  analysisDone: (db) => updateDoc(doc(db, 'analyses', 'an-draft-m'), {
    status: 'done', performed_by: 'gt_rec_v1paid', performed_by_name: 'Ресепшен',
    performed_at: serverTimestamp(), results: [{ code: 'PT', value: 13 }],
    value_editors: arrayUnion('gt_rec_v1paid'), updated_by: 'gt_rec_v1paid',
    updated_at: serverTimestamp(),
  }),
  // Правка значений черновика (ревью фазы 3: правящий попадает в
  // value_editors — «четыре глаза» против каждого, кто вносил).
  analysisDraftEdit: (db) => updateDoc(doc(db, 'analyses', 'an-draft-m'), {
    results: [{ code: 'PT', value: 14 }], value_editors: arrayUnion('gt_rec_v1paid'),
    updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
  }),
  // Проверка (done → verified) — замерил ревью фазы 3, в таблице не было.
  analysisVerify: (db) => updateDoc(doc(db, 'analyses', 'an-done-m'), {
    status: 'verified', verified_by: 'gt_head_v1paid',
    verified_by_name: 'Заведующий лабораторией', verified_at: serverTimestamp(),
  }),
  // Гашение утверждённого результата (исправление в фазе 3).
  voidApproved: (db) => updateDoc(doc(db, 'analyses', 'an-appr-m'), {
    voided: true, void_reason: 'Ошибка ввода', voided_by: 'gt_head_v1paid',
    voided_at: serverTimestamp(),
  }),
  // Решения владельца после 4а (D1): гашение утверждённой РЕДАКЦИИ, по
  // которой бланк не выдан (an-rev-m: маркера нет, пока его не создаст путь
  // replaceLab). Ветка та же, что у «Гашение утверждённого», но документ
  // тяжелее (supersedes_id, issued_ancestor_id, причина) — самый тяжёлый
  // вариант, который эта ветка пропускает. Отказ выданному (маркер есть)
  // замером не меряется — он и должен отказывать; что отказ — от условия,
  // а не от предела, показывает мутант M1 (docs/ibn_sina/budget.md).
  voidApprovedRevision: (db) => updateDoc(doc(db, 'analyses', 'an-rev-m'), {
    voided: true, void_reason: 'Ошибка ввода редакции', voided_by: 'gt_head_v1paid',
    voided_at: serverTimestamp(),
  }),
  // Решение владельца D3: гашение ВЫДАННОГО как «результат не этого
  // пациента» — категория тем же переходом (labVoidingOk), маркер есть, и
  // правило его не читает (категория — первой в «ИЛИ»). Утверждённый и
  // утверждённая редакция (тяжелее: supersedes_id, issued_ancestor_id,
  // причина). На правилах до D3 путь отказывает — «без набивки отказ».
  voidWrongPatient: (db) => updateDoc(doc(db, 'analyses', 'an-iss-m'), {
    voided: true, void_reason: 'Пробирка другого пациента', voided_by: 'gt_head_v1paid',
    voided_at: serverTimestamp(), void_kind: 'wrong_patient',
  }),
  voidWrongPatientRevision: (db) => updateDoc(doc(db, 'analyses', 'an-revi-m'), {
    voided: true, void_reason: 'Пробирка другого пациента', voided_by: 'gt_head_v1paid',
    voided_at: serverTimestamp(), void_kind: 'wrong_patient',
  }),
  // «Цадмир»: правка результата прежней формы.
  analysisUpdateOld: (db) => updateDoc(doc(db, 'analyses', 'an-old-m'), {
    result: '41', updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
  }),
  // «Проверить и утвердить» одним шагом (заведующий, чужой результат).
  approveCombined: (db) => updateDoc(doc(db, 'analyses', 'an-done-m'), {
    status: 'approved',
    verified_by: 'gt_head_v1paid', verified_by_name: 'Заведующий лабораторией',
    verified_at: serverTimestamp(),
    approved_by: 'gt_head_v1paid', approved_by_name: 'Заведующий лабораторией',
    approved_at: serverTimestamp(),
  }),
  // То же со СВОИМ результатом при four_eyes: false — читает настройки.
  approveOwn: (db) => updateDoc(doc(db, 'analyses', 'an-done-h-m'), {
    status: 'approved',
    verified_by: 'gt_head_v1paid', verified_by_name: 'Заведующий лабораторией',
    verified_at: serverTimestamp(),
    approved_by: 'gt_head_v1paid', approved_by_name: 'Заведующий лабораторией',
    approved_at: serverTimestamp(),
  }),
  // Выдача бланка №2: шаг счётчика бланков + запись о выдаче (+ маркер
  // результата с фазы 4а).
  issueLab: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'counters', `${C}__docs-${YEAR}`), { seq: 2 });
    b.set(doc(db, 'document_issues', `${C}__docs-${YEAR}__2`), issueDoc(2));
    if (PHASE4) b.set(doc(db, 'lab_issue_markers', 'an-appr-m'), markerOf('an-appr-m', 2));
    return b.commit();
  },
  // Дубликат бланка №1.
  reprintLab: (db) => setDoc(doc(db, 'document_issues', `${C}__docs-${YEAR}__1__dup1`), {
    clinic_id: C, number: `${YEAR}-000001`, kind: 'reprint',
    ref_issue_id: `${C}__docs-${YEAR}__1`, analysis_id: 'an-appr-m', patient_id: 'pat-m',
    format: 'pdf', layout_version: 1, issued_by: 'gt_rec_v1paid',
    issued_by_name: 'Ресепшен', issued_at: serverTimestamp(),
  }),
  // Ревью D3: дубликат бланка, результат которого заменён рядом из трёх
  // редакций (правило читает каждую — reprintChain1…3).
  // Самый тяжёлый вариант того же пути — см. фикстуру an-cx*-m выше.
  reprintChainLab2: (db) => setDoc(doc(db, 'document_issues', `${C}__docs-${YEAR}__914__dup2`), {
    clinic_id: C, number: `${YEAR}-000914`, kind: 'reprint',
    ref_issue_id: `${C}__docs-${YEAR}__914`, analysis_id: 'an-cx0-m', patient_id: 'pat-m',
    format: 'pdf', layout_version: 1, issued_by: 'gt_rec_v1paid',
    issued_by_name: 'Ресепшен', issued_at: serverTimestamp(),
  }),
  reprintChainLab: (db) => setDoc(doc(db, 'document_issues', `${C}__docs-${YEAR}__913__dup1`), {
    clinic_id: C, number: `${YEAR}-000913`, kind: 'reprint',
    ref_issue_id: `${C}__docs-${YEAR}__913`, analysis_id: 'an-ch0-m', patient_id: 'pat-m',
    format: 'pdf', layout_version: 1, issued_by: 'gt_rec_v1paid',
    issued_by_name: 'Ресепшен', issued_at: serverTimestamp(),
  }),
  // «Цадмир»: печать прежним путём — транзакция счётчика, затем add().
  oldPrintCounter: (db) => setDoc(doc(db, 'counters', `${C}__docs-${YEAR}`), { seq: 2 }),
  oldPrintIssue: (db) => setDoc(doc(db, 'document_issues', 'di-old-m'), {
    clinic_id: C, number: `${YEAR}-000002`, kind: 'analysis_result',
    entity: 'analysis', entity_id: 'an-old-m', patient_name: 'Петров',
    issued_by: 'gt_lab_v1paid', issued_at: serverTimestamp(),
  }),
  // Журнал доступа: открыл карту.
  accessLog: (db) => setDoc(doc(db, 'access_log', 'al-m'), {
    clinic_id: C, uid: 'gt_rec_v1paid', patient_id: 'pat-m', action: 'view',
    at: serverTimestamp(),
  }),
  // Погашение счёта: новый платёж по счёту + закрытие счёта.
  invoicePaydown: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-inv-m'), {
      clinic_id: C, patient_name: 'Петров', invoice_id: 'inv-m',
      items: [{ service: 'Оплата долга', price: 900, qty: 1 }], total: 900,
      method: 'card', status: 'paid', day: dayKey(-1),
      created_by: 'gt_rec_v1paid', created_at: serverTimestamp(), ...inShift,
    });
    b.update(doc(db, 'invoices', 'inv-m'), {
      paid_amount: 900, last_payment_id: 'pay-inv-m',
      status: 'paid', settle_payment_id: 'pay-inv-m',
      settled_by: 'gt_rec_v1paid', settled_at: serverTimestamp(),
    });
    return b.commit();
  },
  // ── Фаза 4б «Ибн Сина» ──
  // «Цадмир»: возврат платежа приёма ЦЕЛИКОМ — без строк и без счёта, чек
  // на три способа, день −1 (статус и день возврата на платеже). Так
  // «Цадмир» возвращает каждый день; до фазы 4б этот путь не мерили —
  // самым тяжёлым возвратом считали возврат по счёту.
  refundVisit: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payment_refunds', 'rf-whole-m'), {
      clinic_id: C, payment_id: 'pay-whole-m', amount: 1000,
      cash_amount: 400, card_amount: 300, transfer_amount: 300,
      reason: 'Пациент отказался от приёма', refund_day: dayKey(-1),
      created_by: 'gt_rec_v1paid', created_at: serverTimestamp(), ...inShift,
    });
    b.update(doc(db, 'payments', 'pay-whole-m'), {
      refunded_amount: 1000, last_refund_id: 'rf-whole-m', status: 'refunded',
      refund_day: dayKey(-1), refunded_cash: 400, refunded_card: 300,
      refunded_transfer: 300, refunded_by: 'gt_rec_v1paid', refunded_at: serverTimestamp(),
      updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
    });
    return b.commit();
  },
  // Возврат строки посещения (K1): документ возврата со строкой, правка
  // платежа и отмена ДВУХ назначений этой строки одним пакетом. Делает
  // кассир: orders.write у него нет, назначения отменяет ветка возврата.
  refundLines: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payment_refunds', 'rf-lines-m'), {
      clinic_id: C, payment_id: 'pay-lines-m', amount: 100,
      cash_amount: 50, card_amount: 50, transfer_amount: 0,
      items: [{ line_index: 1, service_id: 'svc-1', name: 'Анализ 2', qty: 1, amount: 100 }],
      reason: 'Анализ не нужен', refund_day: dayKey(-1),
      created_by: 'gt_cash_v1paid', created_at: serverTimestamp(), ...inShift,
    });
    b.update(doc(db, 'payments', 'pay-lines-m'), {
      refunded_amount: 100, last_refund_id: 'rf-lines-m', refunded_cash: 50,
      refunded_card: 50, refunded_transfer: 0, refunded_by: 'gt_cash_v1paid',
      refunded_at: serverTimestamp(), updated_by: 'gt_cash_v1paid',
      updated_at: serverTimestamp(),
    });
    for (const o of ['ord-line-a', 'ord-line-b']) {
      b.update(doc(db, 'orders', o), {
        status: 'cancelled', cancel_reason: 'Возврат оплаты: Анализ не нужен',
        cancel_refund_id: 'rf-lines-m', cancel_refund_line: 0,
        updated_by: 'gt_cash_v1paid', updated_at: serverTimestamp(),
      });
    }
    return b.commit();
  },
  // Частичная оплата посещения (K2): платёж 300 со скидкой и смешанной
  // разбивкой + счёт на остаток 700 + приём → paid со ссылкой на счёт.
  partialPay: (db) => {
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-part-m'), {
      clinic_id: C, patient_id: 'pat-p', patient_name: 'Петров', mrn: '77',
      visit_id: 'vis-part-m', items: payLines(3), total: 270, gross_total: 300,
      discount_reason: 'пенсионеру', method: 'mixed', splits: { cash: 100, card: 170 },
      cash_amount: 100, card_amount: 170, transfer_amount: 0, status: 'paid',
      day: dayKey(-1), created_by: 'gt_rec_v1paid', created_at: serverTimestamp(),
      ...inShift,
    });
    b.set(doc(db, 'invoices', 'inv-part-m'), {
      clinic_id: C, patient_id: 'pat-p', patient_name: 'Петров', mrn: '77',
      visit_id: 'vis-part-m', items: [{ service: 'Остаток за посещение', price: 700, qty: 1 }],
      total: 700, gross_total: 700, status: 'open', day: dayKey(-1), paid_amount: 0,
      created_by: 'gt_rec_v1paid', created_at: serverTimestamp(), ...inShift,
    });
    b.update(doc(db, 'visits', 'vis-part-m'), {
      status: 'paid', payment_id: 'pay-part-m', invoice_id: 'inv-part-m',
    });
    return b.commit();
  },
  // Фаза 5а «Ибн Сина»: пути staff — ровно записи клиента (StaffRepository,
  // ClinicsRepository.createClinicAdmin, setOwnSignature). С 5б запись
  // ЧУЖОГО профиля и создание — пакетом с записью журнала (staffChange,
  // staffCreate), отключение — с видом и причиной (blockOf).
  staffSuperRole: (db) => staffChange(db, 'st_super', 'st_rec', {
    role: 'Кассир', permissions: ROLE_CASHIER, is_superuser: false, ...staffStamp('st_super'),
  }),
  staffSuperHeavy: (db) => staffChange(db, 'st_super', 'st_heavy', {
    permissions: ALL_CODES.slice(1), ...staffStamp('st_super'),
  }),
  staffSuperPercent: (db) => staffChange(db, 'st_super', 'st_rec', {
    salary_percent: 12, ...staffStamp('st_super'),
  }),
  staffSuperDisable: (db) => staffChange(db, 'st_super', 'st_rec', {
    ...blockOf('st_super'), ...staffStamp('st_super'),
  }),
  staffSuperSelfName: (db) => staffChange(db, 'st_super', 'st_super', {
    full_name: 'Новое имя', ...staffStamp('st_super'),
  }),
  staffOwnerOther: (db) => staffChange(db, 'st_owner', 'st_otherRec', {
    role: 'Кассир', permissions: ROLE_CASHIER, is_superuser: false, ...staffStamp('st_owner'),
  }),
  staffOwnerSelf: (db) => staffChange(db, 'st_owner', 'st_owner', {
    full_name: 'Владелец', position: 'Владелец платформы', ...staffStamp('st_owner'),
  }),
  staffReadOnlyDisable: (db) => staffChange(db, 'st_lateSuper', 'st_lateRec', {
    ...blockOf('st_lateSuper'), ...staffStamp('st_lateSuper'),
  }),
  staffOwnSignatureRec: (db) => updateDoc(doc(db, 'staff', 'st_rec'), {
    signature_png: 'iVBORw0KGgo=', position: 'администратор', ...staffStamp('st_rec'),
  }),
  staffOwnSignatureSuper: (db) => updateDoc(doc(db, 'staff', 'st_super'), {
    signature_png: 'iVBORw0KGgo=', ...staffStamp('st_super'),
  }),
  // Решение владельца 07.12.2026: самый тяжёлый вариант ветки супера после
  // новых условий — правка ДРУГОГО супера (флаг и роль «Супер-админ» и после
  // записи, вычисляются обе половины каждого «или»); и повышение владельцем
  // (ровно updateRole на «Супер-админ»).
  staffSuperOtherSuper: (db) => staffChange(db, 'st_super', 'st_super2', {
    full_name: 'Супер №2', position: 'директор', ...staffStamp('st_super'),
  }),
  staffOwnerPromote: (db) => staffChange(db, 'st_owner', 'st_otherRec', {
    role: 'Супер-админ', permissions: [], is_superuser: true, ...staffStamp('st_owner'),
  }),
  staffSuperCreate: (db) => staffCreate(db, 'st_super', 'st_new1', {
    full_name: 'Новый', email: 'n@clinic.kg', role: 'Кассир', permissions: ROLE_CASHIER,
    is_superuser: false, disabled: false, clinic_id: C, created_at: serverTimestamp(),
    created_by: 'st_super',
  }),
  staffOwnerCreate: (db) => staffCreate(db, 'st_owner', 'st_new2', {
    full_name: 'Админ', email: 'a@other.kg', role: 'Супер-админ', is_superuser: true,
    disabled: false, clinic_id: OTHER, is_platform_admin: false, permissions: [],
    created_at: serverTimestamp(), created_by: 'st_owner',
  }),
  // Фаза 5б: новые пути. Разблокировка — с причиной в записи журнала;
  // перевод владельцем — журнал клиники, КУДА переводит; «всё разом» —
  // самая дорогая сверка пар (четыре ключа пар и блокировка одной записью,
  // тяжёлый профиль: список из всех кодов мастер-списка в обеих половинах
  // пары permissions).
  // С 5г — со свежей меткой сеансов (unblockMarkOk); на правилах до 5г метка
  // правкой не пишется вовсе, там путь — «без набивки отказ».
  staffSuperUnblock: (db) => staffChange(db, 'st_super', 'st_blocked', {
    disabled: false, ...freshMark('st_super'), ...staffStamp('st_super'),
  }, { reason: 'ошибочная блокировка' }),
  // Фаза 5г: «Завершить все сеансы» администратором; своя метка «выйти на
  // всех устройствах» (своя ветка, с журналом); срок сеанса клиники.
  staffSuperEndSessions: (db) => staffChange(db, 'st_super', 'st_rec', {
    ...freshMark('st_super'), ...staffStamp('st_super'),
  }),
  staffSuperEndSessionsHeavy: (db) => staffChange(db, 'st_super', 'st_heavy', {
    ...freshMark('st_super'), ...staffStamp('st_super'),
  }),
  staffOwnerEndSessions: (db) => staffChange(db, 'st_owner', 'st_otherRec', {
    ...freshMark('st_owner'), ...staffStamp('st_owner'),
  }),
  staffOwnEndSessions: (db) => staffChange(db, 'st_rec', 'st_rec', {
    ...freshMark('st_rec'), ...staffStamp('st_rec'),
  }, { sessionId: true }),
  clinicSessionHours: (db) => clinicChange(db, 'st_owner', OTHER, { session_max_hours: 14 }),
  staffOwnerTransfer: (db) => staffChange(db, 'st_owner', 'st_otherRec', {
    clinic_id: C, ...staffStamp('st_owner'),
  }),
  staffSuperAllPairs: (db) => staffChange(db, 'st_super', 'st_heavy', {
    permissions: ALL_CODES.slice(2), salary_percent: 15, role: 'Кассир',
    ...blockOf('st_super', 'deactivated'), ...staffStamp('st_super'),
  }),
  // Журнал (5б, ТЗ 4.2): запись logAudit — полный набор ключей писателя (без
  // session_id — старая вкладка; с ним — 5б) и журнал доступа с session_id.
  auditLog: (db) => setDoc(doc(db, 'audit', 'au-log-m'), {
    clinic_id: C, module: 'patients', entity: 'patient', entity_id: 'pat-m', action: 'update',
    summary: 'Правка карты пациента', changes: { phone: { from: '1', to: '2' } },
    created_by: 'gt_rec_v1paid', created_by_name: 'Ресепшен', created_at: serverTimestamp(),
  }),
  auditLogSession: (db) => setDoc(doc(db, 'audit', 'au-log-s'), {
    clinic_id: C, module: 'patients', entity: 'patient', entity_id: 'pat-m', action: 'update',
    summary: 'Правка карты пациента', changes: { phone: { from: '1', to: '2' } },
    reason: 'уточнение', created_by: 'gt_rec_v1paid', created_by_name: 'Ресепшен',
    created_at: serverTimestamp(), session_id: `gt_rec_v1paid__${AUTH_TIME}`,
    section: '/patients', user_agent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/131',
    build_id: '2026-12-08T10:00:00Z-abc1234',
  }),
  accessLogSession: (db) => setDoc(doc(db, 'access_log', 'al-s'), {
    clinic_id: C, uid: 'gt_rec_v1paid', patient_id: 'pat-m', action: 'view',
    at: serverTimestamp(), session_id: `gt_rec_v1paid__${AUTH_TIME}`,
  }),
  // Клиника (5б, ТЗ 3.4): владелец продлевает оплату и меняет состав модулей
  // — с журналом; переименование — ключ вне списка, журнал не нужен.
  clinicPaid: (db) => clinicChange(db, 'st_owner', OTHER, { paid_until: tsIn(60) }),
  clinicModules: (db) => clinicChange(db, 'st_owner', OTHER, {
    modules: [...V1_MODULES, 'lab_reception', 'lab_workflow'], modules_v: 2,
    modules_at: serverTimestamp(), active: true, cash_override_allowed: false,
    register_priced_when_cash_closed: true,
  }),
  clinicRename: (db) => updateDoc(doc(db, 'clinics', OTHER), { name: 'Другая клиника' }),
  // Настройки клиники: с 5д — пакетом с записью журнала настроек
  // (settingsChange); на правилах до 5д журнал не требуется и не мешает.
  settingsSave: (db) => settingsChange(db, 'st_super', C, {
    legal_name: 'ОсОО «Клиника-2»', address: 'Бишкек', updated_by: 'st_super',
    updated_at: serverTimestamp(),
  }),
  // Фаза 5д (ТЗ 4.5): настройки — владелец заводит в чужой, держатель
  // settings.manage правит и заводит в своей; ветка staff.manage; роли.
  settingsOwnerCreate: (db) => settingsChange(db, 'st_owner', OTHER, settingsDoc('st_owner', OTHER), true),
  settingsMgrSave: (db) => settingsChange(db, 'st_mgr', C, {
    legal_name: 'ОсОО «Клиника-3»', phones: ['+996 555 000 000', '+996 312 000 000'],
    updated_by: 'st_mgr', updated_at: serverTimestamp(),
  }),
  settingsMgrCreate: (db) => settingsChange(db, 'st_mgrOther', OTHER, settingsDoc('st_mgrOther', OTHER), true),
  // Фаза 5ж (ТЗ 4.7): разрешение владельцу на медданные — супер открывает на
  // 7 дней правкой и создаёт документ настроек с разрешением на сутки.
  settingsGrantOpen: (db) => settingsChange(db, 'st_super', C, {
    platform_medical_read_until: tsIn(7), updated_by: 'st_super', updated_at: serverTimestamp(),
  }),
  // Ревью 5ж: закрыть — оплаченная клиника (ветка разрешения) и клиника с
  // истёкшей оплатой (узкая ветка закрытия).
  settingsGrantClose: (db) => settingsChange(db, 'st_super', C, {
    platform_medical_read_until: null, updated_by: 'st_super', updated_at: serverTimestamp(),
  }),
  settingsGrantCloseUnpaid: (db) => settingsChange(db, 'st_superUnpaid', MED_UNPAID, {
    platform_medical_read_until: null, updated_by: 'st_superUnpaid', updated_at: serverTimestamp(),
  }),
  settingsGrantCreate: (db) => settingsChange(db, 'st_superMedOff', MED_OFF, {
    ...settingsDoc('st_superMedOff', MED_OFF), platform_medical_read_until: tsIn(1),
  }, true),
  // Чтение медданных (5ж). getDocs по запросу: правило доказывается для
  // списка один раз, набивка — в операторе чтения.
  medOwnerPatient: async (db) => {
    const s = await getDoc(doc(db, 'patients', `pat-${MED_ON}`));
    if (!s.exists()) throw new Error('карты нет');
  },
  medOwnerPatientsList: (db) => getDocs(query(collection(db, 'patients'),
    where('clinic_id', '==', MED_ON))),
  medRecPatient: async (db) => {
    const s = await getDoc(doc(db, 'patients', `pat-${C}`));
    if (!s.exists()) throw new Error('карты нет');
  },
  medOwnerAuditModules: (db) => getDocs(query(collection(db, 'audit'),
    where('clinic_id', '==', MED_OFF), where('module', 'in', AUDIT_ALWAYS),
    orderBy('created_at', 'desc'), limit(200))),
  medOwnerAuditGrant: (db) => getDocs(query(collection(db, 'audit'),
    where('clinic_id', '==', MED_ON), orderBy('created_at', 'desc'), limit(200))),
  medOwnerAuditEntry: async (db) => {
    const s = await getDoc(doc(db, 'audit', `au-seed-${MED_OFF}-staff`));
    if (!s.exists()) throw new Error('записи нет');
  },
  medRecAudit: (db) => getDocs(query(collection(db, 'audit'),
    where('clinic_id', '==', C), orderBy('created_at', 'desc'), limit(200))),
  staffMgrAddCode: (db) => staffChange(db, 'st_mgr', 'st_rec', {
    permissions: [...ROLE_RECEPTION, 'finance.view'], ...staffStamp('st_mgr'),
  }),
  staffMgrRole: (db) => staffChange(db, 'st_mgr', 'st_rec', {
    role: 'Кассир', role_ids: ['catalog:Кассир', `${C}__seed_role`], permissions: ROLE_CASHIER,
    ...staffStamp('st_mgr'),
  }),
  staffMgrHeavy: (db) => staffChange(db, 'st_mgr', 'st_heavy', {
    permissions: ALL_CODES.filter((c) => c !== 'patients.read'), ...staffStamp('st_mgr'),
  }),
  staffMgrBlock: (db) => staffChange(db, 'st_mgr', 'st_rec', {
    ...blockOf('st_mgr'), ...staffStamp('st_mgr'),
  }, { reason: 'нарушение порядка работы' }),
  staffMgrUnblock: (db) => staffChange(db, 'st_mgr', 'st_blkMgr', {
    disabled: false, ...freshMark('st_mgr'), ...staffStamp('st_mgr'),
  }, { reason: 'ошибочная блокировка' }),
  staffMgrEndSessions: (db) => staffChange(db, 'st_mgr', 'st_heavy', {
    ...freshMark('st_mgr'), ...staffStamp('st_mgr'),
  }),
  staffMgrCreate: (db) => staffCreate(db, 'st_mgr', 'st_new4', {
    full_name: 'Новый', email: 'n4@clinic.kg', phone: '+996 555 000 000', role: 'Кассир',
    role_ids: ['catalog:Кассир'], permissions: ROLE_CASHIER, is_superuser: false, disabled: false,
    clinic_id: C, created_at: serverTimestamp(), created_by: 'st_mgr', invited_at: serverTimestamp(),
  }),
  // Ревью 5д: зеркало specialists — запись самолечения «Сотрудников» (все
  // четыре поля, слиянием) управляющим и супером; создание управляющим.
  mirrorMgrUpdate: (db) => mirrorWrite(db, 'st_rec'),
  mirrorSuperUpdate: (db) => mirrorWrite(db, 'st_rec'),
  mirrorMgrCreate: (db) => mirrorWrite(db, 'st_heavy'),
  staffSuperRoleIds: (db) => staffChange(db, 'st_super', 'st_rec', {
    role: 'Кассир', role_ids: ['catalog:Кассир', 'catalog:Регистратор', `${C}__seed_role`,
      'catalog:Медсестра', 'catalog:Врач'], permissions: ROLE_CASHIER, ...staffStamp('st_super'),
  }),
  rolesSuperCreate: (db) => roleChange(db, 'st_super', `${C}__r_super`, {
    clinic_id: C, key: 'r_super', name: 'Роль супера', permissions: ALL_CODES, base_role: 'Директор',
    archived: false, created_by: 'st_super', created_at: serverTimestamp(),
    updated_by: 'st_super', updated_at: serverTimestamp(),
  }, true),
  rolesMgrCreate: (db) => roleChange(db, 'st_mgr', `${C}__r_mgr`, {
    clinic_id: C, key: 'r_mgr', name: 'Роль управляющего',
    permissions: MGR_CODES.filter((c) => c !== 'staff.manage' && c !== 'settings.manage'),
    base_role: null, archived: false, created_by: 'st_mgr', created_at: serverTimestamp(),
    updated_by: 'st_mgr', updated_at: serverTimestamp(),
  }, true),
  rolesMgrUpdate: (db) => roleChange(db, 'st_mgr', `${C}__seed_role`, {
    name: 'Роль (правка)', permissions: [...ROLE_CASHIER, 'reports.view'], archived: true,
    updated_by: 'st_mgr', updated_at: serverTimestamp(),
  }),
  // Фаза 5в (ТЗ 4.3): вход и попытка заблокированного; свой последний вход;
  // фото и факсимиле — сам и супер, создание и правка; приглашение.
  loginOk: (db) => setDoc(doc(db, 'login_events', `st_rec__${AUTH_TIME}`), loginEvent('st_rec', 'ok')),
  loginBlocked: (db) => setDoc(doc(db, 'login_events', `st_blocked__${AUTH_TIME}`),
    loginEvent('st_blocked', 'blocked')),
  staffOwnLastLogin: (db) => updateDoc(doc(db, 'staff', 'st_rec'), { last_login_at: serverTimestamp() }),
  mediaSelfCreate: (db) => setDoc(doc(db, 'staff_media', 'st_rec'), {
    clinic_id: C, photo_png: MEDIA_PNG, signature_png: MEDIA_PNG, ...staffStamp('st_rec'),
  }),
  mediaSuperCreate: (db) => setDoc(doc(db, 'staff_media', 'st_heavy'), {
    clinic_id: C, photo_png: MEDIA_PNG, ...staffStamp('st_super'),
  }),
  mediaSelfUpdate: (db) => updateDoc(doc(db, 'staff_media', 'st_doc'), {
    signature_png: `${MEDIA_PNG}A`, ...staffStamp('st_doc'),
  }),
  mediaSuperUpdate: (db) => updateDoc(doc(db, 'staff_media', 'st_doc'), {
    photo_png: `${MEDIA_PNG}B`, ...staffStamp('st_super'),
  }),
  staffSuperCreateInvite: (db) => staffCreate(db, 'st_super', 'st_new3', {
    full_name: 'Приглашённый', email: 'inv@clinic.kg', phone: '+996 555 000 000', role: 'Кассир',
    permissions: ROLE_CASHIER, is_superuser: false, disabled: false, clinic_id: C,
    created_at: serverTimestamp(), created_by: 'st_super', invited_at: serverTimestamp(),
  }),
  staffSuperInviteSent: (db) => staffChange(db, 'st_super', 'st_rec', {
    invite_sent_at: serverTimestamp(), ...staffStamp('st_super'),
  }),
  staffSuperPhone: (db) => staffChange(db, 'st_super', 'st_rec', {
    phone: '+996 555 123 456', ...staffStamp('st_super'),
  }),
  // Фаза 5е (ТЗ 4.6, 4.8): узкая ветка временных прав.
  staffSuperTemp5: (db) => staffTemp(db, 'st_super', 'st_rec', {
    'payments.create': tsIn(1), 'payments.refund': tsIn(2), 'finance.view': tsIn(3),
    'reports.view': tsIn(30), 'cash.adjust': tsIn(7),
  }),
  staffSuperTempApprove: (db) => staffTemp(db, 'st_super', 'st_rec', { 'analyses.approve': tsIn(14) }),
  staffSuperTempHeavy: (db) => staffTemp(db, 'st_super', 'st_heavyT', {
    ...TEMP5, 'kkm.manage': tsIn(9),
  }),
  staffMgrTemp2: (db) => staffTemp(db, 'st_mgr', 'st_rec', {
    'finance.view': tsIn(1), 'reports.view': tsIn(2),
  }),
  staffMgrTempAdd5: (db) => staffTemp(db, 'st_mgr', 'st_heavy4', { ...TEMP4, 'finance.view': tsIn(2) }),
  staffMgrTempRevoke: (db) => staffTemp(db, 'st_mgr', 'st_heavyT', withoutKey(TEMP5, 'cash.adjust')),
  staffOwnerTemp: (db) => staffTemp(db, 'st_owner', 'st_otherRec', { 'analyses.approve': tsIn(14) }),
};

// Кто делает запрос пути (по умолчанию — Ресепшен, gt_rec_v1paid).
const PATH_UID = {
  visitPayOverride: 'gt_adm_v1paid',
  visitCreateOverride: 'gt_adm_v1paid',
  refundByInvoiceOverride: 'gt_adm_v1paid',
  invoicePaydownOverride: 'gt_adm_v1paid',
  approveNorms: 'gt_head_v1paid',
  approveCombined: 'gt_head_v1paid',
  approveOwn: 'gt_head_v1paid',
  analysisVerify: 'gt_head_v1paid',
  voidApproved: 'gt_head_v1paid',
  voidRevision: 'gt_head_v1paid',
  voidApprovedRevision: 'gt_head_v1paid',
  voidWrongPatient: 'gt_head_v1paid',
  voidWrongPatientRevision: 'gt_head_v1paid',
  oldPrintCounter: 'gt_lab_v1paid',
  oldPrintIssue: 'gt_lab_v1paid',
  refundLines: 'gt_cash_v1paid',
  // Фаза 5а: пути staff.
  staffSuperRole: 'st_super',
  staffSuperHeavy: 'st_super',
  staffSuperPercent: 'st_super',
  staffSuperDisable: 'st_super',
  staffSuperSelfName: 'st_super',
  staffOwnerOther: 'st_owner',
  staffOwnerSelf: 'st_owner',
  staffReadOnlyDisable: 'st_lateSuper',
  staffOwnSignatureRec: 'st_rec',
  staffOwnSignatureSuper: 'st_super',
  staffSuperCreate: 'st_super',
  staffOwnerCreate: 'st_owner',
  staffSuperOtherSuper: 'st_super',
  staffOwnerPromote: 'st_owner',
  // Фаза 5б.
  staffSuperUnblock: 'st_super',
  staffSuperEndSessions: 'st_super',
  staffSuperEndSessionsHeavy: 'st_super',
  staffOwnerEndSessions: 'st_owner',
  staffOwnEndSessions: 'st_rec',
  clinicSessionHours: 'st_owner',
  staffOwnerTransfer: 'st_owner',
  staffSuperAllPairs: 'st_super',
  clinicPaid: 'st_owner',
  clinicModules: 'st_owner',
  clinicRename: 'st_owner',
  settingsSave: 'st_super',
  // Фаза 5в.
  loginOk: 'st_rec',
  loginBlocked: 'st_blocked',
  staffOwnLastLogin: 'st_rec',
  mediaSelfCreate: 'st_rec',
  mediaSuperCreate: 'st_super',
  mediaSelfUpdate: 'st_doc',
  mediaSuperUpdate: 'st_super',
  staffSuperCreateInvite: 'st_super',
  staffSuperInviteSent: 'st_super',
  staffSuperPhone: 'st_super',
  // Фаза 5д.
  settingsOwnerCreate: 'st_owner',
  settingsMgrSave: 'st_mgr',
  // Фаза 5ж.
  settingsGrantOpen: 'st_super',
  settingsGrantCreate: 'st_superMedOff',
  settingsGrantClose: 'st_super',
  settingsGrantCloseUnpaid: 'st_superUnpaid',
  medOwnerPatient: 'st_owner',
  medOwnerPatientsList: 'st_owner',
  medRecPatient: 'st_rec',
  medOwnerAuditModules: 'st_owner',
  medOwnerAuditGrant: 'st_owner',
  medOwnerAuditEntry: 'st_owner',
  medRecAudit: 'st_rec',
  settingsMgrCreate: 'st_mgrOther',
  staffMgrAddCode: 'st_mgr',
  staffMgrRole: 'st_mgr',
  staffMgrHeavy: 'st_mgr',
  staffMgrBlock: 'st_mgr',
  staffMgrUnblock: 'st_mgr',
  staffMgrEndSessions: 'st_mgr',
  staffMgrCreate: 'st_mgr',
  staffSuperRoleIds: 'st_super',
  mirrorMgrUpdate: 'st_mgr',
  mirrorSuperUpdate: 'st_super',
  mirrorMgrCreate: 'st_mgr',
  rolesSuperCreate: 'st_super',
  rolesMgrCreate: 'st_mgr',
  rolesMgrUpdate: 'st_mgr',
  // Фаза 5е.
  staffSuperTemp5: 'st_super',
  staffSuperTempApprove: 'st_super',
  staffSuperTempHeavy: 'st_super',
  staffMgrTemp2: 'st_mgr',
  staffMgrTempAdd5: 'st_mgr',
  staffMgrTempRevoke: 'st_mgr',
  staffOwnerTemp: 'st_owner',
};

// Куда вставляется набивка: начало оператора allow, который пропускает
// документ. Якорь обязан встречаться в файле РОВНО один раз.
const ANCHORS = {
  visitCreate: 'allow create: if visitCreateOk(request.resource.data)',
  paymentCreate: 'allow create: if request.resource.data.keys().hasOnly(paymentKeys())',
  visitStatus: 'allow update: if visitStatusOk(id)',
  refundCreate:
    "allow create: if request.resource.data.keys().hasOnly([\n            'clinic_id', 'payment_id', 'invoice_id',",
  paymentRefund: 'allow update: if (refundUpdate(id) || fiscalAttachUpdate())',
  invoiceRefund: 'allow update: if invoiceRefunding()',
  invoicePaying: 'allow update: if invoicePaying()',
  // Фаза 2 «Ибн Сина». У правил до фазы 2 двух последних якорей нет —
  // замер пишет «пути нет», а не падает.
  // Создание результата прежней формы: с фазы 3 оператор начинается с
  // запрета ключей процесса (строка hasPerm… теперь — у ветки лаборатории).
  analysesCreate: [
    // Фаза 4а: первым — дешёвый различитель статуса.
    "allow create: if !('status' in request.resource.data)",
    'allow create: if !request.resource.data.keys().hasAny(labResultKeys())',
    "allow create: if hasPerm('analyses.write') && moduleOn('analyses')",
  ],
  versionCreate: 'allow create: if request.resource.data.keys().hasOnly(versionKeys())',
  typeApprove: "allow update: if touched().hasOnly(['current_version',",
  catalogCreate: "allow create: if hasPerm('catalog.manage') && moduleOn('analyses')",
  // Правка вида: в фазе 2 проверка «номер версии не тронут» встала первой;
  // до фазы 2 оператор начинался с hasPerm. Берётся тот вариант, что есть.
  catalogUpdate: [
    'allow update: if !touched().hasAny(typeVersionKeys())',
    "allow update: if hasPerm('catalog.manage') && moduleOn('analyses')",
  ],
  // Фаза 3 «Ибн Сина». Варианты — [после фазы 3, до неё]: берётся тот, что
  // есть в файле; новых веток до фазы 3 нет — «пути нет».
  orderCreateLab: "allow create: if hasPerm('orders.write') && moduleOn('orders')\n        && clinicHasModule(myClinic(), 'lab_workflow')",
  orderCreateOld: [
    "allow create: if !labWorkflowListed(myClinic())\n        && hasPerm('orders.write')",
    "allow create: if hasPerm('orders.write') && moduleOn('orders')\n        && request.resource.data.status == 'ordered'",
  ],
  // Фаза 5г: первым в ветке лаборатории — различитель cancel_refund_id.
  orderUpdateLab: [
    "allow update: if !('cancel_refund_id' in request.resource.data)\n        && hasPerm('orders.write')",
    "allow update: if hasPerm('orders.write') && moduleOn('orders')\n        && clinicHasModule(myClinic(), 'lab_workflow')",
  ],
  orderUpdateOld: [
    "allow update: if !labWorkflowListed(myClinic())\n        && hasPerm('orders.write')",
    "allow update: if hasPerm('orders.write') && moduleOn('orders')\n        && sameClinic() && createSameClinic()",
  ],
  labCounterCreate: "allow create: if doc.split('__')[0] == myClinic()\n        && doc.split('__')[1].matches('lab-[0-9]{4}')",
  // До фазы 3 номер исследования шёл общей веткой счётчиков.
  genericCounterCreate: [
    "allow create: if !doc.matches('.*__(docs|lab)-[0-9]{4}')",
    "allow create: if (hasPerm('patients.create') || hasPerm('visits.create'))",
  ],
  analysesCreateLab: "allow create: if hasPerm('analyses.write') && moduleOn('analyses')\n        && clinicHasModule(myClinic(), 'lab_workflow')",
  analysesUpdateOld: [
    "allow update: if !('status' in resource.data)",
    "allow update: if hasPerm('analyses.write') && moduleOn('analyses')\n        && sameClinic() && createSameClinic()\n        && notVoided()",
  ],
  analysesWork: "allow update: if resource.data.get('status', '') in ['draft', 'done']",
  analysesApprove: "allow update: if request.resource.data.get('status', '') == 'approved'",
  analysesVerify: "allow update: if resource.data.get('status', '') == 'done'\n        && request.resource.data.get('status', '') == 'verified'",
  // Интеграция фазы 4а: ветка гашения утверждённого гасит и редакцию.
  analysesVoidApproved: [
    "allow update: if (resource.data.get('status', '') == 'approved'\n          || resource.data.get('supersedes_id', null) != null)",
    "allow update: if resource.data.get('status', '') == 'approved'\n        && request.resource.data.get('voided', false) == true",
  ],
  analysesVoidOld: "allow update: if request.resource.data.get('voided', false) == true\n        && resource.data.get('status', '') != 'approved'",
  issueCreateLab: "allow create: if request.resource.data.get('kind', '') == 'issue'",
  // Фаза 4а: пометка «заменён редакцией», выдача взамен, маркер выдачи.
  analysesSupersede: "allow update: if request.resource.data.get('superseded_by_id', null) != null",
  replacementCreate: "allow create: if request.resource.data.get('kind', '') == 'replacement'",
  markerCreate: "allow create: if hasPermOpen('analyses.read') && moduleOn('analyses')\n        && clinicHasModule(myClinic(), 'lab_workflow')\n        && createSameClinic()\n        && labMarkerOk",
  reprintCreate: "allow create: if request.resource.data.get('kind', '') == 'reprint'",
  docsCounterLabUpdate: "allow update: if doc.split('__')[0] == myClinic()\n        && doc.split('__')[1].matches('docs-[0-9]{4}')\n        && hasPermOpen('analyses.read') && moduleOn('analyses')",
  docsCounterOldUpdate: [
    "allow update: if doc.split('__')[0] == myClinic()\n        && doc.split('__')[1].matches('docs-[0-9]{4}')\n        && !labWorkflowListed(myClinic())",
    "allow update: if doc.split('__')[0] == myClinic()\n        && doc.split('__')[1].matches('docs-[0-9]{4}')\n        && (hasPermOpen('analyses.read')",
  ],
  issueOldCreate: [
    // Фаза 4а: вид выдачи взамен прежней ветке тоже закрыт.
    "allow create: if !(request.resource.data.get('kind', '') in ['issue', 'reprint', 'replacement'])\n        && !id.matches",
    "allow create: if !(request.resource.data.get('kind', '') in ['issue', 'reprint'])\n        && !id.matches",
    "allow create: if !labWorkflowListed(myClinic())\n        && (hasPermOpen('analyses.read')",
    "allow create: if (hasPermOpen('analyses.read')\n            || hasPermOpen('fibroscan.read')\n            || hasPermOpen('encounters.read'))\n        && createSameClinic()",
  ],
  accessLogCreate: "allow create: if clinicOpen()\n        && request.resource.data.keys().hasOnly(['clinic_id', 'uid',",
  // Фаза 4б: счёт на остаток частичной оплаты; отмена назначения
  // возвращённой строки держателем payments.refund (ветки до фазы 4б нет).
  invoiceCreate: 'allow create: if request.resource.data.keys().hasOnly(invoiceKeys())',
  orderRefundCancel: "allow update: if resource.data.get('status', '') == 'ordered'\n        && request.resource.data.get('status', '') == 'cancelled'",
  // Фаза 5а: ветки staff — владелец и супер; своя подпись; «только
  // просмотр»; создание. В правилах до 5а правка staff — одно условие через
  // ||, этих операторов нет: замер напишет «пути нет в этих правилах».
  staffMain: 'allow update: if (isPlatform()\n        || (isSuper()\n            && resource.data.clinic_id == myClinic()',
  staffOwn: 'allow update: if request.auth.uid == uid\n        && isActive()',
  // 5д: зеркало specialists тоже начинается с `request.auth.uid != uid &&
  // staffOk()` — якорь длиннее (ветка staff проверяет is_platform_admin
  // цели); короткий — для правил до 5д.
  staffReadOnly: ["allow update: if request.auth.uid != uid\n        && staffOk()\n        && staffData().get('is_superuser', false) == true\n        && clinicEnabled()\n        && resource.data.get('clinic_id', '') == myClinic()\n        && resource.data.get('is_platform_admin', false) != true",
    'allow update: if request.auth.uid != uid\n        && staffOk()'],
  staffCreate: 'allow create: if (isPlatform()\n        || (isSuper()\n            && request.resource.data.clinic_id == myClinic()',
  // Фаза 5б: запись журнала, клиники и настроек.
  auditCreate: 'allow create: if clinicOpen()\n        && request.resource.data.created_by == request.auth.uid',
  clinicUpdate: 'allow update: if isPlatform() && clinicFieldsOk()',
  // Фаза 5д: автор первым (clinicSettingsWriter); второй якорь — до 5д.
  settingsUpdate: ['allow update: if clinicSettingsWriter(cid)', 'allow update: if clinicSettingsOk(cid)'],
  settingsCreate: ['allow create: if clinicSettingsWriter(cid)', 'allow create: if clinicSettingsOk(cid)'],
  // 5д: ветки settings.manage — первыми, с отсечкой супера и владельца.
  settingsMgrUpdate: ["allow update: if hasStaff() && staffData().get('is_superuser', false) != true\n        && staffData().get('is_platform_admin', false) != true\n        && hasFixedPerm('settings.manage')",
    "allow update: if hasFixedPerm('settings.manage')"],
  settingsMgrCreate: ["allow create: if hasStaff() && staffData().get('is_superuser', false) != true\n        && staffData().get('is_platform_admin', false) != true\n        && hasFixedPerm('settings.manage')",
    "allow create: if hasFixedPerm('settings.manage')"],
  // Ревью 5д: зеркало specialists — набивка перед всем условием оператора
  // (ветки владельца, супера и управляющего через ||).
  mirrorUpdate: "allow update: if isPlatform()\n        || (isSuper()\n            && resource.data.get('clinic_id', myClinic()) == myClinic()\n            && mirrorOfMyStaff(uid))",
  mirrorCreate: 'allow create: if isPlatform()\n        || (isSuper() && mirrorOfMyStaff(uid))',
  // Фаза 5д: ветка staff.manage (правка и заведение), роли клиники.
  staffMgr: "allow update: if request.auth.uid != uid\n        && hasStaff() && staffData().get('is_superuser', false) != true",
  staffMgrCreate: "allow create: if hasStaff() && staffData().get('is_superuser', false) != true\n        && staffData().get('is_platform_admin', false) != true\n        && hasFixedPerm('staff.manage')",
  rolesCreate: 'allow create: if roleDocOk(rid)',
  rolesUpdate: 'allow update: if roleDocOk(rid)',
  // Фаза 5в. До 5в этих операторов нет — «пути нет».
  loginCreate: 'allow create: if loginEventOk(id, request.resource.data)',
  staffLastLogin: "allow update: if request.auth.uid == uid\n        && touched().hasOnly(['last_login_at'])",
  // Ревью 5в: профиль сотрудника читается один раз и отдаётся mediaOk и
  // mediaAdmin (фото владельца платформы супер клиники не трогает). Второй
  // якорь — правила 5в до правки ревью.
  mediaCreate: ['allow create: if mediaCreate(uid, get(', 'allow create: if mediaOk(uid)'],
  mediaUpdate: ['allow update: if mediaUpdate(uid, get(', 'allow update: if mediaOk(uid)'],
  // Фаза 5г: своя метка сеансов. До 5г оператора нет — «пути нет».
  staffOwnMark: "allow update: if request.auth.uid == uid\n        && touched().hasOnly(['sessions_valid_after',",
  // Фаза 5е: узкая ветка временных прав (2б).
  staffTemp: "allow update: if request.auth.uid != uid\n        && request.resource.data.get('temp_until', {}) != resource.data.get('temp_until', {})",
  // Фаза 5ж: чтение медданных (второй вариант — до 5ж, isPlatform()) и
  // ветки разрешения в clinic_settings (до 5ж их нет — «пути нет»).
  patientsRead: ["allow read: if hasPerm('patients.read')\n        && (sameClinic() || platformMedRead(resource.data.clinic_id));",
    "allow read: if hasPerm('patients.read') && (sameClinic() || isPlatform());"],
  auditRead: "allow read: if (hasPerm('audit.read') || isSuper()) && moduleOn('audit')",
  // С ревью 5ж в той же ветке — закрытие при неоплате (medCloseOk).
  settingsGrantUpdate: "allow update: if touched().hasAny(['platform_medical_read_until'])",
  settingsGrantCreate: "allow create: if 'platform_medical_read_until' in request.resource.data",
};

// [путь, документ, пакет, якорь, вариант клиники]. Первые семь — ровно
// таблица фазы 0 (docs/ibn_sina/budget.md), дальше — пути фазы 1, в конце
// — лабораторные пути фазы 2 (результат, утверждение норм, шаблон бланка).
const CASES = [
  ['Оплата приёма', 'платёж', 'visitPayment', 'paymentCreate', 'base'],
  ['Оплата приёма', 'приём', 'visitPayment', 'visitStatus', 'base'],
  ['Возврат по счёту', 'возврат', 'refundByInvoice', 'refundCreate', 'base'],
  ['Возврат по счёту', 'платёж', 'refundByInvoice', 'paymentRefund', 'base'],
  ['Возврат по счёту', 'счёт', 'refundByInvoice', 'invoiceRefund', 'base'],
  ['Погашение счёта', 'платёж', 'invoicePaydown', 'paymentCreate', 'base'],
  ['Погашение счёта', 'счёт', 'invoicePaydown', 'invoicePaying', 'base'],
  ['Оплата посещения, 1 строка', 'платёж', 'visitPayItems1', 'paymentCreate', 'items'],
  ['Оплата посещения, 1 строка', 'приём', 'visitPayItems1', 'visitStatus', 'items'],
  ['Оплата посещения, 40 строк', 'платёж', 'visitPayItems40', 'paymentCreate', 'items'],
  ['Оплата посещения, 40 строк', 'приём', 'visitPayItems40', 'visitStatus', 'items'],
  ['Исключение, флага нет', 'платёж', 'visitPayOverride', 'paymentCreate', 'base'],
  ['Исключение, флага нет', 'приём', 'visitPayOverride', 'visitStatus', 'base'],
  ['Исключение, флаг true', 'платёж', 'visitPayOverride', 'paymentCreate', 'ovTrue'],
  ['Исключение, флаг true', 'приём', 'visitPayOverride', 'visitStatus', 'ovTrue'],
  ['Запись приёма, касса', 'приём', 'visitCreate', 'visitCreate', 'base'],
  ['Запись, 40 строк, касса', 'приём', 'visitCreateItems40', 'visitCreate', 'items'],
  ['Запись исключением', 'приём', 'visitCreateOverride', 'visitCreate', 'base'],
  ['Запись при закрытой', 'приём', 'visitCreatePricedClosed', 'visitCreate', 'pricedClosed'],
  // Исключение «без смены» на возврате по счёту и погашении счёта —
  // добавлены при интеграции фазы 1 (в первой таблице фазы их не было).
  ['Возврат по счёту исключением', 'возврат', 'refundByInvoiceOverride', 'refundCreate', 'base'],
  ['Возврат по счёту исключением', 'платёж', 'refundByInvoiceOverride', 'paymentRefund', 'base'],
  ['Возврат по счёту исключением', 'счёт', 'refundByInvoiceOverride', 'invoiceRefund', 'base'],
  ['Погашение исключением', 'платёж', 'invoicePaydownOverride', 'paymentCreate', 'base'],
  ['Погашение исключением', 'счёт', 'invoicePaydownOverride', 'invoicePaying', 'base'],
  // Фаза 2 «Ибн Сина»: лабораторные пути (не денежные).
  ['Результат, старая форма', 'результат', 'analysisCreate', 'analysesCreate', 'base'],
  ['Результат по версии норм', 'результат', 'analysisCreateVersion', 'analysesCreate', 'lab'],
  ['Утверждение норм', 'версия', 'approveNorms', 'versionCreate', 'lab'],
  ['Утверждение норм', 'вид', 'approveNorms', 'typeApprove', 'lab'],
  ['Шаблон бланка: создание', 'вид', 'templateCreate', 'catalogCreate', 'lab'],
  ['Шаблон бланка: правка', 'вид', 'templateSave', 'catalogUpdate', 'lab'],
  // Фаза 3 «Ибн Сина»: процесс исследования (не денежные пути, кроме
  // записи посещения — её цифра сравнивается с «Запись, 40 строк»).
  ['Регистрация + 2 назначения', 'приём', 'visitCreateOrders2', 'visitCreate', 'labItems'],
  ['Регистрация + 2 назначения', 'назначение', 'visitCreateOrders2', 'orderCreateLab', 'labItems'],
  ['Регистрация + 40 назначений', 'приём', 'visitCreateOrders40', 'visitCreate', 'labItems'],
  ['Регистрация + 40 назначений', 'назначение', 'visitCreateOrders40', 'orderCreateLab', 'labItems'],
  ['Взятие материала с номером', 'назначение', 'labCollect', 'orderUpdateLab', 'lab'],
  ['Взятие материала с номером', 'счётчик', 'labCollect', 'labCounterCreate', 'lab'],
  ['Взятие: до фазы 3 (общий счётчик)', 'счётчик', 'labCollect', 'genericCounterCreate', 'lab'],
  ['«Цадмир»: материал взят', 'назначение', 'oldCollect', 'orderUpdateOld', 'base'],
  ['Результат лаборатории: черновик', 'результат', 'analysisCreateLab', 'analysesCreateLab', 'lab'],
  ['Результат: черновик → выполнен', 'результат', 'analysisDone', 'analysesWork', 'lab'],
  ['Результат: правка черновика', 'результат', 'analysisDraftEdit', 'analysesWork', 'lab'],
  ['Проверка (готово → проверено)', 'результат', 'analysisVerify', 'analysesVerify', 'lab'],
  ['Гашение утверждённого', 'результат', 'voidApproved', 'analysesVoidApproved', 'lab'],
  ['«Цадмир»: правка результата', 'результат', 'analysisUpdateOld', 'analysesUpdateOld', 'base'],
  ['Проверить и утвердить', 'результат', 'approveCombined', 'analysesApprove', 'lab'],
  ['Утвердить свой (four_eyes: false)', 'результат', 'approveOwn', 'analysesApprove', 'lab'],
  ['Выдача бланка', 'запись выдачи', 'issueLab', 'issueCreateLab', 'lab'],
  ['Выдача бланка', 'счётчик', 'issueLab', 'docsCounterLabUpdate', 'lab'],
  ['Дубликат бланка', 'запись выдачи', 'reprintLab', 'reprintCreate', 'lab'],
  ['«Цадмир»: номер бланка', 'счётчик', 'oldPrintCounter', 'docsCounterOldUpdate', 'base'],
  ['«Цадмир»: запись выдачи', 'запись выдачи', 'oldPrintIssue', 'issueOldCreate', 'base'],
  ['Журнал доступа: открыл карту', 'запись', 'accessLog', 'accessLogCreate', 'lab'],
  // Фаза 4а «Ибн Сина»: замок назначения, редакции, маркер, выдача взамен.
  ['Результат лаборатории: черновик', 'назначение', 'analysisCreateLab', 'orderUpdateLab', 'lab'],
  ['Выдача бланка', 'маркер', 'issueLab', 'markerCreate', 'lab'],
  ['Редакция результата', 'редакция', 'reviseLab', 'analysesCreateLab', 'lab'],
  ['Редакция результата', 'заменённый', 'reviseLab', 'analysesSupersede', 'lab'],
  ['Редакция результата', 'назначение', 'reviseLab', 'orderUpdateLab', 'lab'],
  ['Выдача взамен', 'запись выдачи', 'replaceLab', 'replacementCreate', 'lab'],
  ['Выдача взамен', 'счётчик', 'replaceLab', 'docsCounterLabUpdate', 'lab'],
  ['Выдача взамен', 'маркер', 'replaceLab', 'markerCreate', 'lab'],
  // Интеграция фазы 4а.
  ['Редакция «Готово» с комментарием', 'редакция', 'reviseLabDone', 'analysesCreateLab', 'lab'],
  ['Редакция «Готово» с комментарием', 'заменённый', 'reviseLabDone', 'analysesSupersede', 'lab'],
  ['Редакция «Готово» с комментарием', 'назначение', 'reviseLabDone', 'orderUpdateLab', 'lab'],
  ['Редакция «Готово» с комментарием и шапкой', 'редакция', 'reviseLabDoneHeader', 'analysesCreateLab', 'lab'],
  ['Гашение черновика редакции', 'результат', 'voidRevision', 'analysesVoidApproved', 'lab'],
  ['«Цадмир»: гашение результата', 'результат', 'voidOld', 'analysesVoidOld', 'base'],
  // Ревью фазы 4а: результат заново после погашенного выданного.
  ['Результат заново после погашенного выданного', 'результат', 'reenterLab', 'analysesCreateLab', 'lab'],
  ['Результат заново после погашенного выданного', 'назначение', 'reenterLab', 'orderUpdateLab', 'lab'],
  // Решения владельца после 4а (D1): выданный утверждённый не гасится.
  ['Гашение утверждённой редакции', 'результат', 'voidApprovedRevision', 'analysesVoidApproved', 'lab'],
  // Решение владельца D3: выданный — только как «результат не этого пациента».
  ['Гашение выданного: не этого пациента', 'результат', 'voidWrongPatient', 'analysesVoidApproved', 'lab'],
  ['Гашение выданной редакции: не этого пациента', 'результат', 'voidWrongPatientRevision', 'analysesVoidApproved', 'lab'],
  // Ревью D3: дубликат заменённого бланка — ряд из трёх редакций.
  ['Дубликат заменённого бланка (ряд из 3 редакций)', 'запись выдачи', 'reprintChainLab', 'reprintCreate', 'lab'],
  // Окончательная интеграция D3: его самый тяжёлый разрешённый вариант.
  ['Дубликат №2 заменённого бланка (ряд из 3, ключ без гашения)', 'запись выдачи', 'reprintChainLab2', 'reprintCreate', 'lab'],
  // Фаза 4б «Ибн Сина»: касса.
  ['«Цадмир»: возврат платежа приёма целиком', 'возврат', 'refundVisit', 'refundCreate', 'base'],
  ['«Цадмир»: возврат платежа приёма целиком', 'платёж', 'refundVisit', 'paymentRefund', 'base'],
  ['Возврат строки посещения', 'возврат', 'refundLines', 'refundCreate', 'labItems'],
  ['Возврат строки посещения', 'платёж', 'refundLines', 'paymentRefund', 'labItems'],
  ['Возврат строки посещения', 'назначение', 'refundLines', 'orderRefundCancel', 'labItems'],
  ['Частичная оплата посещения', 'платёж', 'partialPay', 'paymentCreate', 'items'],
  ['Частичная оплата посещения', 'приём', 'partialPay', 'visitStatus', 'items'],
  ['Частичная оплата посещения', 'счёт', 'partialPay', 'invoiceCreate', 'items'],
  ['Возврат строки, клиника v2', 'возврат', 'refundLines', 'refundCreate', 'labItemsV2'],
  ['Возврат строки, клиника v2', 'назначение', 'refundLines', 'orderRefundCancel', 'labItemsV2'],
  ['Частичная оплата, клиника v2', 'платёж', 'partialPay', 'paymentCreate', 'labItemsV2'],
  ['Частичная оплата, клиника v2', 'приём', 'partialPay', 'visitStatus', 'labItemsV2'],
  ['Частичная оплата, клиника v2', 'счёт', 'partialPay', 'invoiceCreate', 'labItemsV2'],
  // Интеграция фазы 4б: самый тяжёлый платёж окна K5.
  ['Оплата K5: 40 строк, скидка, 3 способа', 'платёж', 'visitPayK5', 'paymentCreate', 'items'],
  ['Оплата K5: 40 строк, скидка, 3 способа', 'приём', 'visitPayK5', 'visitStatus', 'items'],
  ['Оплата K5, клиника v2', 'платёж', 'visitPayK5', 'paymentCreate', 'labItemsV2'],
  // Фаза 5а «Ибн Сина»: пути staff (порог ТЗ 4.8 — не ниже 20). Набивка —
  // в ветке, которая ПРОПУСКАЕТ запись; правка своего профиля супером и
  // владельцем идёт главной веткой, своя подпись — своей.
  ['Сотрудники: супер, роль и права чужому', 'профиль', 'staffSuperRole', 'staffMain', 'staff'],
  ['Сотрудники: супер, тяжёлый профиль −1 код', 'профиль', 'staffSuperHeavy', 'staffMain', 'staff'],
  ['Сотрудники: супер, ставка чужому', 'профиль', 'staffSuperPercent', 'staffMain', 'staff'],
  ['Сотрудники: супер отключает чужого', 'профиль', 'staffSuperDisable', 'staffMain', 'staff'],
  ['Сотрудники: супер себе ФИО', 'профиль', 'staffSuperSelfName', 'staffMain', 'staff'],
  ['Сотрудники: владелец, чужая клиника', 'профиль', 'staffOwnerOther', 'staffMain', 'staff'],
  ['Сотрудники: владелец себе ФИО и должность', 'профиль', 'staffOwnerSelf', 'staffMain', 'staff'],
  ['Сотрудники: «только просмотр», отключить другого', 'профиль', 'staffReadOnlyDisable', 'staffReadOnly', 'staff'],
  ['Сотрудники: своя подпись и должность (Ресепшен)', 'профиль', 'staffOwnSignatureRec', 'staffOwn', 'staff'],
  ['Сотрудники: своя подпись (супер)', 'профиль', 'staffOwnSignatureSuper', 'staffOwn', 'staff'],
  ['Сотрудники: супер заводит (createStaff)', 'профиль', 'staffSuperCreate', 'staffCreate', 'staff'],
  ['Сотрудники: владелец заводит в чужой (createClinicAdmin)', 'профиль', 'staffOwnerCreate', 'staffCreate', 'staff'],
  // Решение владельца 07.12.2026: супер-админа ставит только владелец.
  ['Сотрудники: супер, ФИО другому суперу', 'профиль', 'staffSuperOtherSuper', 'staffMain', 'staff'],
  ['Сотрудники: владелец повышает до супера', 'профиль', 'staffOwnerPromote', 'staffMain', 'staff'],
  // Фаза 5б «Ибн Сина» (ТЗ 4.2, 4.9 «Замер»): журнал прав, разблокировка,
  // перевод, все пары разом; запись журнала, журнала доступа, клиники и
  // настроек. MEASURE_ONLY='^(Сотрудники|Журнал|Клиники|Настройки)'.
  ['Сотрудники: супер разблокирует с причиной', 'профиль', 'staffSuperUnblock', 'staffMain', 'staff'],
  ['Сотрудники: владелец переводит в другую клинику', 'профиль', 'staffOwnerTransfer', 'staffMain', 'staff'],
  ['Сотрудники: супер, 4 пары и блокировка, тяжёлый профиль', 'профиль', 'staffSuperAllPairs', 'staffMain', 'staff'],
  ['Сотрудники: супер, роль и права чужому', 'журнал', 'staffSuperRole', 'auditCreate', 'staff'],
  ['Журнал: запись logAudit', 'запись', 'auditLog', 'auditCreate', 'lab'],
  ['Журнал: запись с session_id и полями 5б', 'запись', 'auditLogSession', 'auditCreate', 'lab'],
  ['Журнал доступа: открыл карту, с session_id', 'запись', 'accessLogSession', 'accessLogCreate', 'lab'],
  ['Клиники: владелец продлевает оплату', 'клиника', 'clinicPaid', 'clinicUpdate', 'staff'],
  ['Клиники: владелец меняет модули и флаги', 'клиника', 'clinicModules', 'clinicUpdate', 'staff'],
  ['Клиники: владелец переименовывает', 'клиника', 'clinicRename', 'clinicUpdate', 'staff'],
  ['Настройки: супер правит реквизиты', 'настройки', 'settingsSave', 'settingsUpdate', 'staff'],
  // Фаза 5в «Ибн Сина» (ТЗ 4.3, 4.8).
  ['Входы: свой вход (ok)', 'вход', 'loginOk', 'loginCreate', 'staff'],
  ['Входы: попытка заблокированного (blocked)', 'вход', 'loginBlocked', 'loginCreate', 'staff'],
  ['Сотрудники: свой последний вход', 'профиль', 'staffOwnLastLogin', 'staffLastLogin', 'staff'],
  ['Медиа: сам создаёт фото и подпись', 'медиа', 'mediaSelfCreate', 'mediaCreate', 'staff'],
  ['Медиа: супер создаёт фото сотрудника', 'медиа', 'mediaSuperCreate', 'mediaCreate', 'staff'],
  ['Медиа: сам правит подпись', 'медиа', 'mediaSelfUpdate', 'mediaUpdate', 'staff'],
  ['Медиа: супер правит фото поверх подписи', 'медиа', 'mediaSuperUpdate', 'mediaUpdate', 'staff'],
  ['Сотрудники: супер заводит с приглашением и телефоном', 'профиль', 'staffSuperCreateInvite', 'staffCreate', 'staff'],
  ['Сотрудники: супер отмечает письмо (invite_sent_at)', 'профиль', 'staffSuperInviteSent', 'staffMain', 'staff'],
  ['Сотрудники: супер, телефон чужому', 'профиль', 'staffSuperPhone', 'staffMain', 'staff'],
  // Фаза 5г «Ибн Сина» (ТЗ 4.4, 4.8): метка сеансов и срок сеанса.
  ['Сотрудники: супер завершает сеансы чужому', 'профиль', 'staffSuperEndSessions', 'staffMain', 'staff'],
  ['Сотрудники: супер завершает сеансы, тяжёлый профиль', 'профиль', 'staffSuperEndSessionsHeavy', 'staffMain', 'staff'],
  ['Сотрудники: владелец завершает сеансы в чужой клинике', 'профиль', 'staffOwnerEndSessions', 'staffMain', 'staff'],
  ['Сотрудники: выйти на всех устройствах (своя метка)', 'профиль', 'staffOwnEndSessions', 'staffOwnMark', 'staff'],
  ['Сотрудники: выйти на всех устройствах (своя метка)', 'журнал', 'staffOwnEndSessions', 'auditCreate', 'staff'],
  ['Клиники: владелец задаёт срок сеанса', 'клиника', 'clinicSessionHours', 'clinicUpdate', 'staff'],
  // Фаза 5д «Ибн Сина» (ТЗ 4.5, 4.8): staff.manage, роли, настройки с журналом.
  ['Сотрудники: управляющий, +1 код', 'профиль', 'staffMgrAddCode', 'staffMgr', 'staff'],
  ['Сотрудники: управляющий, роль и роли (role_ids)', 'профиль', 'staffMgrRole', 'staffMgr', 'staff'],
  ['Сотрудники: управляющий, −1 код у тяжёлого профиля', 'профиль', 'staffMgrHeavy', 'staffMgr', 'staff'],
  ['Сотрудники: управляющий блокирует', 'профиль', 'staffMgrBlock', 'staffMgr', 'staff'],
  ['Сотрудники: управляющий снимает свою блокировку', 'профиль', 'staffMgrUnblock', 'staffMgr', 'staff'],
  ['Сотрудники: управляющий завершает сеансы, тяжёлый профиль', 'профиль', 'staffMgrEndSessions', 'staffMgr', 'staff'],
  ['Сотрудники: управляющий заводит', 'профиль', 'staffMgrCreate', 'staffMgrCreate', 'staff'],
  ['Сотрудники: управляющий, +1 код', 'журнал', 'staffMgrAddCode', 'auditCreate', 'staff'],
  ['Сотрудники: супер, роль и 5 ролей (role_ids)', 'профиль', 'staffSuperRoleIds', 'staffMain', 'staff'],
  ['Сотрудники: зеркало, управляющий правит', 'зеркало', 'mirrorMgrUpdate', 'mirrorUpdate', 'staff'],
  ['Сотрудники: зеркало, супер правит', 'зеркало', 'mirrorSuperUpdate', 'mirrorUpdate', 'staff'],
  ['Сотрудники: зеркало, управляющий заводит', 'зеркало', 'mirrorMgrCreate', 'mirrorCreate', 'staff'],
  ['Роли: супер заводит (все коды)', 'роль', 'rolesSuperCreate', 'rolesCreate', 'staff'],
  ['Роли: управляющий заводит (34 кода)', 'роль', 'rolesMgrCreate', 'rolesCreate', 'staff'],
  ['Роли: управляющий правит и архивирует', 'роль', 'rolesMgrUpdate', 'rolesUpdate', 'staff'],
  ['Роли: управляющий правит', 'журнал', 'rolesMgrUpdate', 'auditCreate', 'staff'],
  ['Настройки: владелец заводит в чужой', 'настройки', 'settingsOwnerCreate', 'settingsCreate', 'staff'],
  ['Настройки: управляющий правит реквизиты', 'настройки', 'settingsMgrSave', 'settingsMgrUpdate', 'staff'],
  ['Настройки: управляющий заводит', 'настройки', 'settingsMgrCreate', 'settingsMgrCreate', 'staff'],
  ['Настройки: супер правит реквизиты', 'журнал', 'settingsSave', 'auditCreate', 'staff'],
  // Фаза 5е «Ибн Сина» (ТЗ 4.6, 4.8): узкая ветка временных прав.
  ['Сотрудники: супер, 5 временных кодов', 'профиль', 'staffSuperTemp5', 'staffTemp', 'staff'],
  ['Сотрудники: супер, временно analyses.approve', 'профиль', 'staffSuperTempApprove', 'staffTemp', 'staff'],
  ['Сотрудники: супер, тяжёлый профиль 41 код + 5 временных', 'профиль', 'staffSuperTempHeavy', 'staffTemp', 'staff'],
  ['Сотрудники: управляющий, 2 временных кода', 'профиль', 'staffMgrTemp2', 'staffTemp', 'staff'],
  ['Сотрудники: управляющий, +1 временный к 4 (тяжёлый профиль)', 'профиль', 'staffMgrTempAdd5', 'staffTemp', 'staff'],
  ['Сотрудники: управляющий, отзыв чужого временного', 'профиль', 'staffMgrTempRevoke', 'staffTemp', 'staff'],
  ['Сотрудники: владелец, временный код в чужой клинике', 'профиль', 'staffOwnerTemp', 'staffTemp', 'staff'],
  ['Сотрудники: супер, 5 временных кодов', 'журнал', 'staffSuperTemp5', 'auditCreate', 'staff'],
  // Фаза 5ж «Ибн Сина» (ТЗ 4.7, 4.9 «Замер»): медданные владельцу по
  // разрешению клиники; разрешение пишет супер клиники.
  ['Медданные: владелец, карта по разрешению', 'чтение', 'medOwnerPatient', 'patientsRead', 'staff'],
  ['Медданные: владелец, список карт по разрешению', 'чтение', 'medOwnerPatientsList', 'patientsRead', 'staff'],
  ['Медданные: Ресепшен, своя карта', 'чтение', 'medRecPatient', 'patientsRead', 'staff'],
  ['Медданные: владелец, журнал без разрешения (module in)', 'чтение', 'medOwnerAuditModules', 'auditRead', 'staff'],
  ['Медданные: владелец, запись журнала о сотруднике без разрешения', 'чтение', 'medOwnerAuditEntry', 'auditRead', 'staff'],
  ['Медданные: владелец, журнал по разрешению', 'чтение', 'medOwnerAuditGrant', 'auditRead', 'staff'],
  ['Медданные: Ресепшен, свой журнал', 'чтение', 'medRecAudit', 'auditRead', 'staff'],
  ['Настройки: супер открывает доступ владельцу на 7 дней', 'настройки', 'settingsGrantOpen', 'settingsGrantUpdate', 'staff'],
  ['Настройки: супер открывает доступ владельцу на 7 дней', 'журнал', 'settingsGrantOpen', 'auditCreate', 'staff'],
  ['Настройки: супер создаёт настройки с доступом владельцу', 'настройки', 'settingsGrantCreate', 'settingsGrantCreate', 'staff'],
  ['Настройки: супер закрывает доступ владельцу', 'настройки', 'settingsGrantClose', 'settingsGrantUpdate', 'staff'],
  ['Настройки: супер закрывает доступ при истёкшей оплате', 'настройки', 'settingsGrantCloseUnpaid', 'settingsGrantUpdate', 'staff'],
  ['Настройки: супер закрывает доступ при истёкшей оплате', 'журнал', 'settingsGrantCloseUnpaid', 'auditCreate', 'staff'],
];

/** Запись зеркала specialists/{uid} — как writeSpecialistMirror клиента. */
function mirrorWrite(db, uid) {
  const p = STAFF_5A[uid];
  return setDoc(doc(db, 'specialists', uid), {
    clinic_id: p.clinic_id, full_name: p.full_name, role: p.role, disabled: p.disabled,
    updated_at: serverTimestamp(),
  }, { merge: true });
}

function pad(n) {
  if (n === 1) return '1 == 1';
  const l = Math.floor(n / 2);
  return `(${pad(l)} && ${pad(n - l)})`;
}

function padded(rules, anchorKey, n) {
  const variants = [ANCHORS[anchorKey]].flat();
  const anchor = variants.find((a) => rules.includes(a)) ?? variants[0];
  const parts = rules.split(anchor);
  if (parts.length === 1) return null; // пути нет в этих правилах
  if (parts.length !== 2) {
    throw new Error(`якорь ${anchorKey} найден ${parts.length - 1} раз(а), нужен ровно 1`);
  }
  if (n === 0) return rules;
  const head = anchor.replace(/: if /, `: if (${pad(n)}) && `);
  return parts[0] + head + parts[1];
}

async function attempt(rules, pathKey, variant) {
  const env = await initializeTestEnvironment({
    projectId: PROJECT,
    firestore: { rules },
  });
  try {
    await env.clearFirestore();
    await env.withSecurityRulesDisabled((c) => seed(c.firestore(), variant));
    // Фаза 5г: состояние — метка сеансов в профилях, срок сеанса клиник.
    if (SVA_ON || MAXH != null || TEMP_ALL) {
      await env.withSecurityRulesDisabled(async (c) => {
        const db = c.firestore();
        if (SVA_ON) {
          for (const s of (await getDocs(collection(db, 'staff'))).docs) {
            await updateDoc(s.ref, { sessions_valid_after: SEED_MARK });
          }
        }
        if (MAXH != null) {
          for (const s of (await getDocs(collection(db, 'clinics'))).docs) {
            await updateDoc(s.ref, { session_max_hours: MAXH });
          }
        }
        if (TEMP_ALL) {
          for (const s of (await getDocs(collection(db, 'staff'))).docs) {
            if (!s.id.startsWith('gt_')) continue;
            const codes = s.data().permissions ?? [];
            await updateDoc(s.ref, {
              permissions: [], temp_until: Object.fromEntries(codes.map((c) => [c, tsIn(7)])),
            });
          }
        }
      });
    }
    try {
      const uid = PATH_UID[pathKey] ?? 'gt_rec_v1paid';
      // auth_time — для session_id журнала (фаза 5б); правилам других
      // путей клейм ничего не стоит.
      await PATHS[pathKey](env.authenticatedContext(uid, { auth_time: AUTH_TIME }).firestore());
      return { ok: true };
    } catch (e) {
      return { ok: false, message: String(e?.message ?? e) };
    }
  } finally {
    await env.cleanup();
  }
}

async function measure(rules, pathKey, anchorKey, variant) {
  if (padded(rules, anchorKey, 0) === null) {
    return { headroom: null, note: 'пути нет в этих правилах (якоря нет)' };
  }
  const base = await attempt(padded(rules, anchorKey, 0), pathKey, variant);
  if (!base.ok) return { headroom: null, note: `без набивки отказ: ${base.message}` };
  // Ищем наибольшее N, при котором пакет проходит.
  let lo = 0; // проходит
  let hi = 1;
  let lastFail = '';
  for (;;) {
    const r = await attempt(padded(rules, anchorKey, hi), pathKey, variant);
    if (!r.ok) { lastFail = r.message; break; }
    lo = hi;
    hi *= 2;
    if (hi > 4096) return { headroom: null, note: 'набивка 4096 прошла — якорь не на пути?' };
  }
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    const r = await attempt(padded(rules, anchorKey, mid), pathKey, variant);
    if (r.ok) lo = mid; else { hi = mid; lastFail = r.message; }
  }
  const limitHit = /maximum of 1000 expressions/i.test(lastFail);
  return { headroom: lo, note: limitHit ? '' : `отказ не по пределу: ${lastFail.slice(0, 160)}` };
}

// Аргументы — файлы правил; `--only=<регулярное выражение>` (или переменная
// MEASURE_ONLY — emulators:exec передаёт команду через оболочку, и `|`,
// скобки и пробелы в аргументе она разбирает по-своему) оставляет пути,
// название которых ему соответствует. Замер всех путей одного файла —
// около четверти часа.
const args = process.argv.slice(2);
const onlyArg = args.find((a) => a.startsWith('--only='))?.slice(7)
  ?? process.env.MEASURE_ONLY;
const only = onlyArg ? new RegExp(onlyArg) : null;
// MEASURE_DOC — то же для документа пакета («платёж», «приём»…): опыт с
// одним правилом не перемеряет соседние документы (фаза 4б).
const onlyDoc = process.env.MEASURE_DOC ? new RegExp(process.env.MEASURE_DOC) : null;
const files = args.filter((a) => !a.startsWith('--'));
if (files.length === 0) files.push('../../firestore.rules');
const results = [];
for (const f of files) {
  const rules = readFileSync(f, 'utf8').replace(/\r\n/g, '\n');
  PHASE4 = rules.includes('match /lab_issue_markers/');
  for (const [path, docName, pathKey, anchorKey, variant] of CASES) {
    if (only && !only.test(path)) continue;
    if (onlyDoc && !onlyDoc.test(docName)) continue;
    const r = await measure(rules, pathKey, anchorKey, variant);
    results.push({ file: f, path, doc: docName, ...r });
    console.log(`${f}\t${path}\t${docName}\t${r.headroom ?? '—'}\t${r.note}`);
  }
}
console.log('\nИТОГ (запас в единицах набивки `1 == 1`):');
for (const r of results) {
  console.log(`  ${r.path.padEnd(28)} ${r.doc.padEnd(8)} ${String(r.headroom ?? '—').padStart(4)}  ${r.file}${r.note ? '  ' + r.note : ''}`);
}
