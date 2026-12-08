// Тесты правил безопасности Firestore «Цадмир» (firestore.rules).
//
// ЗАЧЕМ. До появления этого файла граница безопасности проекта — 380 строк
// правил — не проверялась НИЧЕМ: в Dart-тестах Firebase намеренно не
// участвует, CI не было. Любая правка правил проверялась вручную на проде.
//
// Запуск (нужен Node 20+ и firebase-tools):
//   cd test/rules && npm install && npm test
//
// Эмулятор поднимается командой из package.json, реальный проект НЕ трогается.

import { after, before, describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  doc,
  getDoc,
  setDoc,
  updateDoc,
  deleteDoc,
  deleteField,
  collection,
  getDocs,
  query,
  where,
  orderBy,
  limit,
  setLogLevel,
  serverTimestamp,
  Timestamp,
  writeBatch,
  arrayUnion,
  runTransaction,
} from 'firebase/firestore';

setLogLevel('error');

// Файл правил. По умолчанию — боевой firestore.rules; переменная
// CADMIR_RULES подставляет испорченную копию при проверке тестов поломкой
// (сломай охраняемое — тест обязан покраснеть), не трогая сам файл, который
// в это время читают другие проверки.
const RULES_PATH = process.env.CADMIR_RULES || '../../firestore.rules';

const CLINIC_A = 'clinic-a';
const CLINIC_B = 'clinic-b';

/** Дневной ключ в том же формате, что пишет клиент (`YYYY-MM-DD`). */
const dayKey = (offsetDays = 0) => {
  const d = new Date();
  d.setUTCDate(d.getUTCDate() + offsetDays);
  return d.toISOString().slice(0, 10);
};

/**
 * Id расхода выплаты по начислению — ровно payoutExpenseId() из
 * lib/features/payroll/data/payroll_repository.dart. Правило выплаты
 * требует именно его (RV-2): один расход на одно начисление.
 */
const payoutId = (runId) => `${runId}__payout`;

let testEnv;

/** Профили сотрудников, которые правила читают через get(staff/{uid}). */
const STAFF = {
  regA: {
    clinic_id: CLINIC_A,
    role: 'Регистратор',
    permissions: [
      'patients.read', 'patients.create', 'visits.create', 'visits.read',
      'visits.update', 'orders.read', 'orders.write',
    ],
  },
  cashierA: {
    clinic_id: CLINIC_A,
    role: 'Кассир',
    permissions: [
      'payments.read', 'payments.create', 'payments.refund', 'visits.read', 'visits.update',
      // Кассир видит назначения, но НЕ создаёт их — это проверяется тестом.
      // Скидку он тоже не даёт: это отдельное право (разделение обязанностей).
      'orders.read',
      // Фискальная смена ККМ — рядом с кассой (role_catalog.dart).
      'kkm.manage',
    ],
  },
  // Кассир со скидочным правом — им обладает Ресепшен.
  cashierDiscountA: {
    clinic_id: CLINIC_A,
    role: 'Ресепшен',
    permissions: ['payments.read', 'payments.create', 'payments.discount'],
  },
  cashierB: {
    clinic_id: CLINIC_B,
    role: 'Кассир',
    permissions: ['payments.read', 'payments.create', 'visits.read'],
  },
  regB: {
    clinic_id: CLINIC_B,
    role: 'Регистратор',
    permissions: ['patients.read', 'patients.create', 'visits.create'],
  },
  doctorA: {
    clinic_id: CLINIC_A,
    role: 'Врач',
    permissions: [
      'patients.read', 'analyses.read', 'fibroscan.read', 'fibroscan.write',
      'visits.read', 'orders.read', 'orders.write',
      'encounters.read', 'encounters.write',
      'attachments.read', 'attachments.write',
    ],
  },
  directorA: {
    clinic_id: CLINIC_A,
    role: 'Директор',
    permissions: [
      'dashboard.view', 'patients.read', 'visits.read', 'payments.read',
      'audit.read', 'orders.read', 'encounters.read',
      // Управленческие финансовые операции (docs/finance/PLAN.md §6,
      // role_catalog.dart): каждая своим правом, а не через dashboard.view.
      'finance.view', 'finance.export', 'cash.adjust', 'cash.override',
      'payroll.manage', 'kkm.manage',
      // Решение владельца D-1: директор — владелец клиники, финансы ему
      // доступны целиком, в том числе касса (приём оплаты, возврат, скидка).
      // Разделение «кто корректирует, тот не принимает» осталось у
      // главного бухгалтера (accountantA).
      'payments.create', 'payments.refund', 'payments.discount',
    ],
  },
  // Директор ДО миграции прав: только dashboard.view. Раньше этого хватало,
  // чтобы начислять и выплачивать процент; теперь — нет.
  directorOldA: {
    clinic_id: CLINIC_A,
    role: 'Директор',
    permissions: ['dashboard.view', 'payments.read'],
  },
  // Главный бухгалтер — набор ровно из role_catalog.dart: денег не
  // принимает, но корректирует, выплачивает и ведёт ККМ.
  accountantA: {
    clinic_id: CLINIC_A,
    role: 'Главный бухгалтер',
    permissions: [
      'finance.view', 'finance.export', 'reports.view', 'audit.read',
      'payments.read', 'services.read', 'visits.read', 'inventory.read',
      'cash.adjust', 'payroll.manage', 'kkm.manage',
    ],
  },
  // Администратор — касса и стойка плюс исключение «без смены».
  adminA: {
    clinic_id: CLINIC_A,
    role: 'Администратор',
    permissions: [
      'patients.read', 'patients.create', 'patients.update', 'visits.create',
      'visits.read', 'visits.update', 'services.read', 'orders.read',
      'orders.write', 'attachments.read', 'attachments.write', 'payments.read',
      'payments.create', 'payments.refund', 'payments.discount',
      'cash.override', 'kkm.manage', 'reports.view',
    ],
  },
  // Кассир клиники, у которой касса (cash_registers) ещё не заведена:
  // первое открытие смены и «усыновление» уже открытой.
  cashierC: {
    clinic_id: 'clinic-c',
    role: 'Кассир',
    permissions: [
      'payments.read', 'payments.create', 'payments.refund', 'services.read',
      'patients.read', 'visits.read', 'visits.update', 'orders.read',
      'kkm.manage',
    ],
  },
  cashierD: {
    clinic_id: 'clinic-d',
    role: 'Кассир',
    permissions: [
      'payments.read', 'payments.create', 'payments.refund', 'services.read',
      'patients.read', 'visits.read', 'visits.update', 'orders.read',
      'kkm.manage',
    ],
  },
  // Ресепшен ведёт прайс — и, значит, нормы расхода: норма ценообразующая,
  // разводить её с ценой по разным ролям значит гарантировать расхождение.
  receptionA: {
    clinic_id: CLINIC_A,
    role: 'Ресепшен',
    permissions: [
      'services.read', 'services.manage', 'inventory.read', 'payments.read',
    ],
  },
  storekeeperA: {
    clinic_id: CLINIC_A,
    role: 'Кладовщик',
    permissions: ['inventory.read', 'inventory.manage', 'inventory.write_off'],
  },
  // Лаборант вносит результаты — и потому единственный, кто может их гасить.
  labA: {
    clinic_id: CLINIC_A,
    role: 'Лаборант',
    permissions: [
      'patients.read', 'analyses.read', 'analyses.write',
      'fibroscan.read', 'fibroscan.write', 'orders.read', 'orders.write',
      // Склад: читать и списывать — лаборатория расходует реагенты, и
      // автосписание по нормам услуги без этих прав падало каждый раз.
      // Набор должен совпадать с lib/core/auth/role_catalog.dart.
      'inventory.read', 'inventory.write_off',
    ],
  },
  labB: {
    clinic_id: CLINIC_B,
    role: 'Лаборант',
    permissions: ['analyses.read', 'analyses.write'],
  },
  nurseA: {
    clinic_id: CLINIC_A,
    role: 'Медсестра',
    // Смотрит вложения, но не загружает — это проверяется тестом.
    permissions: ['inventory.read', 'inventory.write_off', 'attachments.read'],
  },
  root: {
    clinic_id: CLINIC_A,
    role: 'Супер-админ',
    is_superuser: true,
    permissions: [],
  },
  // Владелец платформы — ЯВНЫЙ флаг. До исправления его роль исполнял любой
  // is_superuser, и супер-админ клиники-арендатора читал данные всех клиник.
  platform: {
    clinic_id: CLINIC_A,
    role: 'Владелец платформы',
    // ОБА флага, как в проде: is_superuser даёт полноту прав (hasPerm),
    // is_platform_admin — выход за пределы своей клиники. Арендатору
    // выдаётся только первый.
    is_superuser: true,
    is_platform_admin: true,
    permissions: [],
  },
  disabledA: {
    clinic_id: CLINIC_A,
    role: 'Кассир',
    disabled: true,
    permissions: ['payments.read', 'payments.create'],
  },
};

const ctx = (uid) => testEnv.authenticatedContext(uid).firestore();
/** Вошедший с явным временем входа (клейм auth_time, целые секунды). */
const ctxAt = (uid, authTime) =>
  testEnv.authenticatedContext(uid, { auth_time: authTime }).firestore();

// ---- Фаза 5б «Ибн Сина»: пакет «профиль + запись журнала» ----
// (PHASE5_TZ 4.2.) Каждая запись ЧУЖОГО профиля (и правка своего главной
// веткой) и каждое создание профиля несут change_id — id записи audit,
// созданной ТЕМ ЖЕ пакетом, про этого сотрудника, в журнал клиники профиля
// после записи; «было/стало» ключей прав — ровно {from, to} из профиля. Так
// же — запись ключей работы клиники (clinicWrite). Тесты, которые до 5б
// писали профиль или клинику одной записью, пишут теперь этим пакетом: иначе
// их «запрещено» отказывало бы уже из-за отсутствия журнала, а не по своей
// причине, а «разрешено» — просто отказывало.

/** Ключи «было/стало» — ровно rightsPairsOk() правил (сверка — в блоке 5б). */
const PAIR_KEYS_5B = ['permissions', 'is_superuser', 'is_platform_admin', 'disabled',
  'role_ids', 'clinic_id', 'salary_percent', 'sessions_valid_after', 'disabled_kind'];
const isDeleteSentinel = (v) => v != null && typeof v === 'object'
  && v._methodName === 'deleteField';
let auditSeq5b = 0;
// Метка прогона: id записей журнала и новых документов не совпадают с
// оставшимися от прежнего прогона в том же эмуляторе (прогон мутантов).
const RUN_5B = Date.now().toString(36);
/** Уникальный id записи журнала: !exists требует запись, которой ещё нет. */
const newAuditId = () => `au5b-${RUN_5B}-${++auditSeq5b}`;
/** Документ как он лежит в базе (правила в обход) — «было» для пар. */
const storedDoc = async (coll, id) => {
  let data = null;
  await testEnv.withSecurityRulesDisabled(async (c) => {
    const s = await getDoc(doc(c.firestore(), coll, id));
    data = s.exists() ? s.data() : null;
  });
  return data;
};
/** Пары {from, to} для ключей прав, которые называет запись data. */
const pairsOf = (prev, data) => Object.fromEntries(PAIR_KEYS_5B.filter((k) => k in data)
  .map((k) => [k, {
    from: prev?.[k] ?? null,
    to: isDeleteSentinel(data[k]) ? null : data[k],
  }]));
/**
 * Запись профиля пакетом с журналом. opts:
 *  create — создание (setDoc), иначе правка (update);
 *  audit — поля записи журнала поверх правильных (undefined — убрать ключ);
 *  auditId — свой id записи журнала (по умолчанию — новый);
 *  noAudit — профиль с change_id, но записи журнала в пакете нет;
 *  db — свой контекст (например, ctxAt с auth_time).
 */
const staffWrite = async (who, uid, data, opts = {}) => {
  const prev = opts.create ? {} : (await storedDoc('staff', uid)) ?? {};
  const id = opts.auditId ?? newAuditId();
  const entry = {
    clinic_id: isDeleteSentinel(data.clinic_id) ? null : (data.clinic_id ?? prev.clinic_id),
    module: 'staff', entity: 'staff', entity_id: uid,
    action: opts.create ? 'create' : 'update',
    changes: pairsOf(prev, data),
    created_by: who, created_at: serverTimestamp(),
    ...(opts.audit ?? {}),
  };
  for (const k of Object.keys(entry)) if (entry[k] === undefined) delete entry[k];
  const db = opts.db ?? ctx(who);
  const b = writeBatch(db);
  const payload = { ...data, change_id: id };
  if (opts.create) b.set(doc(db, 'staff', uid), payload);
  else b.update(doc(db, 'staff', uid), payload);
  if (!opts.noAudit) b.set(doc(db, 'audit', id), entry);
  return b.commit();
};
/** Запись документа клиники пакетом с журналом этой клиники (5б, ТЗ 3.4). */
const clinicWrite = async (who, cid, data, opts = {}) => {
  const id = opts.auditId ?? newAuditId();
  const entry = {
    clinic_id: cid, module: 'clinics', entity: 'clinic', entity_id: cid, action: 'update',
    created_by: who, created_at: serverTimestamp(), ...(opts.audit ?? {}),
  };
  for (const k of Object.keys(entry)) if (entry[k] === undefined) delete entry[k];
  const db = opts.db ?? ctx(who);
  const b = writeBatch(db);
  b.update(doc(db, 'clinics', cid), { ...data, change_id: id });
  if (!opts.noAudit) b.set(doc(db, 'audit', id), entry);
  return b.commit();
};
/**
 * Запись настроек клиники пакетом с журналом этой клиники (5д, ТЗ 3.4, 4.5):
 * change_id — id записи audit того же пакета, module 'clinic_settings',
 * entity_id и clinic_id — id клиники. opts — как у staffWrite (create, audit,
 * auditId, noAudit, db).
 */
const settingsWrite = async (who, cid, data, opts = {}) => {
  const id = opts.auditId ?? newAuditId();
  const entry = {
    clinic_id: cid, module: 'clinic_settings', entity: 'clinic_settings', entity_id: cid,
    action: opts.create ? 'create' : 'update', created_by: who, created_at: serverTimestamp(),
    ...(opts.audit ?? {}),
  };
  for (const k of Object.keys(entry)) if (entry[k] === undefined) delete entry[k];
  const db = opts.db ?? ctx(who);
  const b = writeBatch(db);
  const payload = { ...data, change_id: id };
  if (opts.create) b.set(doc(db, 'clinic_settings', cid), payload);
  else b.update(doc(db, 'clinic_settings', cid), payload);
  if (!opts.noAudit) b.set(doc(db, 'audit', id), entry);
  return b.commit();
};
/** Поля блокировки (5б): вид, причина, кто и когда — вместе с disabled. */
const blockFields = (who, name, isSuper, kind = 'blocked') => ({
  disabled: true, disabled_kind: kind, blocked_reason: 'нарушение порядка работы',
  blocked_at: serverTimestamp(), blocked_by: who, blocked_by_name: name,
  blocked_by_super: isSuper,
});

// Касса клиники и её открытая смена (замок, docs/finance/PLAN.md §2.1).
// Денежный документ проходит, только если касса своей клиники держит ИМЕННО
// его смену. Эти две смены не закрывает ни один тест: на них держатся все
// платежи файла. Тесты открытия и закрытия смены заводят СВОИ кассы.
const REG_A = `${CLINIC_A}__main`;
const SH_A = 'sh-main-a';
const REG_B = `${CLINIC_B}__main`;
const SH_B = 'sh-main-b';
const inShiftA = { register_id: REG_A, shift_id: SH_A };
const inShiftB = { register_id: REG_B, shift_id: SH_B };

/** Снимок отчёта смены в форме ShiftReport.toMap (PLAN §2.3). */
const shiftReport = ({ opening = 0, counted = 0, expected = 0 } = {}) => ({
  v: 1,
  opening,
  income: { cash: 0, card: 0, transfer: 0, total: 0, count: 0 },
  refunds: { cash: 0, card: 0, transfer: 0, total: 0, count: 0 },
  expenses: { cash: 0, card: 0, transfer: 0, total: 0, count: 0 },
  withdrawals: { total: 0, count: 0 },
  deposits: { total: 0, count: 0 },
  adjustments: { in: 0, out: 0, count: 0 },
  expected_cash: expected,
  counted,
  difference: counted - expected,
  fiscal: { gap_count: 0, gap_ids: [] },
  debt_issued: 0,
  debt_collected: 0,
});

/** Правка закрытия смены — ровно то, что пишет клиент новой схемы. */
const closeShiftPatch = (uid, { opening = 0, counted = 0, expected = 0 } = {}, extra = {}) => ({
  status: 'closed',
  counted_amount: counted,
  expected_amount: expected,
  difference: counted - expected,
  closed_by: uid,
  closed_at: serverTimestamp(),
  report: shiftReport({ opening, counted, expected }),
  ...extra,
});

/**
 * Возврат новой схемы: документ payment_refunds + правка платежа ОДНИМ
 * пакетом (PLAN §2.7).
 */
//
// Накопленные возвраты по способам (refunded_cash/card/transfer) клиент
// пишет всегда; если правка их не называет, они заполняются так, как у
// ПЕРВОГО возврата по платежу: ровно части документа. Тесты второго и
// следующих возвратов задают их явно.
const refundBatch = (uid, payId, refId, refund, payPatch) => {
  const db = ctx(uid);
  const b = writeBatch(db);
  const patch = { ...payPatch };
  if ('refunded_amount' in patch) {
    for (const m of ['cash', 'card', 'transfer']) {
      if (!(`refunded_${m}` in patch)) {
        patch[`refunded_${m}`] = refund[`${m}_amount`] ?? 0;
      }
    }
  }
  b.set(doc(db, 'payment_refunds', refId), refund);
  b.update(doc(db, 'payments', payId), patch);
  return b.commit();
};

/** Документ возврата по умолчанию: 100 сом наличными, смена кассы A. */
const refundDocA = (payId, over = {}) => ({
  clinic_id: CLINIC_A,
  payment_id: payId,
  amount: 100,
  cash_amount: 100,
  card_amount: 0,
  transfer_amount: 0,
  reason: 'ошибочно проведён',
  refund_day: dayKey(),
  created_by: 'cashierA',
  created_at: serverTimestamp(),
  ...inShiftA,
  ...over,
});

/** Оплата приёма — платёж + отметка приёма одним пакетом (PLAN §2.5). */
const payVisitBatch = (uid, visitId, payId, payment, visitPatch = {}) => {
  const db = ctx(uid);
  const b = writeBatch(db);
  b.set(doc(db, 'payments', payId), payment);
  b.update(doc(db, 'visits', visitId), {
    status: 'paid', payment_id: payId, ...visitPatch,
  });
  return b.commit();
};

before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: 'cadmir-rules-test',
    firestore: { rules: readFileSync(RULES_PATH, 'utf8') },
  });
  // Профили и стартовые данные пишем в обход правил.
  await testEnv.withSecurityRulesDisabled(async (c) => {
    const db = c.firestore();
    for (const [uid, data] of Object.entries(STAFF)) {
      await setDoc(doc(db, 'staff', uid), data);
    }
    await setDoc(doc(db, 'clinics', CLINIC_A), { name: 'Клиника А' });
    await setDoc(doc(db, 'clinics', CLINIC_B), { name: 'Клиника Б' });
    await setDoc(doc(db, 'counters', `${CLINIC_A}__patients`), { seq: 10 });
    await setDoc(doc(db, 'counters', `${CLINIC_B}__patients`), { seq: 20 });
    for (const [clinic, reg, sh, who] of [
      [CLINIC_A, REG_A, SH_A, 'cashierA'],
      [CLINIC_B, REG_B, SH_B, 'cashierB'],
    ]) {
      await setDoc(doc(db, 'cash_shifts', sh), {
        clinic_id: clinic, register_id: reg, day: dayKey(), opening_amount: 0,
        status: 'open', opened_by: who,
      });
      await setDoc(doc(db, 'cash_registers', reg), {
        clinic_id: clinic, name: 'Основная касса', open_shift_id: sh,
        last_counted: null, last_closed_shift_id: null,
      });
    }
  });
});

after(async () => {
  await testEnv?.cleanup();
});

describe('Изоляция клиник', () => {
  it('карта чужой клиники не читается', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'patients', 'p-a'), {
        clinic_id: CLINIC_A,
        mrn: '00001',
      });
    });
    await assertSucceeds(getDoc(doc(ctx('regA'), 'patients', 'p-a')));
    await assertFails(getDoc(doc(ctx('regB'), 'patients', 'p-a')));
  });

  it('нельзя создать документ в чужой клинике', async () => {
    await assertFails(
      setDoc(doc(ctx('regB'), 'patients', 'p-x'), {
        clinic_id: CLINIC_A,
        mrn: '00002',
      }),
    );
  });

  it('отключённый сотрудник не читает ничего', async () => {
    await assertFails(getDoc(doc(ctx('disabledA'), 'patients', 'p-a')));
  });

  // Тест выше отказывает и без отключения: у disabledA нет patients.read.
  // Здесь — ровно то, на что у него ЕСТЬ права (касса), и отказ только из-за
  // disabled. Мутационная проверка показала, что снятие проверки disabled
  // в hasPerm/isActive не ловил ни один тест.
  it('отключённый кассир не видит кассу и не проводит платёж', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'p-dis'), {
        clinic_id: CLINIC_A, status: 'paid', total: 100, items: [],
        method: 'cash', day: dayKey(), created_by: 'cashierA',
      });
    });
    const pay = (uid) => ({
      clinic_id: CLINIC_A, patient_name: 'Иванов', items: [], total: 100,
      method: 'cash', status: 'paid', day: dayKey(), created_by: uid,
      created_at: serverTimestamp(), ...inShiftA,
    });
    await assertFails(getDoc(doc(ctx('disabledA'), 'payments', 'p-dis')));
    await assertFails(getDoc(doc(ctx('disabledA'), 'cash_registers', REG_A)));
    await assertFails(
      setDoc(doc(ctx('disabledA'), 'payments', 'p-dis-new'), pay('disabledA')),
    );
    // Зеркало: те же права у действующего кассира.
    await assertSucceeds(getDoc(doc(ctx('cashierA'), 'payments', 'p-dis')));
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-dis-ok'), pay('cashierA')),
    );
  });
});

describe('Счётчики (MRN и талоны)', () => {
  it('свой счётчик доступен', async () => {
    await assertSucceeds(
      getDoc(doc(ctx('regA'), 'counters', `${CLINIC_A}__patients`)),
    );
  });

  // Это была реальная дыра: правило не сверяло префикс имени документа с
  // клиникой сотрудника, поэтому чужую нумерацию карт можно было сломать.
  it('чужой счётчик не читается и не перезаписывается', async () => {
    await assertFails(
      getDoc(doc(ctx('regA'), 'counters', `${CLINIC_B}__patients`)),
    );
    await assertFails(
      setDoc(doc(ctx('regA'), 'counters', `${CLINIC_B}__patients`), { seq: 999 }),
    );
  });
});

describe('Реестр клиник', () => {
  it('своя клиника читается, чужая — нет', async () => {
    await assertSucceeds(getDoc(doc(ctx('regA'), 'clinics', CLINIC_A)));
    await assertFails(getDoc(doc(ctx('regA'), 'clinics', CLINIC_B)));
  });

  it('листинг всего реестра закрыт для обычного сотрудника', async () => {
    await assertFails(getDocs(collection(ctx('regA'), 'clinics')));
  });
});

describe('Касса: день операции', () => {
  const payment = (day) => ({
    clinic_id: CLINIC_A,
    status: 'paid',
    created_by: 'cashierA',
    created_at: serverTimestamp(),
    day,
    total: 500,
    items: [{ service: 'ОАК', price: 500, qty: 1 }],
    method: 'cash',
    patient_name: 'Иванов И.',
    ...inShiftA,
  });

  it('сегодняшний день принимается', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'pay-today'), payment(dayKey())),
    );
  });

  it('вчерашний день принимается (офлайн-синхронизация)', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'pay-yst'), payment(dayKey(-1))),
    );
  });

  // Ради этого правило и вводилось: выручку нельзя провести произвольным
  // числом и подложить в чужой отчётный период.
  it('прошлый месяц и следующий год отклоняются', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'pay-old'), payment('2020-01-15')),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'pay-future'), payment('2099-01-15')),
    );
  });

  it('чужой автор в created_by отклоняется', async () => {
    const p = { ...payment(dayKey()), created_by: 'regA' };
    await assertFails(setDoc(doc(ctx('cashierA'), 'payments', 'pay-spoof'), p));
  });

  // Окно теперь считается сравнением дат, а не пятью строками (предел в
  // 1000 выражений). Границы обязаны остаться прежними: [−3; +1] дня UTC.
  //
  // В открытую смену день дополнительно сверяется со сменой (ниже), поэтому
  // само окно проверяется на исключении «без смены» — там оно единственная
  // граница дня.
  it('границы окна дня: −3 и +1 — да, −4 и +2 — нет', async () => {
    const off = (day) => ({
      ...payment(day), created_by: 'adminA', shift_id: null,
      override_reason: 'Касса закрыта, пациент уезжает',
    });
    await assertSucceeds(
      setDoc(doc(ctx('adminA'), 'payments', 'pay-d-3'), off(dayKey(-3))),
    );
    await assertSucceeds(
      setDoc(doc(ctx('adminA'), 'payments', 'pay-d+1'), off(dayKey(1))),
    );
    await assertFails(
      setDoc(doc(ctx('adminA'), 'payments', 'pay-d-4'), off(dayKey(-4))),
    );
    await assertFails(
      setDoc(doc(ctx('adminA'), 'payments', 'pay-d+2'), off(dayKey(2))),
    );
    // В смену — +1 тоже да (часовой пояс).
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'pay-sd+1'), payment(dayKey(1))),
    );
  });

  // РАНЬШЕ 1–3 числа в ТЕКУЩУЮ открытую смену проводили платёж днём
  // прошлого месяца (окно −3 суток): выручка закрытого месяца менялась после
  // сдачи отчёта, а снимок смены и дневная аналитика расходились. Теперь
  // день документа в смене — не раньше дня смены минус сутки (сутки — часы
  // двух устройств около полуночи).
  describe('день документа в смене — не раньше дня смены минус сутки', () => {
    const REG_S10 = `${CLINIC_A}__s10`;
    before(async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        const db = c.firestore();
        // Смена, открытая позавчера и ещё не закрытая (многодневная).
        await setDoc(doc(db, 'cash_shifts', 'sh-s10-old'), {
          clinic_id: CLINIC_A, register_id: REG_S10, day: dayKey(-2),
          opening_amount: 0, status: 'open', opened_by: 'cashierA',
        });
        await setDoc(doc(db, 'cash_registers', REG_S10), {
          clinic_id: CLINIC_A, name: 'Касса S10', open_shift_id: 'sh-s10-old',
        });
        await setDoc(doc(db, 'payments', 'pay-s10-src'), {
          clinic_id: CLINIC_A, patient_name: 'Иванов', total: 500,
          items: [], method: 'cash', status: 'paid', day: dayKey(),
          created_by: 'cashierA', ...inShiftA,
        });
      });
    });

    it('платёж: позавчерашний день в сегодняшнюю смену — отказ, вчера и сегодня — да', async () => {
      await assertFails(
        setDoc(doc(ctx('cashierA'), 'payments', 'pay-s10-2'), payment(dayKey(-2))),
      );
      await assertSucceeds(
        setDoc(doc(ctx('cashierA'), 'payments', 'pay-s10-1'), payment(dayKey(-1))),
      );
      await assertSucceeds(
        setDoc(doc(ctx('cashierA'), 'payments', 'pay-s10-0'), payment(dayKey())),
      );
    });

    it('многодневная смена: сегодняшний платёж в смену, открытую позавчера, — да', async () => {
      await assertSucceeds(
        setDoc(doc(ctx('cashierA'), 'payments', 'pay-s10-multi'), {
          ...payment(dayKey()), register_id: REG_S10, shift_id: 'sh-s10-old',
        }),
      );
    });

    it('возврат: refund_day позавчера в сегодняшнюю смену — отказ, сегодня — да', async () => {
      const patch = (rid) => ({ refunded_amount: 100, last_refund_id: rid });
      await assertFails(
        refundBatch('cashierA', 'pay-s10-src', 'rf-s10-a',
          refundDocA('pay-s10-src', { refund_day: dayKey(-2) }), patch('rf-s10-a')),
      );
      await assertSucceeds(
        refundBatch('cashierA', 'pay-s10-src', 'rf-s10-b',
          refundDocA('pay-s10-src'), patch('rf-s10-b')),
      );
    });

    it('расход и внесение: тот же предел дня', async () => {
      const expense = (day) => ({
        clinic_id: CLINIC_A, amount: 100, category: 'Хозрасходы',
        method: 'cash', day, created_by: 'cashierA',
        created_at: serverTimestamp(), ...inShiftA,
      });
      await assertFails(
        setDoc(doc(ctx('cashierA'), 'cash_expenses', 'ex-s10-2'), expense(dayKey(-2))),
      );
      await assertSucceeds(
        setDoc(doc(ctx('cashierA'), 'cash_expenses', 'ex-s10-0'), expense(dayKey())),
      );
      const deposit = (day) => ({
        clinic_id: CLINIC_A, type: 'deposit', amount: 100, method: 'cash',
        reason: 'Размен', day, created_by: 'cashierA',
        created_at: serverTimestamp(), ...inShiftA,
      });
      await assertFails(
        setDoc(doc(ctx('cashierA'), 'cash_adjustments', 'adj-s10-2'), deposit(dayKey(-2))),
      );
      await assertSucceeds(
        setDoc(doc(ctx('cashierA'), 'cash_adjustments', 'adj-s10-0'), deposit(dayKey())),
      );
    });
  });

  it('день не в формате ГГГГ-ММ-ДД или несуществующий — отказ', async () => {
    const [y, m, d] = dayKey().split('-');
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'pay-fmt1'),
        payment(`${d}.${m}.${y}`)),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'pay-fmt2'), payment(`${y}-13-45`)),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'pay-fmt3'), payment(null)),
    );
  });
});

describe('Касса: возврат', () => {
  // Фикстура ПОЛНАЯ, как пишет клиент: refundFitsPayment сверяет клинику,
  // статус, способ/разбивку и итог платежа — неполная дала бы отказ по НЕ
  // ТОЙ причине.
  const pay = (over = {}) => ({
    clinic_id: CLINIC_A,
    status: 'paid',
    created_by: 'cashierA',
    created_at: new Date(),
    day: dayKey(),
    total: 1000,
    items: [{ service: 'Фиброскан', price: 1000, qty: 1 }],
    method: 'mixed',
    splits: { cash: 400, card: 600 },
    patient_name: 'Петров П.',
    ...inShiftA,
    ...over,
  });
  const full = (refId, over = {}) => ({
    refunded_amount: 1000,
    last_refund_id: refId,
    status: 'refunded',
    refund_day: dayKey(),
    refunded_by: 'cashierA',
    refunded_at: serverTimestamp(),
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const id of ['pay-ref', 'pay-ref-old', 'pay-splits']) {
        await setDoc(doc(db, 'payments', id), pay());
      }
      await setDoc(doc(db, 'payments', 'pay-b'), pay({
        clinic_id: CLINIC_B, created_by: 'cashierB', total: 100,
        items: [], method: 'cash', splits: null, patient_name: 'Без карты',
        ...inShiftB,
      }));
    });
  });

  it('старый путь — статус на платеже без документа возврата — закрыт', async () => {
    // Раньше возврат был только сменой статуса paid → refunded: без суммы,
    // без смены, с необязательной причиной. Новый клиент всегда пишет
    // payment_refunds; прямой запрос старого вида отклоняется — и в
    // минимальном виде, и со всеми полями, что писал прежний клиент.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'pay-ref-old'), {
        status: 'refunded',
        refund_day: dayKey(),
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'pay-ref-old'), {
        status: 'refunded',
        refunded_at: serverTimestamp(),
        refunded_by: 'cashierA',
        refund_day: dayKey(),
        refund_reason: 'ошибочно проведён',
        refund_shift_id: SH_A,
      }),
    );
  });

  it('полный возврат новой схемой — документ и платёж одним пакетом', async () => {
    // Зеркало предыдущего теста: тот же кассир, тот же платёж — путь есть.
    await assertSucceeds(
      refundBatch('cashierA', 'pay-ref', 'rf-full-1',
        refundDocA('pay-ref', { amount: 1000, cash_amount: 400, card_amount: 600 }),
        full('rf-full-1')),
    );
  });

  it('двойной возврат отклоняется', async () => {
    // pay-ref уже возвращён целиком: статус не paid, а сумма вышла бы за итог.
    await assertFails(
      refundBatch('cashierA', 'pay-ref', 'rf-full-2',
        refundDocA('pay-ref'),
        { refunded_amount: 1100, last_refund_id: 'rf-full-2' }),
    );
  });

  it('подмена splits при возврате отклоняется', async () => {
    // Наличный остаток кассы считается именно из splits — подмена позволила бы
    // вынуть наличные, не создав недостачи при сверке смены.
    await assertFails(
      refundBatch('cashierA', 'pay-splits', 'rf-spl',
        refundDocA('pay-splits', { amount: 1000, cash_amount: 400, card_amount: 600 }),
        full('rf-spl', { splits: { cash: 1000 } })),
    );
    // Зеркало: тот же пакет без подмены проходит.
    await assertSucceeds(
      refundBatch('cashierA', 'pay-splits', 'rf-spl',
        refundDocA('pay-splits', { amount: 1000, cash_amount: 400, card_amount: 600 }),
        full('rf-spl')),
    );
  });

  it('кассир без payments.refund вернуть не может', async () => {
    await assertFails(
      refundBatch('cashierB', 'pay-b', 'rf-b',
        refundDocA('pay-b', {
          clinic_id: CLINIC_B, amount: 100, created_by: 'cashierB', ...inShiftB,
        }),
        full('rf-b', { refunded_amount: 100, refunded_by: 'cashierB' })),
    );
  });
});

describe('Приёмы: маршрут статусов', () => {
  const visit = (status) => ({
    clinic_id: CLINIC_A,
    mrn: '00001',
    patient_name: 'Иванов И.',
    birth_year: 1980,
    status,
    queue_number: 1,
    day: dayKey(),
    created_by: 'regA',
  });

  // РАНЬШЕ здесь стоял тест «awaiting_payment → paid разрешён» — регистратор
  // без единого права кассы переводил приём в «оплачен» одной правкой
  // статуса. Это и была дыра «деньги без денег»: приём «оплачен», платежа
  // нет. Теперь тот же запрос — ОТКАЗ, а путь «оплачен» идёт через платёж.
  it('awaiting_payment → paid без платежа отклоняется', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-pay'), visit('awaiting_payment'));
    });
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-pay'), { status: 'paid' }),
    );
    // И со ссылкой на несуществующий платёж — тоже.
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-pay'), {
        status: 'paid', payment_id: 'нет-такого-платежа',
      }),
    );
  });

  it('awaiting_payment → paid — пакетом с платежом этого приёма', async () => {
    // Зеркало: тот же приём, кассир проводит платёж и отметку одним пакетом.
    await assertSucceeds(
      payVisitBatch('cashierA', 'v-pay', 'pv-route-1', {
        clinic_id: CLINIC_A, patient_name: 'Иванов И.', mrn: '00001',
        visit_id: 'v-pay', items: [{ service: 'Приём', price: 800, qty: 1 }],
        total: 800, method: 'cash', status: 'paid', day: dayKey(),
        created_by: 'cashierA', created_at: serverTimestamp(), ...inShiftA,
      }),
    );
  });

  it('awaiting_payment → cancelled разрешён', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-cancel'), visit('awaiting_payment'));
    });
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'visits', 'v-cancel'), {
        status: 'cancelled',
        cancel_reason: 'Пациент передумал',
      }),
    );
  });

  // Оплаченный приём закрывается возвратом в кассе, а не отменой: иначе
  // кассовый отчёт разойдётся со списком приёмов.
  it('paid → cancelled отклоняется', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-paid'), visit('paid'));
    });
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-paid'), { status: 'cancelled' }),
    );
  });

  it('done → paid (обратный переход) отклоняется', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-done'), visit('done'));
    });
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-done'), { status: 'paid' }),
    );
  });

  // Переход — разрешённый (отмена), чтобы отказ был ровно из-за
  // закреплённого поля: с «оплачен» без платежа тест прошёл бы по другой
  // причине.
  it('перенос приёма в другой день отклоняется', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-move'), visit('awaiting_payment'));
    });
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-move'), {
        status: 'cancelled',
        day: '2020-01-01',
      }),
    );
  });

  it('перебивание номера талона отклоняется', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-num'), visit('awaiting_payment'));
    });
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-num'), {
        status: 'cancelled',
        queue_number: 999,
      }),
    );
    // Зеркало: та же отмена без подмены номера проходит.
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'visits', 'v-num'), { status: 'cancelled' }),
    );
  });
});

describe('Журнал аудита', () => {
  it('append-only: править и удалять нельзя', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'audit', 'a1'), {
        clinic_id: CLINIC_A,
        created_by: 'regA',
        action: 'create',
      });
    });
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'audit', 'a1'), { action: 'delete' }),
    );
    await assertFails(deleteDoc(doc(ctx('directorA'), 'audit', 'a1')));
  });

  it('запись от чужого имени отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('regA'), 'audit', 'a2'), {
        clinic_id: CLINIC_A,
        created_by: 'cashierA',
        action: 'create',
        // Серверное время — чтобы отказ был именно из-за чужого автора.
        created_at: serverTimestamp(),
      }),
    );
  });
});

describe('Персонал', () => {
  it('сотрудник не выдаёт себе права', async () => {
    await assertFails(
      staffWrite('regA', 'regA', { is_superuser: true }),
    );
  });

  it('свой профиль читается', async () => {
    await assertSucceeds(getDoc(doc(ctx('regA'), 'staff', 'regA')));
  });

  it('чужой профиль обычным сотрудником не читается', async () => {
    await assertFails(getDoc(doc(ctx('regA'), 'staff', 'cashierA')));
  });
});

describe('Deny-by-default', () => {
  it('неописанная коллекция закрыта', async () => {
    await assertFails(
      setDoc(doc(ctx('regA'), 'encounters', 'e1'), { clinic_id: CLINIC_A }),
    );
    await assertFails(
      getDocs(query(collection(ctx('regA'), 'encounters'), where('clinic_id', '==', CLINIC_A))),
    );
  });
});

// Подстраховка: если describe-блоки выше по какой-то причине не выполнились,
// падение должно быть явным, а не «0 тестов, всё хорошо».
describe('Санити', () => {
  it('окружение эмулятора поднято', () => {
    assert.ok(testEnv, 'testEnv не инициализирован');
  });
});

describe('Справочник МКБ-10', () => {
  it('читается активным сотрудником своей клиники', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'icd_codes', 'i1'), {
        clinic_id: CLINIC_A,
        code: 'B18.2',
        title: 'Хронический вирусный гепатит C',
        active: true,
      });
    });
    await assertSucceeds(getDoc(doc(ctx('regA'), 'icd_codes', 'i1')));
    await assertFails(getDoc(doc(ctx('regB'), 'icd_codes', 'i1')));
  });

  it('править может только держатель catalog.manage', async () => {
    // У регистратора этого права нет: справочник диагнозов задаёт трактовку
    // когорт и отчётности, менять его стойка не должна.
    await assertFails(
      updateDoc(doc(ctx('regA'), 'icd_codes', 'i1'), { active: false }),
    );
    await assertFails(
      setDoc(doc(ctx('regA'), 'icd_codes', 'i2'), {
        clinic_id: CLINIC_A,
        code: 'K74.0',
        title: 'Фиброз печени',
      }),
    );
  });
});

describe('Реквизиты бланка в профиле', () => {
  it('сотрудник заводит СЕБЕ факсимиле и должность', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'staff', 'regA'), {
        signature_png: 'iVBORw0KGgo=',
        position: 'регистратор',
      }),
    );
  });

  // Точечность разрешения — главное в этом правиле: список изменяемых полей
  // ограничен, поэтому «заодно» повысить себя или воскреснуть из disabled
  // через тот же запрос нельзя.
  it('под видом подписи нельзя выдать себе права', async () => {
    await assertFails(
      staffWrite('regA', 'regA', {
        signature_png: 'iVBORw0KGgo=',
        is_superuser: true,
      }),
    );
    await assertFails(
      staffWrite('regA', 'regA', {
        signature_png: 'iVBORw0KGgo=',
        permissions: ['payments.refund'],
      }),
    );
    await assertFails(
      staffWrite('regA', 'regA', {
        signature_png: 'iVBORw0KGgo=',
        clinic_id: CLINIC_B,
      }),
    );
  });

  it('чужую подпись поставить нельзя', async () => {
    await assertFails(
      staffWrite('regA', 'cashierA', {
        signature_png: 'iVBORw0KGgo=',
      }),
    );
  });

  it('слишком большое факсимиле отклоняется', async () => {
    // Документ Firestore ограничен 1 MiB; профиль — не файловое хранилище.
    await assertFails(
      updateDoc(doc(ctx('regA'), 'staff', 'regA'), {
        signature_png: 'A'.repeat(300000),
      }),
    );
  });
});

describe('Заказы исследований', () => {
  // Назначение ссылается на ОПЛАЧЕННЫЙ приём того же пациента: без этого
  // «материал взят» (collected) не пройдёт в клинике с «Кассой», а без
  // collected назначение не попадёт в работу (фаза 0 «Ибн Сина»: хранимого
  // «оплачено» больше нет).
  const order = (status = 'ordered') => ({
    clinic_id: CLINIC_A,
    patient_id: 'p-a',
    patient_name: 'Иванов И.',
    visit_id: 'v-ord-paid',
    kind: 'analysis',
    analysis_type_name: 'ОАК (панель)',
    status,
    priority: 'routine',
    day: dayKey(),
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-ord-paid'), {
        clinic_id: CLINIC_A, patient_id: 'p-a', patient_name: 'Иванов И.',
        status: 'paid', payment_id: 'pay-ord-paid', day: dayKey(), queue_number: 1,
        mrn: '1', created_by: 'regA',
      });
      // Платёж приёма: «материал взят» читает и его (возвращённый не годится).
      await setDoc(doc(c.firestore(), 'payments', 'pay-ord-paid'), {
        clinic_id: CLINIC_A, visit_id: 'v-ord-paid', status: 'paid', total: 1000,
      });
    });
  });

  it('назначение создаётся только в статусе ordered', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('regA'), 'orders', 'o-new'), order()),
    );
    // Иначе заказ можно было бы создать сразу «выполненным», минуя оплату и
    // лабораторию — то есть вписать в отчётность работу, которой не было.
    await assertFails(
      setDoc(doc(ctx('regA'), 'orders', 'o-cheat'), order('resulted')),
    );
    // И сразу «оплаченным» — тоже нет.
    await assertFails(
      setDoc(doc(ctx('regA'), 'orders', 'o-cheat2'), order('paid')),
    );
  });

  it('заказ без карты пациента не создаётся', async () => {
    await assertFails(
      setDoc(doc(ctx('regA'), 'orders', 'o-nopat'), {
        ...order(),
        patient_id: '',
      }),
    );
  });

  it('маршрут статусов соблюдается', async () => {
    // «Оплачено» без денег — закрыто: об оплате говорит приём, а не заказ.
    await assertFails(
      updateDoc(doc(ctx('regA'), 'orders', 'o-new'), { status: 'paid' }),
    );
    // В работу — только после «материал взят».
    await assertFails(
      updateDoc(doc(ctx('regA'), 'orders', 'o-new'), { status: 'in_progress' }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'orders', 'o-new'), { status: 'collected' }),
    );
    // collected → resulted напрямую запрещён: результат вносится из «в работе».
    await assertFails(
      updateDoc(doc(ctx('regA'), 'orders', 'o-new'), { status: 'resulted' }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'orders', 'o-new'), { status: 'in_progress' }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'orders', 'o-new'), {
        status: 'resulted',
        result_id: 'a-1',
      }),
    );
    // Из resulted выхода нет.
    await assertFails(
      updateDoc(doc(ctx('regA'), 'orders', 'o-new'), { status: 'in_progress' }),
    );
  });

  it('заказ нельзя переписать на другого пациента', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'orders', 'o-swap'), order());
    });
    await assertFails(
      updateDoc(doc(ctx('regA'), 'orders', 'o-swap'), {
        status: 'cancelled',
        patient_id: 'p-other',
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('regA'), 'orders', 'o-swap'), {
        status: 'cancelled',
        analysis_type_name: 'Фиброскан',
      }),
    );
    // Зеркало: та же отмена без правки пациента и вида проходит.
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'orders', 'o-swap'), {
        status: 'cancelled',
        cancel_reason: 'Назначено ошибочно',
      }),
    );
  });

  it('без orders.write назначение не создать', async () => {
    // У кассира только orders.read: он видит, за что берёт деньги, но
    // назначать исследования не может.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'orders', 'o-cashier'), order()),
    );
  });

  it('чужая клиника заказ не видит', async () => {
    await assertFails(getDoc(doc(ctx('regB'), 'orders', 'o-swap')));
  });
});

describe('Врачебный приём (ЭМК)', () => {
  const enc = (status = 'draft') => ({
    clinic_id: CLINIC_A,
    patient_id: 'p-a',
    patient_name: 'Иванов И.',
    day: dayKey(),
    status,
  });

  it('приём создаётся черновиком', async () => {
    await assertSucceeds(setDoc(doc(ctx('doctorA'), 'encounters', 'e1'), enc()));
    // Сразу «подписанным» создать нельзя: подпись должна быть отдельным
    // осознанным действием, иначе неизменяемость ничего не значит.
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'encounters', 'e-signed'), enc('signed')),
    );
  });

  it('черновик правится и подписывается', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e1'), {
        complaints: 'слабость',
        icd_code: 'B18.2',
      }),
    );
    // Подпись несёт подписавшего: его uid и ФИО. Раньше тест подписывал
    // одним полем `status`, и тем самым закреплял модель, в которой
    // неизменяемая медицинская запись может быть подписана кем угодно и без
    // имени.
    await assertSucceeds(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e1'), {
        status: 'signed',
        signed_by: 'doctorA',
        signed_by_name: 'Иванов И.И.',
        signed_at: serverTimestamp(),
      }),
    );
  });

  // Главное правило модуля: подписанная медицинская запись неизменяема.
  it('подписанный приём не редактируется и не распечатывается обратно', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e1'), {
        complaints: 'переписано задним числом',
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e1'), { status: 'draft' }),
    );
  });

  it('приём нельзя перевесить на другого пациента или другой день', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'encounters', 'e2'), enc());
    });
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e2'), {
        patient_id: 'p-other',
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e2'), { day: '2020-01-01' }),
    );
  });

  it('медицинская запись не удаляется даже супер-админом', async () => {
    // НАЗВАНИЕ ОБЕЩАЛО БОЛЬШЕ УТВЕРЖДЕНИЯ: проверялся врач, а не супер-админ.
    // Если запрет когда-нибудь смягчат до isSuper() — а именно так выглядят
    // delete-правила половины остальных коллекций, — тест бы этого не заметил
    // и продолжил зеленеть под тем же именем.
    await assertFails(deleteDoc(doc(ctx('doctorA'), 'encounters', 'e2')));
    await assertFails(deleteDoc(doc(ctx('root'), 'encounters', 'e2')));
    await assertFails(deleteDoc(doc(ctx('platform'), 'encounters', 'e2')));
  });

  it('без encounters.write приём не завести', async () => {
    await assertFails(
      setDoc(doc(ctx('regA'), 'encounters', 'e-reg'), enc()),
    );
  });

  it('директор читает, но не пишет', async () => {
    await assertSucceeds(getDoc(doc(ctx('directorA'), 'encounters', 'e2')));
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'encounters', 'e2'), {
        complaints: 'правка директором',
      }),
    );
  });

  it('чужая клиника приём не видит', async () => {
    await assertFails(getDoc(doc(ctx('regB'), 'encounters', 'e2')));
  });
});

describe('Склад: партии и себестоимость', () => {
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'products', 'prod-1'), {
        clinic_id: CLINIC_A, name: 'Реактив АЛТ', unit: 'уп', stock: 10,
      });
      await setDoc(doc(db, 'stock_batches', 'batch-1'), {
        clinic_id: CLINIC_A, product_id: 'prod-1', qty: 10, remaining: 10,
        unit_cost: 1200, date: dayKey(),
      });
      await setDoc(doc(db, 'products', 'prod-b'), {
        clinic_id: CLINIC_B, name: 'Чужой товар', unit: 'шт', stock: 1,
      });
      await setDoc(doc(db, 'stock_batches', 'batch-b'), {
        clinic_id: CLINIC_B, product_id: 'prod-b', qty: 1, remaining: 1,
      });
    });
  });

  it('списывающий может уменьшить остаток товара', async () => {
    // Движение и `products.stock` пишутся ОДНОЙ транзакцией: без права на
    // правку остатка списание отклонялось бы целиком.
    await assertSucceeds(
      updateDoc(doc(ctx('nurseA'), 'products', 'prod-1'), {
        stock: 9, updated_by: 'nurseA',
      }),
    );
  });

  it('списывающий не может переименовать товар', async () => {
    await assertFails(
      updateDoc(doc(ctx('nurseA'), 'products', 'prod-1'), {
        name: 'Подменённое название',
      }),
    );
  });

  it('списывающий не может править товар вместе с остатком', async () => {
    // Иначе правку карточки можно было бы протащить «прицепом» к списанию.
    await assertFails(
      updateDoc(doc(ctx('nurseA'), 'products', 'prod-1'), {
        stock: 8, min_stock: 999,
      }),
    );
  });

  it('списывающий уменьшает остаток партии', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('nurseA'), 'stock_batches', 'batch-1'), {
        remaining: 5,
      }),
    );
  });

  it('списывающий не может переписать цену партии', async () => {
    // Цена — это себестоимость: правка расходом сделала бы отчёт по марже
    // управляемым с рабочего места медсестры.
    await assertFails(
      updateDoc(doc(ctx('nurseA'), 'stock_batches', 'batch-1'), {
        unit_cost: 1,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('nurseA'), 'stock_batches', 'batch-1'), {
        remaining: 4, unit_cost: 1,
      }),
    );
  });

  it('кладовщик заводит партию с ценой', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('storekeeperA'), 'stock_batches', 'batch-new'), {
        clinic_id: CLINIC_A, product_id: 'prod-1', qty: 5, remaining: 5,
        unit_cost: 1500, date: dayKey(),
      }),
    );
  });

  it('без прав склада партия не видна и не создаётся', async () => {
    await assertFails(getDoc(doc(ctx('cashierA'), 'stock_batches', 'batch-1')));
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'stock_batches', 'batch-x'), {
        clinic_id: CLINIC_A, product_id: 'prod-1', qty: 1, remaining: 1,
      }),
    );
  });

  it('чужая клиника не видит и не правит партии', async () => {
    await assertFails(getDoc(doc(ctx('nurseA'), 'stock_batches', 'batch-b')));
    await assertFails(
      updateDoc(doc(ctx('storekeeperA'), 'stock_batches', 'batch-b'), {
        remaining: 0,
      }),
    );
  });

  it('партию нельзя перебросить в другую клинику', async () => {
    await assertFails(
      updateDoc(doc(ctx('storekeeperA'), 'stock_batches', 'batch-1'), {
        clinic_id: CLINIC_B,
      }),
    );
  });
});

describe('Вложения: карточки файлов', () => {
  const att = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_id: 'pat-1',
    owner_kind: 'patient',
    owner_id: 'pat-1',
    name: 'Выписка.pdf',
    size: 120000,
    content_type: 'application/pdf',
    storage_path: `clinics/${CLINIC_A}/patients/pat-1/a-new`,
    day: dayKey(),
    deleted: false,
    created_by: 'doctorA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'attachments', 'a1'), att());
      await setDoc(doc(db, 'attachments', 'a-hide'), att());
      await setDoc(doc(db, 'attachments', 'a-b'), att({
        clinic_id: CLINIC_B,
        storage_path: `clinics/${CLINIC_B}/patients/pat-b/a-b`,
      }));
    });
  });

  it('врач загружает и читает вложение', async () => {
    await assertSucceeds(getDoc(doc(ctx('doctorA'), 'attachments', 'a1')));
    await assertSucceeds(
      setDoc(doc(ctx('doctorA'), 'attachments', 'a-doc'), att()),
    );
  });

  it('без attachments.write вложение не завести', async () => {
    // Медсестра видит файлы врача, но своих не добавляет.
    await assertSucceeds(getDoc(doc(ctx('nurseA'), 'attachments', 'a1')));
    await assertFails(
      setDoc(doc(ctx('nurseA'), 'attachments', 'a-nurse'), att()),
    );
  });

  it('вложение без пациента не создаётся', async () => {
    // Пациент — это то, по чему проверяется доступ и строится путь файла.
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'attachments', 'a-nopat'),
        att({ patient_id: '' })),
    );
  });

  it('вложение нельзя создать сразу скрытым', async () => {
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'attachments', 'a-pre'),
        att({ deleted: true })),
    );
  });

  it('скрыть можно только с причиной', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'attachments', 'a-hide'), {
        deleted: true,
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('doctorA'), 'attachments', 'a-hide'), {
        deleted: true, deleted_reason: 'загружен по ошибке',
      }),
    );
  });

  it('скрытое вложение не «воскрешается»', async () => {
    // Иначе файл можно было бы то показывать, то прятать задним числом.
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'attachments', 'a-hide'), {
        deleted: false,
      }),
    );
  });

  it('подменить файл, имя или пациента нельзя', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'attachments', 'a1'), {
        storage_path: `clinics/${CLINIC_A}/patients/pat-2/other`,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'attachments', 'a1'), { name: 'Другое.pdf' }),
    );
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'attachments', 'a1'), {
        deleted: true, deleted_reason: 'ок', patient_id: 'pat-999',
      }),
    );
  });

  it('вложение не удаляется даже супер-админом', async () => {
    // Запись о том, что файл был, остаётся в карте пациента навсегда.
    await assertFails(deleteDoc(doc(ctx('root'), 'attachments', 'a1')));
  });

  it('чужая клиника вложение не видит', async () => {
    await assertFails(getDoc(doc(ctx('doctorA'), 'attachments', 'a-b')));
  });

  it('вложение нельзя перебросить в другую клинику', async () => {
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'attachments', 'a-cross'),
        att({ clinic_id: CLINIC_B })),
    );
  });
});

describe('Фискализация: чек ККМ', () => {
  const pay = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов',
    items: [{ service: 'ОАК', price: 350, qty: 1 }],
    total: 350,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    shift_id: 'shift-1',
    created_by: 'cashierA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'payments', 'f-new'), pay());
      await setDoc(doc(db, 'payments', 'f-has'), pay({ fiscal_number: 'ККМ-777' }));
      await setDoc(doc(db, 'payments', 'f-refunded'), pay({
        status: 'refunded', fiscal_number: 'ККМ-1', refund_day: dayKey(),
      }));
      await setDoc(doc(db, 'payments', 'f-paid'), pay());
      await setDoc(doc(db, 'payments', 'f-refund-src'), pay({
        fiscal_number: 'ККМ-9',
      }));
      await setDoc(doc(db, 'cash_shifts', 'sh-gap'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 1000,
        status: 'open', opened_by: 'cashierA',
      });
      await setDoc(doc(db, 'cash_shifts', 'sh-gap2'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 1000,
        status: 'open', opened_by: 'cashierA',
      });
      await setDoc(doc(db, 'cash_shifts', 'sh-clean'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 1000,
        status: 'open', opened_by: 'cashierA',
      });
    });
  });

  it('кассир привязывает чек к платежу без чека', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-new'), {
        fiscal_number: 'ККМ-100', fiscal_attached_by: 'cashierA',
      }),
    );
  });

  it('уже привязанный чек переписать нельзя', async () => {
    // Иначе номер можно было бы поправить задним числом под проверку, и учёт
    // фискализации стал бы декоративным.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-has'), {
        fiscal_number: 'ККМ-подмена', fiscal_attached_by: 'cashierA',
      }),
    );
  });

  it('пустой номер за чек не считается', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-paid'), {
        fiscal_number: '', fiscal_attached_by: 'cashierA',
      }),
    );
  });

  it('под видом привязки чека нельзя поменять сумму или статус', async () => {
    // Список изменяемых ключей закрыт hasOnly — «заодно» протащить правку
    // состава чека невозможно.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-paid'), {
        fiscal_number: 'ККМ-101', fiscal_attached_by: 'cashierA', total: 1,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-paid'), {
        fiscal_number: 'ККМ-102', fiscal_attached_by: 'cashierA',
        status: 'refunded',
      }),
    );
  });

  it('чужим uid привязать чек нельзя', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-paid'), {
        fiscal_number: 'ККМ-103', fiscal_attached_by: 'regA',
      }),
    );
  });

  it('чек возврата — только у возвращённого платежа', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-paid'), {
        fiscal_refund_number: 'ККМ-В-1', fiscal_attached_by: 'cashierA',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-refunded'), {
        fiscal_refund_number: 'ККМ-В-1', fiscal_attached_by: 'cashierA',
      }),
    );
  });

  it('возврат не переписывает чек продажи', async () => {
    // Иначе через «возврат» можно было бы подменить номер фискализированной
    // продажи. Пакет — новой схемы, иначе отказ был бы из-за закрытого
    // старого пути, а не из-за чека.
    const refund = () => refundDocA('f-refund-src', {
      amount: 350, cash_amount: 350,
    });
    const patch = {
      refunded_amount: 350, last_refund_id: 'rf-fiscal-src',
      status: 'refunded', refund_day: dayKey(),
    };
    await assertFails(
      refundBatch('cashierA', 'f-refund-src', 'rf-fiscal-src', refund(), {
        ...patch, fiscal_number: 'ККМ-подмена',
      }),
    );
    await assertSucceeds(
      refundBatch('cashierA', 'f-refund-src', 'rf-fiscal-src', refund(), patch),
    );
  });

  // РАНЬШЕ: «смену с разрывом нельзя закрыть без объяснения». Это и
  // связывало внутреннюю смену с ККМ: каждый возврат без чека возврата давал
  // неустранимый «разрыв», и кассир в конце дня обязан был писать причину.
  // Теперь закрытие от ККМ не зависит (PLAN §2.2): пропущенные чеки — в
  // снимке (report.fiscal) и в реестре ККМ, где их и закрывают.
  it('смена с разрывом ККМ закрывается без объяснения разрыва', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'sh-gap'),
        closeShiftPatch('cashierA', { opening: 1000, counted: 1000, expected: 1000 },
          { fiscal_gap_count: 3 })),
    );
  });

  it('прежнее поле причины разрыва по-прежнему допустимо', async () => {
    // Старые экраны его пишут — мешать им незачем.
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'sh-gap2'),
        closeShiftPatch('cashierA', { opening: 1000, counted: 1000, expected: 1000 }, {
          fiscal_gap_count: 3,
          fiscal_gap_reason: 'ККМ не работала с 14:00, чеки пробьём утром',
        })),
    );
  });

  it('закрытие прежнего вида (без снимка, без автора и времени) отклоняется', async () => {
    // Раньше правило принимало любой difference: смена «сходилась» при любой
    // недостаче. Теперь без снимка отчёта и арифметики закрыть нельзя.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'sh-clean'), {
        status: 'closed', counted_amount: 1000, expected_amount: 1000,
        difference: 0,
      }),
    );
    // Зеркало: та же смена со снимком закрывается.
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'sh-clean'),
        closeShiftPatch('cashierA', { opening: 1000, counted: 1000, expected: 1000 })),
    );
  });

  it('чужая клиника чек не привязывает', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierB'), 'payments', 'f-paid'), {
        fiscal_number: 'ККМ-чужой', fiscal_attached_by: 'cashierB',
      }),
    );
  });
});

describe('Платформенный админ ≠ супер-админ клиники', () => {
  // Регресс на дыру, прожившую четыре волны: isPlatform() возвращал true для
  // ЛЮБОГО is_superuser. Каждой клинике-арендатору заводится свой супер-админ
  // (createClinicAdmin пишет ему is_platform_admin: false), поэтому арендатор
  // получал кросс-клиничное чтение картотеки, кассы и аудита всех клиник.
  //
  // Тестов на этот сценарий не было вовсе: изоляция проверялась только на
  // рядовых ролях, а единственный супер участвовал в одном ассерте про
  // вложения. Отсюда и живучесть дефекта.
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'patients', 'pat-b-secret'), {
        clinic_id: CLINIC_B, last_name: 'Чужой', first_name: 'Пациент',
      });
      await setDoc(doc(db, 'payments', 'pay-b-secret'), {
        clinic_id: CLINIC_B, patient_name: 'Чужой', total: 5000,
        method: 'cash', status: 'paid', day: dayKey(), items: [],
        created_by: 'cashierB',
      });
    });
  });

  it('супер клиники А НЕ читает пациента клиники Б', async () => {
    await assertFails(getDoc(doc(ctx('root'), 'patients', 'pat-b-secret')));
  });

  it('супер клиники А НЕ читает кассу клиники Б', async () => {
    await assertFails(getDoc(doc(ctx('root'), 'payments', 'pay-b-secret')));
  });

  it('супер клиники А НЕ читает персонал клиники Б', async () => {
    await assertFails(getDoc(doc(ctx('root'), 'staff', 'cashierB')));
  });

  it('супер клиники А НЕ управляет реестром клиник', async () => {
    await assertFails(
      updateDoc(doc(ctx('root'), 'clinics', CLINIC_B), { name: 'Захвачено' }),
    );
    await assertFails(
      setDoc(doc(ctx('root'), 'clinics', 'clinic-new'), { name: 'Своя' }),
    );
  });

  it('супер клиники А НЕ переезжает в чужую клинику через свой профиль', async () => {
    // Ключевая эскалация: сменив себе clinic_id, супер получил бы sameClinic()
    // в чужой клинике — то есть уже ЗАПИСЬ, а не только чтение.
    await assertFails(
      staffWrite('root', 'root', { clinic_id: CLINIC_B }),
    );
  });

  it('супер клиники А НЕ выдаёт себе платформенный флаг', async () => {
    await assertFails(
      staffWrite('root', 'root', { is_platform_admin: true }),
    );
  });

  it('супер клиники А остаётся полновластным ВНУТРИ своей клиники', async () => {
    // Сужение isPlatform() не должно отобрать у него собственную клинику.
    await assertSucceeds(getDoc(doc(ctx('root'), 'staff', 'cashierA')));
    await assertSucceeds(
      staffWrite('root', 'cashierA', { role: 'Кассир' }),
    );
  });

  it('владелец платформы читает данные любой клиники', async () => {
    // Кросс-клиничный надзор — это то, ради чего флаг существует.
    await assertSucceeds(
      getDoc(doc(ctx('platform'), 'patients', 'pat-b-secret')),
    );
    await assertSucceeds(getDoc(doc(ctx('platform'), 'staff', 'cashierB')));
  });

  it('владелец платформы управляет реестром клиник', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('platform'), 'clinics', CLINIC_B), { name: 'Клиника Б' }),
    );
  });
});

describe('Касса: платёж привязан к настоящей смене', () => {
  // Поле shift_id проставляет КЛИЕНТ, а на нём держится сверка кассы. Без
  // проверки платёж можно записать в чужую или уже закрытую смену — и
  // расхождение закрытой смены, уже сохранённое в её документе, разъедется.
  //
  // Теперь мало и того, чтобы смена была открыта: её обязана держать касса
  // своей клиники (замок cash_registers.open_shift_id, PLAN §2.1).
  const pay = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов',
    items: [{ service: 'ОАК', price: 350, qty: 1 }],
    total: 350,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    created_by: 'cashierA',
    created_at: serverTimestamp(),
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'cash_shifts', 'sh-open-a'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 0,
        status: 'open', opened_by: 'cashierA',
      });
      await setDoc(doc(db, 'cash_shifts', 'sh-closed-a'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 0,
        status: 'closed', opened_by: 'cashierA', counted_amount: 0,
      });
      await setDoc(doc(db, 'cash_shifts', 'sh-open-b'), {
        clinic_id: CLINIC_B, day: dayKey(), opening_amount: 0,
        status: 'open', opened_by: 'cashierB',
      });
      // Касса, замок которой указывает на уже закрытую смену (так бывает
      // только после ручной миграции): платёж туда не должен пройти.
      await setDoc(doc(db, 'cash_registers', `${CLINIC_A}__stale`), {
        clinic_id: CLINIC_A, name: 'Устаревший замок', open_shift_id: 'sh-closed-a',
      });
    });
  });

  it('платёж в смену, которую держит касса своей клиники, проходит', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-ok'), pay(inShiftA)),
    );
  });

  // РАНЬШЕ здесь стоял тест «платёж без смены по-прежнему проходит»: правила
  // пропускали платёж без shift_id, и «нет смены — нет денег» держалось
  // только на клиенте. Прямой запрос проводил выручку мимо любой сверки.
  it('платёж без смены отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-noshift'), pay()),
    );
    // Касса без смены (только register_id) — тоже.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-noshift2'),
        pay({ register_id: REG_A })),
    );
  });

  it('открытая смена, которую касса НЕ держит, не годится', async () => {
    // Вторая открытая смена (гонка двух устройств до появления замка) —
    // ровно тот случай, ради которого замок заведён.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-unlocked'),
        pay({ register_id: REG_A, shift_id: 'sh-open-a' })),
    );
  });

  it('платёж в ЗАКРЫТУЮ смену отклоняется — даже если её «держит» замок', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-closed'),
        pay({ register_id: REG_A, shift_id: 'sh-closed-a' })),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-stale'),
        pay({ register_id: `${CLINIC_A}__stale`, shift_id: 'sh-closed-a' })),
    );
  });

  it('платёж в смену или кассу ЧУЖОЙ клиники отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-foreign'),
        pay({ register_id: REG_A, shift_id: 'sh-open-b' })),
    );
    // Касса B держит свою смену — но платёж клиники A в неё не попадёт.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-foreign2'), pay(inShiftB)),
    );
  });

  it('платёж в несуществующую смену или кассу отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-ghost'),
        pay({ register_id: REG_A, shift_id: 'нет-такой-смены' })),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-ghost2'),
        pay({ register_id: `${CLINIC_A}__nope`, shift_id: SH_A })),
    );
  });

  it('created_at — только серверное время', async () => {
    // По нему потом судят о сроках; время устройства подделывается.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-time'),
        pay({ ...inShiftA, created_at: new Date('2026-01-01T00:00:00Z') })),
    );
  });
});

describe('Касса: исключение «без смены» (cash.override)', () => {
  // PLAN §2.8: при закрытой кассе платить может только держатель
  // cash.override (директор, администратор), с причиной от 10 символов и БЕЗ
  // смены — такая запись помечена причиной в отчётах. Остальным — отказ.
  const pay = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов',
    items: [{ service: 'ОАК', price: 350, qty: 1 }],
    total: 350,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    created_by: uid,
    created_at: serverTimestamp(),
    ...over,
  });

  it('администратор проводит платёж без смены с причиной', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('adminA'), 'payments', 'ov-ok'), pay('adminA', {
        register_id: REG_A,
        override_reason: 'Касса закрыта, пациент уезжает',
      })),
    );
  });

  it('короткая причина или её отсутствие — отказ', async () => {
    await assertFails(
      setDoc(doc(ctx('adminA'), 'payments', 'ov-short'), pay('adminA', {
        override_reason: 'срочно',
      })),
    );
    await assertFails(
      setDoc(doc(ctx('adminA'), 'payments', 'ov-none'), pay('adminA')),
    );
  });

  it('кассир без cash.override исключением не пользуется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'ov-cashier'), pay('cashierA', {
        override_reason: 'Касса закрыта, пациент уезжает',
      })),
    );
  });

  it('исключение — только БЕЗ смены: в закрытую смену им не попасть', async () => {
    // Иначе через исключение дописывали бы деньги в уже сведённую смену.
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'cash_shifts', 'ov-closed'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 0,
        status: 'closed', opened_by: 'cashierA',
      });
    });
    await assertFails(
      setDoc(doc(ctx('adminA'), 'payments', 'ov-into-closed'), pay('adminA', {
        register_id: REG_A,
        shift_id: 'ov-closed',
        override_reason: 'Касса закрыта, пациент уезжает',
      })),
    );
  });
});

describe('Нормы расхода на услугу', () => {
  const norm = (over = {}) => ({
    clinic_id: CLINIC_A,
    service_id: 'svc-oak',
    service_name: 'ОАК',
    product_id: 'prod-1',
    product_name: 'Реактив',
    qty_per_service: 2,
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'service_materials', 'n1'), norm());
      await setDoc(doc(db, 'service_materials', 'n-b'), norm({
        clinic_id: CLINIC_B,
      }));
    });
  });

  it('ведущий прайс заводит норму', async () => {
    // Норма — ценообразующая величина; разводить её с ценой по разным ролям
    // значит гарантировать расхождение.
    await assertSucceeds(
      setDoc(doc(ctx('receptionA'), 'service_materials', 'n-new'), norm()),
    );
  });

  it('нулевая и отрицательная норма отклоняются', async () => {
    // Ноль молча обнулил бы себестоимость услуги.
    await assertFails(
      setDoc(doc(ctx('receptionA'), 'service_materials', 'n-zero'),
        norm({ qty_per_service: 0 })),
    );
    await assertFails(
      setDoc(doc(ctx('receptionA'), 'service_materials', 'n-neg'),
        norm({ qty_per_service: -1 })),
    );
  });

  it('норма без услуги или без товара отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('receptionA'), 'service_materials', 'n-nosvc'),
        norm({ service_id: '' })),
    );
    await assertFails(
      setDoc(doc(ctx('receptionA'), 'service_materials', 'n-noprod'),
        norm({ product_id: '' })),
    );
  });

  it('услугу и товар у существующей нормы менять нельзя', async () => {
    // Это была бы уже ДРУГАЯ норма, а история правок связала бы её со старой.
    await assertFails(
      updateDoc(doc(ctx('receptionA'), 'service_materials', 'n1'), {
        service_id: 'svc-другая',
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('receptionA'), 'service_materials', 'n1'), {
        product_id: 'prod-другой',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('receptionA'), 'service_materials', 'n1'), {
        qty_per_service: 3,
      }),
    );
  });

  it('без права вести прайс норму не завести', async () => {
    // Кассир видит цены, но не задаёт себестоимость.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'service_materials', 'n-cash'), norm()),
    );
  });

  it('склад видит нормы, но не правит', async () => {
    // Кладовщику норма нужна, чтобы понимать расход; менять её — не его дело.
    await assertSucceeds(
      getDoc(doc(ctx('storekeeperA'), 'service_materials', 'n1')),
    );
    await assertFails(
      updateDoc(doc(ctx('storekeeperA'), 'service_materials', 'n1'), {
        qty_per_service: 99,
      }),
    );
  });

  it('чужая клиника нормы не видит и не правит', async () => {
    await assertFails(getDoc(doc(ctx('receptionA'), 'service_materials', 'n-b')));
    await assertFails(
      setDoc(doc(ctx('receptionA'), 'service_materials', 'n-cross'),
        norm({ clinic_id: CLINIC_B })),
    );
  });
});

describe('Касса: скидки', () => {
  // Скидка — единственный способ легально провести меньше денег, чем стоит
  // услуга. Поэтому у неё отдельное право и обязательное основание: иначе
  // сумма меньше, объяснения нет, а в отчёте виден только итог.
  const pay = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов',
    items: [{ service: 'ОАК', price: 350, qty: 1 }],
    total: 350,
    gross_total: 350,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    created_by: 'cashierDiscountA',
    created_at: serverTimestamp(),
    ...inShiftA,
    ...over,
  });

  it('со скидочным правом и основанием чек проходит', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('cashierDiscountA'), 'payments', 'd-ok'),
        pay({ total: 300, gross_total: 350, discount_reason: 'пенсионеру' })),
    );
  });

  it('без права на скидку чек со скидкой отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-noperm'),
        pay({
          created_by: 'cashierA', total: 300, gross_total: 350,
          discount_reason: 'пенсионеру',
        })),
    );
  });

  it('скидка без основания отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierDiscountA'), 'payments', 'd-noreason'),
        pay({ total: 300, gross_total: 350 })),
    );
    await assertFails(
      setDoc(doc(ctx('cashierDiscountA'), 'payments', 'd-shortreason'),
        pay({ total: 300, gross_total: 350, discount_reason: '-' })),
    );
  });

  it('«скидка» с отрицательным знаком (наценка) отклоняется', async () => {
    // gross_total меньше total означал бы наценку мимо прайса.
    await assertFails(
      setDoc(doc(ctx('cashierDiscountA'), 'payments', 'd-markup'),
        pay({ total: 400, gross_total: 350, discount_reason: 'наценка' })),
    );
  });

  it('отрицательный итог отклоняется', async () => {
    // Иначе «продажа» стала бы выдачей денег из кассы.
    await assertFails(
      setDoc(doc(ctx('cashierDiscountA'), 'payments', 'd-negative'),
        pay({ total: -100, gross_total: 350, discount_reason: 'ошибка' })),
    );
  });

  it('чек БЕЗ скидки проходит и без скидочного права', async () => {
    // Обычная работа кассира не должна требовать нового права.
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-plain'),
        pay({ created_by: 'cashierA' })),
    );
  });

  it('возврат не переписывает скидку и её основание', async () => {
    // Иначе возврат стал бы способом задним числом «объяснить» скидку.
    // Пакет — новой схемы: старый путь закрыт сам по себе, и отказ был бы
    // не из-за скидки.
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'd-refund'),
        pay({ total: 300, gross_total: 350, discount_reason: 'пенсионеру',
          created_at: new Date() }));
    });
    const refund = () => refundDocA('d-refund', { amount: 300, cash_amount: 300 });
    const patch = {
      refunded_amount: 300, last_refund_id: 'rf-disc',
      status: 'refunded', refund_day: dayKey(),
    };
    await assertFails(
      refundBatch('cashierA', 'd-refund', 'rf-disc', refund(), {
        ...patch, discount_reason: 'другое основание',
      }),
    );
    await assertFails(
      refundBatch('cashierA', 'd-refund', 'rf-disc', refund(), {
        ...patch, gross_total: 300,
      }),
    );
    await assertSucceeds(
      refundBatch('cashierA', 'd-refund', 'rf-disc', refund(), patch),
    );
  });

  it('способ оплаты — из перечня, разбивка — только у смешанного', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-method'),
        pay({ created_by: 'cashierA', method: 'barter' })),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-splits-card'),
        pay({ created_by: 'cashierA', method: 'card', splits: { cash: 350 } })),
    );
    // Отрицательная наличная часть уменьшила бы ожидаемый остаток ящика.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-splits-neg'),
        pay({ created_by: 'cashierA', method: 'mixed',
          splits: { cash: -150, card: 500 } })),
    );
    // Разбивка не сходится с итогом.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-splits-sum'),
        pay({ created_by: 'cashierA', method: 'mixed',
          splits: { cash: 100, card: 100 } })),
    );
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-splits-ok'),
        pay({ created_by: 'cashierA', method: 'mixed',
          splits: { cash: 150, card: 200 },
          cash_amount: 150, card_amount: 200, transfer_amount: 0 })),
    );
  });

  it('разбивка по способам (cash_amount…) обязана совпасть со способом', async () => {
    // «Наличный» чек с cash_amount = 0 вынул бы деньги из ожидаемого остатка.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-parts'),
        pay({ created_by: 'cashierA', cash_amount: 0, card_amount: 350,
          transfer_amount: 0 })),
    );
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-parts-ok'),
        pay({ created_by: 'cashierA', cash_amount: 350, card_amount: 0,
          transfer_amount: 0 })),
    );
  });

  it('набор ключей платежа закрыт: возврат на создании не протащить', async () => {
    // Раньше платёж создавали сразу с refund_day — и отчёт считал его и
    // приходом, и возвратом.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-keys'),
        pay({ created_by: 'cashierA', refund_day: dayKey() })),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-keys2'),
        pay({ created_by: 'cashierA', refunded_amount: 350 })),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'd-keys3'),
        pay({ created_by: 'cashierA', anything: 1 })),
    );
  });
});

describe('Касса: счета и задолженность', () => {
  // Счёт говорит, что оказано и сколько должны; платёж — сколько денег пришло.
  // Правка суммы задним числом либо создала бы долг из ничего, либо списала бы
  // существующий, поэтому состав и сумма неизменны.
  // Ровно то, что пишет buildInvoiceDoc: набор ключей при создании закрыт.
  const inv = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов',
    items: [{ service: 'Пакет', price: 5000, qty: 1 }],
    total: 5000,
    gross_total: 5000,
    status: 'open',
    day: dayKey(),
    paid_amount: 0,
    created_by: 'cashierA',
    created_at: serverTimestamp(),
    ...inShiftA,
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'invoices', 'inv-1'), inv());
      await setDoc(doc(db, 'invoices', 'inv-2'), inv());
      await setDoc(doc(db, 'invoices', 'inv-3'), inv());
      await setDoc(doc(db, 'invoices', 'inv-paid'), inv({ status: 'paid' }));
      await setDoc(doc(db, 'invoices', 'inv-b'), inv({ clinic_id: CLINIC_B }));
    });
  });

  it('кассир выставляет счёт', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'invoices', 'inv-new'), inv()),
    );
  });

  it('счёт на ноль или минус не выставить', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'invoices', 'inv-zero'), inv({ total: 0 })),
    );
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'invoices', 'inv-neg'), inv({ total: -100 })),
    );
  });

  it('счёт без открытой смены не выставить', async () => {
    // PLAN §2.9: долг заводится только при открытой кассе.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'invoices', 'inv-noshift'),
        inv({ register_id: null, shift_id: null })),
    );
  });

  it('сумму и состав счёта переписать нельзя', async () => {
    // По счёту уже могли принять деньги: правка суммы создала бы долг из
    // ничего или списала бы существующий. Переход — разрешённое
    // аннулирование с правом и причиной, чтобы отказ был из-за суммы.
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-1'), {
        status: 'cancelled', cancel_reason: 'ошибка оформления', total: 100,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-1'), {
        status: 'cancelled', cancel_reason: 'ошибка оформления',
        items: [{ service: 'Другое', price: 1, qty: 1 }],
      }),
    );
  });

  // РАНЬШЕ: «счёт закрывается оплатой» — одной правкой статуса, без единого
  // платежа. Долг исчезал с экрана бесследно, то есть кассир списывал его в
  // обход права на списание. Теперь тот же запрос — ОТКАЗ.
  it('счёт без платежа «оплаченным» не сделать', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-1'), { status: 'paid' }),
    );
    // Ссылка на УЖЕ ПРОВЕДЁННЫЙ платёж ДРУГОГО счёта — тоже нет, даже с
    // правильными paid_amount и отметкой автора.
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'pay-other-inv'), {
        clinic_id: CLINIC_A, status: 'paid', invoice_id: 'inv-3', total: 5000,
        items: [], method: 'cash', day: dayKey(), created_by: 'cashierA',
      });
    });
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-1'), {
        status: 'paid', settle_payment_id: 'pay-other-inv',
        paid_amount: 5000, last_payment_id: 'pay-other-inv',
        settled_by: 'cashierA', settled_at: serverTimestamp(),
      }),
    );
  });

  it('счёт закрывается платежом по нему — одним пакетом', async () => {
    const db = ctx('cashierA');
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-inv-1'), {
      clinic_id: CLINIC_A, patient_name: 'Иванов', invoice_id: 'inv-1',
      items: [{ service: 'Оплата долга', price: 5000, qty: 1 }], total: 5000,
      method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierA',
      created_at: serverTimestamp(), ...inShiftA,
    });
    b.update(doc(db, 'invoices', 'inv-1'), {
      paid_amount: 5000, last_payment_id: 'pay-inv-1',
      status: 'paid', settle_payment_id: 'pay-inv-1',
      settled_by: 'cashierA', settled_at: serverTimestamp(),
    });
    await assertSucceeds(b.commit());
  });

  it('по закрытому или аннулированному счёту деньги не принимаются', async () => {
    // Иначе «долг» гасили бы повторно: платёж ушёл бы в счёт, которого уже
    // нет в задолженности. Пакет — полный (с правкой счёта), чтобы отказ
    // был из-за статуса, а не из-за пропущенной правки.
    const db = ctx('cashierA');
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-inv-paid'), {
      clinic_id: CLINIC_A, patient_name: 'Иванов', invoice_id: 'inv-paid',
      items: [{ service: 'Оплата долга', price: 100, qty: 1 }], total: 100,
      method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierA',
      created_at: serverTimestamp(), ...inShiftA,
    });
    b.update(doc(db, 'invoices', 'inv-paid'), {
      paid_amount: 100, last_payment_id: 'pay-inv-paid',
    });
    await assertFails(b.commit());
    // Зеркало: частичная оплата открытого счёта (статус не меняется).
    const db2 = ctx('cashierA');
    const b2 = writeBatch(db2);
    b2.set(doc(db2, 'payments', 'pay-inv-part'), {
      clinic_id: CLINIC_A, patient_name: 'Иванов', invoice_id: 'inv-3',
      items: [{ service: 'Оплата долга', price: 100, qty: 1 }], total: 100,
      method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierA',
      created_at: serverTimestamp(), ...inShiftA,
    });
    b2.update(doc(db2, 'invoices', 'inv-3'), {
      paid_amount: 100, last_payment_id: 'pay-inv-part',
    });
    await assertSucceeds(b2.commit());
  });

  it('аннулировать можно только с причиной', async () => {
    // Роль с правом скидки: само ПРАВО на списание проверяется отдельным
    // блоком ниже, здесь проверяется только обязательность причины. Раньше
    // тест был написан на `cashierA` и тем самым закреплял модель, в которой
    // долг списывает любой, кто принимает оплату.
    const who = { cancelled_by: 'cashierDiscountA', cancelled_at: serverTimestamp() };
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-2'), {
        status: 'cancelled', ...who,
      }),
    );
    // Причина из одних пробелов — не причина.
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-2'), {
        status: 'cancelled', cancel_reason: '     ', ...who,
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-2'), {
        status: 'cancelled', cancel_reason: 'ошибка оформления', ...who,
      }),
    );
  });

  it('закрытый счёт не «воскресает»', async () => {
    // Иначе оплаченный счёт можно было бы снова сделать долгом.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-paid'), {
        status: 'open',
      }),
    );
  });

  it('счёт не удаляется даже супер-админом', async () => {
    // Он основание для долга: убрать бесследно значит переписать историю.
    await assertFails(deleteDoc(doc(ctx('root'), 'invoices', 'inv-3')));
  });

  it('чужая клиника счёт не видит и не правит', async () => {
    await assertFails(getDoc(doc(ctx('cashierA'), 'invoices', 'inv-b')));
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'invoices', 'inv-cross'),
        inv({ clinic_id: CLINIC_B })),
    );
  });

  it('без права кассы счёт не завести', async () => {
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'invoices', 'inv-doc'),
        inv({ created_by: 'doctorA' })),
    );
  });
});

describe('Зарплата: процент специалиста', () => {
  // Главное свойство — идемпотентность: id документа собран из клиники,
  // специалиста и периода, поэтому второй раз за тот же месяц начислить
  // невозможно физически, а не «интерфейс не даст».
  const run = (over = {}) => ({
    clinic_id: CLINIC_A,
    performer_id: 'doctorA',
    performer_name: 'Сидорова А. А.',
    from_iso: '2026-08-01',
    to_iso: '2026-08-31',
    revenue: 50000,
    percent: 20,
    amount: 10000,
    created_by: 'directorA',
    ...over,
  });

  const ID = `${CLINIC_A}__doctorA__2026-08-01_2026-08-31`;
  // Отметку «выплачено» ставим на СВОЁМ начислении: ID ждёт выплаты в блоке
  // «Начисление процента: выплата доходит до кассы».
  const ID_MARK = `${CLINIC_A}__labA__2026-08-01_2026-08-31`;

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payroll_runs', ID), run());
      await setDoc(doc(c.firestore(), 'payroll_runs', ID_MARK),
        run({ performer_id: 'labA', performer_name: 'Лаборант' }));
    });
  });

  it('директор начисляет процент', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('directorA'), 'payroll_runs',
        `${CLINIC_A}__doctorA__2026-09-01_2026-09-30`),
        run({ from_iso: '2026-09-01', to_iso: '2026-09-30' })),
    );
  });

  it('ставка вне 0–100 отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', 'pr-bad'),
        run({ percent: 150 })),
    );
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', 'pr-neg'),
        run({ percent: -1 })),
    );
  });

  it('нулевое и отрицательное начисление отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', 'pr-zero'),
        run({ amount: 0 })),
    );
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', 'pr-minus'),
        run({ amount: -5000 })),
    );
  });

  it('сумму и выработку начисления переписать нельзя', async () => {
    // Через месяц платежи могут вернуть, а ставку поменять — расчёт обязан
    // оставаться воспроизводимым.
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID), { amount: 99999 }),
    );
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID), { revenue: 1 }),
    );
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID), { percent: 90 }),
    );
  });

  it('отметка о выплате разрешена — серверным временем и от своего имени', async () => {
    // Отметка без paid_at (как раньше проверял этот тест) — уже не отметка:
    // правило требует момент выплаты.
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID_MARK), {
        paid_by: 'directorA',
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID_MARK), {
        paid_at: serverTimestamp(), paid_by: 'accountantA',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID_MARK), {
        paid_at: serverTimestamp(), paid_by: 'directorA',
        paid_by_name: 'Директор',
      }),
    );
  });

  it('отметку «выплачено» нельзя снять или переписать', async () => {
    // Раньше снятие paid_at было обычной правкой — и после него ветка
    // выплаты снова пропускала расход: вторая выплата по тому же начислению.
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID_MARK), {
        paid_at: null,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID_MARK), {
        paid_at: serverTimestamp(),
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('root'), 'payroll_runs', ID_MARK), {
        paid_by_name: 'Другой',
      }),
    );
  });

  it('dashboard.view больше не даёт начислять процент', async () => {
    // Право экрана молча значило «начислять и выплачивать зарплату».
    await assertFails(
      setDoc(doc(ctx('directorOldA'), 'payroll_runs',
        `${CLINIC_A}__doctorA__2026-10-01_2026-10-31`),
        run({ from_iso: '2026-10-01', to_iso: '2026-10-31',
          created_by: 'directorOldA' })),
    );
  });

  it('главный бухгалтер начисляет процент (payroll.manage)', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('accountantA'), 'payroll_runs',
        `${CLINIC_A}__doctorA__2026-11-01_2026-11-30`),
        run({ from_iso: '2026-11-01', to_iso: '2026-11-30',
          created_by: 'accountantA' })),
    );
    // И читает ставки для «Выработки» — без dashboard.view.
    await assertSucceeds(getDoc(doc(ctx('accountantA'), 'staff', 'doctorA')));
    await assertFails(getDoc(doc(ctx('accountantA'), 'staff', 'cashierB')));
  });

  it('начисление не удаляется даже супер-админом', async () => {
    // Удаление открыло бы возможность заплатить за тот же период второй раз.
    await assertFails(deleteDoc(doc(ctx('root'), 'payroll_runs', ID)));
  });

  it('кассир начислять не может', async () => {
    // Процент — директорская операция: кассир видит деньги, но не распределяет.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payroll_runs', 'pr-cash'),
        run({ created_by: 'cashierA' })),
    );
  });

  it('чужая клиника начисление не видит и не создаёт', async () => {
    await assertFails(getDoc(doc(ctx('regB'), 'payroll_runs', ID)));
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', 'pr-cross'),
        run({ clinic_id: CLINIC_B })),
    );
  });
});

describe('Курсы противовирусной терапии', () => {
  // Курс определяет дату SVR12, по которой судят об излечении. Сдвиг схемы,
  // длительности или даты начала смещает контрольные точки, и пациента позовут
  // на анализ не вовремя — результат станет непригодным для суждения.
  const course = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_id: 'pat-1',
    patient_name: 'Иванов',
    regimen: 'Софосбувир 400 мг + даклатасвир 60 мг',
    weeks: 12,
    start_iso: '2026-01-01',
    status: 'planned',
    created_by: 'doctorA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'treatment_courses', 'tc-planned'), course());
      await setDoc(doc(db, 'treatment_courses', 'tc-active'),
        course({ status: 'active' }));
      await setDoc(doc(db, 'treatment_courses', 'tc-active2'),
        course({ status: 'active' }));
      await setDoc(doc(db, 'treatment_courses', 'tc-done'),
        course({ status: 'completed' }));
      await setDoc(doc(db, 'treatment_courses', 'tc-b'),
        course({ clinic_id: CLINIC_B }));
    });
  });

  it('врач назначает курс', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-new'), course()),
    );
  });

  it('регистратура терапию не выписывает', async () => {
    await assertFails(
      setDoc(doc(ctx('regA'), 'treatment_courses', 'tc-reg'),
        course({ created_by: 'regA' })),
    );
  });

  it('опечатка в числе недель отклоняется', async () => {
    // 120 вместо 12 сдвинуло бы SVR12 на годы вперёд.
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-typo'),
        course({ weeks: 120 })),
    );
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-zero'),
        course({ weeks: 0 })),
    );
  });

  it('курс нельзя создать сразу завершённым', async () => {
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-pre'),
        course({ status: 'completed' })),
    );
  });

  it('схему, длительность и дату начала переписать нельзя', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-active'), {
        status: 'completed', weeks: 24,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-active'), {
        status: 'completed', start_iso: '2026-05-01',
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-active'), {
        status: 'completed', regimen: 'Другая схема',
      }),
    );
  });

  it('курс завершается из «идёт»', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-active'), {
        status: 'completed',
      }),
    );
  });

  it('прервать можно только с причиной', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-active2'), {
        status: 'stopped',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-active2'), {
        status: 'stopped', stop_reason: 'непереносимость препарата',
      }),
    );
  });

  it('завершённый курс не «воскресает»', async () => {
    // Повторную терапию оформляют новым курсом, а не правкой старого.
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-done'), {
        status: 'active',
      }),
    );
  });

  it('курс не удаляется даже супер-админом', async () => {
    await assertFails(
      deleteDoc(doc(ctx('root'), 'treatment_courses', 'tc-done')),
    );
  });

  it('чужая клиника курс не видит', async () => {
    await assertFails(
      getDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-b')),
    );
  });
});

describe('Кабинеты и вызов на табло', () => {
  const visit = (over = {}) => ({
    clinic_id: CLINIC_A,
    mrn: '42',
    patient_name: 'Иванов',
    birth_year: 1980,
    status: 'paid',
    day: dayKey(),
    queue_number: 7,
    created_by: 'regA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'cabinets', 'cab-1'), {
        clinic_id: CLINIC_A, name: 'Кабинет 3', active: true,
      });
      await setDoc(doc(db, 'cabinets', 'cab-b'), {
        clinic_id: CLINIC_B, name: 'Чужой', active: true,
      });
      await setDoc(doc(db, 'visits', 'v-call'), visit());
      await setDoc(doc(db, 'visits', 'v-call2'), visit());
      await setDoc(doc(db, 'visits', 'v-call3'), visit());
    });
  });

  it('ведущий настройки заводит кабинет', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('receptionA'), 'cabinets', 'cab-new'), {
        clinic_id: CLINIC_A, name: 'Процедурный', active: true,
      }),
    );
  });

  it('кабинет без названия не заводится', async () => {
    await assertFails(
      setDoc(doc(ctx('receptionA'), 'cabinets', 'cab-empty'), {
        clinic_id: CLINIC_A, name: '', active: true,
      }),
    );
  });

  it('сотрудник клиники видит кабинеты', async () => {
    await assertSucceeds(getDoc(doc(ctx('regA'), 'cabinets', 'cab-1')));
  });

  it('чужая клиника кабинет не видит', async () => {
    await assertFails(getDoc(doc(ctx('regA'), 'cabinets', 'cab-b')));
  });

  it('регистратура вызывает пациента в кабинет', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'visits', 'v-call'), {
        cabinet_id: 'cab-1', cabinet_name: 'Кабинет 3',
        called_at: new Date(),
      }),
    );
  });

  it('повторный вызов разрешён', async () => {
    // Пациент мог отойти — звать придётся снова, и это не «откат» приёма.
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'visits', 'v-call'), {
        cabinet_id: 'cab-1', cabinet_name: 'Кабинет 3',
        called_at: new Date(),
      }),
    );
  });

  it('под видом вызова нельзя перебить номер талона', async () => {
    // Номер талона — то, по чему пациент себя узнаёт на табло: подменив его,
    // можно позвать чужого человека.
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-call2'), {
        cabinet_id: 'cab-1', called_at: new Date(), queue_number: 1,
      }),
    );
  });

  it('под видом вызова нельзя протащить ЗАПРЕЩЁННЫЙ переход', async () => {
    // Завершить приём и записать кабинет одним действием — законно (это
    // разрешает правило маршрута статусов). А вот «воскресить» завершённый
    // приём нельзя ни само по себе, ни прицепом к вызову.
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-done'),
        visit({ status: 'done' }));
    });
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-done'), {
        cabinet_id: 'cab-1', called_at: new Date(), status: 'paid',
      }),
    );
  });

  it('вызов без кабинета отклоняется', async () => {
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-call3'), {
        called_at: new Date(),
      }),
    );
  });

  it('без права на приёмы вызвать нельзя', async () => {
    await assertFails(
      updateDoc(doc(ctx('storekeeperA'), 'visits', 'v-call3'), {
        cabinet_id: 'cab-1', called_at: new Date(),
      }),
    );
  });
});

describe('Реестр оборудования', () => {
  const dev = (over = {}) => ({
    clinic_id: CLINIC_A,
    name: 'Фиброскан',
    status: 'working',
    created_by: 'storekeeperA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'devices', 'dev-1'), dev());
      await setDoc(doc(db, 'devices', 'dev-b'), dev({ clinic_id: CLINIC_B }));
    });
  });

  it('кладовщик заводит прибор', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('storekeeperA'), 'devices', 'dev-new'), dev()),
    );
  });

  it('прибор без названия не заводится', async () => {
    await assertFails(
      setDoc(doc(ctx('storekeeperA'), 'devices', 'dev-noname'),
        dev({ name: '' })),
    );
  });

  it('лаборант видит приборы, но не правит', async () => {
    // ТЕСТ ПОДСТАВЛЯЛ МЕДСЕСТРУ и потому ничего не говорил о лаборанте — а
    // именно лаборанту нужно знать, поверен ли анализатор, на котором он
    // прямо сейчас считает АЛТ и АСТ. У настоящего лаборанта этого доступа не
    // было: `inventory.read` в роли отсутствовал, и экрана «Оборудование» он
    // не видел. Право добавлено вместе с `inventory.write_off` (лаборатория
    // расходует реагенты), и теперь тест проверяет того, о ком говорит.
    await assertSucceeds(getDoc(doc(ctx('labA'), 'devices', 'dev-1')));
    await assertFails(
      updateDoc(doc(ctx('labA'), 'devices', 'dev-1'), {
        verified_iso: '2026-01-01',
      }),
    );
    // Медсестра тоже видит — это отдельное утверждение, и оно сохранено.
    await assertSucceeds(getDoc(doc(ctx('nurseA'), 'devices', 'dev-1')));
  });

  it('лаборант списывает расходники, но номенклатуру не ведёт', async () => {
    // Автосписание по нормам услуги срабатывает при закрытии анализа. Без
    // права списания оно падало на правилах КАЖДЫЙ РАЗ: остаток на складе
    // расходился с реальностью всю смену, а лаборант об этом не узнавал —
    // экран рапортовал об успехе.
    await assertSucceeds(
      updateDoc(doc(ctx('labA'), 'products', 'prod-1'), {
        stock: 7,
        updated_by: 'labA',
        updated_at: serverTimestamp(),
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('labA'), 'products', 'prod-1'), {
        name: 'Переименован',
      }),
    );
  });

  it('кладовщик отмечает поверку', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('storekeeperA'), 'devices', 'dev-1'), {
        verified_iso: '2026-01-01', verification_months: 12,
      }),
    );
  });

  it('прибор не удаляется даже супер-админом', async () => {
    // По нему есть история поверок: результаты прошлых лет должны оставаться
    // объяснимыми.
    await assertFails(deleteDoc(doc(ctx('root'), 'devices', 'dev-1')));
  });

  it('чужая клиника прибор не видит и не правит', async () => {
    await assertFails(getDoc(doc(ctx('storekeeperA'), 'devices', 'dev-b')));
    await assertFails(
      setDoc(doc(ctx('storekeeperA'), 'devices', 'dev-cross'),
        dev({ clinic_id: CLINIC_B })),
    );
  });

  it('без прав склада прибор не завести', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'devices', 'dev-cash'),
        dev({ created_by: 'cashierA' })),
    );
  });
});

describe('Справочник поставщиков', () => {
  const sup = (over = {}) => ({
    clinic_id: CLINIC_A,
    name: 'ОсОО МедТех',
    archived: false,
    created_by: 'storekeeperA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'suppliers', 'sup-1'), sup());
      await setDoc(doc(db, 'suppliers', 'sup-b'), sup({ clinic_id: CLINIC_B }));
    });
  });

  it('кладовщик заводит поставщика', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('storekeeperA'), 'suppliers', 'sup-new'),
        sup({ name: 'Фарм Групп' })),
    );
  });

  it('поставщик без названия не заводится', async () => {
    await assertFails(
      setDoc(doc(ctx('storekeeperA'), 'suppliers', 'sup-empty'),
        sup({ name: '' })),
    );
  });

  it('название переписать нельзя', async () => {
    // В партиях лежит СНИМОК названия: правка здесь создала бы расхождение
    // между справочником и историей приходов. Ошибку исправляют архивом.
    await assertFails(
      updateDoc(doc(ctx('storekeeperA'), 'suppliers', 'sup-1'), {
        name: 'Другое ОсОО',
      }),
    );
  });

  it('телефон и архив править можно', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('storekeeperA'), 'suppliers', 'sup-1'), {
        phone: '+996700123456',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('storekeeperA'), 'suppliers', 'sup-1'), {
        archived: true,
      }),
    );
  });

  it('лаборант видит поставщиков, но не правит', async () => {
    // Телефон нужен тому, кто увидел «мало на складе».
    await assertSucceeds(getDoc(doc(ctx('nurseA'), 'suppliers', 'sup-1')));
    await assertFails(
      updateDoc(doc(ctx('nurseA'), 'suppliers', 'sup-1'), { phone: '000' }),
    );
  });

  it('чужая клиника поставщика не видит и не заводит', async () => {
    await assertFails(getDoc(doc(ctx('storekeeperA'), 'suppliers', 'sup-b')));
    await assertFails(
      setDoc(doc(ctx('storekeeperA'), 'suppliers', 'sup-cross'),
        sup({ clinic_id: CLINIC_B })),
    );
  });
});

describe('Экстренные извещения (ф. 058/у)', () => {
  // По этому документу судят, уложилась ли клиника в 12-часовой срок. Поэтому
  // момент выявления неизменен, а запись не удаляется: иначе просрочку можно
  // было бы стереть.
  const notice = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_id: 'pat-1',
    patient_name: 'Иванов',
    icd_code: 'B18.2',
    diagnosis: 'Хронический гепатит C',
    detected_at: new Date('2026-08-10T09:00:00Z'),
    status: 'draft',
    created_by: 'doctorA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'emergency_notices', 'nt-1'), notice());
      await setDoc(doc(db, 'emergency_notices', 'nt-2'), notice());
      await setDoc(doc(db, 'emergency_notices', 'nt-sent'),
        notice({ status: 'sent', sent_to_name: 'ЦГСЭН' }));
      await setDoc(doc(db, 'emergency_notices', 'nt-b'),
        notice({ clinic_id: CLINIC_B }));
    });
  });

  it('врач оформляет извещение', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-new'), notice()),
    );
  });

  it('извещение без пациента или диагноза не создаётся', async () => {
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-nopat'),
        notice({ patient_id: '' })),
    );
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-noicd'),
        notice({ icd_code: '' })),
    );
  });

  it('нельзя создать сразу отправленным', async () => {
    // Иначе можно было бы «отправить» задним числом, минуя отсчёт срока.
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-pre'),
        notice({ status: 'sent' })),
    );
  });

  it('момент выявления сдвинуть нельзя', async () => {
    // Сдвинув его вперёд, можно было бы задним числом убрать нарушение срока.
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-1'), {
        status: 'sent', sent_to_name: 'ЦГСЭН',
        detected_at: new Date('2026-08-11T09:00:00Z'),
      }),
    );
  });

  it('отметка об отправке требует адресата', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-2'), {
        status: 'sent',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-2'), {
        status: 'sent', sent_to_name: 'ЦГСЭН Первомайского района',
      }),
    );
  });

  it('отправленное не возвращается в черновик', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-sent'), {
        status: 'draft',
      }),
    );
  });

  it('извещение не удаляется даже супер-админом', async () => {
    await assertFails(
      deleteDoc(doc(ctx('root'), 'emergency_notices', 'nt-sent')),
    );
  });

  it('регистратура извещений не оформляет', async () => {
    await assertFails(
      setDoc(doc(ctx('regA'), 'emergency_notices', 'nt-reg'),
        notice({ created_by: 'regA' })),
    );
  });

  it('чужая клиника извещение не видит', async () => {
    await assertFails(
      getDoc(doc(ctx('doctorA'), 'emergency_notices', 'nt-b')),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Результаты исследований: гашение вместо удаления.
//
// РАНЬШЕ здесь стоял `allow delete`, и любой, кто может вносить результаты,
// мог стереть чужой анализ бесследно. Аудит фиксировал факт удаления, но само
// значение — по которому считали FIB-4 и назначали противовирусный курс —
// было не восстановить и не перепроверить.
// ─────────────────────────────────────────────────────────────────────────────
describe('Гашение результатов исследований', () => {
  const analysis = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_id: 'pat-1',
    full_name: 'Иванов Иван',
    birth_year: 1980,
    analysis_type: 'АЛТ',
    result: '120',
    date: dayKey(),
    ...over,
  });
  const scan = (over = {}) => ({
    clinic_id: CLINIC_A,
    full_name: 'Иванов Иван',
    birth_year: 1980,
    date: dayKey(),
    diagnosis: 'ХГC',
    lsm: 8.2,
    ...over,
  });
  const voidPatch = (reason = 'заведено дважды') => ({
    voided: true,
    void_reason: reason,
    voided_by: 'labA',
    voided_at: serverTimestamp(),
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const id of ['an-del', 'an-void', 'an-frozen', 'an-partial',
                        'an-sneak', 'an-edit', 'an-cross']) {
        await setDoc(doc(db, 'analyses', id), analysis());
      }
      await setDoc(doc(db, 'analyses', 'an-done'),
        analysis({ voided: true, void_reason: 'дубликат' }));
      await setDoc(doc(db, 'analyses', 'an-b'), analysis({
        clinic_id: CLINIC_B,
      }));
      await setDoc(doc(db, 'fibroscan', 'fs-del'), scan());
      await setDoc(doc(db, 'fibroscan', 'fs-void'), scan());
      await setDoc(doc(db, 'fibroscan', 'fs-done'),
        scan({ voided: true, void_reason: 'дубликат' }));
    });
  });

  it('анализ нельзя удалить — даже супер-админу', async () => {
    // Главное в этом блоке. Право вносить результаты больше не даёт права
    // стирать их, и «полный доступ» тоже не даёт: результат исследования —
    // медицинский факт, а не строка справочника.
    await assertFails(deleteDoc(doc(ctx('labA'), 'analyses', 'an-del')));
    await assertFails(deleteDoc(doc(ctx('root'), 'analyses', 'an-del')));
    await assertFails(deleteDoc(doc(ctx('platform'), 'analyses', 'an-del')));
  });

  it('фиброскан нельзя удалить — даже супер-админу', async () => {
    await assertFails(deleteDoc(doc(ctx('labA'), 'fibroscan', 'fs-del')));
    await assertFails(deleteDoc(doc(ctx('root'), 'fibroscan', 'fs-del')));
  });

  it('погасить можно — с причиной и полным набором полей', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('labA'), 'analyses', 'an-void'), voidPatch()),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('labA'), 'fibroscan', 'fs-void'), voidPatch()),
    );
  });

  it('погасить без причины нельзя', async () => {
    await assertFails(
      updateDoc(doc(ctx('labA'), 'analyses', 'an-partial'), {
        voided: true, void_reason: '',
        voided_by: 'labA', voided_at: serverTimestamp(),
      }),
    );
    // И «забыл дописать остальные поля» тоже не проходит: гашение — один
    // переход, а не набор независимых правок.
    await assertFails(
      updateDoc(doc(ctx('labA'), 'analyses', 'an-partial'), { voided: true }),
    );
  });

  it('погашенная запись заморожена целиком', async () => {
    // Иначе «погасить и переписать» стало бы обходом запрета на правку
    // задним числом: значение подменили, а перечёркнутый вид остался.
    await assertFails(
      updateDoc(doc(ctx('labA'), 'analyses', 'an-done'), { result: '40' }),
    );
    await assertFails(
      updateDoc(doc(ctx('labA'), 'fibroscan', 'fs-done'), { lsm: 4.0 }),
    );
  });

  it('погашенную запись не «воскресить»', async () => {
    await assertFails(
      updateDoc(doc(ctx('labA'), 'analyses', 'an-done'), { voided: false }),
    );
  });

  it('обычная правка не может протащить гашение', async () => {
    // Под видом правки результата проставить `voided` мимо обязательной
    // причины — самый вероятный способ обойти требование.
    await assertFails(
      updateDoc(doc(ctx('labA'), 'analyses', 'an-sneak'), {
        result: '40', voided: true,
      }),
    );
    // А сама по себе правка результата у живой записи по-прежнему разрешена.
    await assertSucceeds(
      updateDoc(doc(ctx('labA'), 'analyses', 'an-edit'), { result: '40' }),
    );
  });

  it('чужую клинику не погасить', async () => {
    // Настоящее направление угрозы: лаборант клиники Б гасит анализ
    // клиники А. Обратное (свой сотрудник — свой документ) разрешено и
    // проверено выше.
    await assertFails(
      updateDoc(doc(ctx('labB'), 'analyses', 'an-cross'), voidPatch()),
    );
    await assertFails(
      updateDoc(doc(ctx('labA'), 'analyses', 'an-b'), voidPatch()),
    );
  });

  it('без права записи не погасить', async () => {
    // Директор читает анализы, но результатами не распоряжается.
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'analyses', 'an-partial'), voidPatch()),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Маршрут «приём → оплата» при РАЗДЕЛЁННЫХ ролях.
//
// Регистратор заводит приём, кассир берёт деньги. Пока у кассира не было
// visits.update, платёж проходил, а приём навсегда оставался «ожидает
// оплаты»: пациента не звали дальше, и очередь не разбиралась.
// ─────────────────────────────────────────────────────────────────────────────
describe('Приём и оплата при разделённых ролях', () => {
  const visit = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_id: 'pat-1',
    patient_name: 'Иванов Иван',
    mrn: 'A-000001',
    queue_number: 1,
    status: 'awaiting_payment',
    day: dayKey(),
    created_by: 'regA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'visits', 'v-pay'), visit());
      await setDoc(doc(db, 'visits', 'v-done'), visit({ status: 'paid' }));
      await setDoc(doc(db, 'visits', 'v-reg'), visit());
    });
  });

  // Раньше кассир переводил приём в «оплачен» одной правкой статуса. Теперь
  // «оплачен» — только платежом этого приёма в том же пакете; без платежа
  // тот же запрос отклоняется (оба направления — ниже).
  it('кассир переводит приём в «оплачен» платежом в том же пакете', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'visits', 'v-pay'), {
        ...visit(), status: 'paid',
      }),
    );
    await assertSucceeds(
      payVisitBatch('cashierA', 'v-pay', 'pv-split-1', {
        clinic_id: CLINIC_A, patient_id: 'pat-1', patient_name: 'Иванов Иван',
        mrn: 'A-000001', visit_id: 'v-pay',
        items: [{ service: 'Приём', price: 1500, qty: 1 }], total: 1500,
        method: 'card', status: 'paid', day: dayKey(), created_by: 'cashierA',
        created_at: serverTimestamp(), ...inShiftA,
      }),
    );
  });

  it('второй платёж за уже оплаченный приём не проходит', async () => {
    // Сбой между платежом и отметкой раньше давал «деньги взяты, приём
    // ждёт» — и кассир брал деньги второй раз. Теперь второй платёж со
    // ссылкой на приём отклоняется: приём указывает на первый.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'pv-split-2'), {
        clinic_id: CLINIC_A, patient_id: 'pat-1', patient_name: 'Иванов Иван',
        mrn: 'A-000001', visit_id: 'v-pay',
        items: [{ service: 'Приём', price: 1500, qty: 1 }], total: 1500,
        method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierA',
        created_at: serverTimestamp(), ...inShiftA,
      }),
    );
  });

  it('платёж приёма без отметки приёма (половинка пакета) не проходит', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-half'), visit());
    });
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'pv-half'), {
        clinic_id: CLINIC_A, patient_name: 'Иванов Иван', visit_id: 'v-half',
        items: [{ service: 'Приём', price: 1500, qty: 1 }], total: 1500,
        method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierA',
        created_at: serverTimestamp(), ...inShiftA,
      }),
    );
  });

  it('регистратор отмечает приём по уже проведённому платежу (восстановление)', async () => {
    // Платёж старой сборки ушёл, а отметка — нет: приём завис в «ждёт
    // оплаты». Отметить его по ссылке на тот платёж может и регистратор —
    // денег это не создаёт.
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'visits', 'v-recover'), visit());
      await setDoc(doc(db, 'payments', 'pv-recover'), {
        clinic_id: CLINIC_A, patient_name: 'Иванов Иван', visit_id: 'v-recover',
        items: [], total: 1500, method: 'cash', status: 'paid', day: dayKey(),
        created_by: 'cashierA',
      });
      await setDoc(doc(db, 'payments', 'pv-refunded'), {
        clinic_id: CLINIC_A, patient_name: 'Иванов Иван', visit_id: 'v-recover',
        items: [], total: 1500, method: 'cash', status: 'refunded',
        day: dayKey(), created_by: 'cashierA',
      });
    });
    // Возвращённый платёж приём не оплачивает.
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-recover'), {
        status: 'paid', payment_id: 'pv-refunded',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'visits', 'v-recover'), {
        status: 'paid', payment_id: 'pv-recover',
      }),
    );
  });

  it('под видом оплаты цену, услугу и пациента не переписать', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-price'),
        visit({ service_id: 'svc-1', service_price: 5000 }));
    });
    // Платёж — на полную цену приёма: меньшая сумма теперь отклоняется сама
    // по себе (см. «Оплата приёма не дешевле его цены»), и отказы ниже были
    // бы не из-за подмены полей.
    const payment = (id) => ({
      clinic_id: CLINIC_A, patient_name: 'Иванов Иван', visit_id: 'v-price',
      items: [{ service: 'Приём', price: 5000, qty: 1 }], total: 5000,
      method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierA',
      created_at: serverTimestamp(), ...inShiftA,
    });
    await assertFails(
      payVisitBatch('cashierA', 'v-price', 'pv-price-1', payment(),
        { service_price: 500 }),
    );
    await assertFails(
      payVisitBatch('cashierA', 'v-price', 'pv-price-2', payment(),
        { patient_name: 'Другой' }),
    );
    await assertFails(
      payVisitBatch('cashierA', 'v-price', 'pv-price-3', payment(),
        { service_id: 'svc-cheap' }),
    );
    // Зеркало: тот же пакет без подмены проходит — отказы выше из-за полей.
    await assertSucceeds(
      payVisitBatch('cashierA', 'v-price', 'pv-price-4', payment()),
    );
  });

  it('приём не удаляется даже супер-админом', async () => {
    // Раньше супер-админ удалял любой приём, в том числе оплаченный.
    await assertFails(deleteDoc(doc(ctx('root'), 'visits', 'v-done')));
  });

  it('кассир закрывает оплаченный приём', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'visits', 'v-done'), {
        ...visit({ status: 'paid' }), status: 'done',
      }),
    );
  });

  it('кассир не заводит приёмы — разделение ролей сохраняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'visits', 'v-new'), visit()),
    );
  });

  it('регистратор не проводит платежи', async () => {
    await assertFails(
      setDoc(doc(ctx('regA'), 'payments', 'p-reg'), {
        clinic_id: CLINIC_A, patient_name: 'Иванов', total: 500,
        method: 'cash', status: 'paid', day: dayKey(),
      }),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Счётчик номеров печатных бланков.
//
// Бланк результата печатают лаборант и врач, а counters были под правом
// patients.create/visits.create — его есть только у регистратуры. Счётчик
// отказывал, клиент это глотал, и бланк выходил без номера и без QR, причём
// никому об этом не сообщалось.
// ─────────────────────────────────────────────────────────────────────────────
describe('Счётчик номеров бланков', () => {
  const docsCounter = `${CLINIC_A}__docs-2026`;

  it('лаборант присваивает номер бланку', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('labA'), 'counters', docsCounter), { seq: 1 }),
    );
  });

  it('врач присваивает номер бланку', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('doctorA'), 'counters', docsCounter), { seq: 2 }),
    );
  });

  it('регистратура по-прежнему нумерует карты и талоны', async () => {
    // Счётчик карт клиники А засеян значением 10 (общая фикстура файла), и
    // клиент крутит его транзакцией: читает текущее и пишет +1.
    await assertSucceeds(
      setDoc(doc(ctx('regA'), 'counters', `${CLINIC_A}__patients`), {
        seq: 11,
      }),
    );
  });

  it('счётчик нельзя обнулить, откатить, перепрыгнуть или удалить', async () => {
    // РАНЬШЕ здесь стоял `allow write`, то есть регистратор (или ошибка
    // клиента) мог поставить счётчик карт в ноль — и новые пациенты начали бы
    // получать номера, уже выданные раньше. Поиск по номеру карты отдавал бы
    // двух разных людей, а в бумажном журнале номер указывал бы на обоих.
    const c = `${CLINIC_A}__patients`; // после предыдущего теста здесь 11
    await assertFails(setDoc(doc(ctx('regA'), 'counters', c), { seq: 0 }));
    await assertFails(setDoc(doc(ctx('regA'), 'counters', c), { seq: 5 }));
    // Прыжок через диапазон тоже запрещён: пропуск в нумерации требует
    // объяснения так же, как повтор.
    await assertFails(setDoc(doc(ctx('regA'), 'counters', c), { seq: 99 }));
    await assertFails(deleteDoc(doc(ctx('regA'), 'counters', c)));
    // А законный следующий шаг работает.
    await assertSucceeds(setDoc(doc(ctx('regA'), 'counters', c), { seq: 12 }));
  });

  it('новый счётчик начинается с единицы, а не с произвольного числа', async () => {
    await assertFails(
      setDoc(doc(ctx('regA'), 'counters', `${CLINIC_A}__visits`), { seq: 500 }),
    );
    await assertSucceeds(
      setDoc(doc(ctx('regA'), 'counters', `${CLINIC_A}__visits`), { seq: 1 }),
    );
  });

  it('счётчик бланков чужой клиники недоступен', async () => {
    await assertFails(
      setDoc(doc(ctx('labA'), 'counters', `${CLINIC_B}__docs-2026`), { seq: 1 }),
    );
  });

  it('послабление касается ТОЛЬКО счётчика бланков', async () => {
    // Врач нумерует бланки, но не выдаёт номера карт: иначе правка правила
    // тихо раздала бы регистратурные полномочия всей клинике.
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'counters', `${CLINIC_A}__patients`),
        { seq: 13 }),
    );
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'counters', `${CLINIC_A}__docs`), { seq: 1 }),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Отчёты об ошибках клиента.
//
// Больше сотни catch-блоков заканчивались debugPrint — в релизной веб-сборке
// это ровно ничего. Клиника звонила «не работает», а посмотреть было некуда.
// ─────────────────────────────────────────────────────────────────────────────
describe('Отчёты об ошибках клиента', () => {
  const report = (over = {}) => ({
    clinic_id: CLINIC_A,
    module: 'dashboard',
    operation: 'payments_range',
    message: 'permission-denied',
    uid: 'labA',
    created_at: serverTimestamp(),
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'client_errors', 'e-a'), report());
    });
  });

  it('любой сотрудник может сообщить об ошибке', async () => {
    // Ошибка случается там, где прав может уже не хватать. Требовать для
    // ОТЧЁТА отдельное право значило бы терять ровно те случаи, ради которых
    // коллекция и заведена.
    await assertSucceeds(
      setDoc(doc(ctx('labA'), 'client_errors', 'e-lab'), report()),
    );
    await assertSucceeds(
      setDoc(doc(ctx('nurseA'), 'client_errors', 'e-nurse'),
        report({ uid: 'nurseA', module: 'inventory' })),
    );
  });

  it('чужим именем и в чужую клинику не отчитаться', async () => {
    await assertFails(
      setDoc(doc(ctx('labA'), 'client_errors', 'e-fake'),
        report({ uid: 'root' })),
    );
    await assertFails(
      setDoc(doc(ctx('labA'), 'client_errors', 'e-cross'),
        report({ clinic_id: CLINIC_B })),
    );
  });

  it('журнал сбоев читает супер-админ, но не рядовой сотрудник', async () => {
    await assertSucceeds(getDoc(doc(ctx('root'), 'client_errors', 'e-a')));
    await assertFails(getDoc(doc(ctx('labA'), 'client_errors', 'e-a')));
  });

  it('журнал сбоев нельзя подчистить', async () => {
    // Журнал, который можно переписать или стереть, — не журнал.
    await assertFails(
      updateDoc(doc(ctx('root'), 'client_errors', 'e-a'), { message: 'ok' }),
    );
    await assertFails(deleteDoc(doc(ctx('root'), 'client_errors', 'e-a')));
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Касса append-only на самом деле, а не на словах.
//
// Заголовок блока payments объявлял append-only, update был сведён к двум
// узким переходам — а delete оставался открытым супер-админу клиники. То есть
// весь append-only обходился одним нажатием: платёж исчезал, сверка смены
// сходилась, и доказать, что деньги были, становилось нечем.
// ─────────────────────────────────────────────────────────────────────────────
describe('Кассу нельзя стереть', () => {
  // Фикстура ПОЛНАЯ намеренно. refundUpdate() сверяет items, created_at и
  // другие поля напрямую, а не через .get(): на документе без них правило
  // падает в ошибку вычисления, и assertFails прошёл бы по НЕ ТОЙ причине —
  // из-за неполной фикстуры, а не из-за проверяемого запрета.
  const pay = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов Иван',
    items: [{ service: 'Консультация', price: 500, qty: 1 }],
    total: 500,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    created_by: 'cashierA',
    created_at: serverTimestamp(),
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'payments', 'p-del'), pay());
      await setDoc(doc(db, 'payments', 'p-refund'), pay());
      await setDoc(doc(db, 'cash_shifts', 's-del'), {
        clinic_id: CLINIC_A, day: dayKey(), status: 'open',
        opened_by: 'cashierA', opening_amount: 0,
      });
      await setDoc(doc(db, 'cash_withdrawals', 'w-del'), {
        clinic_id: CLINIC_A, day: dayKey(), amount: 100,
        created_by: 'cashierA',
      });
      await setDoc(doc(db, 'cash_expenses', 'x-del'), {
        clinic_id: CLINIC_A, day: dayKey(), amount: 100,
        category: 'прочее', method: 'cash', created_by: 'cashierA',
      });
    });
  });

  it('платёж не удалить ни кассиру, ни супер-админу, ни владельцу', async () => {
    await assertFails(deleteDoc(doc(ctx('cashierA'), 'payments', 'p-del')));
    await assertFails(deleteDoc(doc(ctx('root'), 'payments', 'p-del')));
    await assertFails(deleteDoc(doc(ctx('platform'), 'payments', 'p-del')));
  });

  it('смену, изъятие и расход тоже не удалить', async () => {
    await assertFails(deleteDoc(doc(ctx('root'), 'cash_shifts', 's-del')));
    await assertFails(
      deleteDoc(doc(ctx('root'), 'cash_withdrawals', 'w-del')),
    );
    await assertFails(deleteDoc(doc(ctx('root'), 'cash_expenses', 'x-del')));
  });

  it('возврат по-прежнему оформляется — append-only не сломан', async () => {
    // Обратная сторона: запрет не должен лишить кассу законной операции.
    // Ошибочный платёж гасится возвратом, и этот путь обязан работать —
    // теперь документом возврата вместе с правкой платежа.
    await assertSucceeds(
      refundBatch('cashierA', 'p-refund', 'rf-del-1',
        refundDocA('p-refund', { amount: 500, cash_amount: 500 }), {
          status: 'refunded',
          refunded_amount: 500,
          last_refund_id: 'rf-del-1',
          refunded_at: serverTimestamp(),
          refunded_by: 'cashierA',
          refund_day: dayKey(),
        }),
    );
  });

  it('документ возврата не правится и не удаляется', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payment_refunds', 'rf-del-1'), {
        amount: 1,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('root'), 'payment_refunds', 'rf-del-1'), {
        reason: 'другая причина',
      }),
    );
    await assertFails(
      deleteDoc(doc(ctx('root'), 'payment_refunds', 'rf-del-1')),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Управленческое чтение состава клиники.
//
// Экран «Выработка» читает ставки из staff, а правило пускало только
// супер-админа: у директора запрос падал целиком, и экран не открывался.
// ─────────────────────────────────────────────────────────────────────────────
describe('Директор читает состав своей клиники', () => {
  it('директор видит сотрудника своей клиники', async () => {
    await assertSucceeds(getDoc(doc(ctx('directorA'), 'staff', 'doctorA')));
  });

  it('директор НЕ видит сотрудника чужой клиники', async () => {
    await assertFails(getDoc(doc(ctx('directorA'), 'staff', 'cashierB')));
  });

  it('директор не может ни завести сотрудника, ни правкой выдать себе права', async () => {
    // Чтение открыто, запись — нет: иначе управленческий доступ стал бы
    // способом самоэскалации.
    await assertFails(
      staffWrite('directorA', 'new-uid', {
        clinic_id: CLINIC_A, role: 'Врач', permissions: [],
      }, { create: true }),
    );
    await assertFails(
      staffWrite('directorA', 'directorA', {
        is_superuser: true,
      }),
    );
    await assertFails(
      staffWrite('directorA', 'doctorA', {
        salary_percent: 90,
      }),
    );
  });

  it('без dashboard.view состав клиники по-прежнему закрыт', async () => {
    // Послабление адресное: оно для управленческих экранов, а не для всех.
    await assertFails(getDoc(doc(ctx('cashierA'), 'staff', 'doctorA')));
    await assertFails(getDoc(doc(ctx('labA'), 'staff', 'doctorA')));
    // Свой профиль каждый читает всегда — на этом держится вход в систему.
    await assertSucceeds(getDoc(doc(ctx('cashierA'), 'staff', 'cashierA')));
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Курс терапии — медицинская часть карты.
//
// Чтение стояло под `patients.read`, то есть диагноз, генотип и схему лечения
// видели кассир, регистратор, медсестра и лаборант. Это право заведено, чтобы
// найти карту и сверить ФИО, а не для истории лечения.
// ─────────────────────────────────────────────────────────────────────────────
describe('Курс терапии закрыт медицинским правом', () => {
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'treatment_courses', 'tc-a'), {
        clinic_id: CLINIC_A,
        patient_id: 'pat-1',
        patient_name: 'Иванов Иван',
        regimen: 'СОФ/ВЕЛ',
        weeks: 12,
        start_iso: dayKey(),
        status: 'active',
        icd_code: 'B18.2',
        genotype: '1b',
      });
    });
  });

  it('врач и директор курс читают', async () => {
    await assertSucceeds(
      getDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-a')),
    );
    await assertSucceeds(
      getDoc(doc(ctx('directorA'), 'treatment_courses', 'tc-a')),
    );
  });

  it('кассир, регистратор, медсестра и лаборант — нет', async () => {
    // У всех четверых есть patients.read, и под ним они видели схему лечения.
    for (const who of ['cashierA', 'regA', 'nurseA', 'labA']) {
      await assertFails(
        getDoc(doc(ctx(who), 'treatment_courses', 'tc-a')),
      );
    }
  });

  it('чужая клиника закрыта и для врача', async () => {
    await assertFails(
      setDoc(doc(ctx('doctorA'), 'treatment_courses', 'tc-b'), {
        clinic_id: CLINIC_B,
        patient_id: 'pat-b',
        patient_name: 'Петров',
        regimen: 'СОФ/ВЕЛ',
        weeks: 12,
        start_iso: dayKey(),
        status: 'planned',
      }),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Журнал выдачи печатных бланков.
//
// Номер присваивался и печатался, но запись о выдаче не создавалась: сверить
// предъявленный бланк было НЕ С ЧЕМ — ровно то, ради чего нумерация и
// заводилась.
// ─────────────────────────────────────────────────────────────────────────────
describe('Журнал выдачи бланков', () => {
  const issue = (over = {}) => ({
    clinic_id: CLINIC_A,
    number: '2026-000042',
    kind: 'analysis_result',
    entity: 'analysis',
    entity_id: 'an-1',
    patient_name: 'Иванов Иван',
    issued_by: 'labA',
    issued_at: serverTimestamp(),
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'document_issues', 'di-a'), issue());
    });
  });

  it('тот, кто печатает, регистрирует выдачу', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('labA'), 'document_issues', 'di-lab'), issue()),
    );
    await assertSucceeds(
      setDoc(doc(ctx('doctorA'), 'document_issues', 'di-doc'),
        issue({ issued_by: 'doctorA', kind: 'fibroscan_conclusion' })),
    );
  });

  it('чужим именем и без номера не зарегистрировать', async () => {
    await assertFails(
      setDoc(doc(ctx('labA'), 'document_issues', 'di-fake'),
        issue({ issued_by: 'doctorA' })),
    );
    await assertFails(
      setDoc(doc(ctx('labA'), 'document_issues', 'di-empty'),
        issue({ number: '' })),
    );
  });

  it('журнал выдачи нельзя переписать или стереть', async () => {
    // Журнал, который можно поправить, не подтверждает подлинность ничего.
    await assertFails(
      updateDoc(doc(ctx('root'), 'document_issues', 'di-a'), {
        number: '2026-999999',
      }),
    );
    await assertFails(
      deleteDoc(doc(ctx('root'), 'document_issues', 'di-a')),
    );
  });

  it('кассиру журнал выдачи не нужен и не доступен', async () => {
    await assertFails(getDoc(doc(ctx('cashierA'), 'document_issues', 'di-a')));
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Списание долга — не то же, что приём оплаты.
//
// Аннулирование счёта шло под `payments.create`, то есть любой кассир мог
// снять задолженность пациента тем же правом, которым принимает деньги.
// Экономически это скидка сто процентов, и отдельное право для этого уже есть.
// ─────────────────────────────────────────────────────────────────────────────
describe('Аннулирование счёта под отдельным правом', () => {
  const invoice = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов Иван',
    items: [{ service: 'Консультация', price: 500, qty: 1 }],
    total: 500,
    status: 'open',
    day: dayKey(),
    created_by: 'cashierA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'invoices', 'inv-cancel'), invoice());
      await setDoc(doc(db, 'invoices', 'inv-cancel2'), invoice());
      await setDoc(doc(db, 'invoices', 'inv-pay'), invoice());
    });
  });

  // Кто и когда — вошедший и серверное время (как пишет клиент).
  const by = (uid) => ({ cancelled_by: uid, cancelled_at: serverTimestamp() });

  it('кассир БЕЗ права скидки долг не списывает', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-cancel'), {
        status: 'cancelled', cancel_reason: 'договорились', ...by('cashierA'),
      }),
    );
  });

  it('кассир с правом скидки — списывает, но только с причиной', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-cancel'), {
        status: 'cancelled', ...by('cashierDiscountA'),
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-cancel2'), {
        status: 'cancelled', cancel_reason: 'безнадёжный долг',
        ...by('cashierDiscountA'),
      }),
    );
  });

  // РАНЬШЕ cancelled_by/cancelled_at не сверялись: автором списания долга
  // через REST записывали коллегу, а журнал аудита при прямой записи не
  // пишется — кто списал, по данным было не установить.
  it('автор и время списания — вошедший и серверное время', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-cancel'), {
        status: 'cancelled', cancel_reason: 'безнадёжный долг',
        ...by('cashierA'),
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-cancel'), {
        status: 'cancelled', cancel_reason: 'безнадёжный долг',
        cancelled_by: 'cashierDiscountA',
        cancelled_at: new Date('2026-01-01T00:00:00Z'),
      }),
    );
    // Под видом аннулирования не стереть пометку исключения и не
    // переписать пациента.
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-cancel'), {
        status: 'cancelled', cancel_reason: 'безнадёжный долг',
        ...by('cashierDiscountA'), patient_name: 'Другой',
      }),
    );
  });

  it('принять оплату по счёту кассир по-прежнему может', async () => {
    // Обратная сторона: разделение не должно лишить кассу основной работы.
    // Пишем ровно то, что пишет клиент новой схемы: платёж по счёту и
    // закрытие счёта ссылкой на него — одним пакетом. Прежний вид («только
    // статус») теперь отклоняется: счёт без платежа «оплаченным» не станет.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-pay'), {
        status: 'paid',
      }),
    );
    const db = ctx('cashierA');
    const b = writeBatch(db);
    b.set(doc(db, 'payments', 'pay-inv-pay'), {
      clinic_id: CLINIC_A, patient_name: 'Иванов Иван', invoice_id: 'inv-pay',
      items: [{ service: 'Оплата долга', price: 500, qty: 1 }], total: 500,
      method: 'card', status: 'paid', day: dayKey(), created_by: 'cashierA',
      created_at: serverTimestamp(), ...inShiftA,
    });
    b.update(doc(db, 'invoices', 'inv-pay'), {
      paid_amount: 500, last_payment_id: 'pay-inv-pay',
      status: 'paid', settle_payment_id: 'pay-inv-pay',
      settled_by: 'cashierA', settled_at: serverTimestamp(),
    });
    await assertSucceeds(b.commit());
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Подпись врачебного приёма принадлежит тому, кто подписывает.
//
// Переход draft → signed не требовал ни привязки подписи к вошедшему, ни
// неизменности автора. Врач с правом записи мог подписать чужой черновик
// чужим именем — а подписанный приём уже НЕИЗМЕНЯЕМ.
// ─────────────────────────────────────────────────────────────────────────────
describe('Подпись приёма привязана к подписавшему', () => {
  const enc = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_id: 'pat-1',
    patient_name: 'Иванов Иван',
    day: dayKey(),
    status: 'draft',
    complaints: 'жалобы',
    diagnosis: 'B18.2',
    created_by: 'doctorA',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const id of ['e-sign', 'e-other', 'e-noname', 'e-author']) {
        await setDoc(doc(db, 'encounters', id), enc());
      }
    });
  });

  it('врач подписывает своим именем', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e-sign'), {
        ...enc(),
        status: 'signed',
        signed_by: 'doctorA',
        signed_by_name: 'Иванов И.И.',
        signed_at: serverTimestamp(),
      }),
    );
  });

  it('подписать чужим uid нельзя', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e-other'), {
        ...enc(),
        status: 'signed',
        signed_by: 'receptionA',
        signed_by_name: 'Петров П.П.',
        signed_at: serverTimestamp(),
      }),
    );
  });

  it('подпись без имени не принимается', async () => {
    // Документ с подписью «неизвестно кто» не годится ни как основание для
    // лечения, ни как доказательство.
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e-noname'), {
        ...enc(),
        status: 'signed',
        signed_by: 'doctorA',
        signed_at: serverTimestamp(),
      }),
    );
  });

  it('автора создания при подписи не переписать', async () => {
    await assertFails(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e-author'), {
        ...enc({ created_by: 'receptionA' }),
        status: 'signed',
        signed_by: 'doctorA',
        signed_by_name: 'Иванов И.И.',
        signed_at: serverTimestamp(),
      }),
    );
  });

  it('правка черновика по-прежнему работает', async () => {
    // Обратная сторона: требование подписи не должно мешать вести черновик.
    await assertSucceeds(
      updateDoc(doc(ctx('doctorA'), 'encounters', 'e-author'), {
        ...enc(), complaints: 'уточнённые жалобы',
      }),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Графа «Кто» в журнале изменений.
//
// `created_by` был привязан к вошедшему, а читаемое человеком
// `created_by_name` приходило свободным текстом от самого автора записи:
// директор, разбирающий недостачу, мог прочитать там имя другого сотрудника.
// ─────────────────────────────────────────────────────────────────────────────
describe('Автор в журнале изменений не подделывается', () => {
  const entry = (over = {}) => ({
    clinic_id: CLINIC_A,
    module: 'payments',
    entity: 'payment',
    entity_id: 'p-1',
    action: 'create',
    summary: 'Проведён платёж',
    created_by: 'cashierA',
    created_at: serverTimestamp(),
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      // Профилю нужно ФИО: именно с ним правило сверяет графу «Кто».
      await setDoc(doc(c.firestore(), 'staff', 'cashierA'), {
        ...STAFF.cashierA,
        full_name: 'Петрова Анна',
      });
    });
  });

  it('своим именем — можно', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'audit', 'au-own'),
        entry({ created_by_name: 'Петрова Анна' })),
    );
  });

  it('ЧУЖИМ именем — нельзя', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'audit', 'au-fake'),
        entry({ created_by_name: 'Иванов Иван' })),
    );
  });

  it('без имени и под своим uid — можно', async () => {
    // Профиль без заполненного ФИО встречается, и клиент тогда пишет uid.
    // Врать можно только чужим именем, а не отсутствием своего.
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'audit', 'au-noname'), entry()),
    );
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'audit', 'au-uid'),
        entry({ created_by_name: 'cashierA' })),
    );
  });

  it('чужим uid запись не создать', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'audit', 'au-uid2'),
        entry({ created_by: 'root' })),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Начисление процента специалисту.
//
// Две проблемы сразу. Начисление — ДВЕ записи (документ начисления и расход
// кассы), а проверялось право только на первую: руководитель подтверждал
// «сумма уйдёт расходом из кассы», получал отказ на втором шаге и оставался с
// начислением, которое нельзя ни повторить (идентификатор занят), ни закрыть.
// И идемпотентность держалась на имени документа, которого правила НЕ
// проверяли: достаточно было передать другое имя, чтобы начислить тому же
// врачу за тот же месяц второй раз — а выплата уходит реальными деньгами.
// ─────────────────────────────────────────────────────────────────────────────
describe('Начисление процента: выплата доходит до кассы', () => {
  const FROM = '2026-08-01';
  const TO = '2026-08-31';
  const docId = (performer) => `${CLINIC_A}__${performer}__${FROM}_${TO}`;
  const run = (over = {}) => ({
    clinic_id: CLINIC_A,
    performer_id: 'doctorA',
    performer_name: 'Иванов И.И.',
    from_iso: FROM,
    to_iso: TO,
    revenue: 50000,
    percent: 20,
    amount: 10000,
    created_by: 'directorA',
    created_at: serverTimestamp(),
    ...over,
  });
  const payout = (over = {}) => ({
    clinic_id: CLINIC_A,
    amount: 10000,
    category: 'Зарплата (процент)',
    method: 'cash',
    day: dayKey(),
    payroll_run_id: docId('doctorA'),
    created_by: 'directorA',
    created_at: serverTimestamp(),
    ...inShiftA,
    ...over,
  });
  // Выплата — расход кассы и отметка «выплачено» ОДНИМ пакетом.
  const payoutBatch = (uid, expId, exp, runId = docId('doctorA')) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.set(doc(db, 'cash_expenses', expId), exp);
    b.update(doc(db, 'payroll_runs', runId), {
      paid_at: serverTimestamp(), paid_by: uid,
    });
    return b.commit();
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const p of ['regA', 'storekeeperA', 'cashierA']) {
        await setDoc(doc(db, 'payroll_runs', docId(p)),
          run({ performer_id: p, performer_name: p }));
      }
    });
  });

  it('директор начисляет — имя документа обязано совпадать', async () => {
    // Идемпотентность держалась на имени документа, а правила его НЕ
    // проверяли: достаточно было передать другое имя, чтобы начислить тому же
    // врачу за тот же месяц второй раз — выплата уходит реальными деньгами.
    //
    // Берём СВОЕГО специалиста: начисление на doctorA за этот период уже
    // создано соседним блоком, и повторное создание упало бы по другой
    // причине — что проверяется отдельным тестом ниже.
    const r = run({ performer_id: 'nurseA', performer_name: 'Петрова А.' });
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', 'что-угодно'), r),
    );
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', docId('nurseA') + '-2'), r),
    );
    // Подмена врача в теле при чужом имени документа тоже не проходит.
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', docId('nurseA')), run()),
    );
    await assertSucceeds(
      setDoc(doc(ctx('directorA'), 'payroll_runs', docId('nurseA')), r),
    );
  });

  // РАНЬШЕ выплатой был одиночный расход, а отметка «выплачено» шла
  // отдельной записью позже. Пока её не было, ту же выплату проводили
  // второй раз — расходом и изъятием или с двух устройств.
  it('выплата без отметки начисления в том же пакете отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('directorA'), 'cash_expenses', payoutId(docId('doctorA'))), payout()),
    );
  });

  it('директор проводит ВЫПЛАТУ расходом кассы — вместе с отметкой', async () => {
    // Главное в этом блоке. Раньше директор создавал начисление и получал
    // отказ на расходе кассы (у него нет `payments.create`), оставаясь с
    // суммой, навсегда висящей как «начислено, не выплачено».
    await assertSucceeds(payoutBatch('directorA', payoutId(docId('doctorA')), payout()));
  });

  it('повторная выплата по выплаченному начислению отклоняется', async () => {
    // Повтор с тем же id (сбой связи, второе устройство) — это уже правка
    // существующего расхода, а начисление уже отмечено «выплачено».
    await assertFails(
      payoutBatch('directorA', payoutId(docId('doctorA')), payout()),
    );
    await assertFails(
      setDoc(doc(ctx('directorA'), 'cash_expenses', payoutId(docId('doctorA'))),
        payout()),
    );
  });

  it('послаблением нельзя завести обычный расход', async () => {
    // Послабление payroll.manage — только выплата по начислению. Проверяем
    // его на главном бухгалтере: у него payroll.manage есть, а права кассы
    // (payments.create) нет — хозяйственный расход ему недоступен.
    //
    // РАНЬШЕ здесь стоял директор («по-прежнему не кассир»). Решение
    // владельца D-1: директор — владелец клиники и ведёт кассу сам, поэтому
    // обычный расход ему теперь разрешён (зеркало ниже), а на нём этот
    // запрет больше ничего не проверял бы.
    await assertFails(
      setDoc(doc(ctx('accountantA'), 'cash_expenses', 'ex-rent'), payout({
        category: 'Аренда',
        payroll_run_id: '',
        created_by: 'accountantA',
      })),
    );
    await assertFails(
      setDoc(doc(ctx('accountantA'), 'cash_expenses', 'ex-nolink'), payout({
        payroll_run_id: '',
        created_by: 'accountantA',
      })),
    );
    // Зеркало (D-1): директор с правом кассы проводит хозяйственный расход
    // в открытую смену — как кассир.
    await assertSucceeds(
      setDoc(doc(ctx('directorA'), 'cash_expenses', 'ex-rent-owner'), payout({
        category: 'Аренда',
        payroll_run_id: '',
      })),
    );
    // И не по чужому/несуществующему начислению.
    await assertFails(
      setDoc(doc(ctx('directorA'), 'cash_expenses',
        payoutId(`${CLINIC_A}__nobody__${FROM}_${TO}`)), payout({
        payroll_run_id: `${CLINIC_A}__nobody__${FROM}_${TO}`,
      })),
    );
  });

  it('через выплату нельзя вынуть больше начисленного', async () => {
    await assertFails(
      payoutBatch('directorA', payoutId(docId('nurseA')), payout({
        amount: 99999, payroll_run_id: docId('nurseA'),
      }), docId('nurseA')),
    );
    // Зеркало: ровно начисленное — проходит.
    await assertSucceeds(
      payoutBatch('directorA', payoutId(docId('nurseA')), payout({
        payroll_run_id: docId('nurseA'),
      }), docId('nurseA')),
    );
  });

  it('выплата при закрытой кассе — только исключением с причиной', async () => {
    // Выплата наличными без смены не принадлежала бы ни одной сверке.
    await assertFails(
      payoutBatch('directorA', payoutId(docId('regA')), payout({
        payroll_run_id: docId('regA'), register_id: null, shift_id: null,
      }), docId('regA')),
    );
    // У директора есть cash.override: без смены, с причиной — можно.
    await assertSucceeds(
      payoutBatch('directorA', payoutId(docId('regA')), payout({
        payroll_run_id: docId('regA'), register_id: REG_A, shift_id: null,
        override_reason: 'Касса закрыта, выплата по графику',
      }), docId('regA')),
    );
  });

  it('главный бухгалтер выплачивает процент без права кассы', async () => {
    await assertSucceeds(
      payoutBatch('accountantA', payoutId(docId('storekeeperA')), payout({
        payroll_run_id: docId('storekeeperA'), created_by: 'accountantA',
      }), docId('storekeeperA')),
    );
  });

  it('кассир проводит свои расходы как раньше', async () => {
    // Обратная сторона: послабление не должно подменить обычный путь.
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'cash_expenses', 'ex-normal'), {
        clinic_id: CLINIC_A,
        amount: 500,
        category: 'Хозтовары',
        method: 'cash',
        day: dayKey(),
        created_by: 'cashierA',
        created_at: serverTimestamp(),
        ...inShiftA,
      }),
    );
  });

  it('кассир не проводит «выплату» мимо отметки начисления', async () => {
    // Расход со ссылкой на начисление — только веткой выплаты: иначе по
    // одному начислению уходило бы две суммы.
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'cash_expenses', payoutId(docId('cashierA'))), payout({
        payroll_run_id: docId('cashierA'), created_by: 'cashierA',
      })),
    );
    await assertFails(
      payoutBatch('cashierA', payoutId(docId('cashierA')), payout({
        payroll_run_id: docId('cashierA'), created_by: 'cashierA',
      }), docId('cashierA')),
    );
  });

  it('выплата изъятием больше не проходит', async () => {
    // Второй путь выплаты был лишь вторым способом заплатить дважды.
    await assertFails(
      setDoc(doc(ctx('directorA'), 'cash_withdrawals', 'wd-payout'), {
        clinic_id: CLINIC_A, amount: 10000, reason: 'выплата процента',
        category: 'Зарплата (процент)', payroll_run_id: docId('cashierA'),
        day: dayKey(), created_by: 'directorA', created_at: serverTimestamp(),
        ...inShiftA,
      }),
    );
  });

  it('повторное начисление за тот же период не создаётся', async () => {
    await assertFails(
      setDoc(doc(ctx('directorA'), 'payroll_runs', docId('doctorA')), run({
        amount: 99999,
      })),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Возврат привязан к смене, из ящика которой отдали деньги.
//
// Раньше возврат относили к смене ПЛАТЕЖА, и возврат вчерашнего чека выпадал
// из сегодняшней сверки: наличные ушли, а кассиру писали недостачу. Теперь
// возврат — документ payment_refunds со СВОЕЙ сменой: той, что держит касса.
// ─────────────────────────────────────────────────────────────────────────────
describe('Смена возврата', () => {
  const pay = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов Иван',
    items: [{ service: 'Консультация', price: 500, qty: 1 }],
    total: 500,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    created_by: 'cashierA',
    created_at: new Date(),
    ...over,
  });
  const refund = (uid, payId, refId, over = {}) => refundBatch(uid, payId, refId,
    refundDocA(payId, { amount: 500, cash_amount: 500, created_by: uid, ...over }),
    { refunded_amount: 500, last_refund_id: refId, status: 'refunded',
      refund_day: dayKey() });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'cash_shifts', 'rs-closed'), {
        clinic_id: CLINIC_A, day: dayKey(), status: 'closed',
        opened_by: 'cashierA', opening_amount: 0,
      });
      for (const id of ['rp-1', 'rp-2', 'rp-3', 'rp-4', 'rp-5']) {
        await setDoc(doc(db, 'payments', id), pay());
      }
      // Платёж смены, которая уже закрыта (вчерашний чек).
      await setDoc(doc(db, 'payments', 'rp-6'), pay({ shift_id: 'rs-closed' }));
    });
  });

  it('возврат в смену, которую держит касса своей клиники, проходит', async () => {
    await assertSucceeds(refund('cashierA', 'rp-1', 'rs-ref-1'));
  });

  // РАНЬШЕ: «возврат без смены (смена не открыта) по-прежнему проходит».
  // Это и было «нет смены — нет денег» только на клиенте: прямой запрос
  // отдавал деньги мимо любой сверки. Теперь — отказ.
  it('возврат без смены отклоняется', async () => {
    await assertFails(
      refund('cashierA', 'rp-2', 'rs-ref-2', { register_id: null, shift_id: null }),
    );
  });

  it('в ЗАКРЫТУЮ смену возврат не оформить', async () => {
    // Иначе возврат уходил бы в уже сведённую смену, и наличные вынимались
    // бы из ящика без недостачи в текущей.
    await assertFails(refund('cashierA', 'rp-3', 'rs-ref-3', { shift_id: 'rs-closed' }));
  });

  it('в смену ЧУЖОЙ клиники возврат не оформить', async () => {
    await assertFails(refund('cashierA', 'rp-4', 'rs-ref-4', inShiftB));
  });

  it('при закрытой кассе — только cash.override с причиной', async () => {
    const closed = {
      register_id: REG_A, shift_id: null,
      override_reason: 'Касса закрыта, пациент не может ждать',
    };
    await assertFails(refund('cashierA', 'rp-5', 'rs-ref-5a', closed));
    await assertFails(refund('adminA', 'rp-5', 'rs-ref-5b', {
      ...closed, override_reason: 'срочно',
    }));
    await assertSucceeds(refund('adminA', 'rp-5', 'rs-ref-5c', closed));
  });

  it('возврат вчерашнего чека идёт в ТЕКУЩУЮ смену', async () => {
    // Смена платежа закрыта — возврат относится к открытой смене кассы.
    await assertSucceeds(refund('cashierA', 'rp-6', 'rs-ref-6'));
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Частичный возврат (PLAN §2.7).
//
// Возврат был только полным: вернуть часть суммы было нечем, и кассир либо
// возвращал всё и проводил новый чек, либо отдавал деньги без записи.
// ─────────────────────────────────────────────────────────────────────────────
describe('Касса: частичный возврат', () => {
  const pay = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Сидоров С.',
    items: [{ service: 'Курс', price: 1000, qty: 1 }],
    total: 1000,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    created_by: 'cashierA',
    created_at: new Date(),
    ...inShiftA,
    ...over,
  });
  // [before] — прежняя сумма возвратов; у платежей этого блока прежние
  // возвраты — наличными, так что накопленный наличный возврат = before +
  // наличная часть документа.
  const part = (payId, refId, amount, before, over = {}, patch = {}) =>
    refundBatch('cashierA', payId, refId,
      refundDocA(payId, { amount, cash_amount: amount, ...over }),
      {
        refunded_amount: before + amount, last_refund_id: refId,
        refunded_cash: before + (over.cash_amount ?? amount),
        refunded_card: over.card_amount ?? 0,
        refunded_transfer: over.transfer_amount ?? 0,
        ...patch,
      });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'payments', 'pp-1'), pay({ refunded_amount: 0 }));
      await setDoc(doc(db, 'payments', 'pp-over'), pay());
      // Платёж старой схемы: поля refunded_amount нет вовсе.
      await setDoc(doc(db, 'payments', 'pp-legacy'), {
        clinic_id: CLINIC_A, patient_name: 'Старый чек', total: 800,
        items: [], method: 'cash', status: 'paid', day: dayKey(-2),
        created_by: 'cashierA',
      });
      await setDoc(doc(db, 'payments', 'pp-card'), pay({ method: 'card' }));
      await setDoc(doc(db, 'payments', 'pp-mixed'), pay({
        method: 'mixed', splits: { cash: 400, card: 600 },
      }));
      await setDoc(doc(db, 'payments', 'pp-misc'), pay());
    });
  });

  it('частичный возврат: сумма возвратов растёт, статус не меняется', async () => {
    await assertSucceeds(part('pp-1', 'pr-1', 300, 0));
  });

  it('второй частичный возврат — к прежней сумме', async () => {
    await assertSucceeds(part('pp-1', 'pr-2', 200, 300));
  });

  it('сумма возвратов не может превысить итог платежа', async () => {
    await assertFails(part('pp-1', 'pr-3', 600, 500));
  });

  it('возврат, добивающий до итога, — полный: статус и день обязательны', async () => {
    // Без статуса: старые экраны и отчёты не увидели бы, что чек возвращён.
    await assertFails(part('pp-1', 'pr-4', 500, 500));
    await assertSucceeds(part('pp-1', 'pr-4', 500, 500, {}, {
      status: 'refunded', refund_day: dayKey(),
    }));
  });

  it('частичный возврат не трогает статус и день возврата', async () => {
    // Старые экраны читают refund_day как «возвращён целиком».
    await assertFails(part('pp-over', 'pr-o1', 100, 0, {}, { status: 'refunded' }));
    await assertFails(part('pp-over', 'pr-o2', 100, 0, {}, { refund_day: dayKey() }));
  });

  it('сумму возвратов на платеже не подогнать', async () => {
    // refunded_amount — ровно прежний + сумма документа.
    await assertFails(
      refundBatch('cashierA', 'pp-over', 'pr-o3', refundDocA('pp-over'),
        { refunded_amount: 50, last_refund_id: 'pr-o3' }),
    );
  });

  it('платёж старой схемы: refunded_amount нет — считается 0', async () => {
    await assertSucceeds(part('pp-legacy', 'pr-l1', 100, 0));
    await assertSucceeds(part('pp-legacy', 'pr-l2', 100, 100));
  });

  it('документ возврата без правки платежа не создаётся', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payment_refunds', 'pr-alone'),
        refundDocA('pp-misc')),
    );
  });

  it('без документа возврата сумму на платеже не поднять', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'pp-misc'), {
        refunded_amount: 100, last_refund_id: 'pr-nope',
      }),
    );
  });

  it('прежний документ возврата второй раз не засчитывается', async () => {
    // pr-l1 (100 сом этого же платежа) уже существует: сумма и ссылка
    // сходятся, но засчитать его ещё раз нельзя — документ не новый.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'pp-legacy'), {
        refunded_amount: 300, last_refund_id: 'pr-l1',
      }),
    );
  });

  it('карточный чек наличными не возвращается', async () => {
    // Иначе из ящика уходили бы наличные, которых там никогда не было.
    await assertFails(part('pp-card', 'pr-c1', 100, 0));
    await assertSucceeds(part('pp-card', 'pr-c2', 100, 0, {
      cash_amount: 0, card_amount: 100,
    }));
  });

  it('части возврата обязаны сойтись с суммой', async () => {
    await assertFails(part('pp-mixed', 'pr-m1', 100, 0, {
      cash_amount: 50, card_amount: 0,
    }));
    await assertSucceeds(part('pp-mixed', 'pr-m2', 100, 0, {
      cash_amount: 40, card_amount: 60,
    }));
  });

  it('причина обязательна, сумма положительна', async () => {
    await assertFails(part('pp-misc', 'pr-x1', 100, 0, { reason: '' }));
    await assertFails(part('pp-misc', 'pr-x2', 100, 0, { reason: null }));
    await assertFails(part('pp-misc', 'pr-x3', 0, 0));
    await assertFails(part('pp-misc', 'pr-x4', -100, 0));
  });

  it('автор — вошедший, день — текущий, время — серверное', async () => {
    await assertFails(part('pp-misc', 'pr-y1', 100, 0, { created_by: 'regA' }));
    await assertFails(part('pp-misc', 'pr-y2', 100, 0, { refund_day: '2020-01-01' }));
    await assertFails(part('pp-misc', 'pr-y3', 100, 0, {
      created_at: new Date('2026-01-01T00:00:00Z'),
    }));
    // Зеркало: тот же возврат с честными полями проходит.
    await assertSucceeds(part('pp-misc', 'pr-y4', 100, 0));
  });

  it('возврат на платёж ЧУЖОЙ клиники не проходит', async () => {
    // pay-b — платёж клиники B (блок «Касса: возврат»).
    await assertFails(
      refundBatch('cashierA', 'pay-b', 'pr-foreign', refundDocA('pay-b'),
        { refunded_amount: 100, last_refund_id: 'pr-foreign' }),
    );
  });

  it('номер чека возврата привязывается один раз', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'payment_refunds', 'pr-1'), {
        fiscal_number: 'ККМ-В-10', fiscal_attached_by: 'cashierA',
        fiscal_attached_at: serverTimestamp(),
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payment_refunds', 'pr-1'), {
        fiscal_number: 'ККМ-В-подмена', fiscal_attached_by: 'cashierA',
      }),
    );
    // Бухгалтер (kkm.manage, без права кассы) — тоже привязывает.
    await assertSucceeds(
      updateDoc(doc(ctx('accountantA'), 'payment_refunds', 'pr-2'), {
        fiscal_number: 'ККМ-В-11', fiscal_attached_by: 'accountantA',
      }),
    );
    // Сумму под видом привязки не поправить.
    await assertFails(
      updateDoc(doc(ctx('accountantA'), 'payment_refunds', 'pr-l1'), {
        fiscal_number: 'ККМ-В-12', fiscal_attached_by: 'accountantA', amount: 1,
      }),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Касса и замок смены (PLAN §2.1, §2.2).
//
// Две открытые смены одновременно правила раньше не запрещали: два
// устройства открывали две, остаток на начало учитывался дважды, платежи
// уходили в ту, что нашлась первой. Теперь смена открывается только вместе с
// замком кассы, а закрывается только вместе с его освобождением.
// ─────────────────────────────────────────────────────────────────────────────
describe('Касса: замок смены (cash_registers)', () => {
  const C = 'clinic-c';
  const D = 'clinic-d';
  const shift = (clinic, reg, uid, over = {}) => ({
    clinic_id: clinic,
    register_id: reg,
    day: dayKey(),
    opening_amount: 0,
    status: 'open',
    opened_by: uid,
    opened_at: serverTimestamp(),
    ...over,
  });
  // Пакет: смена + касса (create — новая касса, иначе правка замка).
  const openBatch = (uid, shiftId, shiftData, regId, reg) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    if (shiftData) b.set(doc(db, 'cash_shifts', shiftId), shiftData);
    if (reg.create) b.set(doc(db, 'cash_registers', regId), reg.create);
    if (reg.update) b.update(doc(db, 'cash_registers', regId), reg.update);
    return b.commit();
  };
  const closeBatch = (uid, shiftId, shiftPatch, regId, regPatch) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.update(doc(db, 'cash_shifts', shiftId), shiftPatch);
    if (regPatch) b.update(doc(db, 'cash_registers', regId), regPatch);
    return b.commit();
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      // Клиника D переходит на кассы с уже открытой сменой старой схемы.
      await setDoc(doc(db, 'cash_shifts', 'd-legacy'), {
        clinic_id: D, day: dayKey(), opening_amount: 200, status: 'open',
        opened_by: 'cashierD',
      });
      await setDoc(doc(db, 'cash_shifts', 'd-closed'), {
        clinic_id: D, day: dayKey(-1), opening_amount: 0, status: 'closed',
        opened_by: 'cashierD', counted_amount: 0,
      });
      // Старая открытая смена клиники A вне замка.
      await setDoc(doc(db, 'cash_shifts', 'lg-open-a'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 0, status: 'open',
        opened_by: 'cashierA',
      });
      // Замок, указывающий на закрытую смену (после ручной миграции).
      await setDoc(doc(db, 'cash_shifts', 'st-closed'), {
        clinic_id: CLINIC_A, day: dayKey(-1), opening_amount: 0,
        status: 'closed', opened_by: 'cashierA', counted_amount: 0,
      });
      await setDoc(doc(db, 'cash_registers', `${CLINIC_A}__stale2`), {
        clinic_id: CLINIC_A, name: 'Касса 2', open_shift_id: 'st-closed',
      });
    });
  });

  it('первое открытие: касса заводится вместе со сменой', async () => {
    await assertSucceeds(
      openBatch('cashierC', 'c-sh-1', shift(C, `${C}__main`, 'cashierC'),
        `${C}__main`, { create: {
          clinic_id: C, name: 'Основная касса', open_shift_id: 'c-sh-1',
          last_counted: null, last_closed_shift_id: null,
          updated_by: 'cashierC', updated_at: serverTimestamp(),
        } }),
    );
  });

  it('вторую смену на ту же кассу не открыть — замок занят', async () => {
    await assertFails(
      openBatch('cashierC', 'c-sh-2', shift(C, `${C}__main`, 'cashierC'),
        `${C}__main`, { update: { open_shift_id: 'c-sh-2' } }),
    );
    // И смену без пакета с кассой — тоже.
    await assertFails(
      setDoc(doc(ctx('cashierC'), 'cash_shifts', 'c-sh-3'),
        shift(C, `${C}__main`, 'cashierC')),
    );
  });

  it('платёж идёт в смену, которую держит касса', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('cashierC'), 'payments', 'c-pay-1'), {
        clinic_id: C, patient_name: 'Пациент', items: [], total: 500,
        method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierC',
        created_at: serverTimestamp(), register_id: `${C}__main`,
        shift_id: 'c-sh-1',
      }),
    );
  });

  it('кассу не правят отдельно от смены', async () => {
    const ref = doc(ctx('cashierC'), 'cash_registers', `${C}__main`);
    // Снять замок, не закрыв смену, — нет.
    await assertFails(updateDoc(ref, { open_shift_id: null }));
    // Подогнать «пересчёт прошлой смены» под нужный остаток — нет.
    await assertFails(updateDoc(ref, { last_counted: 100000 }));
    await assertFails(updateDoc(ref, { name: 'Другая' }));
    await assertFails(deleteDoc(doc(ctx('root'), 'cash_registers', REG_A)));
  });

  it('закрыть смену, которую держит касса, можно только вместе с замком', async () => {
    const patch = closeShiftPatch('cashierC', { opening: 0, counted: 500, expected: 500 });
    // Без освобождения замка касса «держала» бы закрытую смену.
    await assertFails(closeBatch('cashierC', 'c-sh-1', patch));
    // last_counted — ровно пересчёт закрываемой смены.
    await assertFails(
      closeBatch('cashierC', 'c-sh-1', patch, `${C}__main`, {
        open_shift_id: null, last_counted: 999, last_closed_shift_id: 'c-sh-1',
      }),
    );
    // Освободить замок, не закрыв смену, — нет.
    await assertFails(
      updateDoc(doc(ctx('cashierC'), 'cash_registers', `${C}__main`), {
        open_shift_id: null, last_counted: 500, last_closed_shift_id: 'c-sh-1',
      }),
    );
    await assertSucceeds(
      closeBatch('cashierC', 'c-sh-1', patch, `${C}__main`, {
        open_shift_id: null, last_counted: 500, last_closed_shift_id: 'c-sh-1',
        updated_by: 'cashierC', updated_at: serverTimestamp(),
      }),
    );
  });

  it('касса закрыта — платёж отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierC'), 'payments', 'c-pay-2'), {
        clinic_id: C, patient_name: 'Пациент', items: [], total: 500,
        method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierC',
        created_at: serverTimestamp(), register_id: `${C}__main`,
        shift_id: 'c-sh-1',
      }),
    );
  });

  it('остаток на начало ≠ пересчёту прошлой смены — только с причиной', async () => {
    const reg = { update: { open_shift_id: 'c-sh-4' } };
    await assertFails(
      openBatch('cashierC', 'c-sh-4',
        shift(C, `${C}__main`, 'cashierC', { opening_amount: 400 }), `${C}__main`, reg),
    );
    await assertFails(
      openBatch('cashierC', 'c-sh-4',
        shift(C, `${C}__main`, 'cashierC', {
          opening_amount: 400, opening_reason: 'размен',
        }), `${C}__main`, reg),
    );
    // Отрицательный остаток — никогда.
    await assertFails(
      openBatch('cashierC', 'c-sh-4',
        shift(C, `${C}__main`, 'cashierC', {
          opening_amount: -100, opening_reason: 'ошибка пересчёта вчера',
        }), `${C}__main`, reg),
    );
    await assertSucceeds(
      openBatch('cashierC', 'c-sh-4',
        shift(C, `${C}__main`, 'cashierC', {
          opening_amount: 400, opening_reason: 'Сто сом отдали инкассатору утром',
        }), `${C}__main`, reg),
    );
  });

  it('остаток, равный пересчёту прошлой смены, причины не требует', async () => {
    // Закрываем c-sh-4 (пересчитано 500) и открываем следующую на 500.
    await assertSucceeds(
      closeBatch('cashierC', 'c-sh-4',
        closeShiftPatch('cashierC', { opening: 400, counted: 500, expected: 500 }),
        `${C}__main`, {
          open_shift_id: null, last_counted: 500, last_closed_shift_id: 'c-sh-4',
        }),
    );
    await assertSucceeds(
      openBatch('cashierC', 'c-sh-5',
        shift(C, `${C}__main`, 'cashierC', { opening_amount: 500 }),
        `${C}__main`, { update: { open_shift_id: 'c-sh-5' } }),
    );
  });

  it('при переходе касса «усыновляет» уже открытую смену своей клиники', async () => {
    // Закрытую смену и смену чужой клиники — нет.
    await assertFails(
      setDoc(doc(ctx('cashierD'), 'cash_registers', `${D}__main`), {
        clinic_id: D, name: 'Основная касса', open_shift_id: 'd-closed',
      }),
    );
    await assertFails(
      setDoc(doc(ctx('cashierD'), 'cash_registers', `${D}__main`), {
        clinic_id: D, name: 'Основная касса', open_shift_id: SH_A,
      }),
    );
    // Подставленный «пересчёт» на создании — нет.
    await assertFails(
      setDoc(doc(ctx('cashierD'), 'cash_registers', `${D}__main`), {
        clinic_id: D, name: 'Основная касса', open_shift_id: 'd-legacy',
        last_counted: 200,
      }),
    );
    await assertSucceeds(
      setDoc(doc(ctx('cashierD'), 'cash_registers', `${D}__main`), {
        clinic_id: D, name: 'Основная касса', open_shift_id: 'd-legacy',
        last_counted: null, last_closed_shift_id: null,
      }),
    );
    // Платёж идёт в усыновлённую смену.
    await assertSucceeds(
      setDoc(doc(ctx('cashierD'), 'payments', 'd-pay-1'), {
        clinic_id: D, patient_name: 'Пациент', items: [], total: 300,
        method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierD',
        created_at: serverTimestamp(), register_id: `${D}__main`,
        shift_id: 'd-legacy',
      }),
    );
  });

  it('усыновлённая смена старой схемы закрывается вместе с замком', async () => {
    const patch = closeShiftPatch('cashierD', { opening: 200, counted: 500, expected: 500 });
    await assertFails(closeBatch('cashierD', 'd-legacy', patch));
    await assertSucceeds(
      closeBatch('cashierD', 'd-legacy', patch, `${D}__main`, {
        open_shift_id: null, last_counted: 500, last_closed_shift_id: 'd-legacy',
      }),
    );
  });

  it('старая открытая смена ВНЕ замка закрывается без кассы', async () => {
    // Касса A держит другую смену: эта смена — наследие (например, вторая
    // открытая смена той самой гонки). Закрыть её надо, и касса тут ни при
    // чём.
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'lg-open-a'),
        closeShiftPatch('cashierA', { opening: 0, counted: 0, expected: 0 })),
    );
  });

  it('замок на закрытой смене (после миграции) не запирает кассу', async () => {
    await assertSucceeds(
      openBatch('cashierA', 'st-new',
        shift(CLINIC_A, `${CLINIC_A}__stale2`, 'cashierA'),
        `${CLINIC_A}__stale2`, { update: { open_shift_id: 'st-new' } }),
    );
  });

  it('вторую кассу клиники заводит только супер-админ', async () => {
    const reg = (id) => setDoc(doc(ctx('cashierA'), 'cash_registers', id), {
      clinic_id: CLINIC_A, name: 'Касса 3', open_shift_id: null,
    });
    await assertFails(reg(`${CLINIC_A}__third`));
    await assertSucceeds(
      setDoc(doc(ctx('root'), 'cash_registers', `${CLINIC_A}__third`), {
        clinic_id: CLINIC_A, name: 'Касса 3', open_shift_id: null,
      }),
    );
  });

  it('касса чужой клиники не читается и не заводится', async () => {
    await assertSucceeds(getDoc(doc(ctx('cashierA'), 'cash_registers', REG_A)));
    await assertFails(getDoc(doc(ctx('cashierA'), 'cash_registers', REG_B)));
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'cash_registers', `${CLINIC_B}__x`), {
        clinic_id: CLINIC_B, name: 'Чужая', open_shift_id: null,
      }),
    );
    // Имя документа обязано начинаться со своей клиники.
    await assertFails(
      setDoc(doc(ctx('root'), 'cash_registers', `${CLINIC_B}__y`), {
        clinic_id: CLINIC_A, name: 'Подмена', open_shift_id: null,
      }),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Закрытие смены: снимок отчёта (PLAN §2.3).
//
// Раньше закрытие проверяло только переход статуса: difference мог быть
// любым, и смена с любой недостачей выглядела в истории «сходится».
// ─────────────────────────────────────────────────────────────────────────────
describe('Закрытие смены: снимок отчёта', () => {
  const ids = ['cs-1', 'cs-2', 'cs-3', 'cs-4', 'cs-5', 'cs-6', 'cs-7'];
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      for (const id of ids) {
        await setDoc(doc(c.firestore(), 'cash_shifts', id), {
          clinic_id: CLINIC_A, day: dayKey(), opening_amount: 1000,
          status: 'open', opened_by: 'cashierA',
        });
      }
    });
  });
  const close = (id, patch) =>
    updateDoc(doc(ctx('cashierA'), 'cash_shifts', id), patch);
  const ok = (over = {}, nums = { opening: 1000, counted: 1000, expected: 1000 }) =>
    ({ ...closeShiftPatch('cashierA', nums), ...over });

  it('difference обязан быть равен counted − expected', async () => {
    // Снимок и документ согласованы между собой (оба говорят «0»), но не с
    // арифметикой: недостача 100 выдана за «сходится». Ровно так раньше
    // выглядела бы любая смена — правило difference не проверяло.
    const nums = { opening: 1000, counted: 900, expected: 1000 };
    await assertFails(close('cs-1', ok({
      difference: 0,
      report: { ...shiftReport(nums), difference: 0 },
    }, nums)));
    // И снимок не может разойтись с документом.
    await assertFails(close('cs-1', ok({
      difference_reason: 'Сдача выдана дважды, пациент обещал вернуть',
      report: { ...shiftReport(nums), difference: 0 },
    }, nums)));
  });

  it('расхождение — только с причиной от 10 символов', async () => {
    const nums = { opening: 1000, counted: 900, expected: 1000 };
    await assertFails(close('cs-1', ok({}, nums)));
    await assertFails(close('cs-1', ok({ difference_reason: 'недостача' }, nums)));
    await assertSucceeds(close('cs-1', ok({
      difference_reason: 'Сдача выдана дважды, пациент обещал вернуть',
    }, nums)));
  });

  it('снимок обязан сходиться с документом смены', async () => {
    const r = shiftReport({ opening: 1000, counted: 1000, expected: 1000 });
    // Остаток на начало в снимке — не тот, что в смене.
    await assertFails(close('cs-2', ok({ report: { ...r, opening: 0 } })));
    // Пересчёт в снимке — не тот, что в документе.
    await assertFails(close('cs-2', ok({ report: { ...r, counted: 5 } })));
    // Ожидаемое в документе — не то, что в снимке.
    await assertFails(close('cs-2', ok({ expected_amount: 1 })));
    // Без снимка — нет.
    await assertFails(close('cs-2', ok({ report: null })));
  });

  it('отрицательные суммы снимка и пересчёта отклоняются', async () => {
    const r = shiftReport({ opening: 1000, counted: 1000, expected: 1000 });
    await assertFails(close('cs-3', ok({
      report: { ...r, income: { ...r.income, total: -1 } },
    })));
    await assertFails(close('cs-3', ok({
      report: { ...r, adjustments: { in: 0, out: -5, count: 1 } },
    })));
    await assertFails(close('cs-3', ok({}, { opening: 1000, counted: -5, expected: -5 })));
  });

  it('закрыл — вошедший, в серверное время', async () => {
    await assertFails(close('cs-4', ok({ closed_by: 'regA' })));
    await assertFails(close('cs-4', ok({
      closed_at: new Date('2026-01-01T00:00:00Z'),
    })));
    await assertSucceeds(close('cs-4', ok()));
  });

  it('при закрытии остаток, день и автор открытия не переписываются', async () => {
    await assertFails(close('cs-5', ok({ opening_amount: 0 })));
    await assertFails(close('cs-5', ok({ day: '2020-01-01' })));
    await assertFails(close('cs-5', ok({ opened_by: 'regA' })));
    await assertFails(close('cs-5', ok({ anything: true })));
  });

  it('закрытая смена неизменна, повторно не закрывается', async () => {
    await assertFails(close('cs-4', ok()));
    await assertFails(close('cs-4', { difference_reason: 'дописать задним числом' }));
  });

  it('ожидаемый остаток может быть отрицательным — смену всё равно закрыть', async () => {
    // Корректировка «−» больше остатка дала бы минус в формуле; запирать
    // из-за этого смену значило бы оставить кассира без выхода.
    await assertSucceeds(close('cs-6', ok({
      difference_reason: 'Корректировка превысила остаток, разбирается',
    }, { opening: 1000, counted: 0, expected: -50 })));
  });

  it('без права кассы смену не закрыть', async () => {
    await assertFails(
      updateDoc(doc(ctx('regA'), 'cash_shifts', 'cs-7'),
        closeShiftPatch('regA', { opening: 1000, counted: 1000, expected: 1000 })),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Внесения и корректировки (PLAN §2.6).
// ─────────────────────────────────────────────────────────────────────────────
describe('Касса: внесения и корректировки', () => {
  const adj = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    type: 'deposit',
    amount: 1000,
    method: 'cash',
    reason: 'размен',
    day: dayKey(),
    created_by: uid,
    created_at: serverTimestamp(),
    ...inShiftA,
    ...over,
  });
  const add = (uid, id, data) =>
    setDoc(doc(ctx(uid), 'cash_adjustments', id), data);

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'cash_shifts', 'adj-closed'), {
        clinic_id: CLINIC_A, day: dayKey(-1), opening_amount: 0,
        status: 'closed', opened_by: 'cashierA', counted_amount: 0,
      });
      await setDoc(doc(db, 'cash_shifts', 'adj-closed-b'), {
        clinic_id: CLINIC_B, day: dayKey(-1), opening_amount: 0,
        status: 'closed', opened_by: 'cashierB', counted_amount: 0,
      });
      await setDoc(doc(db, 'cash_shifts', 'adj-open-free'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 0,
        status: 'open', opened_by: 'cashierA',
      });
    });
  });

  it('кассир вносит наличные в открытую смену', async () => {
    await assertSucceeds(add('cashierA', 'adj-dep-1', adj('cashierA')));
  });

  it('внесение — только наличными, с причиной, в открытую смену', async () => {
    await assertFails(add('cashierA', 'adj-dep-2', adj('cashierA', { method: 'card' })));
    await assertFails(add('cashierA', 'adj-dep-3', adj('cashierA', { reason: '' })));
    await assertFails(add('cashierA', 'adj-dep-4', adj('cashierA', {
      register_id: null, shift_id: null,
    })));
    await assertFails(add('cashierA', 'adj-dep-5', adj('cashierA', { amount: 0 })));
    await assertFails(add('cashierA', 'adj-dep-6', adj('cashierA', { amount: -500 })));
  });

  it('бухгалтер не вносит наличные (нет права кассы)', async () => {
    await assertFails(add('accountantA', 'adj-dep-acc', adj('accountantA')));
  });

  it('корректировку делает cash.adjust с причиной от 10 символов', async () => {
    const corr = (uid, over = {}) => adj(uid, {
      type: 'correction_out', amount: 50,
      reason: 'Пересчёт: ошибка в сдаче утром', ...over,
    });
    // Кассир — нет: тот, кто принимает деньги, свою недостачу не правит.
    await assertFails(add('cashierA', 'adj-c-1', corr('cashierA')));
    await assertFails(add('accountantA', 'adj-c-2', corr('accountantA', {
      reason: 'ошибка',
    })));
    await assertSucceeds(add('accountantA', 'adj-c-3', corr('accountantA')));
    await assertSucceeds(add('directorA', 'adj-c-4', corr('directorA', {
      type: 'correction_in',
    })));
    // Неизвестный тип — нет.
    await assertFails(add('accountantA', 'adj-c-5', corr('accountantA', {
      type: 'gift',
    })));
  });

  it('поправка ЗАКРЫТОЙ смены — target_shift_id без shift_id', async () => {
    const fix = (over = {}) => adj('accountantA', {
      type: 'correction_in', amount: 100,
      reason: 'Найден неучтённый чек вчерашней смены', register_id: REG_A,
      shift_id: null, target_shift_id: 'adj-closed', ...over,
    });
    await assertSucceeds(add('accountantA', 'adj-t-1', fix()));
    // Заодно и в открытую смену — нет: сумма учлась бы дважды.
    await assertFails(add('accountantA', 'adj-t-2', fix({ shift_id: SH_A })));
    // Открытую смену «поправкой закрытой» — нет.
    await assertFails(add('accountantA', 'adj-t-3', fix({
      target_shift_id: 'adj-open-free',
    })));
    // Чужую клинику — нет.
    await assertFails(add('accountantA', 'adj-t-4', fix({
      target_shift_id: 'adj-closed-b',
    })));
  });

  it('корректировка неизменна', async () => {
    await assertFails(
      updateDoc(doc(ctx('accountantA'), 'cash_adjustments', 'adj-c-3'), {
        amount: 1,
      }),
    );
    await assertFails(
      deleteDoc(doc(ctx('root'), 'cash_adjustments', 'adj-c-3')),
    );
  });

  it('чужая клиника корректировки не видит и не пишет', async () => {
    await assertFails(getDoc(doc(ctx('cashierB'), 'cash_adjustments', 'adj-dep-1')));
    await assertSucceeds(getDoc(doc(ctx('cashierA'), 'cash_adjustments', 'adj-dep-1')));
    await assertFails(add('cashierB', 'adj-b', adj('cashierB', {
      clinic_id: CLINIC_A,
    })));
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Расходы и изъятия: суммы, смена и сторно (PLAN §2.6, §2.9).
// ─────────────────────────────────────────────────────────────────────────────
describe('Касса: расходы, изъятия и сторно', () => {
  const wd = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    amount: 1000,
    reason: 'инкассация',
    day: dayKey(),
    created_by: uid,
    created_at: serverTimestamp(),
    ...inShiftA,
    ...over,
  });
  const ex = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    amount: 700,
    category: 'Хозтовары',
    method: 'cash',
    day: dayKey(),
    created_by: uid,
    created_at: serverTimestamp(),
    ...inShiftA,
    ...over,
  });
  const voidPatch = (uid, over = {}) => ({
    voided: true,
    void_reason: 'Расход проведён дважды по ошибке',
    voided_by: uid,
    voided_at: serverTimestamp(),
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'cash_expenses', 'ex-void'), {
        clinic_id: CLINIC_A, amount: 700, category: 'Хозтовары', method: 'cash',
        day: dayKey(), created_by: 'cashierA', shift_id: SH_A,
      });
      await setDoc(doc(db, 'cash_withdrawals', 'wd-void'), {
        clinic_id: CLINIC_A, amount: 500, reason: 'инкассация',
        day: dayKey(), created_by: 'cashierA', shift_id: SH_A,
      });
      await setDoc(doc(db, 'cash_expenses', 'ex-void-b'), {
        clinic_id: CLINIC_B, amount: 700, category: 'Хозтовары', method: 'cash',
        day: dayKey(), created_by: 'cashierB',
      });
    });
  });

  it('изъятие: сумма > 0, причина, открытая смена', async () => {
    const put = (id, data) => setDoc(doc(ctx('cashierA'), 'cash_withdrawals', id), data);
    // Отрицательное изъятие скрывало бы излишек.
    await assertFails(put('wd-1', wd('cashierA', { amount: -100 })));
    await assertFails(put('wd-2', wd('cashierA', { amount: '100' })));
    await assertFails(put('wd-3', wd('cashierA', { reason: null })));
    await assertFails(put('wd-4', wd('cashierA', { register_id: null, shift_id: null })));
    await assertSucceeds(put('wd-5', wd('cashierA')));
  });

  it('изъятие при закрытой кассе — только cash.override с причиной', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('adminA'), 'cash_withdrawals', 'wd-ov'), wd('adminA', {
        shift_id: null, override_reason: 'Инкассация после закрытия кассы',
      })),
    );
  });

  it('расход: способ из перечня, сумма > 0, смена при ЛЮБОМ способе', async () => {
    const put = (id, data) => setDoc(doc(ctx('cashierA'), 'cash_expenses', id), data);
    await assertFails(put('ex-1', ex('cashierA', { method: 'barter' })));
    await assertFails(put('ex-2', ex('cashierA', { amount: 0 })));
    await assertFails(put('ex-3', ex('cashierA', { category: '' })));
    // Безналичный расход тоже — только в смене.
    await assertFails(put('ex-4', ex('cashierA', {
      method: 'transfer', register_id: null, shift_id: null,
    })));
    await assertSucceeds(put('ex-5', ex('cashierA', { method: 'transfer' })));
    // Запись не рождается погашенной.
    await assertFails(put('ex-6', ex('cashierA', { voided: true })));
  });

  it('сторно расхода: cash.adjust, один раз, с причиной, от своего имени', async () => {
    const ref = (uid) => doc(ctx(uid), 'cash_expenses', 'ex-void');
    // Кассир сам свой расход не гасит.
    await assertFails(updateDoc(ref('cashierA'), voidPatch('cashierA')));
    await assertFails(updateDoc(ref('accountantA'), voidPatch('accountantA', {
      void_reason: 'ошибка',
    })));
    await assertFails(updateDoc(ref('accountantA'), voidPatch('directorA')));
    // Гашение без отметки «кто/когда» — нет: все четыре поля вместе.
    await assertFails(updateDoc(ref('accountantA'), {
      voided: true, void_reason: 'Расход проведён дважды по ошибке',
    }));
    // Под видом сторно сумму не поправить.
    await assertFails(updateDoc(ref('accountantA'), voidPatch('accountantA', {
      amount: 1,
    })));
    await assertSucceeds(updateDoc(ref('accountantA'), voidPatch('accountantA')));
    // Погашенное заморожено: ни второго гашения, ни правки.
    await assertFails(updateDoc(ref('directorA'), voidPatch('directorA')));
    await assertFails(updateDoc(ref('directorA'), { amount: 1 }));
  });

  it('сторно изъятия — директором; чужой клиники — никем', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('directorA'), 'cash_withdrawals', 'wd-void'),
        voidPatch('directorA')),
    );
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'cash_expenses', 'ex-void-b'),
        voidPatch('directorA')),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Фискальные смены ККМ (PLAN §2.4).
// ─────────────────────────────────────────────────────────────────────────────
describe('ККМ: фискальные смены', () => {
  const kkm = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    register_id: REG_A,
    status: 'open',
    opened_by: uid,
    opened_at: serverTimestamp(),
    ...over,
  });
  const closePatch = (uid, over = {}) => ({
    status: 'closed',
    closed_by: uid,
    closed_at: serverTimestamp(),
    z_number: 'Z-0042',
    z_totals: { cash: 15000, card: 8000, refunds: 500 },
    ...over,
  });
  // Открытие и закрытие фискальной смены — пакетом с замком kkm_locks/{касса}
  // (S11): одна открытая фискальная смена на кассу держится сервером.
  const lockA = (uid, sid) => ({
    clinic_id: CLINIC_A, open_kkm_shift_id: sid,
    updated_by: uid, updated_at: serverTimestamp(),
  });
  const openKkm = (uid, id, data = kkm(uid), lock = lockA(uid, id)) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.set(doc(db, 'kkm_shifts', id), data);
    if (lock) b.set(doc(db, 'kkm_locks', data.register_id), lock);
    return b.commit();
  };
  const closeKkm = (uid, id, patch, release = true) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.update(doc(db, 'kkm_shifts', id), patch);
    if (release) b.set(doc(db, 'kkm_locks', REG_A), lockA(uid, null));
    return b.commit();
  };

  it('кассир открывает фискальную смену; регистратор — нет', async () => {
    // Регистратор — первым, пока замок свободен: отказ из-за права, а не
    // из-за занятого замка.
    await assertFails(openKkm('regA', 'kkm-reg'));
    await assertFails(
      openKkm('cashierA', 'kkm-bad', kkm('cashierA', { status: 'closed' })),
    );
    await assertSucceeds(openKkm('cashierA', 'kkm-1'));
  });

  it('закрытие — один раз, с номером Z-отчёта и итогами', async () => {
    const ref = (uid) => doc(ctx(uid), 'kkm_shifts', 'kkm-1');
    await assertFails(closeKkm('cashierA', 'kkm-1', closePatch('cashierA', { z_number: '' })));
    await assertFails(closeKkm('cashierA', 'kkm-1', closePatch('cashierA', {
      z_totals: { cash: -1, card: 0, refunds: 0 },
    })));
    await assertFails(closeKkm('cashierA', 'kkm-1', closePatch('cashierA', {
      z_totals: { cash: 1, card: 0 },
    })));
    await assertFails(closeKkm('cashierA', 'kkm-1', closePatch('regA')));
    await assertSucceeds(closeKkm('cashierA', 'kkm-1', closePatch('cashierA')));
    // Неизменна после закрытия.
    await assertFails(updateDoc(ref('cashierA'), { z_number: 'Z-0043' }));
    await assertFails(updateDoc(ref('directorA'), { note: 'исправление' }));
    await assertFails(deleteDoc(doc(ctx('root'), 'kkm_shifts', 'kkm-1')));
  });

  it('бухгалтер ведёт ККМ и привязывает чеки к платежам', async () => {
    await assertSucceeds(openKkm('accountantA', 'kkm-acc'));
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'kkm-pay'), {
        clinic_id: CLINIC_A, status: 'paid', total: 300, items: [],
        method: 'cash', day: dayKey(), created_by: 'cashierA',
      });
    });
    await assertSucceeds(
      updateDoc(doc(ctx('accountantA'), 'payments', 'kkm-pay'), {
        fiscal_number: 'ККМ-500', fiscal_attached_by: 'accountantA',
      }),
    );
  });

  it('фискальная смена независима от внутренней', async () => {
    // Внутреннюю смену закрывают, не закрывая ККМ (и наоборот): ради этого
    // их и развели. kkm-acc остаётся открытой.
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'cash_shifts', 'kkm-internal'), {
        clinic_id: CLINIC_A, day: dayKey(), opening_amount: 0,
        status: 'open', opened_by: 'cashierA',
      });
    });
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'kkm-internal'),
        closeShiftPatch('cashierA', { opening: 0, counted: 0, expected: 0 }, {
          report: {
            ...shiftReport({ opening: 0, counted: 0, expected: 0 }),
            fiscal: { gap_count: 2, gap_ids: ['p1', 'p2'] },
          },
        })),
    );
  });

  it('чужая клиника ККМ не видит', async () => {
    await assertFails(getDoc(doc(ctx('cashierB'), 'kkm_shifts', 'kkm-1')));
    await assertSucceeds(getDoc(doc(ctx('directorA'), 'kkm_shifts', 'kkm-1')));
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Платный приём при закрытой кассе (PLAN §2.9).
// ─────────────────────────────────────────────────────────────────────────────
describe('Приём: платная запись только при открытой кассе', () => {
  const visit = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    mrn: '00077',
    patient_name: 'Новиков Н.',
    birth_year: 1975,
    service_id: 'svc-fib',
    service_name: 'Фиброскан',
    service_price: 2500,
    status: 'awaiting_payment',
    queue_number: 1,
    day: dayKey(),
    created_by: uid,
    created_at: serverTimestamp(),
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'cash_registers', `${CLINIC_A}__empty`), {
        clinic_id: CLINIC_A, name: 'Закрытая касса', open_shift_id: null,
      });
    });
  });

  it('при открытой кассе регистратор записывает платного пациента', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('regA'), 'visits', 'vc-1'),
        visit('regA', { register_id: REG_A })),
    );
  });

  it('без кассы (или при закрытой) — отказ', async () => {
    await assertFails(setDoc(doc(ctx('regA'), 'visits', 'vc-2'), visit('regA')));
    await assertFails(
      setDoc(doc(ctx('regA'), 'visits', 'vc-3'),
        visit('regA', { register_id: `${CLINIC_A}__empty` })),
    );
    // Касса чужой клиники открытость не подтверждает.
    await assertFails(
      setDoc(doc(ctx('regA'), 'visits', 'vc-4'),
        visit('regA', { register_id: REG_B })),
    );
  });

  it('cash.override записывает платного при закрытой кассе — только с причиной', async () => {
    // РАНЬШЕ здесь стоял assertSucceeds исключения БЕЗ причины: ветка
    // cash.override у приёма причину не требовала, и след оставался только
    // в журнале, который пишется по возможности. Теперь — как у денег
    // (overrideOk): причина от 10 символов (без пробелов по краям).
    await assertFails(setDoc(doc(ctx('adminA'), 'visits', 'vc-5'), visit('adminA')));
    await assertFails(setDoc(doc(ctx('adminA'), 'visits', 'vc-5'),
      visit('adminA', { override_reason: '   коротко   ' })));
    // Без права cash.override причина не помогает.
    await assertFails(setDoc(doc(ctx('regA'), 'visits', 'vc-5r'),
      visit('regA', { override_reason: 'Касса закрыта, пациент из района' })));
    await assertSucceeds(setDoc(doc(ctx('adminA'), 'visits', 'vc-5'),
      visit('adminA', { override_reason: 'Касса закрыта, пациент из района' })));
  });

  it('приём без услуги — без цены и без кассы, бесплатная услуга — тоже', async () => {
    // РАНЬШЕ здесь проходил vc-6 — УСЛУГА прайса (svc-fib) с ценой null при
    // закрытой кассе: отсутствием цены обходили запрет платной записи.
    // Клиент услугу без цены не записывает («Не удалось определить
    // услугу»), поэтому названная услуга обязана нести цену.
    await assertFails(
      setDoc(doc(ctx('regA'), 'visits', 'vc-6'),
        visit('regA', { service_price: null })),
    );
    // Своя услуга (название без id прайса) — то же самое.
    const custom = visit('regA', { service_price: null });
    delete custom.service_id;
    await assertFails(setDoc(doc(ctx('regA'), 'visits', 'vc-6n'), custom));
    // Приём без услуги — как раньше: без цены, без кассы.
    const free = visit('regA');
    delete free.service_id;
    delete free.service_name;
    delete free.service_price;
    await assertSucceeds(setDoc(doc(ctx('regA'), 'visits', 'vc-6f'), free));
    await assertSucceeds(
      setDoc(doc(ctx('regA'), 'visits', 'vc-6z'),
        { ...free, service_price: null }),
    );
    // Бесплатная услуга (цена 0) — не платная запись, касса не нужна.
    await assertSucceeds(
      setDoc(doc(ctx('regA'), 'visits', 'vc-7'), visit('regA', { service_price: 0 })),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Касса закрыта — медицинская работа идёт.
//
// Проверка кассы стоит ТОЛЬКО в денежных коллекциях, а не в isActive():
// урок «оплаты платформы» — проверка в основании прав закрывает всё сразу, и
// закрытая касса остановила бы приём врача, анализы и карты.
// ─────────────────────────────────────────────────────────────────────────────
describe('Касса закрыта — ЭМК и анализы пишутся', () => {
  const E = 'clinic-e';
  const STAFF_E = {
    doctorE: {
      clinic_id: E, role: 'Врач',
      permissions: [
        'patients.read', 'patients.update', 'analyses.read', 'fibroscan.read',
        'fibroscan.write', 'visits.read', 'orders.read', 'orders.write',
        'encounters.read', 'encounters.write',
      ],
    },
    labE: {
      clinic_id: E, role: 'Лаборант',
      permissions: ['analyses.read', 'analyses.write', 'patients.read'],
    },
    regE: {
      clinic_id: E, role: 'Регистратор',
      permissions: [
        'patients.read', 'patients.create', 'patients.update', 'visits.create',
        'visits.read', 'visits.update',
      ],
    },
    cashierE: {
      clinic_id: E, role: 'Кассир',
      permissions: ['payments.read', 'payments.create', 'visits.read', 'visits.update'],
    },
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const [uid, data] of Object.entries(STAFF_E)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      await setDoc(doc(db, 'cash_shifts', 'e-sh-0'), {
        clinic_id: E, register_id: `${E}__main`, day: dayKey(-1),
        opening_amount: 0, status: 'closed', opened_by: 'cashierE',
        counted_amount: 0,
      });
      // Касса закрыта: замок пуст.
      await setDoc(doc(db, 'cash_registers', `${E}__main`), {
        clinic_id: E, name: 'Основная касса', open_shift_id: null,
        last_counted: 0, last_closed_shift_id: 'e-sh-0',
      });
      await setDoc(doc(db, 'patients', 'e-pat'), {
        clinic_id: E, last_name: 'Пациентов',
      });
      await setDoc(doc(db, 'encounters', 'e-enc'), {
        clinic_id: E, status: 'draft', patient_id: 'e-pat', day: dayKey(),
        created_by: 'doctorE',
      });
      await setDoc(doc(db, 'visits', 'e-vis-paid'), {
        clinic_id: E, mrn: '1', patient_name: 'Пациентов', status: 'paid',
        queue_number: 1, day: dayKey(), created_by: 'regE',
      });
    });
  });

  it('фикстура честная: касса действительно закрыта — денег не принять', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierE'), 'payments', 'e-pay'), {
        clinic_id: E, patient_name: 'Пациентов', items: [], total: 500,
        method: 'cash', status: 'paid', day: dayKey(), created_by: 'cashierE',
        created_at: serverTimestamp(), register_id: `${E}__main`,
        shift_id: 'e-sh-0',
      }),
    );
  });

  it('врач ведёт ЭМК: создаёт, правит и подписывает приём', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('doctorE'), 'encounters', 'e-enc-new'), {
        clinic_id: E, status: 'draft', patient_id: 'e-pat', day: dayKey(),
        created_by: 'doctorE',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('doctorE'), 'encounters', 'e-enc'), {
        status: 'signed', signed_by: 'doctorE', signed_by_name: 'Врач Е.',
      }),
    );
  });

  it('лаборант вносит анализ, врач — фиброскан и назначение', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('labE'), 'analyses', 'e-an'), {
        clinic_id: E, patient_id: 'e-pat', analysis_type_name: 'АЛТ', value: 42,
      }),
    );
    await assertSucceeds(
      setDoc(doc(ctx('doctorE'), 'fibroscan', 'e-fib'), {
        clinic_id: E, patient_id: 'e-pat', lsm_kpa: 6.2,
      }),
    );
    await assertSucceeds(
      setDoc(doc(ctx('doctorE'), 'orders', 'e-ord'), {
        clinic_id: E, status: 'ordered', patient_id: 'e-pat', day: dayKey(),
        analysis_type_name: 'АСТ',
      }),
    );
  });

  it('регистратура ведёт карты и записывает на бесплатный приём', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('regE'), 'patients', 'e-pat'), { phone: '+996555000111' }),
    );
    await assertSucceeds(
      setDoc(doc(ctx('regE'), 'visits', 'e-vis-free'), {
        clinic_id: E, mrn: '1', patient_name: 'Пациентов', status: 'awaiting_payment',
        queue_number: 2, day: dayKey(), created_by: 'regE',
      }),
    );
  });

  it('оплаченная услуга завершается и при закрытой кассе', async () => {
    // paid → done: деньги уже приняты, завершение — не денежное действие.
    await assertSucceeds(
      updateDoc(doc(ctx('cashierE'), 'visits', 'e-vis-paid'), { status: 'done' }),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Владелец платформы оставляет след в журнале чужой клиники.
//
// Он управляет персоналом любой клиники, а записать об этом строку в её журнал
// не мог: правило требовало его домашнюю клинику. Действия самого
// привилегированного аккаунта не оставляли следов.
// ─────────────────────────────────────────────────────────────────────────────
describe('Журнал: владелец платформы в чужой клинике', () => {
  const entry = (who, clinic) => ({
    clinic_id: clinic,
    module: 'staff',
    entity: 'staff',
    entity_id: 'x',
    action: 'role_change',
    summary: 'Роль изменена',
    created_by: who,
    created_at: serverTimestamp(),
  });

  it('владелец платформы пишет в журнал другой клиники', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('platform'), 'audit', 'pl-1'), entry('platform', CLINIC_B)),
    );
  });

  it('сотрудник клиники в чужой журнал по-прежнему не пишет', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'audit', 'pl-2'), entry('cashierA', CLINIC_B)),
    );
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Продажа платформы: модули клиники, приостановка и «оплачено до».
//
// Владелец платформы решает, какие функции у какой клиники включены, может
// приостановить клинику целиком и задаёт срок оплаты. Всё это — поля
// clinics/{id}, и граница — здесь: скрытая в меню кнопка не мешает прямому
// запросу к коллекции.
//
// Фикстуры — СВОИ клиники с префиксом gt-, а не clinic-a/clinic-b: на тех
// держится весь файл и параллельный storage.test.js (одна база эмулятора), и
// любой флаг на них перевернул бы чужие тесты. Наборы прав — ровно из
// lib/core/auth/role_catalog.dart.
// ─────────────────────────────────────────────────────────────────────────────
const DAY_MS = 864e5;
const tsIn = (days) => Timestamp.fromDate(new Date(Date.now() + days * DAY_MS));

// kAllModules (lib/core/auth/clinic_types.dart).
const ALL_MODULES = [
  'patients', 'reception', 'cabinets', 'payments', 'debts', 'payroll',
  'encounters', 'analyses', 'orders', 'attachments', 'messaging', 'inventory',
  'service_costing', 'devices', 'fibroscan', 'fibrosis_indices', 'therapy',
  'followup', 'notices', 'dashboard', 'reports', 'audit',
];
// Девять ключей, которые были модулями до версии 2.
const V1_MODULES = [
  'dashboard', 'reception', 'patients', 'analyses', 'fibroscan', 'inventory',
  'payments', 'audit', 'catalog',
];

const ROLE_DOCTOR = [
  'patients.read', 'patients.update', 'analyses.read', 'fibroscan.read',
  'fibroscan.write', 'visits.read', 'followup.view', 'orders.read',
  'orders.write', 'encounters.read', 'encounters.write', 'attachments.read',
  'attachments.write',
];
const ROLE_REGISTRAR = [
  'patients.read', 'patients.create', 'patients.update', 'visits.create',
  'visits.read', 'visits.update', 'services.read', 'orders.read',
  'orders.write', 'attachments.read', 'attachments.write',
];
const ROLE_DIRECTOR = [
  'dashboard.view', 'patients.read', 'visits.read', 'analyses.read',
  'fibroscan.read', 'inventory.read', 'payments.read', 'services.read',
  'audit.read', 'followup.view', 'orders.read', 'encounters.read',
  'reports.view', 'attachments.read',
  'finance.view', 'finance.export', 'cash.adjust', 'cash.override',
  'payroll.manage', 'kkm.manage',
  // Решение владельца D-1 (role_catalog.dart): владелец ведёт и кассу.
  'payments.create', 'payments.refund', 'payments.discount',
];
const ROLE_CASHIER = [
  'payments.read', 'payments.create', 'payments.refund', 'services.read',
  'patients.read', 'visits.read', 'visits.update', 'orders.read',
  'kkm.manage',
];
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
const ROLE_ACCOUNTANT = [
  'finance.view', 'finance.export', 'reports.view', 'audit.read',
  'payments.read', 'services.read', 'visits.read', 'inventory.read',
  'cash.adjust', 'payroll.manage', 'kkm.manage',
];
// «Заведующий лабораторией» (фаза 2 «Ибн Сина», контракт L4): работа
// лаборанта, справочник бланков и ЯВНОЕ право утверждения норм. Ровно
// roleLabHead из role_catalog.dart — сверяет тест «L4» фазы 2.
// Фаза 3 (контракт P3): проверка и утверждение результатов —
// analyses.verify / analyses.approve, тоже только явным кодом.
const ROLE_LAB_HEAD = [
  'analyses.read', 'analyses.write', 'patients.read', 'visits.read',
  'catalog.manage', 'lab.refs.approve', 'inventory.read', 'inventory.write_off',
  'analyses.verify', 'analyses.approve', 'orders.read', 'orders.write',
];

const GT_CLINICS = {
  // Урезанная клиника: четыре модуля выключены явно (схема версии 2).
  'gt-lite': {
    name: 'Без фиброскана, кабинетов, выработки и журнала',
    modules_v: 2,
    modules: ALL_MODULES.filter(
      (m) => !['fibroscan', 'cabinets', 'payroll', 'audit'].includes(m),
    ),
  },
  // Всё включено и оплачено вперёд — зеркало для каждого отказа.
  'gt-paid': {
    name: 'Оплачена', active: true, modules_v: 2, modules: ALL_MODULES,
    paid_until: tsIn(30),
  },
  // Заведена ДО версии 2: старый явный список без фиброскана, без modules_v.
  'gt-v1': {
    name: 'Старый список',
    modules: V1_MODULES.filter((m) => m !== 'fibroscan'),
  },
  // Тот же старый список, но уже сохранённый новым клиентом (modules_v: 2):
  // теперь он буквальный, и ЭМК в нём нет.
  'gt-v2old': { name: 'v2 без ЭМК', modules_v: 2, modules: V1_MODULES },
  // Клиника без кассы: оплаты нет, приём закрывается сразу из «ждёт оплаты».
  'gt-nocash': {
    name: 'Без кассы',
    modules_v: 2,
    modules: ALL_MODULES.filter(
      (m) => !['payments', 'debts', 'payroll'].includes(m),
    ),
  },
  'gt-off': { name: 'Приостановлена', active: false },
  'gt-late': { name: 'Просрочена', paid_until: tsIn(-10) },
  'gt-grace': { name: 'Льготное окно', paid_until: tsIn(-1) },
  // Для проверки типов полей: её правит владелец платформы.
  'gt-types': { name: 'Типы полей' },
  // Модули-ИСТОЧНИКИ выключены, а переключатели зависимых остались включены
  // — ровно так остаётся после выключения «Кассы»: диалог владельца прямо
  // пишет, что переключатели зависимых модулей не трогаются.
  'gt-deps': {
    name: 'Зависимые без источников',
    modules_v: 2,
    modules: ALL_MODULES.filter(
      (m) => !['payments', 'analyses', 'inventory', 'encounters', 'reception']
        .includes(m),
    ),
  },
  // Старый документ без modules_v и без кассы: modulesV2() сам добавляет к
  // нему «Долги» и «Выработку» — владелец их не включал.
  'gt-v1nocash': {
    name: 'Старый список без кассы',
    modules: V1_MODULES.filter((m) => m !== 'payments'),
  },
  // Состав модулей правит владелец платформы (признак modules_at).
  'gt-mods': { name: 'Состав модулей v2', modules_v: 2, modules: ALL_MODULES },
  'gt-mods-v1': { name: 'Состав модулей v1', modules: V1_MODULES },
  // Самый дорогой для правил документ клиники — так выглядят действующие
  // клиники в проде: старый список (модули версии 2 добавляются правилом),
  // срок оплаты задан, флаг активности есть.
  'gt-v1paid': {
    name: 'Старый список, оплачена', active: true, modules: V1_MODULES,
    paid_until: tsIn(30),
  },
  // Тот же самый дорогой документ, но владелец включил «ККМ» (ключ в
  // старом списке без modules_v): пределы правил на путях ККМ мерятся здесь.
  // У gt-v1paid «ККМ» выключена — ключа нет, а в modulesV2() его нет.
  'gt-v1kkm': {
    name: 'Старый список с ККМ, оплачена', active: true,
    modules: [...V1_MODULES, 'kkm'], paid_until: tsIn(30),
  },
};

const GT_STAFF = {
  gt_doc_lite: { clinic_id: 'gt-lite', role: 'Врач', permissions: ROLE_DOCTOR },
  gt_doc_paid: { clinic_id: 'gt-paid', role: 'Врач', permissions: ROLE_DOCTOR },
  gt_doc_v1: { clinic_id: 'gt-v1', role: 'Врач', permissions: ROLE_DOCTOR },
  gt_doc_v2old: { clinic_id: 'gt-v2old', role: 'Врач', permissions: ROLE_DOCTOR },
  // Документа clinics/gt-ghost НЕТ — как у bootstrap-клиники "default".
  gt_doc_ghost: { clinic_id: 'gt-ghost', role: 'Врач', permissions: ROLE_DOCTOR },
  gt_doc_off: { clinic_id: 'gt-off', role: 'Врач', permissions: ROLE_DOCTOR },
  gt_doc_late: { clinic_id: 'gt-late', role: 'Врач', permissions: ROLE_DOCTOR },
  gt_reg_lite: { clinic_id: 'gt-lite', role: 'Регистратор', permissions: ROLE_REGISTRAR },
  gt_reg_paid: { clinic_id: 'gt-paid', role: 'Регистратор', permissions: ROLE_REGISTRAR },
  gt_reg_off: { clinic_id: 'gt-off', role: 'Регистратор', permissions: ROLE_REGISTRAR },
  gt_reg_nocash: { clinic_id: 'gt-nocash', role: 'Регистратор', permissions: ROLE_REGISTRAR },
  gt_reg_late: { clinic_id: 'gt-late', role: 'Регистратор', permissions: ROLE_REGISTRAR },
  gt_reg_grace: { clinic_id: 'gt-grace', role: 'Регистратор', permissions: ROLE_REGISTRAR },
  gt_dir_lite: { clinic_id: 'gt-lite', role: 'Директор', permissions: ROLE_DIRECTOR },
  gt_dir_paid: { clinic_id: 'gt-paid', role: 'Директор', permissions: ROLE_DIRECTOR },
  gt_root_lite: { clinic_id: 'gt-lite', role: 'Супер-админ', is_superuser: true, permissions: [] },
  gt_root_paid: { clinic_id: 'gt-paid', role: 'Супер-админ', is_superuser: true, permissions: [] },
  gt_root_off: { clinic_id: 'gt-off', role: 'Супер-админ', is_superuser: true, permissions: [] },
  gt_root_late: { clinic_id: 'gt-late', role: 'Супер-админ', is_superuser: true, permissions: [] },
  // Владельцы платформы с «неудачной» домашней клиникой.
  gt_platform_lite: {
    clinic_id: 'gt-lite', role: 'Владелец платформы',
    is_superuser: true, is_platform_admin: true, permissions: [],
  },
  gt_platform_off: {
    clinic_id: 'gt-off', role: 'Владелец платформы',
    is_superuser: true, is_platform_admin: true, permissions: [],
  },
  // Кого отключают: у каждого теста свой, чтобы порядок не влиял.
  gt_victim_off: { clinic_id: 'gt-off', role: 'Кассир', permissions: ['payments.read'] },
  gt_victim_late: { clinic_id: 'gt-late', role: 'Кассир', permissions: ['payments.read'] },
  gt_victim_late2: { clinic_id: 'gt-late', role: 'Кассир', permissions: ['payments.read'] },
  gt_victim_late_dis: {
    clinic_id: 'gt-late', role: 'Кассир', disabled: true, permissions: ['payments.read'],
  },
  gt_victim_paid: { clinic_id: 'gt-paid', role: 'Кассир', permissions: ['payments.read'] },
  gt_victim_paid2: { clinic_id: 'gt-paid', role: 'Кассир', permissions: ['payments.read'] },
  gt_victim_paid3: { clinic_id: 'gt-paid', role: 'Кассир', permissions: ['payments.read'] },
  gt_victim_late3: { clinic_id: 'gt-late', role: 'Кассир', permissions: ['payments.read'] },
  // Владелец платформы, числящийся в клинике, где работает её СОБСТВЕННЫЙ
  // супер-админ (как владелец в 'default' по README → Bootstrap).
  gt_platform_paid: {
    clinic_id: 'gt-paid', role: 'Владелец платформы',
    is_superuser: true, is_platform_admin: true, permissions: [],
  },
  gt_platform_late: {
    clinic_id: 'gt-late', role: 'Владелец платформы',
    is_superuser: true, is_platform_admin: true, permissions: [],
  },
  // Зависимости модулей: те же роли в клинике без источников и в полной.
  gt_cash_deps: { clinic_id: 'gt-deps', role: 'Кассир', permissions: ROLE_CASHIER },
  gt_cash_paid: { clinic_id: 'gt-paid', role: 'Кассир', permissions: ROLE_CASHIER },
  gt_cash_v1nocash: {
    clinic_id: 'gt-v1nocash', role: 'Кассир', permissions: ROLE_CASHIER,
  },
  gt_cash_v1: { clinic_id: 'gt-v1', role: 'Кассир', permissions: ROLE_CASHIER },
  gt_dir_deps: { clinic_id: 'gt-deps', role: 'Директор', permissions: ROLE_DIRECTOR },
  gt_doc_deps: { clinic_id: 'gt-deps', role: 'Врач', permissions: ROLE_DOCTOR },
  gt_rec_deps: { clinic_id: 'gt-deps', role: 'Ресепшен', permissions: ROLE_RECEPTION },
  gt_rec_paid: { clinic_id: 'gt-paid', role: 'Ресепшен', permissions: ROLE_RECEPTION },
  gt_reg_v1paid: {
    clinic_id: 'gt-v1paid', role: 'Регистратор', permissions: ROLE_REGISTRAR,
  },
  gt_dir_v1paid: {
    clinic_id: 'gt-v1paid', role: 'Директор', permissions: ROLE_DIRECTOR,
  },
  gt_rec_v1paid: {
    clinic_id: 'gt-v1paid', role: 'Ресепшен', permissions: ROLE_RECEPTION,
  },
  gt_adm_v1paid: {
    clinic_id: 'gt-v1paid', role: 'Администратор', permissions: ROLE_ADMINISTRATOR,
  },
  gt_acc_v1paid: {
    clinic_id: 'gt-v1paid', role: 'Главный бухгалтер', permissions: ROLE_ACCOUNTANT,
  },
  gt_rec_v1kkm: {
    clinic_id: 'gt-v1kkm', role: 'Ресепшен', permissions: ROLE_RECEPTION,
  },
  gt_acc_v1kkm: {
    clinic_id: 'gt-v1kkm', role: 'Главный бухгалтер', permissions: ROLE_ACCOUNTANT,
  },
};

// Касса каждой GT-клиники с открытой сменой: без неё денежные документы
// отклонялись бы из-за смены, а не из-за модуля, который проверяет тест.
const gtReg = (clinic) => `${clinic}__main`;
const gtShift = (clinic) => `${clinic}-sh`;
const gtInShift = (clinic) => ({ register_id: gtReg(clinic), shift_id: gtShift(clinic) });

const GT_FROM = '2026-08-01';
const GT_TO = '2026-08-31';
const gtRunId = (clinic) => `${clinic}__gt_doc_${clinic.slice(3)}__${GT_FROM}_${GT_TO}`;

const gtVisit = (clinic) => ({
  clinic_id: clinic,
  mrn: '77',
  patient_name: 'Петров',
  status: 'awaiting_payment',
  day: dayKey(),
  queue_number: 3,
  created_by: `gt_reg_${clinic.slice(3)}`,
});

describe('Продажа платформы: модули, приостановка, оплата', () => {
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const [id, data] of Object.entries(GT_CLINICS)) {
        await setDoc(doc(db, 'clinics', id), data);
      }
      for (const [uid, data] of Object.entries(GT_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      for (const c2 of ['gt-lite', 'gt-paid', 'gt-v1', 'gt-v2old']) {
        await setDoc(doc(db, 'fibroscan', `fib-${c2}`), {
          clinic_id: c2, patient_id: 'p1', lsm_kpa: 7.1,
        });
      }
      await setDoc(doc(db, 'analyses', 'an-gt-lite'), {
        clinic_id: 'gt-lite', patient_id: 'p1', analysis_type_name: 'АЛТ',
      });
      for (const c2 of ['gt-nocash', 'gt-paid']) {
        await setDoc(doc(db, 'visits', `vis3-${c2}`), gtVisit(c2));
        await setDoc(doc(db, 'visits', `vis4-${c2}`), gtVisit(c2));
      }
      for (const c2 of ['gt-lite', 'gt-paid']) {
        await setDoc(doc(db, 'audit', `au-${c2}`), {
          clinic_id: c2, created_by: 'x', action: 'update',
        });
        await setDoc(doc(db, 'visits', `vis-${c2}`), gtVisit(c2));
        await setDoc(doc(db, 'visits', `vis2-${c2}`), gtVisit(c2));
        await setDoc(doc(db, 'payroll_runs', gtRunId(c2)), {
          clinic_id: c2,
          performer_id: `gt_doc_${c2.slice(3)}`,
          from_iso: GT_FROM,
          to_iso: GT_TO,
          percent: 10,
          amount: 7000,
          created_by: `gt_dir_${c2.slice(3)}`,
        });
      }
      for (const c2 of ['gt-off', 'gt-late', 'gt-paid']) {
        await setDoc(doc(db, 'patients', `pat-${c2}`), {
          clinic_id: c2, last_name: 'Иванов', first_name: 'Пётр',
        });
      }
      // Зависимости модулей: по документу каждой зависимой коллекции в
      // клинике без источников и в полной (зеркало).
      for (const c2 of ['gt-deps', 'gt-paid', 'gt-v1nocash', 'gt-v1']) {
        await setDoc(doc(db, 'invoices', `inv-${c2}`), {
          clinic_id: c2, status: 'open', total: 900, items: [], day: dayKey(),
          created_by: 'x',
        });
      }
      for (const c2 of ['gt-deps', 'gt-paid']) {
        await setDoc(doc(db, 'payroll_runs', gtRunId(c2)), {
          clinic_id: c2,
          performer_id: `gt_doc_${c2.slice(3)}`,
          from_iso: GT_FROM,
          to_iso: GT_TO,
          percent: 10,
          amount: 7000,
          created_by: `gt_dir_${c2.slice(3)}`,
        });
        await setDoc(doc(db, 'orders', `ord-${c2}`), {
          clinic_id: c2, status: 'ordered', patient_id: 'p1', day: dayKey(),
          analysis_type_name: 'АЛТ',
        });
        await setDoc(doc(db, 'emergency_notices', `en-${c2}`), {
          clinic_id: c2, status: 'draft', patient_id: 'p1', icd_code: 'B18.2',
        });
        await setDoc(doc(db, 'service_materials', `sm-${c2}`), {
          clinic_id: c2, service_id: 's1', product_id: 'pr1', qty_per_service: 1,
        });
        await setDoc(doc(db, 'cabinets', `cab-${c2}`), {
          clinic_id: c2, name: 'Кабинет 1',
        });
      }
      // Зеркало исполнителей (specialists) для отключения при просрочке.
      const spec = (clinic, disabled = false) => ({
        clinic_id: clinic, full_name: 'Уволенный Кассир', role: 'Кассир', disabled,
      });
      await setDoc(doc(db, 'specialists', 'gt_spec_late'), spec('gt-late'));
      await setDoc(doc(db, 'specialists', 'gt_spec_late2'), spec('gt-late'));
      await setDoc(doc(db, 'specialists', 'gt_spec_late3'), spec('gt-late'));
      await setDoc(doc(db, 'specialists', 'gt_spec_late_dis'), spec('gt-late', true));
      await setDoc(doc(db, 'specialists', 'gt_spec_off'), spec('gt-off'));
      await setDoc(doc(db, 'specialists', 'gt_spec_paid'), spec('gt-paid'));
      for (const c2 of ['gt-paid', 'gt-v1', 'gt-deps', 'gt-v1nocash', 'gt-v1paid',
        'gt-lite']) {
        await setDoc(doc(db, 'cash_shifts', gtShift(c2)), {
          clinic_id: c2, register_id: gtReg(c2), day: dayKey(),
          opening_amount: 0, status: 'open', opened_by: 'x',
        });
        await setDoc(doc(db, 'cash_registers', gtReg(c2)), {
          clinic_id: c2, name: 'Основная касса', open_shift_id: gtShift(c2),
          last_counted: null, last_closed_shift_id: null,
        });
      }
      // Пределы правил на дорогом документе клиники. Приём — с ценой: сверка
      // платежа с ценой приёма (paysBack) — самый длинный вариант пути.
      await setDoc(doc(db, 'visits', 'vis-gt-v1paid'),
        { ...gtVisit('gt-v1paid'), service_price: 1000 });
      await setDoc(doc(db, 'visits', 'vis2-gt-v1paid'),
        { ...gtVisit('gt-v1paid'), service_price: 1000 });
      // Платёж для частичного возврата и смена отдельной кассы — для
      // закрытия пакетом с замком.
      await setDoc(doc(db, 'payments', 'pay-gt-v1paid'), {
        clinic_id: 'gt-v1paid', patient_name: 'Петров', total: 3000,
        items: [{ service: 'Курс', price: 3000, qty: 1 }], method: 'mixed',
        splits: { cash: 1000, card: 2000 }, status: 'paid', day: dayKey(),
        created_by: 'gt_rec_v1paid', ...gtInShift('gt-v1paid'),
      });
      await setDoc(doc(db, 'cash_shifts', 'gt-v1paid-close'), {
        clinic_id: 'gt-v1paid', register_id: 'gt-v1paid__close', day: dayKey(),
        opening_amount: 500, status: 'open', opened_by: 'gt_rec_v1paid',
      });
      await setDoc(doc(db, 'cash_registers', 'gt-v1paid__close'), {
        clinic_id: 'gt-v1paid', name: 'Касса 2', open_shift_id: 'gt-v1paid-close',
        last_counted: 500, last_closed_shift_id: 'x',
      });
      await setDoc(doc(db, 'invoices', 'inv-gt-v1paid'), {
        clinic_id: 'gt-v1paid', status: 'open', total: 900, items: [],
        day: dayKey(), created_by: 'x',
      });
      // Счёт, оплаченный смешанным платежом, — для возврата по счёту
      // пакетом из трёх документов (возврат + платёж + счёт).
      await setDoc(doc(db, 'invoices', 'inv2-gt-v1paid'), {
        clinic_id: 'gt-v1paid', status: 'paid', total: 3000, items: [],
        day: dayKey(), created_by: 'x', paid_amount: 3000,
        settle_payment_id: 'pay-inv2-gt-v1paid',
      });
      await setDoc(doc(db, 'payments', 'pay-inv2-gt-v1paid'), {
        clinic_id: 'gt-v1paid', patient_name: 'Петров', total: 3000,
        invoice_id: 'inv2-gt-v1paid',
        items: [{ service: 'Оплата долга', price: 3000, qty: 1 }],
        method: 'mixed', splits: { cash: 1000, card: 1500, transfer: 500 },
        status: 'paid', day: dayKey(), created_by: 'gt_rec_v1paid',
        ...gtInShift('gt-v1paid'),
      });
      await setDoc(doc(db, 'payroll_runs', 'gt-v1paid__gt_rec_v1paid__2026-08-01_2026-08-31'), {
        clinic_id: 'gt-v1paid', performer_id: 'gt_rec_v1paid', from_iso: GT_FROM,
        to_iso: GT_TO, percent: 10, amount: 5000, created_by: 'gt_dir_v1paid',
      });
      await setDoc(doc(db, 'payroll_runs', gtRunId('gt-v1paid')), {
        clinic_id: 'gt-v1paid',
        performer_id: 'gt_doc_v1paid',
        from_iso: GT_FROM,
        to_iso: GT_TO,
        percent: 10,
        amount: 7000,
        created_by: 'gt_dir_v1paid',
      });
    });
  });

  describe('Модули клиники', () => {
    it('выключенный модуль закрыт: фиброскан не читается и не пишется', async () => {
      await assertFails(getDoc(doc(ctx('gt_doc_lite'), 'fibroscan', 'fib-gt-lite')));
      await assertFails(
        setDoc(doc(ctx('gt_doc_lite'), 'fibroscan', 'fib-new-lite'), {
          clinic_id: 'gt-lite', patient_id: 'p1',
        }),
      );
      // Зеркало: тот же набор прав в клинике с модулем.
      await assertSucceeds(getDoc(doc(ctx('gt_doc_paid'), 'fibroscan', 'fib-gt-paid')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_paid'), 'fibroscan', 'fib-new-paid'), {
          clinic_id: 'gt-paid', patient_id: 'p1',
        }),
      );
    });

    it('тот же врач работает с включёнными модулями своей клиники', async () => {
      // Отказ выше — именно из-за модуля, а не из-за фикстуры врача.
      await assertSucceeds(getDoc(doc(ctx('gt_doc_lite'), 'analyses', 'an-gt-lite')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_lite'), 'encounters', 'enc-gt-lite'), {
          clinic_id: 'gt-lite', status: 'draft', patient_id: 'p1',
        }),
      );
    });

    it('супер-админ клиники модулем НЕ освобождается', async () => {
      // Модуль — ограничение над клиникой, а не над ролью: иначе выключенная
      // функция оставалась бы доступна любому супер-админу арендатора.
      await assertFails(getDoc(doc(ctx('gt_root_lite'), 'fibroscan', 'fib-gt-lite')));
      await assertSucceeds(getDoc(doc(ctx('gt_root_lite'), 'analyses', 'an-gt-lite')));
    });

    it('владелец платформы модулем не ограничен — даже в домашней клинике', async () => {
      await assertSucceeds(
        getDoc(doc(ctx('gt_platform_lite'), 'fibroscan', 'fib-gt-lite')),
      );
      await assertSucceeds(
        setDoc(doc(ctx('gt_platform_lite'), 'fibroscan', 'fib-plat-lite'), {
          clinic_id: 'gt-lite', patient_id: 'p1',
        }),
      );
    });

    it('журнал: выключенный модуль закрывает ЧТЕНИЕ, запись идёт', async () => {
      // logAudit глотает ошибки: закрой модуль запись — и журнал тихо
      // перестал бы вестись, а после включения в нём зияла бы дыра.
      await assertFails(getDoc(doc(ctx('gt_dir_lite'), 'audit', 'au-gt-lite')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_dir_lite'), 'audit', 'au-new-lite'), {
          clinic_id: 'gt-lite', created_by: 'gt_dir_lite', action: 'update',
          created_at: serverTimestamp(),
        }),
      );
      await assertSucceeds(getDoc(doc(ctx('gt_dir_paid'), 'audit', 'au-gt-paid')));
    });

    it('вызов в кабинет — функция модуля «Кабинеты»', async () => {
      const call = {
        cabinet_id: 'cab-1', cabinet_name: 'Кабинет 1', called_at: new Date(),
      };
      await assertFails(updateDoc(doc(ctx('gt_reg_lite'), 'visits', 'vis-gt-lite'), call));
      // Регистратура в этой клинике включена — приём ведётся как обычно.
      await assertSucceeds(
        updateDoc(doc(ctx('gt_reg_lite'), 'visits', 'vis2-gt-lite'), {
          status: 'cancelled',
        }),
      );
      await assertSucceeds(updateDoc(doc(ctx('gt_reg_paid'), 'visits', 'vis-gt-paid'), call));
    });

    it('без кассы приём закрывается из «ждёт оплаты», «оплачен» — нельзя', async () => {
      // Клиника без кассы: оплаты нет, приём завершают сразу.
      await assertSucceeds(
        updateDoc(doc(ctx('gt_reg_nocash'), 'visits', 'vis3-gt-nocash'), {
          status: 'done',
        }),
      );
      // «Оплачен» без кассы — деньги, которых никто не принимал.
      await assertFails(
        updateDoc(doc(ctx('gt_reg_nocash'), 'visits', 'vis4-gt-nocash'), {
          status: 'paid',
        }),
      );
      // Зеркало: с кассой — наоборот, мимо оплаты приём не закрыть.
      await assertFails(
        updateDoc(doc(ctx('gt_reg_paid'), 'visits', 'vis3-gt-paid'), {
          status: 'done',
        }),
      );
      // «Оплачен» и с кассой — только платежом этого приёма. Раньше здесь
      // регистратор отмечал «оплачен» одной правкой статуса — без денег.
      await assertFails(
        updateDoc(doc(ctx('gt_reg_paid'), 'visits', 'vis4-gt-paid'), {
          status: 'paid',
        }),
      );
      await assertSucceeds(
        payVisitBatch('gt_rec_paid', 'vis4-gt-paid', 'pay-vis4-gt-paid', {
          clinic_id: 'gt-paid', patient_name: 'Петров', mrn: '77',
          visit_id: 'vis4-gt-paid', items: [{ service: 'Приём', price: 900, qty: 1 }],
          total: 900, method: 'cash', status: 'paid', day: dayKey(),
          created_by: 'gt_rec_paid', created_at: serverTimestamp(),
          ...gtInShift('gt-paid'),
        }),
      );
    });

    it('платный приём у клиники без кассы заводится без смены', async () => {
      const visit = (clinic, uid, id) => setDoc(doc(ctx(uid), 'visits', id), {
        clinic_id: clinic, mrn: '88', patient_name: 'Платный', status: 'awaiting_payment',
        service_price: 1500, day: dayKey(), queue_number: 9, created_by: uid,
      });
      // Клиника без «Кассы» — как раньше: оплаты здесь нет вовсе.
      await assertSucceeds(visit('gt-nocash', 'gt_reg_nocash', 'vis-price-nocash'));
      // Зеркало: с «Кассой» платный приём без открытой кассы — нет.
      await assertFails(visit('gt-paid', 'gt_reg_paid', 'vis-price-paid'));
    });

    it('выплата процента — функция модуля «Выработка»', async () => {
      const payout = (clinic, uid) => ({
        clinic_id: clinic,
        amount: 7000,
        category: 'Зарплата (процент)',
        method: 'cash',
        day: dayKey(),
        payroll_run_id: gtRunId(clinic),
        created_by: uid,
        created_at: serverTimestamp(),
        ...gtInShift(clinic),
      });
      // Выплата — расход и отметка начисления одним пакетом.
      const payoutBatch = (clinic, uid, expId) => {
        const db = ctx(uid);
        const b = writeBatch(db);
        b.set(doc(db, 'cash_expenses', expId), payout(clinic, uid));
        b.update(doc(db, 'payroll_runs', gtRunId(clinic)), {
          paid_at: serverTimestamp(), paid_by: uid,
        });
        return b.commit();
      };
      // Без модуля ветка payrollPayout не открывает кассу держателю
      // payroll.manage, хотя касса в этой клинике включена.
      await assertFails(payoutBatch('gt-lite', 'gt_dir_lite', payoutId(gtRunId('gt-lite'))));
      await assertFails(
        getDoc(doc(ctx('gt_dir_lite'), 'payroll_runs', gtRunId('gt-lite'))),
      );
      await assertSucceeds(payoutBatch('gt-paid', 'gt_dir_paid', payoutId(gtRunId('gt-paid'))));
      await assertSucceeds(
        getDoc(doc(ctx('gt_dir_paid'), 'payroll_runs', gtRunId('gt-paid'))),
      );
    });

    it('старый список без modules_v: модули версии 2 включены, старые — по списку', async () => {
      // Главная гарантия выкатки: у действующей клиники ничего не пропадает.
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_v1'), 'encounters', 'enc-gt-v1'), {
          clinic_id: 'gt-v1', status: 'draft', patient_id: 'p1',
        }),
      );
      // Старый ключ, которого нет в списке, по-прежнему выключен.
      await assertFails(getDoc(doc(ctx('gt_doc_v1'), 'fibroscan', 'fib-gt-v1')));
    });

    it('modules_v: 2 — список буквальный: ЭМК в нём нет, значит выключена', async () => {
      await assertFails(
        setDoc(doc(ctx('gt_doc_v2old'), 'encounters', 'enc-gt-v2old'), {
          clinic_id: 'gt-v2old', status: 'draft', patient_id: 'p1',
        }),
      );
      await assertSucceeds(getDoc(doc(ctx('gt_doc_v2old'), 'fibroscan', 'fib-gt-v2old')));
    });

    it('нет документа клиники — всё включено (bootstrap-клиника «default»)', async () => {
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_ghost'), 'fibroscan', 'fib-gt-ghost'), {
          clinic_id: 'gt-ghost', patient_id: 'p1',
        }),
      );
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_ghost'), 'encounters', 'enc-gt-ghost'), {
          clinic_id: 'gt-ghost', status: 'draft', patient_id: 'p1',
        }),
      );
    });

    it('супер клиники не включает себе модули, не продлевает оплату, не снимает приостановку', async () => {
      await assertFails(
        clinicWrite('gt_root_lite', 'gt-lite', {
          modules: ALL_MODULES, modules_at: serverTimestamp(),
        }),
      );
      await assertFails(
        clinicWrite('gt_root_paid', 'gt-paid', {
          paid_until: tsIn(365),
        }),
      );
      await assertFails(
        clinicWrite('gt_root_off', 'gt-off', { active: true }),
      );
    });

    it('реестр клиник: типы полей продажи проверяются', async () => {
      // Строка вместо отметки времени или списка дала бы ошибку вычисления в
      // КАЖДОМ правиле — клиника встала бы целиком из-за опечатки в одном поле.
      // Состав модулей пишется с признаком modules_at, как его пишет клиент:
      // отказ ниже — из-за типа, а не из-за отсутствия признака.
      // С фазы 5б эти ключи пишутся пакетом с записью журнала клиники
      // (clinicWrite): отказ — из-за типа, а не из-за отсутствия журнала.
      const put = (data) => clinicWrite('platform', 'gt-types', data);
      await assertFails(put({ paid_until: '2030-01-01' }));
      await assertFails(put({ modules: 'all', modules_at: serverTimestamp() }));
      await assertFails(put({ modules_v: '2', modules_at: serverTimestamp() }));
      await assertFails(put({ active: 'нет' }));
      await assertSucceeds(put({
        modules: ALL_MODULES, modules_v: 2, modules_at: serverTimestamp(),
        active: true, paid_until: tsIn(30),
      }));
      // Снять срок оплаты — тоже штатная правка.
      await assertSucceeds(put({ paid_until: null }));
    });

    it('клинику не удалить даже владельцу платформы', async () => {
      // Нет документа — значит «наследие: всё включено и оплачено»: удаление
      // было бы способом снять приостановку и оплату.
      await assertFails(deleteDoc(doc(ctx('platform'), 'clinics', 'gt-types')));
    });
  });

  // Зависимый модуль без модуля-источника не работает — и в интерфейсе
  // (effectiveModules), и в правилах (moduleDepsOk). Раньше правила смотрели
  // только на переключатель самого зависимого модуля: экран владельца писал
  // «Не работают: Долги (нет «Касса»)», а прямой запрос кассира выставлял
  // счета и читал начисления зарплаты.
  describe('Зависимости модулей', () => {
    // Касса открыта у каждой из этих клиник (см. gtInShift): отказ ниже —
    // из-за зависимостей модулей, а не из-за смены.
    const invoice = (clinic, uid) => ({
      clinic_id: clinic, status: 'open', total: 1200, items: [], day: dayKey(),
      created_by: uid, created_at: serverTimestamp(), ...gtInShift(clinic),
    });

    it('фикстура рабочая: включённое в клинике без источников работает', async () => {
      // Иначе отказы ниже могли бы быть из-за клиники или роли, а не из-за
      // зависимостей.
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_deps'), 'fibroscan', 'fib-new-deps'), {
          clinic_id: 'gt-deps', patient_id: 'p1',
        }),
      );
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_deps'), 'treatment_courses', 'tc-new-deps'), {
          clinic_id: 'gt-deps', patient_id: 'p1', status: 'planned', weeks: 12,
          regimen: 'SOF/VEL', start_iso: dayKey(),
        }),
      );
    });

    it('«Долги» без «Кассы»: счета закрыты, хотя переключатель «Долгов» включён', async () => {
      await assertFails(getDoc(doc(ctx('gt_cash_deps'), 'invoices', 'inv-gt-deps')));
      await assertFails(
        setDoc(doc(ctx('gt_cash_deps'), 'invoices', 'inv-new-deps'),
          invoice('gt-deps', 'gt_cash_deps')),
      );
      // Зеркало: та же роль там, где касса есть.
      await assertSucceeds(getDoc(doc(ctx('gt_cash_paid'), 'invoices', 'inv-gt-paid')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_cash_paid'), 'invoices', 'inv-new-paid'),
          invoice('gt-paid', 'gt_cash_paid')),
      );
    });

    it('«Выработка» без «Кассы»: начисления зарплаты закрыты', async () => {
      const run = (clinic, uid, performer) => ({
        clinic_id: clinic, performer_id: performer, from_iso: '2026-07-01',
        to_iso: '2026-07-31', percent: 10, amount: 5000, created_by: uid,
      });
      await assertFails(
        getDoc(doc(ctx('gt_dir_deps'), 'payroll_runs', gtRunId('gt-deps'))),
      );
      await assertFails(
        setDoc(
          doc(ctx('gt_dir_deps'), 'payroll_runs',
            'gt-deps__gt_rec_deps__2026-07-01_2026-07-31'),
          run('gt-deps', 'gt_dir_deps', 'gt_rec_deps'),
        ),
      );
      await assertSucceeds(
        getDoc(doc(ctx('gt_dir_paid'), 'payroll_runs', gtRunId('gt-paid'))),
      );
      await assertSucceeds(
        setDoc(
          doc(ctx('gt_dir_paid'), 'payroll_runs',
            'gt-paid__gt_rec_paid__2026-07-01_2026-07-31'),
          run('gt-paid', 'gt_dir_paid', 'gt_rec_paid'),
        ),
      );
    });

    it('«Назначения» без «Лаборатории» закрыты', async () => {
      const order = (clinic) => ({
        clinic_id: clinic, status: 'ordered', patient_id: 'p1', day: dayKey(),
        analysis_type_name: 'АСТ',
      });
      await assertFails(getDoc(doc(ctx('gt_doc_deps'), 'orders', 'ord-gt-deps')));
      await assertFails(
        setDoc(doc(ctx('gt_doc_deps'), 'orders', 'ord-new-deps'), order('gt-deps')),
      );
      await assertSucceeds(getDoc(doc(ctx('gt_doc_paid'), 'orders', 'ord-gt-paid')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_paid'), 'orders', 'ord-new-paid'), order('gt-paid')),
      );
    });

    it('извещения ф.058 без «Приёмов врача» закрыты', async () => {
      const notice = (clinic) => ({
        clinic_id: clinic, status: 'draft', patient_id: 'p1', icd_code: 'B18.2',
      });
      await assertFails(
        getDoc(doc(ctx('gt_doc_deps'), 'emergency_notices', 'en-gt-deps')),
      );
      await assertFails(
        setDoc(doc(ctx('gt_doc_deps'), 'emergency_notices', 'en-new-deps'),
          notice('gt-deps')),
      );
      await assertSucceeds(
        getDoc(doc(ctx('gt_doc_paid'), 'emergency_notices', 'en-gt-paid')),
      );
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_paid'), 'emergency_notices', 'en-new-paid'),
          notice('gt-paid')),
      );
    });

    it('нормы расхода без «Склада» закрыты', async () => {
      const norm = (clinic) => ({
        clinic_id: clinic, service_id: 's2', product_id: 'pr2', qty_per_service: 2,
      });
      await assertFails(
        getDoc(doc(ctx('gt_rec_deps'), 'service_materials', 'sm-gt-deps')),
      );
      await assertFails(
        setDoc(doc(ctx('gt_rec_deps'), 'service_materials', 'sm-new-deps'),
          norm('gt-deps')),
      );
      await assertSucceeds(
        getDoc(doc(ctx('gt_rec_paid'), 'service_materials', 'sm-gt-paid')),
      );
      await assertSucceeds(
        setDoc(doc(ctx('gt_rec_paid'), 'service_materials', 'sm-new-paid'),
          norm('gt-paid')),
      );
    });

    it('кабинеты без «Регистратуры» закрыты', async () => {
      await assertFails(getDoc(doc(ctx('gt_doc_deps'), 'cabinets', 'cab-gt-deps')));
      await assertSucceeds(getDoc(doc(ctx('gt_doc_paid'), 'cabinets', 'cab-gt-paid')));
    });

    it('старый документ без modules_v и без кассы: «Долги» версии 2 счета не открывают', async () => {
      await assertFails(
        getDoc(doc(ctx('gt_cash_v1nocash'), 'invoices', 'inv-gt-v1nocash')),
      );
      await assertFails(
        setDoc(doc(ctx('gt_cash_v1nocash'), 'invoices', 'inv-new-v1nocash'),
          invoice('gt-v1nocash', 'gt_cash_v1nocash')),
      );
      // Зеркало: старый список С кассой — «Долги» из modulesV2() работают.
      await assertSucceeds(getDoc(doc(ctx('gt_cash_v1'), 'invoices', 'inv-gt-v1')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_cash_v1'), 'invoices', 'inv-new-v1'),
          invoice('gt-v1', 'gt_cash_v1')),
      );
    });
  });

  // Сборка до версии 2 списка модулей (44fb290) пишет modules только из своих
  // девяти ключей и modules_v не трогает. Её запись в документ с modules_v: 2
  // молча выключила бы клинике все модули версии 2. Новый клиент пишет вместе
  // с составом modules_at — серверное время записи; без него состав не
  // меняется.
  describe('Состав модулей: только клиент, знающий modules_v', () => {
    // С фазы 5б состав, оплата и активность пишутся пакетом с записью
    // журнала клиники (clinicWrite): отказ ниже — из-за признака, а не из-за
    // отсутствия журнала.
    it('прежняя сборка (без modules_at) состав клиники v2 не меняет', async () => {
      const put = (data) => clinicWrite('platform', 'gt-mods', data);
      // Ровно так пишет setModules сборки 44fb290.
      await assertFails(
        put({
          modules: V1_MODULES, updated_by: 'platform', updated_at: serverTimestamp(),
        }),
      );
      // Признак, скопированный из документа (устаревший), — тоже нет.
      await assertFails(
        put({
          modules: V1_MODULES, modules_v: 2,
          modules_at: Timestamp.fromDate(new Date(Date.now() - DAY_MS)),
        }),
      );
      // Сменить одну только версию без признака тоже нельзя: понижение до 1
      // «доприбавило» бы модули версии 2.
      await assertFails(put({ modules_v: 1 }));
      // Зеркало: новый клиент (_modulesFields) — modules, modules_v и признак.
      await assertSucceeds(
        put({
          modules: ALL_MODULES.filter((m) => m !== 'inventory'),
          modules_v: 2,
          modules_at: serverTimestamp(),
          updated_by: 'platform',
          updated_at: serverTimestamp(),
        }),
      );
    });

    it('старый документ без modules_v: первая запись нового клиента идёт с признаком', async () => {
      const put = (data) => clinicWrite('platform', 'gt-mods-v1', data);
      await assertFails(
        put({ modules: V1_MODULES.filter((m) => m !== 'inventory') }),
      );
      await assertSucceeds(
        put({
          modules: ALL_MODULES, modules_v: 2, modules_at: serverTimestamp(),
        }),
      );
    });

    it('правка без состава модулей (название, приостановка, оплата) идёт из любой сборки', async () => {
      const ref = doc(ctx('platform'), 'clinics', 'gt-mods');
      // Приостановка и оплата — с журналом (5б), но без признака modules_at.
      await assertSucceeds(
        clinicWrite('platform', 'gt-mods', {
          name: 'Переименована', active: true, paid_until: tsIn(60),
          updated_by: 'platform', updated_at: serverTimestamp(),
        }),
      );
      // Повтор того же состава (в diff его нет) признака не требует.
      let same;
      await testEnv.withSecurityRulesDisabled(async (c) => {
        same = (await getDoc(doc(c.firestore(), 'clinics', 'gt-mods'))).data().modules;
      });
      await assertSucceeds(updateDoc(ref, { modules: same, name: 'Снова' }));
    });

    it('создание клиники признака не требует (семантика версии 1 безвредна)', async () => {
      await assertSucceeds(
        setDoc(doc(ctx('platform'), 'clinics', 'gt-mods-new'), {
          name: 'Заведена старой сборкой', modules: V1_MODULES, active: true,
        }),
      );
    });
  });

  describe('Приостановленная клиника (active: false)', () => {
    it('сотрудник не читает и не пишет ничего', async () => {
      await assertFails(getDoc(doc(ctx('gt_reg_off'), 'patients', 'pat-gt-off')));
      await assertFails(
        setDoc(doc(ctx('gt_reg_off'), 'patients', 'pat-new-off'), {
          clinic_id: 'gt-off', last_name: 'Новый',
        }),
      );
      // Зеркало: та же роль в действующей клинике.
      await assertSucceeds(getDoc(doc(ctx('gt_reg_paid'), 'patients', 'pat-gt-paid')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_reg_paid'), 'patients', 'pat-new-paid'), {
          clinic_id: 'gt-paid', last_name: 'Новый',
        }),
      );
    });

    it('но видит свой профиль и документ клиники и сообщает о сбое', async () => {
      // Иначе экран «Доступ клиники приостановлен» не узнал бы причину, а
      // его собственный сбой не дошёл бы до владельца.
      await assertSucceeds(getDoc(doc(ctx('gt_reg_off'), 'staff', 'gt_reg_off')));
      await assertSucceeds(getDoc(doc(ctx('gt_reg_off'), 'clinics', 'gt-off')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_reg_off'), 'client_errors', 'ce-gt-off'), {
          clinic_id: 'gt-off', uid: 'gt_reg_off', message: 'нет доступа',
        }),
      );
      // Чужой документ клиники — по-прежнему нет.
      await assertFails(getDoc(doc(ctx('gt_reg_off'), 'clinics', 'gt-paid')));
    });

    it('супер-админ приостановленной клиники тоже остановлен', async () => {
      await assertFails(getDoc(doc(ctx('gt_root_off'), 'staff', 'gt_reg_off')));
      await assertFails(
        staffWrite('gt_root_off', 'gt_new_off', {
          clinic_id: 'gt-off', role: 'Кассир', permissions: [],
        }, { create: true }),
      );
      // Исключение «отключить сотрудника» — только для просрочки, не для
      // приостановки: здесь закрыто всё. С 5б — с видом, причиной и
      // журналом: отказ из-за приостановки, а не из-за их отсутствия.
      await assertFails(
        staffWrite('gt_root_off', 'gt_victim_off', {
          ...blockFields('gt_root_off', '', true),
          updated_by: 'gt_root_off', updated_at: serverTimestamp(),
        }),
      );
      await assertSucceeds(getDoc(doc(ctx('gt_root_paid'), 'staff', 'gt_reg_paid')));
    });

    it('печать тоже закрыта', async () => {
      await assertFails(
        setDoc(doc(ctx('gt_doc_off'), 'counters', 'gt-off__docs-2026'), { seq: 1 }),
      );
    });

    it('владелец платформы не блокируется, даже если приостановлена его домашняя клиника', async () => {
      await assertSucceeds(getDoc(doc(ctx('gt_platform_off'), 'patients', 'pat-gt-off')));
      await assertSucceeds(getDoc(doc(ctx('gt_platform_off'), 'patients', 'pat-gt-paid')));
      await assertSucceeds(
        setDoc(doc(ctx('gt_platform_off'), 'patients', 'pat-plat-off'), {
          clinic_id: 'gt-off', last_name: 'Платформа',
        }),
      );
      // Иначе снять приостановку было бы некому.
      await assertSucceeds(
        updateDoc(doc(ctx('gt_platform_off'), 'clinics', 'gt-off'), {
          name: 'Приостановлена',
        }),
      );
    });
  });

  describe('Оплата клиники (paid_until)', () => {
    it('после льготного окна — только просмотр: чтение есть, записи нет', async () => {
      await assertSucceeds(getDoc(doc(ctx('gt_reg_late'), 'patients', 'pat-gt-late')));
      await assertFails(
        setDoc(doc(ctx('gt_reg_late'), 'patients', 'pat-new-late'), {
          clinic_id: 'gt-late', last_name: 'Новый',
        }),
      );
      await assertFails(
        updateDoc(doc(ctx('gt_reg_late'), 'patients', 'pat-gt-late'), {
          last_name: 'Сидоров',
        }),
      );
    });

    it('внутри льготного окна (3 дня) запись ещё идёт', async () => {
      await assertSucceeds(
        setDoc(doc(ctx('gt_reg_grace'), 'patients', 'pat-new-grace'), {
          clinic_id: 'gt-grace', last_name: 'Новый',
        }),
      );
    });

    it('печать при просрочке работает: номер бланка, запись о выдаче, журнал', async () => {
      // «Только просмотр И ПЕЧАТЬ»: без этого бланк выходил бы без номера.
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_late'), 'counters', 'gt-late__docs-2026'), { seq: 1 }),
      );
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_late'), 'document_issues', 'di-gt-late'), {
          clinic_id: 'gt-late',
          number: '2026-000001',
          kind: 'analysis',
          issued_by: 'gt_doc_late',
          issued_at: serverTimestamp(),
        }),
      );
      await assertSucceeds(
        setDoc(doc(ctx('gt_doc_late'), 'audit', 'au-gt-late'), {
          clinic_id: 'gt-late', created_by: 'gt_doc_late', action: 'print',
          created_at: serverTimestamp(),
        }),
      );
      // Счётчик талонов — это уже новая запись приёма, он закрыт.
      await assertFails(
        setDoc(doc(ctx('gt_reg_late'), 'counters', `gt-late__queue-${dayKey()}`), {
          seq: 1,
        }),
      );
    });

    it('супер-админ при просрочке ОТКЛЮЧАЕТ сотрудника', async () => {
      // Иначе уволенный на всё время неоплаты сохранял бы чтение карт.
      // С 5б — с видом и причиной и записью журнала (ветка «только
      // просмотр», PHASE5_TZ 4.2).
      await assertSucceeds(
        staffWrite('gt_root_late', 'gt_victim_late', {
          ...blockFields('gt_root_late', '', true),
          updated_by: 'gt_root_late', updated_at: serverTimestamp(),
        }),
      );
    });

    // С 5б каждая запись — с журналом, отключение — с видом и причиной:
    // отказ ниже — из-за лишнего ключа, включения или чужой клиники.
    it('…но ничего больше: ни права, ни лишние поля, ни включение обратно', async () => {
      await assertFails(
        staffWrite('gt_root_late', 'gt_victim_late2', {
          permissions: ['payments.read', 'payments.create'],
        }),
      );
      await assertFails(
        staffWrite('gt_root_late', 'gt_victim_late2', {
          ...blockFields('gt_root_late', '', true), role: 'Директор',
        }),
      );
      await assertFails(
        staffWrite('gt_root_late', 'gt_victim_late_dis', {
          disabled: false,
        }, { audit: { reason: 'ошибочное отключение' } }),
      );
      // Чужую клинику это исключение не открывает.
      await assertFails(
        staffWrite('gt_root_late', 'gt_victim_paid', {
          ...blockFields('gt_root_late', '', true),
        }),
      );
      // Зеркало: при оплаченной клинике супер правит права как обычно.
      await assertSucceeds(
        staffWrite('gt_root_paid', 'gt_victim_paid', {
          permissions: ['payments.read', 'payments.create'],
        }),
      );
    });

    // StaffRepository.setDisabled пишет staff, а затем зеркало specialists.
    // Раньше при просрочке первое проходило, а второе получало отказ:
    // уволенный оставался «работает» в списке исполнителей кассы.
    it('при просрочке отключение доходит и до зеркала исполнителей', async () => {
      const off = { disabled: true, updated_at: serverTimestamp() };
      await assertSucceeds(
        setDoc(doc(ctx('gt_root_late'), 'specialists', 'gt_spec_late'), off,
          { merge: true }),
      );
      // Самолечение зеркала пишет все поля разом — имя, роль и клиника те же.
      await assertSucceeds(
        setDoc(doc(ctx('gt_root_late'), 'specialists', 'gt_spec_late2'), {
          clinic_id: 'gt-late', full_name: 'Уволенный Кассир', role: 'Кассир',
          ...off,
        }, { merge: true }),
      );
    });

    it('…но зеркало при просрочке не переименовать, не сменить роль, не включить обратно', async () => {
      const db = ctx('gt_root_late');
      const ref = doc(db, 'specialists', 'gt_spec_late3');
      await assertFails(
        setDoc(ref, { full_name: 'Другое имя', disabled: true }, { merge: true }),
      );
      await assertFails(
        setDoc(ref, { role: 'Директор', disabled: true }, { merge: true }),
      );
      await assertFails(
        setDoc(doc(db, 'specialists', 'gt_spec_late_dis'), {
          disabled: false, updated_at: serverTimestamp(),
        }, { merge: true }),
      );
      // Чужая клиника — нет.
      await assertFails(
        setDoc(doc(db, 'specialists', 'gt_spec_paid'), {
          disabled: true, updated_at: serverTimestamp(),
        }, { merge: true }),
      );
      // Не супер — нет.
      await assertFails(
        setDoc(doc(ctx('gt_reg_late'), 'specialists', 'gt_spec_late3'), {
          disabled: true, updated_at: serverTimestamp(),
        }, { merge: true }),
      );
      // Приостановленной клинике закрыто и это.
      await assertFails(
        setDoc(doc(ctx('gt_root_off'), 'specialists', 'gt_spec_off'), {
          disabled: true, updated_at: serverTimestamp(),
        }, { merge: true }),
      );
    });
  });

  // Владелец платформы числится в домашней клинике, где может работать её
  // собственный супер-админ. Раньше ветки супера в staff проверяли только,
  // что платформенный флаг не меняется, — а не то, чей это профиль: супер
  // мог отключить или удалить владельца, и isPlatform() становился ложным.
  describe('Профиль владельца платформы', () => {
    it('супер-админ клиники не отключает, не правит и не удаляет владельца', async () => {
      const ref = doc(ctx('gt_root_paid'), 'staff', 'gt_platform_paid');
      // С 5б — пакетом с журналом и полями блокировки: отказ из-за того,
      // ЧЕЙ это профиль.
      await assertFails(
        staffWrite('gt_root_paid', 'gt_platform_paid', {
          ...blockFields('gt_root_paid', '', true),
          updated_by: 'gt_root_paid', updated_at: serverTimestamp(),
        }),
      );
      await assertFails(staffWrite('gt_root_paid', 'gt_platform_paid', { full_name: 'Кто-то другой' }));
      await assertFails(deleteDoc(ref));
      // Зеркало: рядового сотрудника той же клиники — может.
      await assertSucceeds(
        staffWrite('gt_root_paid', 'gt_victim_paid2', {
          ...blockFields('gt_root_paid', '', true),
          updated_by: 'gt_root_paid', updated_at: serverTimestamp(),
        }),
      );
      // Удалить профиль нельзя НИКОМУ (фаза 0 «Ибн Сина»): ни рядового
      // сотрудника, ни владельца. Раньше здесь стояло зеркало «рядового —
      // может», и вместе с профилем из отчётов и журнала пропадало имя
      // исполнителя. Увольнение — disabled (зеркало выше).
      await assertFails(deleteDoc(doc(ctx('gt_root_paid'), 'staff', 'gt_victim_paid3')));
      await assertFails(deleteDoc(doc(ctx('gt_platform_paid'), 'staff', 'gt_victim_paid3')));
    });

    it('…и при просрочке: исключение «отключить» владельца не касается', async () => {
      await assertFails(
        staffWrite('gt_root_late', 'gt_platform_late', {
          ...blockFields('gt_root_late', '', true),
          updated_by: 'gt_root_late', updated_at: serverTimestamp(),
        }),
      );
      await assertSucceeds(
        staffWrite('gt_root_late', 'gt_victim_late3', {
          ...blockFields('gt_root_late', '', true),
          updated_by: 'gt_root_late', updated_at: serverTimestamp(),
        }),
      );
    });

    it('владелец сам правит свою подпись и свой профиль', async () => {
      await assertSucceeds(
        updateDoc(doc(ctx('gt_platform_paid'), 'staff', 'gt_platform_paid'), {
          position: 'Владелец платформы',
          updated_by: 'gt_platform_paid',
          updated_at: serverTimestamp(),
        }),
      );
      // ФИО — главной веткой, с 5б с записью журнала (своя ветка — только
      // подпись и должность).
      await assertSucceeds(
        staffWrite('gt_platform_late', 'gt_platform_late', {
          full_name: 'Владелец',
        }),
      );
    });
  });

  describe('Пределы правил: пакеты записей', () => {
    // Проверка клиники и модуля добавила к каждой записи чтение clinics/{id}
    // и десятки выражений. У правил есть пределы: 1000 выражений и 20
    // обращений к документам на запрос. Первая версия этих проверок
    // упиралась в предел выражений уже на ОДНОЙ правке приёма. Клиент же
    // пишет пакетами: заполнение справочников (до 26 записей) и
    // переиндексация поиска (до 200 карт за раз). Если бы предел считался
    // на пакет целиком, эти кнопки молча перестали бы работать у клиник с
    // документом clinics/{id} — то есть у всех, кроме «default».
    it('пакет из 26 записей справочника под модулем проходит', async () => {
      const db = ctx('gt_root_paid');
      const batch = writeBatch(db);
      for (let i = 0; i < 26; i++) {
        batch.set(doc(db, 'analysis_types', `at-batch-${i}`), {
          clinic_id: 'gt-paid', name: `Вид ${i}`, active: true,
        });
      }
      await assertSucceeds(batch.commit());
    });

    // Оплата приёма — самый дорогой запрос правил: оба allow update
    // приёма, права, регистратура и касса. Проверка зависимостей модулей
    // однажды перевела его за предел (сотрудник со всеми правами получал
    // отказ), а тесты выше ходят по документам версии 2, где дешевле.
    // Здесь — документ, как у действующих клиник в проде.
    //
    // Теперь оплата приёма — пакет: платёж (права, модуль, скидка, замок
    // кассы, смена, ссылка на приём) и приём (маршрут, права, модуль,
    // платёж через getAfter). Каждый документ пакета считается отдельно, но
    // оба пути — самые тяжёлые в файле правил.
    // День −1 при смене, открытой сегодня, — самый длинный вариант сверки
    // дня со сменой (dayFromShift строит даты только на границе суток).
    it('оплата приёма пакетом у клиники со старым списком модулей', async () => {
      await assertSucceeds(
        payVisitBatch('gt_rec_v1paid', 'vis-gt-v1paid', 'pay-vis-gt-v1paid', {
          clinic_id: 'gt-v1paid', patient_name: 'Петров', mrn: '77',
          visit_id: 'vis-gt-v1paid',
          items: [{ service: 'Приём', price: 1000, qty: 1 }],
          total: 900, gross_total: 1000, discount_reason: 'пенсионеру',
          method: 'mixed', splits: { cash: 400, card: 500 },
          cash_amount: 400, card_amount: 500, transfer_amount: 0,
          status: 'paid', day: dayKey(-1), created_by: 'gt_rec_v1paid',
          created_at: serverTimestamp(), ...gtInShift('gt-v1paid'),
        }),
      );
    });

    it('оплата приёма исключением «без смены» со скидкой — самый длинный путь платежа', async () => {
      // Скидка (второе право), исключение (третье право), смешанная
      // разбивка, ссылка на приём — всё сразу.
      await assertSucceeds(
        payVisitBatch('gt_adm_v1paid', 'vis2-gt-v1paid', 'pay-vis2-gt-v1paid', {
          clinic_id: 'gt-v1paid', patient_name: 'Петров', mrn: '77',
          visit_id: 'vis2-gt-v1paid',
          items: [{ service: 'Приём', price: 1000, qty: 1 }],
          total: 900, gross_total: 1000, discount_reason: 'пенсионеру',
          method: 'mixed', splits: { cash: 400, card: 300, transfer: 200 },
          cash_amount: 400, card_amount: 300, transfer_amount: 200,
          status: 'paid', day: dayKey(-3), created_by: 'gt_adm_v1paid',
          created_at: serverTimestamp(), register_id: gtReg('gt-v1paid'),
          override_reason: 'Касса закрыта на пересчёт, пациент уходит',
        }),
      );
    });

    it('выплата процента пакетом у клиники со старым списком модулей', async () => {
      const db = ctx('gt_dir_v1paid');
      const b = writeBatch(db);
      b.set(doc(db, 'cash_expenses', payoutId(gtRunId('gt-v1paid'))), {
        clinic_id: 'gt-v1paid',
        amount: 7000,
        category: 'Зарплата (процент)',
        method: 'cash',
        day: dayKey(-1),
        payroll_run_id: gtRunId('gt-v1paid'),
        created_by: 'gt_dir_v1paid',
        created_at: serverTimestamp(),
        ...gtInShift('gt-v1paid'),
      });
      b.update(doc(db, 'payroll_runs', gtRunId('gt-v1paid')), {
        paid_at: serverTimestamp(), paid_by: 'gt_dir_v1paid',
      });
      await assertSucceeds(b.commit());
    });

    it('частичный возврат смешанного чека пакетом', async () => {
      await assertSucceeds(
        refundBatch('gt_rec_v1paid', 'pay-gt-v1paid', 'rf-gt-v1paid', {
          clinic_id: 'gt-v1paid', payment_id: 'pay-gt-v1paid', amount: 1500,
          cash_amount: 500, card_amount: 1000, transfer_amount: 0,
          reason: 'Часть курса не оказана', refund_day: dayKey(-1),
          created_by: 'gt_rec_v1paid', created_at: serverTimestamp(),
          ...gtInShift('gt-v1paid'),
        }, {
          refunded_amount: 1500, last_refund_id: 'rf-gt-v1paid',
          refunded_by: 'gt_rec_v1paid', refunded_at: serverTimestamp(),
        }),
      );
    });

    // Самый длинный путь возврата: смешанный чек по СЧЁТУ — три документа
    // (возврат, платёж, счёт с переоткрытием), три части по способам, день
    // на границе суток. Обращения к документам у пакета тоже ограничены.
    it('возврат по счёту: возврат + платёж + переоткрытие счёта одним пакетом', async () => {
      const db = ctx('gt_rec_v1paid');
      const b = writeBatch(db);
      b.set(doc(db, 'payment_refunds', 'rf-inv2-gt-v1paid'), {
        clinic_id: 'gt-v1paid', payment_id: 'pay-inv2-gt-v1paid',
        invoice_id: 'inv2-gt-v1paid', amount: 600,
        cash_amount: 300, card_amount: 200, transfer_amount: 100,
        reason: 'Часть курса не оказана', refund_day: dayKey(-1),
        created_by: 'gt_rec_v1paid', created_at: serverTimestamp(),
        ...gtInShift('gt-v1paid'),
      });
      b.update(doc(db, 'payments', 'pay-inv2-gt-v1paid'), {
        refunded_amount: 600, last_refund_id: 'rf-inv2-gt-v1paid',
        refunded_cash: 300, refunded_card: 200, refunded_transfer: 100,
        refunded_by: 'gt_rec_v1paid', refunded_at: serverTimestamp(),
        updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
      });
      b.update(doc(db, 'invoices', 'inv2-gt-v1paid'), {
        paid_amount: 2400, last_refund_id: 'rf-inv2-gt-v1paid',
        status: 'open', settle_payment_id: null,
      });
      await assertSucceeds(b.commit());
    });

    it('закрытие смены со снимком и освобождением замка', async () => {
      const db = ctx('gt_rec_v1paid');
      const b = writeBatch(db);
      b.update(doc(db, 'cash_shifts', 'gt-v1paid-close'),
        closeShiftPatch('gt_rec_v1paid', { opening: 500, counted: 480, expected: 500 }, {
          difference_reason: 'Недостача 20 сом, сдача выдана с ошибкой',
        }));
      b.update(doc(db, 'cash_registers', 'gt-v1paid__close'), {
        open_shift_id: null, last_counted: 480,
        last_closed_shift_id: 'gt-v1paid-close',
        updated_by: 'gt_rec_v1paid', updated_at: serverTimestamp(),
      });
      await assertSucceeds(b.commit());
    });

    it('погашение счёта пакетом и корректировка бухгалтером', async () => {
      const db = ctx('gt_rec_v1paid');
      const b = writeBatch(db);
      // Счёт старше поля paid_amount (до миграции): правила считают от нуля.
      b.set(doc(db, 'payments', 'pay-inv-gt-v1paid'), {
        clinic_id: 'gt-v1paid', patient_name: 'Петров',
        invoice_id: 'inv-gt-v1paid',
        items: [{ service: 'Оплата долга', price: 900, qty: 1 }], total: 900,
        method: 'card', status: 'paid', day: dayKey(-1),
        created_by: 'gt_rec_v1paid', created_at: serverTimestamp(),
        ...gtInShift('gt-v1paid'),
      });
      b.update(doc(db, 'invoices', 'inv-gt-v1paid'), {
        paid_amount: 900, last_payment_id: 'pay-inv-gt-v1paid',
        status: 'paid', settle_payment_id: 'pay-inv-gt-v1paid',
        settled_by: 'gt_rec_v1paid', settled_at: serverTimestamp(),
      });
      await assertSucceeds(b.commit());
      await assertSucceeds(
        setDoc(doc(ctx('gt_acc_v1paid'), 'cash_adjustments', 'adj-gt-v1paid'), {
          clinic_id: 'gt-v1paid', type: 'correction_out', amount: 20,
          method: 'cash', reason: 'Недостача прошлой смены подтверждена',
          day: dayKey(-1), created_by: 'gt_acc_v1paid',
          created_at: serverTimestamp(), ...gtInShift('gt-v1paid'),
        }),
      );
    });

    it('переиндексация: пакет из 200 правок карт проходит', async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        const wb = writeBatch(c.firestore());
        for (let i = 0; i < 200; i++) {
          wb.set(doc(c.firestore(), 'patients', `pat-reidx-${i}`), {
            clinic_id: 'gt-paid', last_name: `Карта ${i}`,
          });
        }
        await wb.commit();
      });
      const db = ctx('gt_reg_paid');
      const batch = writeBatch(db);
      for (let i = 0; i < 200; i++) {
        batch.update(doc(db, 'patients', `pat-reidx-${i}`), {
          search_prefixes: ['кар'], search_v: 2,
        });
      }
      await assertSucceeds(batch.commit());
    });
  });
});

describe('Чтение по id ещё не созданного денежного документа', () => {
  // Идемпотентность: клиент спрашивает «проведена ли уже попытка с этим id»,
  // а касса до первого открытия смены — «заведена ли касса». Ответ должен
  // быть «документа нет», а не отказ правил.
  it('кассир читает несуществующий платёж и возврат по id — «нет», не отказ', async () => {
    const pay = await assertSucceeds(
      getDoc(doc(ctx('cashierA'), 'payments', 'attempt-never-written')));
    if (pay.exists()) throw new Error('платёж не должен существовать');
    const rf = await assertSucceeds(
      getDoc(doc(ctx('cashierA'), 'payment_refunds', 'refund-never-written')));
    if (rf.exists()) throw new Error('возврат не должен существовать');
  });

  it('без payments.read несуществующий платёж не читается', async () => {
    await assertFails(
      getDoc(doc(ctx('doctorA'), 'payments', 'attempt-never-written')));
    await assertFails(
      getDoc(doc(ctx('regA'), 'payment_refunds', 'refund-never-written')));
  });

  it('существующий платёж чужой клиники по-прежнему закрыт', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'pay-of-b-get'), {
        clinic_id: CLINIC_B, total: 10, status: 'paid',
      });
    });
    await assertFails(getDoc(doc(ctx('cashierA'), 'payments', 'pay-of-b-get')));
    await assertSucceeds(getDoc(doc(ctx('cashierB'), 'payments', 'pay-of-b-get')));
  });

  it('несуществующая касса своей клиники читается, чужой — нет', async () => {
    const own = await assertSucceeds(
      getDoc(doc(ctx('cashierA'), 'cash_registers', `${CLINIC_A}__never`)));
    if (own.exists()) throw new Error('касса не должна существовать');
    await assertFails(
      getDoc(doc(ctx('cashierA'), 'cash_registers', `${CLINIC_B}__never`)));
    await assertFails(
      getDoc(doc(ctx('doctorA'), 'cash_registers', `${CLINIC_A}__never`)));
  });

  it('список платежей — только своей клиники', async () => {
    await assertSucceeds(getDocs(query(collection(ctx('cashierA'), 'payments'),
      where('clinic_id', '==', CLINIC_A))));
    await assertFails(getDocs(query(collection(ctx('cashierA'), 'payments'),
      where('clinic_id', '==', CLINIC_B))));
    await assertFails(getDocs(collection(ctx('cashierA'), 'payments')));
  });
});

// ═════════════════════════════════════════════════════════════════════════════
// Целостность денег (проверка волны 3: S2–S5, S7, S12; решение владельца D-3).
//
// Каждый блок ниже — дыра, через которую прямой запрос (REST, SDK из
// devtools) проводил деньги мимо смысла кассы, хотя экран так не делал.
// Тесты двусторонние: отказ тому, что нельзя, и проход честной операции —
// тем же сотрудником, тем же документом с одним изменённым условием.
// ═════════════════════════════════════════════════════════════════════════════

/** Платёж клиники A в открытую смену — ровно как пишет buildPaymentDoc. */
const moneyPay = (over = {}) => ({
  clinic_id: CLINIC_A,
  patient_name: 'Иванов',
  items: [{ service: 'Приём', price: 500, qty: 1 }],
  total: 500,
  method: 'cash',
  status: 'paid',
  day: dayKey(),
  created_by: 'cashierA',
  created_at: serverTimestamp(),
  ...inShiftA,
  ...over,
});

describe('Деньги: суммы конечны — Infinity и NaN не проходят', () => {
  // РАНЬШЕ суммы проверялись только знаком: Infinity >= 0 и Inf == Inf.
  // Платёж «на бесконечность» делал ожидаемый остаток смены Infinity,
  // разницу при закрытии — NaN, и честный кассир не мог закрыть смену.
  it('платёж: итог, наличная часть и итог до скидок', async () => {
    await assertFails(setDoc(doc(ctx('cashierA'), 'payments', 'inf-p1'),
      moneyPay({ total: Infinity })));
    await assertFails(setDoc(doc(ctx('cashierA'), 'payments', 'inf-p2'),
      moneyPay({ total: Infinity, cash_amount: Infinity, card_amount: 0,
        transfer_amount: 0 })));
    await assertFails(setDoc(doc(ctx('cashierA'), 'payments', 'inf-p3'),
      moneyPay({ total: NaN })));
    // Держатель скидки — «итог до скидок» на бесконечность.
    await assertFails(setDoc(doc(ctx('cashierDiscountA'), 'payments', 'inf-p4'),
      moneyPay({ created_by: 'cashierDiscountA', gross_total: Infinity,
        discount_reason: 'пенсионеру' })));
    // Зеркало: обычные суммы.
    await assertSucceeds(setDoc(doc(ctx('cashierA'), 'payments', 'inf-p-ok'),
      moneyPay()));
    await assertSucceeds(setDoc(doc(ctx('cashierDiscountA'), 'payments', 'inf-p-ok2'),
      moneyPay({ created_by: 'cashierDiscountA', gross_total: 600,
        discount_reason: 'пенсионеру' })));
  });

  it('внесение, корректировка, расход, изъятие', async () => {
    const adj = (over) => ({
      clinic_id: CLINIC_A, type: 'deposit', amount: 100, method: 'cash',
      reason: 'Размен', day: dayKey(), created_by: 'cashierA',
      created_at: serverTimestamp(), ...inShiftA, ...over,
    });
    await assertFails(setDoc(doc(ctx('cashierA'), 'cash_adjustments', 'inf-a1'),
      adj({ amount: Infinity })));
    await assertFails(setDoc(doc(ctx('accountantA'), 'cash_adjustments', 'inf-a2'),
      adj({ type: 'correction_in', amount: Infinity, created_by: 'accountantA',
        reason: 'Нашли ошибку пересчёта смены' })));
    await assertSucceeds(setDoc(doc(ctx('cashierA'), 'cash_adjustments', 'inf-a-ok'),
      adj()));
    const exp = (over) => ({
      clinic_id: CLINIC_A, amount: 100, category: 'Хозрасходы', method: 'cash',
      day: dayKey(), created_by: 'cashierA', created_at: serverTimestamp(),
      ...inShiftA, ...over,
    });
    await assertFails(setDoc(doc(ctx('cashierA'), 'cash_expenses', 'inf-e1'),
      exp({ amount: Infinity })));
    await assertSucceeds(setDoc(doc(ctx('cashierA'), 'cash_expenses', 'inf-e-ok'),
      exp()));
    const wd = (over) => ({
      clinic_id: CLINIC_A, amount: 100, reason: 'Инкассация', day: dayKey(),
      created_by: 'cashierA', created_at: serverTimestamp(), ...inShiftA,
      ...over,
    });
    await assertFails(setDoc(doc(ctx('cashierA'), 'cash_withdrawals', 'inf-w1'),
      wd({ amount: Infinity })));
    await assertSucceeds(setDoc(doc(ctx('cashierA'), 'cash_withdrawals', 'inf-w-ok'),
      wd()));
  });

  it('возврат и счёт', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'inf-src'),
        moneyPay({ created_at: new Date() }));
    });
    await assertFails(
      refundBatch('cashierA', 'inf-src', 'inf-r1',
        refundDocA('inf-src', { amount: Infinity, cash_amount: Infinity }),
        { refunded_amount: Infinity, last_refund_id: 'inf-r1' }),
    );
    await assertSucceeds(
      refundBatch('cashierA', 'inf-src', 'inf-r-ok', refundDocA('inf-src'),
        { refunded_amount: 100, last_refund_id: 'inf-r-ok' }),
    );
    const inv = (over) => ({
      clinic_id: CLINIC_A, patient_name: 'Иванов',
      items: [{ service: 'Пакет', price: 5000, qty: 1 }], total: 5000,
      gross_total: 5000, status: 'open', day: dayKey(), paid_amount: 0,
      created_by: 'cashierA', created_at: serverTimestamp(), ...inShiftA,
      ...over,
    });
    await assertFails(setDoc(doc(ctx('cashierA'), 'invoices', 'inf-i1'),
      inv({ total: Infinity, gross_total: Infinity })));
    await assertSucceeds(setDoc(doc(ctx('cashierA'), 'invoices', 'inf-i-ok'),
      inv()));
  });

  it('открытие смены с остатком на начало Infinity', async () => {
    const REG = `${CLINIC_A}__inf`;
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'cash_registers', REG), {
        clinic_id: CLINIC_A, name: 'Касса Inf', open_shift_id: null,
      });
    });
    const open = (sid, opening) => {
      const db = ctx('cashierA');
      const b = writeBatch(db);
      b.set(doc(db, 'cash_shifts', sid), {
        clinic_id: CLINIC_A, register_id: REG, day: dayKey(),
        opening_amount: opening, status: 'open', opened_by: 'cashierA',
        opened_at: serverTimestamp(),
      });
      b.update(doc(db, 'cash_registers', REG), {
        open_shift_id: sid, updated_by: 'cashierA', updated_at: serverTimestamp(),
      });
      return b.commit();
    };
    await assertFails(open('sh-inf-1', Infinity));
    await assertSucceeds(open('sh-inf-2', 0));
  });
});

describe('Оплата приёма не дешевле его цены (меньше — только скидкой)', () => {
  // РАНЬШЕ приём за 2500 отмечался оплаченным платежом на 100 без
  // gross_total: validDiscount видел «скидки нет», и скидка 96 % проходила
  // без права payments.discount и без основания; долг по приёму исчезал.
  const visit = (over = {}) => ({
    clinic_id: CLINIC_A, patient_id: 'pat-1', patient_name: 'Иванов Иван',
    mrn: 'A-000001', queue_number: 7, status: 'awaiting_payment',
    day: dayKey(), created_by: 'regA', service_id: 'svc-fib',
    service_price: 2500, ...over,
  });
  const pay = (visitId, over = {}) => moneyPay({
    patient_name: 'Иванов Иван', visit_id: visitId,
    items: [{ service: 'Фиброскан', price: 2500, qty: 1 }], total: 2500,
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const id of ['v-s3-1', 'v-s3-2', 'v-s3-3']) {
        await setDoc(doc(db, 'visits', id), visit());
      }
      // Приём старой записи: цена строкой — правила её не сравнивают.
      await setDoc(doc(db, 'visits', 'v-s3-legacy'), visit({ service_price: '2500' }));
    });
  });

  it('платёж на 100 без скидки за приём ценой 2500 — отказ, на 2500 — да', async () => {
    await assertFails(payVisitBatch('cashierA', 'v-s3-1', 'p-s3-100',
      pay('v-s3-1', { items: [{ service: 'Фиброскан', price: 100, qty: 1 }],
        total: 100 })));
    await assertSucceeds(payVisitBatch('cashierA', 'v-s3-1', 'p-s3-2500',
      pay('v-s3-1')));
  });

  it('меньше цены — только скидкой: с правом и основанием — да, без права — нет', async () => {
    const discounted = (uid) => pay('v-s3-2', {
      items: [{ service: 'Фиброскан', price: 2500, qty: 1, discount: 250 }],
      total: 2250, gross_total: 2500, discount_reason: 'пенсионеру',
      created_by: uid,
    });
    // Кассир без payments.discount — отказ даже с основанием.
    await assertFails(payVisitBatch('cashierA', 'v-s3-2', 'p-s3-d1',
      discounted('cashierA')));
    // «Итог до скидок» меньше цены — тоже не скидка, а занижение.
    await assertFails(payVisitBatch('adminA', 'v-s3-3', 'p-s3-d2', {
      ...discounted('adminA'), visit_id: 'v-s3-3', gross_total: 2400,
    }));
    await assertSucceeds(payVisitBatch('adminA', 'v-s3-2', 'p-s3-d3',
      discounted('adminA')));
  });

  it('приём старой записи с ценой-строкой — как раньше', async () => {
    await assertSucceeds(payVisitBatch('cashierA', 'v-s3-legacy', 'p-s3-leg',
      pay('v-s3-legacy', { items: [{ service: 'Фиброскан', price: 100, qty: 1 }],
        total: 100 })));
  });
});

describe('Привязка уже проведённой оплаты к приёму, застрявшему в «ждёт оплаты» (D4)', () => {
  // Старый поток: платёж прошёл, а отметка приёма — нет. Регистратура и
  // миграция привязывают СУЩЕСТВУЮЩИЙ платёж без нового в пакете. Правила
  // пускают это только для проведённого платежа ЭТОГО приёма своей клиники.
  const visit = (over = {}) => ({
    clinic_id: CLINIC_A, patient_id: 'pat-1', patient_name: 'Иванов Иван',
    mrn: 'A-000001', queue_number: 9, status: 'awaiting_payment',
    day: dayKey(), created_by: 'regA', service_id: 'svc-fib',
    service_price: 500, ...over,
  });
  const link = (uid, visitId, payId) => updateDoc(
    doc(ctx(uid), 'visits', visitId), {
      status: 'paid', payment_id: payId, paid_at: new Date(),
      updated_by: uid, updated_at: serverTimestamp(),
    });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const id of ['v-d4-ok', 'v-d4-other', 'v-d4-ref', 'v-d4-b']) {
        await setDoc(doc(db, 'visits', id), visit());
      }
      await setDoc(doc(db, 'payments', 'p-d4-ok'), moneyPay({ visit_id: 'v-d4-ok' }));
      // Платёж другого приёма той же клиники.
      await setDoc(doc(db, 'payments', 'p-d4-other'), moneyPay({ visit_id: 'v-d4-x' }));
      // Возвращённый платёж этого приёма.
      await setDoc(doc(db, 'payments', 'p-d4-ref'), moneyPay({
        visit_id: 'v-d4-ref', status: 'refunded',
      }));
      // Платёж чужой клиники с тем же visit_id.
      await setDoc(doc(db, 'payments', 'p-d4-b'), moneyPay({
        visit_id: 'v-d4-b', clinic_id: CLINIC_B,
      }));
    });
  });

  it('кассир привязывает проведённый платёж этого приёма своей клиники', async () => {
    await assertSucceeds(link('cashierA', 'v-d4-ok', 'p-d4-ok'));
  });

  it('платёж другого приёма, возвращённый или чужой клиники — отказ', async () => {
    await assertFails(link('cashierA', 'v-d4-other', 'p-d4-other'));
    await assertFails(link('cashierA', 'v-d4-ref', 'p-d4-ref'));
    await assertFails(link('cashierA', 'v-d4-b', 'p-d4-b'));
    // Несуществующий платёж — тоже.
    await assertFails(link('cashierA', 'v-d4-other', 'p-d4-none'));
  });
});

describe('Возвраты по способам: не больше, чем пришло этим способом', () => {
  // РАНЬШЕ предел стоял на ОДИН документ возврата: чек {нал 400, карта 600}
  // тремя возвратами наличными (400 + 400 + 200) выносил из ящика 1000
  // наличных при 400 пришедших — каждый документ ≤ 400, сумма ≤ 1000.
  const mixed = { method: 'mixed', splits: { cash: 400, card: 600 },
    cash_amount: 400, card_amount: 600, transfer_amount: 0, total: 1000,
    items: [{ service: 'Курс', price: 1000, qty: 1 }], created_at: new Date() };
  const rf = (payId, cash, card) => refundDocA(payId, {
    amount: cash + card, cash_amount: cash, card_amount: card,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'payments', 'p-s4'), moneyPay(mixed));
      await setDoc(doc(db, 'payments', 'p-s4b'), moneyPay(mixed));
    });
  });

  it('второй наличный возврат сверх наличной части — отказ, картой — да', async () => {
    await assertSucceeds(refundBatch('cashierA', 'p-s4', 'rf-s4-1', rf('p-s4', 400, 0), {
      refunded_amount: 400, last_refund_id: 'rf-s4-1',
      refunded_cash: 400, refunded_card: 0, refunded_transfer: 0,
    }));
    // Честный накопленный итог (800 наличными) больше наличной части.
    await assertFails(refundBatch('cashierA', 'p-s4', 'rf-s4-2', rf('p-s4', 400, 0), {
      refunded_amount: 800, last_refund_id: 'rf-s4-2',
      refunded_cash: 800, refunded_card: 0, refunded_transfer: 0,
    }));
    // Подогнанный накопленный итог (не прибавили часть) — тоже нет.
    await assertFails(refundBatch('cashierA', 'p-s4', 'rf-s4-3', rf('p-s4', 400, 0), {
      refunded_amount: 800, last_refund_id: 'rf-s4-3',
      refunded_cash: 400, refunded_card: 0, refunded_transfer: 0,
    }));
    // Зеркало: те же 400 — картой.
    await assertSucceeds(refundBatch('cashierA', 'p-s4', 'rf-s4-4', rf('p-s4', 0, 400), {
      refunded_amount: 800, last_refund_id: 'rf-s4-4',
      refunded_cash: 400, refunded_card: 400, refunded_transfer: 0,
    }));
  });

  it('правка платежа без накопленных по способам — отказ', async () => {
    const raw = (rid, patch) => {
      const db = ctx('cashierA');
      const b = writeBatch(db);
      b.set(doc(db, 'payment_refunds', rid), rf('p-s4b', 100, 0));
      b.update(doc(db, 'payments', 'p-s4b'), patch);
      return b.commit();
    };
    await assertFails(raw('rf-s4b-1', {
      refunded_amount: 100, last_refund_id: 'rf-s4b-1',
    }));
    await assertSucceeds(raw('rf-s4b-2', {
      refunded_amount: 100, last_refund_id: 'rf-s4b-2',
      refunded_cash: 100, refunded_card: 0, refunded_transfer: 0,
    }));
  });
});

describe('Счёт: оплачено по счёту (paid_amount, решение D-3)', () => {
  // paid_amount — чистая сумма, оставшаяся у клиники по счёту. Её ведут
  // правила: платёж прибавляет ровно свой total, возврат — вычитает свою
  // сумму; «оплачен» — только когда дошли до итога; аннулировать — только
  // пока ничего не принято.
  const invoice = (over = {}) => ({
    clinic_id: CLINIC_A, patient_name: 'Сидоров',
    items: [{ service: 'Пакет', price: 5000, qty: 1 }], total: 5000,
    gross_total: 5000, status: 'open', day: dayKey(), paid_amount: 0,
    created_by: 'cashierA', created_at: new Date(), ...inShiftA, ...over,
  });
  const payInv = (payId, invId, amount, invPatch, uid = 'cashierA') => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.set(doc(db, 'payments', payId), moneyPay({
      patient_name: 'Сидоров', invoice_id: invId, created_by: uid,
      items: [{ service: 'Оплата по счёту', price: amount, qty: 1 }],
      total: amount,
    }));
    if (invPatch) b.update(doc(db, 'invoices', invId), invPatch);
    return b.commit();
  };
  const settled = (payId, uid = 'cashierA') => ({
    status: 'paid', settle_payment_id: payId, settled_by: uid,
    settled_at: serverTimestamp(),
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'invoices', 'inv-d3-a'), invoice());
      // Счёт до миграции: поля paid_amount нет, по нему уже платили.
      const legacy = invoice();
      delete legacy.paid_amount;
      await setDoc(doc(db, 'invoices', 'inv-d3-legacy'), legacy);
      await setDoc(doc(db, 'payments', 'pay-d3-old'), moneyPay({
        invoice_id: 'inv-d3-legacy', total: 1000, created_at: new Date(),
        items: [{ service: 'Оплата по счёту', price: 1000, qty: 1 }],
      }));
      await setDoc(doc(db, 'invoices', 'inv-d3-part'), invoice({ paid_amount: 1000 }));
      await setDoc(doc(db, 'invoices', 'inv-d3-none'), invoice());
      // Оплаченный счёт и его платёж — для возврата.
      await setDoc(doc(db, 'invoices', 'inv-d3-r'), invoice({
        status: 'paid', paid_amount: 5000, settle_payment_id: 'pay-d3-r',
      }));
      await setDoc(doc(db, 'payments', 'pay-d3-r'), moneyPay({
        invoice_id: 'inv-d3-r', total: 5000, created_at: new Date(),
        items: [{ service: 'Оплата по счёту', price: 5000, qty: 1 }],
      }));
      // Платёж без счёта — им чужой счёт не переоткрыть.
      await setDoc(doc(db, 'payments', 'pay-d3-plain'), moneyPay({
        total: 3000, created_at: new Date(),
        items: [{ service: 'Курс', price: 3000, qty: 1 }],
      }));
      // Оплаченный счёт СТАРОЙ схемы (без paid_amount) и его платёж.
      const legacyPaid = invoice({ status: 'paid', settle_payment_id: 'pay-d3-lp' });
      delete legacyPaid.paid_amount;
      await setDoc(doc(db, 'invoices', 'inv-d3-lp'), legacyPaid);
      await setDoc(doc(db, 'payments', 'pay-d3-lp'), moneyPay({
        invoice_id: 'inv-d3-lp', total: 5000, created_at: new Date(),
        day: dayKey(-20), shift_id: 'sh-d3-closed',
        items: [{ service: 'Оплата по счёту', price: 5000, qty: 1 }],
      }));
      // Закрытая смена прошлого месяца и платёж из неё.
      await setDoc(doc(db, 'cash_shifts', 'sh-d3-closed'), {
        clinic_id: CLINIC_A, register_id: REG_A, day: dayKey(-20),
        opening_amount: 0, status: 'closed', opened_by: 'cashierA',
      });
      await setDoc(doc(db, 'payments', 'pay-d3-past'), moneyPay({
        total: 700, created_at: new Date(), day: dayKey(-20),
        shift_id: 'sh-d3-closed',
        items: [{ service: 'Курс', price: 700, qty: 1 }],
      }));
    });
  });

  it('платёж по счёту без правки счёта — отказ', async () => {
    await assertFails(payInv('pay-d3-nolink', 'inv-d3-a', 100, null));
  });

  it('копеечный платёж не закрывает счёт — только прибавляется', async () => {
    await assertFails(payInv('pay-d3-1a', 'inv-d3-a', 1, {
      paid_amount: 1, last_payment_id: 'pay-d3-1a', ...settled('pay-d3-1a'),
    }));
    await assertSucceeds(payInv('pay-d3-1b', 'inv-d3-a', 1, {
      paid_amount: 1, last_payment_id: 'pay-d3-1b',
    }));
  });

  it('paid_amount растёт ровно на сумму платежа', async () => {
    await assertFails(payInv('pay-d3-2a', 'inv-d3-a', 100, {
      paid_amount: 4000, last_payment_id: 'pay-d3-2a',
    }));
    await assertSucceeds(payInv('pay-d3-2b', 'inv-d3-a', 100, {
      paid_amount: 101, last_payment_id: 'pay-d3-2b',
    }));
  });

  it('переплата по счёту не принимается', async () => {
    await assertFails(payInv('pay-d3-3a', 'inv-d3-a', 6000, {
      paid_amount: 6101, last_payment_id: 'pay-d3-3a', ...settled('pay-d3-3a'),
    }));
  });

  it('дошли до итога — тем же пакетом «оплачен», автор — вошедший', async () => {
    // Без перевода в «оплачен» — нет: статус обязан следовать сумме.
    await assertFails(payInv('pay-d3-4a', 'inv-d3-a', 4899, {
      paid_amount: 5000, last_payment_id: 'pay-d3-4a',
    }));
    // Чужой автор закрытия — нет.
    await assertFails(payInv('pay-d3-4b', 'inv-d3-a', 4899, {
      paid_amount: 5000, last_payment_id: 'pay-d3-4b',
      ...settled('pay-d3-4b', 'regA'),
    }));
    await assertSucceeds(payInv('pay-d3-4c', 'inv-d3-a', 4899, {
      paid_amount: 5000, last_payment_id: 'pay-d3-4c', ...settled('pay-d3-4c'),
    }));
  });

  it('старым частичным платежом счёт не закрыть и не дополнить', async () => {
    // РАНЬШЕ хватало правки {status: paid, settle_payment_id: <старый
    // частичный платёж>}: остаток 4000 пропадал из «Долгов» без права.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-d3-legacy'), {
        ...settled('pay-d3-old'),
      }),
    );
    // Наращивать paid_amount старым платежом — тоже нет: сумма сходится
    // (0 + 1000), но платёж не новый.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-d3-legacy'), {
        paid_amount: 1000, last_payment_id: 'pay-d3-old',
      }),
    );
    // Зеркало: новый платёж по счёту старше поля — считается от нуля.
    await assertSucceeds(payInv('pay-d3-5', 'inv-d3-legacy', 500, {
      paid_amount: 500, last_payment_id: 'pay-d3-5',
    }));
  });

  it('аннулирование: с оплатой — отказ, без оплаты — да', async () => {
    const cancel = (id) => updateDoc(doc(ctx('cashierDiscountA'), 'invoices', id), {
      status: 'cancelled', cancel_reason: 'ошибка оформления',
      cancelled_by: 'cashierDiscountA', cancelled_at: serverTimestamp(),
    });
    await assertFails(cancel('inv-d3-part'));
    await assertSucceeds(cancel('inv-d3-none'));
  });

  it('возврат по счёту уменьшает paid_amount и переоткрывает «оплаченный»', async () => {
    const refund = (rid, refOver, invPatch) => {
      const db = ctx('cashierA');
      const b = writeBatch(db);
      b.set(doc(db, 'payment_refunds', rid), refundDocA('pay-d3-r', {
        amount: 2000, cash_amount: 2000, invoice_id: 'inv-d3-r', ...refOver,
      }));
      b.update(doc(db, 'payments', 'pay-d3-r'), {
        refunded_amount: 2000, last_refund_id: rid, refunded_cash: 2000,
        refunded_card: 0, refunded_transfer: 0,
      });
      if (invPatch) b.update(doc(db, 'invoices', 'inv-d3-r'), invPatch(rid));
      return b.commit();
    };
    const reopen = (rid) => ({
      paid_amount: 3000, last_refund_id: rid, status: 'open',
      settle_payment_id: null,
    });
    // Без правки счёта — нет: долг на сервере не вернулся бы.
    await assertFails(refund('rf-d3-1', {}, null));
    // Счёт остался «оплачен» при вернувшемся долге — нет.
    await assertFails(refund('rf-d3-2', {}, (rid) => ({
      paid_amount: 3000, last_refund_id: rid,
    })));
    // paid_amount не на сумму возврата — нет.
    await assertFails(refund('rf-d3-3', {}, (rid) => ({
      ...reopen(rid), paid_amount: 4500,
    })));
    // Документ возврата без invoice_id платежа — нет.
    await assertFails(refund('rf-d3-4', { invoice_id: null }, reopen));
    await assertSucceeds(refund('rf-d3-5', {}, reopen));
  });

  it('платёж по переоткрытому счёту закрывает его обычным путём', async () => {
    await assertSucceeds(payInv('pay-d3-6', 'inv-d3-r', 2000, {
      paid_amount: 5000, last_payment_id: 'pay-d3-6', ...settled('pay-d3-6'),
    }));
  });

  it('возвратом платежа без счёта чужой счёт не переоткрыть', async () => {
    const db = ctx('cashierA');
    const b = writeBatch(db);
    b.set(doc(db, 'payment_refunds', 'rf-d3-x'), refundDocA('pay-d3-plain', {
      amount: 1000, cash_amount: 1000, invoice_id: 'inv-d3-a',
    }));
    b.update(doc(db, 'payments', 'pay-d3-plain'), {
      refunded_amount: 1000, last_refund_id: 'rf-d3-x', refunded_cash: 1000,
      refunded_card: 0, refunded_transfer: 0,
    });
    b.update(doc(db, 'invoices', 'inv-d3-a'), {
      paid_amount: 4000, last_refund_id: 'rf-d3-x', status: 'open',
      settle_payment_id: null,
    });
    await assertFails(b.commit());
    // Документ без invoice_id (как у платежа), но правка счёта ссылается на
    // него — отказ правила самого счёта.
    const db2 = ctx('cashierA');
    const b2 = writeBatch(db2);
    b2.set(doc(db2, 'payment_refunds', 'rf-d3-y'), refundDocA('pay-d3-plain', {
      amount: 1000, cash_amount: 1000,
    }));
    b2.update(doc(db2, 'payments', 'pay-d3-plain'), {
      refunded_amount: 1000, last_refund_id: 'rf-d3-y', refunded_cash: 1000,
      refunded_card: 0, refunded_transfer: 0,
    });
    b2.update(doc(db2, 'invoices', 'inv-d3-a'), {
      paid_amount: 4000, last_refund_id: 'rf-d3-y', status: 'open',
      settle_payment_id: null,
    });
    await assertFails(b2.commit());
  });

  // Исполнитель экрана смены строит на этом кнопку «Возврат» в карточке
  // ЗАКРЫТОЙ смены: возврат уходит в сегодняшнюю открытую смену.
  it('платёж прошлой закрытой смены и давнего дня возвращается в ТЕКУЩУЮ смену', async () => {
    await assertSucceeds(refundBatch('cashierA', 'pay-d3-past', 'rf-d3-past',
      refundDocA('pay-d3-past', { amount: 700, cash_amount: 700 }), {
        refunded_amount: 700, last_refund_id: 'rf-d3-past', status: 'refunded',
        refund_day: dayKey(),
      }));
  });

  it('возврат по счёту старше поля paid_amount (до миграции) проходит и переоткрывает', async () => {
    // Правила считают отсутствующий paid_amount нулём: после возврата он
    // уходит в минус до миграции, но возврат не блокируется, а счёт снова
    // принимает оплату (см. migration_needs: пересчёт paid_amount).
    const db = ctx('cashierA');
    const b = writeBatch(db);
    b.set(doc(db, 'payment_refunds', 'rf-d3-lp'), refundDocA('pay-d3-lp', {
      amount: 5000, cash_amount: 5000, invoice_id: 'inv-d3-lp',
    }));
    b.update(doc(db, 'payments', 'pay-d3-lp'), {
      refunded_amount: 5000, last_refund_id: 'rf-d3-lp', refunded_cash: 5000,
      refunded_card: 0, refunded_transfer: 0, status: 'refunded',
      refund_day: dayKey(),
    });
    b.update(doc(db, 'invoices', 'inv-d3-lp'), {
      paid_amount: -5000, last_refund_id: 'rf-d3-lp', status: 'open',
      settle_payment_id: null,
    });
    await assertSucceeds(b.commit());
  });
});

describe('Счёт: день текущий, набор ключей закрыт, скидка — по праву', () => {
  // РАНЬШЕ день счёта не проверялся («выставить задним числом безвредно»),
  // а он задаёт начисление периода и срез дебиторки в «Финансах»: счёт днём
  // прошлого месяца менял «Начислено» уже сданного отчёта.
  const inv = (over = {}) => ({
    clinic_id: CLINIC_A, patient_name: 'Петров',
    items: [{ service: 'Пакет', price: 5000, qty: 1 }], total: 5000,
    gross_total: 5000, status: 'open', day: dayKey(), paid_amount: 0,
    created_by: 'cashierA', created_at: serverTimestamp(), ...inShiftA,
    ...over,
  });

  it('прошлый месяц и будущее — отказ, сегодня — да', async () => {
    await assertFails(setDoc(doc(ctx('cashierA'), 'invoices', 's7-old'),
      inv({ day: '2020-01-01' })));
    await assertFails(setDoc(doc(ctx('cashierA'), 'invoices', 's7-future'),
      inv({ day: dayKey(5) })));
    await assertSucceeds(setDoc(doc(ctx('cashierA'), 'invoices', 's7-today'), inv()));
  });

  it('счёт не рождается оплаченным, закрытым или с чужим временем', async () => {
    await assertFails(setDoc(doc(ctx('cashierA'), 'invoices', 's7-paid'),
      inv({ paid_amount: 5000 })));
    await assertFails(setDoc(doc(ctx('cashierA'), 'invoices', 's7-settle'),
      inv({ settle_payment_id: 'x' })));
    await assertFails(setDoc(doc(ctx('cashierA'), 'invoices', 's7-time'),
      inv({ created_at: new Date('2026-01-01T00:00:00Z') })));
  });

  it('скидка в счёте — только с правом и основанием', async () => {
    const disc = (uid, over = {}) => inv({
      items: [{ service: 'Пакет', price: 5000, qty: 1, discount: 500 }],
      total: 4500, gross_total: 5000, discount_reason: 'многодетная семья',
      created_by: uid, ...over,
    });
    await assertFails(setDoc(doc(ctx('cashierA'), 'invoices', 's7-d1'),
      disc('cashierA')));
    await assertFails(setDoc(doc(ctx('cashierDiscountA'), 'invoices', 's7-d2'),
      disc('cashierDiscountA', { discount_reason: '   ' })));
    await assertSucceeds(setDoc(doc(ctx('cashierDiscountA'), 'invoices', 's7-d3'),
      disc('cashierDiscountA')));
  });
});

// ═════════════════════════════════════════════════════════════════════════════
// Волна 3, исполнитель A2: приёмы, замок кассы, ККМ, роли.
// ═════════════════════════════════════════════════════════════════════════════

// Приём рождается «ждёт оплаты» (S1). Раньше create статус не смотрел:
// регистратор, у которого нет ни одного права кассы, одной записью заводил
// приём сразу «оплачен» или «завершён» — деньги мимо кассы, а дебиторка и
// «не оплачено услуг» (они берут только awaiting_payment) его не видели.
describe('Приём рождается «ждёт оплаты» — без следов оплаты (S1)', () => {
  const visit = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    mrn: '00078',
    patient_name: 'Орлов О.',
    birth_year: 1980,
    service_id: 'svc-fib',
    service_name: 'Фиброскан',
    service_price: 2500,
    register_id: REG_A,
    status: 'awaiting_payment',
    queue_number: 4,
    day: dayKey(),
    created_by: uid,
    created_at: serverTimestamp(),
    ...over,
  });
  const put = (uid, id, data) => setDoc(doc(ctx(uid), 'visits', id), data);

  it('сразу «оплачен» или «завершён» — отказ, даже при открытой кассе', async () => {
    await assertFails(put('regA', 's1-paid', visit('regA', { status: 'paid' })));
    await assertFails(put('regA', 's1-done', visit('regA', { status: 'done' })));
    // Без услуги и цены «завершён» тоже не рождается: клиника без «Кассы»
    // доходит до done переходом (тест «без кассы приём закрывается…»).
    const free = visit('regA', { status: 'done' });
    delete free.service_id;
    delete free.service_name;
    delete free.service_price;
    delete free.register_id;
    await assertFails(put('regA', 's1-done-free', free));
    // Без статуса — тоже нет.
    const noStatus = visit('regA');
    delete noStatus.status;
    await assertFails(put('regA', 's1-nostatus', noStatus));
  });

  it('следы оплаты на создании — отказ', async () => {
    await assertFails(put('regA', 's1-pid', visit('regA', { payment_id: 'p-x' })));
    await assertFails(put('regA', 's1-pat', visit('regA', { paid_at: serverTimestamp() })));
    await assertFails(put('regA', 's1-dat', visit('regA', { done_at: serverTimestamp() })));
    // Супер-админ — не исключение.
    await assertFails(put('root', 's1-root', visit('root', { status: 'paid' })));
  });

  it('зеркало: тот же приём «ждёт оплаты» проходит', async () => {
    await assertSucceeds(put('regA', 's1-ok', visit('regA')));
  });
});

// Цена приёма и открытость кассы (S9, C5, D5).
describe('Приём: цена — число, касса держит ОТКРЫТУЮ смену (S9, D5)', () => {
  const STALE_REG = `${CLINIC_A}__a2-stale`;
  const visit = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    mrn: '00079',
    patient_name: 'Зуев З.',
    birth_year: 1970,
    service_id: 'svc-fib',
    service_name: 'Фиброскан',
    service_price: 2500,
    status: 'awaiting_payment',
    queue_number: 5,
    day: dayKey(),
    created_by: uid,
    created_at: serverTimestamp(),
    ...over,
  });
  const put = (uid, id, data) => setDoc(doc(ctx(uid), 'visits', id), data);

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      // Замок остался на уже закрытой смене: миграция кассы прошла ДО
      // выкатки, а старый клиент закрыл смену, не тронув кассу.
      await setDoc(doc(db, 'cash_shifts', 'a2-stale-closed'), {
        clinic_id: CLINIC_A, register_id: STALE_REG, day: dayKey(-1),
        opening_amount: 0, status: 'closed', opened_by: 'cashierA',
        counted_amount: 0,
      });
      await setDoc(doc(db, 'cash_registers', STALE_REG), {
        clinic_id: CLINIC_A, name: 'Касса с устаревшим замком',
        open_shift_id: 'a2-stale-closed',
      });
      // Замок на смену, которой нет вовсе.
      await setDoc(doc(db, 'cash_registers', `${CLINIC_A}__a2-ghost`), {
        clinic_id: CLINIC_A, name: 'Касса-призрак', open_shift_id: 'a2-no-such-shift',
      });
    });
  });

  it('цена строкой обходила запрет платной записи — теперь отказ', async () => {
    // Клиент читает '2500' через num.tryParse как 2500: на экране это
    // обычный платный приём, записанный при закрытой кассе.
    await assertFails(put('regA', 's9-str', visit('regA', { service_price: '2500' })));
    // И при открытой кассе строка — не цена.
    await assertFails(put('regA', 's9-str-open',
      visit('regA', { service_price: '2500', register_id: REG_A })));
  });

  it('отрицательная, бесконечная и запредельная цена — отказ', async () => {
    // −50000 занижал дебиторку: receivablesOf складывает цены без отсечки.
    await assertFails(put('regA', 's9-neg', visit('regA', { service_price: -50000 })));
    await assertFails(put('regA', 's9-inf',
      visit('regA', { service_price: Infinity, register_id: REG_A })));
    await assertFails(put('regA', 's9-big',
      visit('regA', { service_price: 1e12, register_id: REG_A })));
  });

  it('зеркало: честная цена при открытой кассе проходит', async () => {
    await assertSucceeds(put('regA', 's9-ok', visit('regA', { register_id: REG_A })));
    await assertSucceeds(put('regA', 's9-frac',
      visit('regA', { service_price: 2499.5, register_id: REG_A })));
  });

  it('замок на ЗАКРЫТОЙ смене — касса закрыта, платная запись — отказ (D5)', async () => {
    // Раньше хватало open_shift_id != null.
    await assertFails(put('regA', 'd5-stale', visit('regA', { register_id: STALE_REG })));
    await assertFails(put('regA', 'd5-ghost',
      visit('regA', { register_id: `${CLINIC_A}__a2-ghost` })));
    // Исключение с причиной при этом работает — касса закрыта честно.
    await assertSucceeds(put('adminA', 'd5-override', visit('adminA', {
      register_id: STALE_REG,
      override_reason: 'Смена закрыта, пациент по записи',
    })));
    // Бесплатный приём кассу не спрашивает.
    await assertSucceeds(put('regA', 'd5-free',
      visit('regA', { service_price: 0, register_id: STALE_REG })));
  });
});

// Замок кассы не «усыновляет» существующую смену правкой (S6).
describe('Касса: правка замка — только на смену из того же пакета (S6)', () => {
  const S = 'clinic-s6';
  const REG = `${S}__main`;
  const shift = (over = {}) => ({
    clinic_id: S, register_id: REG, day: dayKey(), opening_amount: 12000,
    status: 'open', opened_by: 'cashierS6', opened_at: serverTimestamp(),
    ...over,
  });
  const lockTo = (sid) => ({
    open_shift_id: sid, updated_by: 'cashierS6', updated_at: serverTimestamp(),
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'staff', 'cashierS6'), {
        clinic_id: S, role: 'Кассир',
        permissions: ['payments.read', 'payments.create', 'payments.refund',
          'visits.read', 'visits.update', 'kkm.manage'],
      });
      // Вчера смена закрыта с пересчётом 12000.
      await setDoc(doc(db, 'cash_shifts', 's6-prev'), {
        clinic_id: S, register_id: REG, day: dayKey(-1), opening_amount: 0,
        status: 'closed', opened_by: 'cashierS6', counted_amount: 12000,
      });
      await setDoc(doc(db, 'cash_registers', REG), {
        clinic_id: S, name: 'Основная касса', open_shift_id: null,
        last_counted: 12000, last_closed_shift_id: 's6-prev',
      });
      // Сирота старой схемы: открыта, без register_id, на начало 0.
      await setDoc(doc(db, 'cash_shifts', 's6-orphan'), {
        clinic_id: S, day: dayKey(), opening_amount: 0, status: 'open',
        opened_by: 'cashierS6',
      });
      // Открытая смена новой схемы, заведённая мимо замка.
      await setDoc(doc(db, 'cash_shifts', 's6-stray'), {
        clinic_id: S, register_id: REG, day: dayKey(), opening_amount: 0,
        status: 'open', opened_by: 'cashierS6',
      });
    });
  });

  it('захватить замок существующей сменой одной правкой — отказ', async () => {
    // Разница «пересчитано вчера 12000 — на начало 0» исчезала без причины.
    await assertFails(updateDoc(doc(ctx('cashierS6'), 'cash_registers', REG),
      lockTo('s6-orphan')));
    await assertFails(updateDoc(doc(ctx('cashierS6'), 'cash_registers', REG),
      lockTo('s6-stray')));
  });

  it('новая смена с остатком ≠ пересчёту пакетом — только с причиной', async () => {
    const open = (id, data) => {
      const db = ctx('cashierS6');
      const b = writeBatch(db);
      b.set(doc(db, 'cash_shifts', id), data);
      b.update(doc(db, 'cash_registers', REG), lockTo(id));
      return b.commit();
    };
    await assertFails(open('s6-zero', shift({ opening_amount: 0 })));
    // Зеркало: остаток = пересчёту — проходит.
    await assertSucceeds(open('s6-new', shift()));
  });
});

// Замок фискальной смены ККМ (S11). Выполняется после «ККМ: фискальные
// смены»: там замок кассы A остаётся на открытой смене kkm-acc.
describe('ККМ: замок фискальной смены — одна открытая на кассу (S11)', () => {
  const SECOND_REG = `${CLINIC_A}__a2-second`;
  const K = 'clinic-kkm';
  const kkm = (uid, over = {}) => ({
    clinic_id: CLINIC_A, register_id: REG_A, status: 'open',
    opened_by: uid, opened_at: serverTimestamp(), ...over,
  });
  const lock = (uid, sid, clinic = CLINIC_A) => ({
    clinic_id: clinic, open_kkm_shift_id: sid,
    updated_by: uid, updated_at: serverTimestamp(),
  });
  const openKkm = (uid, id, data = kkm(uid), l = lock(uid, id, data.clinic_id)) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.set(doc(db, 'kkm_shifts', id), data);
    if (l) b.set(doc(db, 'kkm_locks', data.register_id), l);
    return b.commit();
  };
  const closePatch = (uid) => ({
    status: 'closed', closed_by: uid, closed_at: serverTimestamp(),
    z_number: 'Z-7', z_totals: { cash: 0, card: 0, refunds: 0 },
  });
  const closeKkm = (uid, id, release, regId = REG_A) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.update(doc(db, 'kkm_shifts', id), closePatch(uid));
    if (release) b.set(doc(db, 'kkm_locks', regId), lock(uid, null));
    return b.commit();
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      // Клиника, у которой ещё нет документа кассы: фискальную смену
      // открывают и до первой смены кассы.
      await setDoc(doc(db, 'staff', 'kkmZ'), {
        clinic_id: K, role: 'Кассир', permissions: ['payments.read', 'kkm.manage'],
      });
      await setDoc(doc(db, 'cash_registers', SECOND_REG), {
        clinic_id: CLINIC_A, name: 'Касса 2', open_shift_id: null,
      });
      // Фискальная смена, открытая ДО появления замка.
      await setDoc(doc(db, 'kkm_shifts', 'kkm-legacy-a'), {
        clinic_id: CLINIC_A, register_id: REG_A, status: 'open',
        opened_by: 'cashierA', opened_at: new Date(Date.now() - 3600e3),
      });
      // Возврат без номера чека — его номер привязывает бухгалтер (K3).
      await setDoc(doc(db, 'payment_refunds', 'k3-refund'), {
        clinic_id: CLINIC_A, payment_id: 'kkm-pay', amount: 100,
        cash_amount: 100, card_amount: 0, transfer_amount: 0,
        reason: 'частичный возврат', refund_day: dayKey(),
        created_by: 'cashierA', ...inShiftA,
      });
    });
  });

  it('вторую фискальную смену на ту же кассу не открыть', async () => {
    // Замок держит открытую kkm-acc.
    await assertFails(openKkm('cashierA', 'kkm-second'));
    // И без замка — тоже: смена открывается только пакетом с ним.
    await assertFails(setDoc(doc(ctx('cashierA'), 'kkm_shifts', 'kkm-nolock'),
      kkm('cashierA')));
  });

  it('замок отдельно от смены не правится и не удаляется', async () => {
    const ref = (uid) => doc(ctx(uid), 'kkm_locks', REG_A);
    // «Освободить» замок открытой смены — нет.
    await assertFails(setDoc(ref('cashierA'), lock('cashierA', null)));
    // Перевесить на существующую (закрытую) смену — нет.
    await assertFails(setDoc(ref('cashierA'), lock('cashierA', 'kkm-1')));
    // На смену, которой нет и которая не создаётся в пакете, — нет.
    await assertFails(setDoc(ref('cashierA'), lock('cashierA', 'kkm-ghost')));
    await assertFails(deleteDoc(ref('root')));
  });

  it('касса фискальной смены — своей клиники', async () => {
    // Чужая касса — нет (и чужой замок тоже).
    await assertFails(openKkm('cashierA', 'kkm-foreign', kkm('cashierA', {
      register_id: REG_B,
    })));
    // Несуществующая неосновная касса своей клиники — нет.
    await assertFails(openKkm('cashierA', 'kkm-ghost-reg', kkm('cashierA', {
      register_id: `${CLINIC_A}__ghost`,
    })));
    // Чужой клиники от своего имени — нет.
    await assertFails(openKkm('kkmZ', 'kkm-z-cross', kkm('kkmZ', {
      clinic_id: CLINIC_A, register_id: REG_A,
    }), lock('kkmZ', 'kkm-z-cross', CLINIC_A)));
    // Зеркала: основная касса без документа кассы (первый день) и заведённая
    // вторая касса своей клиники — проходят, у каждой свой замок.
    await assertSucceeds(openKkm('kkmZ', 'kkm-z-1', kkm('kkmZ', {
      clinic_id: K, register_id: `${K}__main`,
    })));
    await assertSucceeds(openKkm('cashierA', 'kkm-second-reg', kkm('cashierA', {
      register_id: SECOND_REG,
    })));
  });

  it('закрыть смену, которую держит замок, — только с освобождением', async () => {
    await assertFails(closeKkm('accountantA', 'kkm-acc', false));
    await assertSucceeds(closeKkm('accountantA', 'kkm-acc', true));
    // Замок свободен — следующая смена открывается.
    await assertSucceeds(openKkm('cashierA', 'kkm-next'));
  });

  it('смена, открытая до замка, закрывается как раньше', async () => {
    // Замок держит kkm-next, а kkm-legacy-a он не держит: её закрывают без
    // замка — иначе её нечем было бы закрыть.
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'kkm_shifts', 'kkm-legacy-a'),
        closePatch('cashierA')),
    );
  });

  it('две попытки открыть одновременно — открывается одна', async () => {
    await assertSucceeds(closeKkm('cashierA', 'kkm-next', true));
    const results = await Promise.allSettled([
      openKkm('cashierA', 'kkm-race-1'),
      openKkm('accountantA', 'kkm-race-2'),
    ]);
    assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1);
  });

  it('свободный замок не «усыновляет» уже открытую смену одной правкой', async () => {
    // Та же дыра, что S6 у кассы: замок пишется только пакетом с
    // ОТКРЫТИЕМ смены. Смена, открытая до замка, им не захватывается.
    await assertSucceeds(closeKkm('cashierA', 'kkm-second-reg', true, SECOND_REG));
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'kkm_shifts', 'kkm-legacy-2'), {
        clinic_id: CLINIC_A, register_id: SECOND_REG, status: 'open',
        opened_by: 'cashierA', opened_at: new Date(Date.now() - 600e3),
      });
    });
    await assertFails(setDoc(doc(ctx('cashierA'), 'kkm_locks', SECOND_REG),
      lock('cashierA', 'kkm-legacy-2')));
    // Зеркало: новая смена этой кассы пакетом с замком — проходит.
    await assertSucceeds(openKkm('cashierA', 'kkm-second-reg-2', kkm('cashierA', {
      register_id: SECOND_REG,
    })));
  });

  it('замок читает своя клиника; несуществующий — «нет», а не отказ', async () => {
    await assertSucceeds(getDoc(doc(ctx('cashierA'), 'kkm_locks', REG_A)));
    await assertFails(getDoc(doc(ctx('cashierB'), 'kkm_locks', REG_A)));
    const none = await assertSucceeds(
      getDoc(doc(ctx('cashierA'), 'kkm_locks', `${CLINIC_A}__none`)));
    assert.equal(none.exists(), false);
    await assertFails(getDoc(doc(ctx('cashierB'), 'kkm_locks', `${CLINIC_A}__none`)));
    // Без права кассы или ККМ — нет.
    await assertFails(getDoc(doc(ctx('regA'), 'kkm_locks', REG_A)));
  });

  it('номер чека возврата привязывает ведущий ККМ — один раз (K3)', async () => {
    const ref = (uid) => doc(ctx(uid), 'payment_refunds', 'k3-refund');
    await assertFails(updateDoc(ref('cashierB'), {
      fiscal_number: 'В-1', fiscal_attached_by: 'cashierB',
    }));
    await assertSucceeds(updateDoc(ref('accountantA'), {
      fiscal_number: 'В-1', fiscal_attached_by: 'accountantA',
      fiscal_attached_at: serverTimestamp(),
    }));
    await assertFails(updateDoc(ref('accountantA'), {
      fiscal_number: 'В-2', fiscal_attached_by: 'accountantA',
    }));
  });
});

// Карта пациента и назначение не удаляются (S13).
describe('Карта пациента и назначение не удаляются даже супер-админом (S13)', () => {
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'patients', 's13-pat'), {
        clinic_id: CLINIC_A, last_name: 'Удалёнкин', first_name: 'У',
      });
      await setDoc(doc(db, 'orders', 's13-ord'), {
        clinic_id: CLINIC_A, status: 'paid', patient_id: 's13-pat',
        day: dayKey(), analysis_type_name: 'АЛТ',
      });
    });
  });

  it('супер-админ не удаляет карту, но правит её', async () => {
    await assertFails(deleteDoc(doc(ctx('root'), 'patients', 's13-pat')));
    await assertFails(deleteDoc(doc(ctx('platform'), 'patients', 's13-pat')));
    await assertSucceeds(updateDoc(doc(ctx('root'), 'patients', 's13-pat'), {
      phone: '+996555000222',
    }));
  });

  it('оплаченное назначение не удаляется, а отменяется', async () => {
    await assertFails(deleteDoc(doc(ctx('root'), 'orders', 's13-ord')));
    await assertSucceeds(updateDoc(doc(ctx('root'), 'orders', 's13-ord'), {
      status: 'cancelled',
    }));
    // Отменённое — тоже не удалить.
    await assertFails(deleteDoc(doc(ctx('root'), 'orders', 's13-ord')));
  });
});

// Выплаты врачам (U1, решение D-2).
describe('Выплаты врачам: читают payroll.manage и finance.view (U1, D-2)', () => {
  const RUN = `${CLINIC_A}__doctorA__2026-10-01_2026-10-31`;
  const NOT_YET = `${CLINIC_A}__doctorA__2026-07-01_2026-07-31`;
  const NOT_YET_B = `${CLINIC_B}__x__2026-07-01_2026-07-31`;

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'payroll_runs', RUN), {
        clinic_id: CLINIC_A, performer_id: 'doctorA', performer_name: 'Врач',
        from_iso: '2026-10-01', to_iso: '2026-10-31', revenue: 10000,
        percent: 20, amount: 2000, created_by: 'directorA',
      });
      // Аналитик: только обзор финансов, без выплат и без кассы.
      await setDoc(doc(db, 'staff', 'analystA'), {
        clinic_id: CLINIC_A, role: 'Главный бухгалтер',
        permissions: ['finance.view'],
      });
    });
  });

  it('кассир, ресепшен и администратор процент врача не читают (D-2)', async () => {
    // Раньше читали по payments.read: процент, база и сумма каждого врача.
    for (const uid of ['cashierA', 'cashierDiscountA', 'adminA']) {
      await assertFails(getDoc(doc(ctx(uid), 'payroll_runs', RUN)));
    }
    await assertFails(getDocs(query(collection(ctx('cashierA'), 'payroll_runs'),
      where('clinic_id', '==', CLINIC_A))));
  });

  it('бухгалтер, директор и аналитик читают', async () => {
    for (const uid of ['accountantA', 'directorA', 'analystA', 'root']) {
      await assertSucceeds(getDoc(doc(ctx(uid), 'payroll_runs', RUN)));
    }
    await assertSucceeds(getDocs(query(collection(ctx('accountantA'), 'payroll_runs'),
      where('clinic_id', '==', CLINIC_A))));
  });

  it('ещё не созданное начисление своей клиники — «нет», а не отказ (U1)', async () => {
    // Начисление проверяет «уже начислено?» чтением по составному id ДО
    // записи. Раньше это был отказ у всех, кроме владельца платформы.
    for (const uid of ['accountantA', 'directorA']) {
      const snap = await assertSucceeds(
        getDoc(doc(ctx(uid), 'payroll_runs', NOT_YET)));
      assert.equal(snap.exists(), false);
    }
    // Чужой клиники — отказ: по префиксу id о чужих начислениях не узнать.
    await assertFails(getDoc(doc(ctx('accountantA'), 'payroll_runs', NOT_YET_B)));
    // Кассиру — отказ и здесь.
    await assertFails(getDoc(doc(ctx('cashierA'), 'payroll_runs', NOT_YET)));
  });
});

// Директор — владелец клиники (решение D-1): касса целиком.
describe('Директор — владелец: принимает оплату, возвращает, даёт скидку (D-1)', () => {
  const pay = (uid, over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Владельцев В.',
    items: [{ service: 'Консультация', price: 1000, qty: 1 }],
    total: 1000,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    created_by: uid,
    created_at: serverTimestamp(),
    ...over,
  });

  it('принимает оплату в открытую смену и даёт скидку с основанием', async () => {
    await assertSucceeds(setDoc(doc(ctx('directorA'), 'payments', 'd1-pay'),
      pay('directorA', { ...inShiftA })));
    await assertSucceeds(setDoc(doc(ctx('directorA'), 'payments', 'd1-disc'),
      pay('directorA', {
        ...inShiftA,
        items: [{ service: 'Консультация', price: 1000, qty: 1, discount: 100 }],
        total: 900, gross_total: 1000, discount_reason: 'постоянный пациент',
      })));
  });

  it('исключение «без смены» у директора теперь живое', async () => {
    // Раньше cash.override у директора работал только для выплаты процента:
    // принять оплату он не мог вовсе.
    await assertSucceeds(setDoc(doc(ctx('directorA'), 'payments', 'd1-override'),
      pay('directorA', {
        register_id: REG_A,
        override_reason: 'Кассир ушёл, касса закрыта',
      })));
  });

  it('оформляет возврат', async () => {
    await assertSucceeds(
      refundBatch('directorA', 'd1-pay', 'd1-ref',
        refundDocA('d1-pay', { created_by: 'directorA' }),
        { refunded_amount: 100, last_refund_id: 'd1-ref' }),
    );
  });

  it('разделение обязанностей у главного бухгалтера осталось', async () => {
    // Кто корректирует остаток, тот денег не принимает и не возвращает.
    await assertFails(setDoc(doc(ctx('accountantA'), 'payments', 'd1-acc'),
      pay('accountantA', { ...inShiftA })));
    await assertFails(
      refundBatch('accountantA', 'd1-pay', 'd1-ref-acc',
        refundDocA('d1-pay', { created_by: 'accountantA' }),
        { refunded_amount: 200, last_refund_id: 'd1-ref-acc' }),
    );
  });
});

// Пределы правил на путях A2: документ клиники старой схемы (самый дорогой).
describe('Пределы правил: запись приёма и ККМ у клиники со старым списком модулей', () => {
  const visit = (uid, over = {}) => ({
    clinic_id: 'gt-v1paid', mrn: '91', patient_name: 'Платный',
    service_id: 'svc-x', service_name: 'Приём', service_price: 1500,
    status: 'awaiting_payment', day: dayKey(), queue_number: 11,
    created_by: uid, created_at: serverTimestamp(), ...over,
  });

  it('платный приём при открытой кассе (касса + смена)', async () => {
    await assertSucceeds(setDoc(doc(ctx('gt_reg_v1paid'), 'visits', 'a2-gt-vis'),
      visit('gt_reg_v1paid', { register_id: gtReg('gt-v1paid') })));
  });

  it('платный приём исключением с причиной', async () => {
    await assertSucceeds(setDoc(doc(ctx('gt_adm_v1paid'), 'visits', 'a2-gt-vis-ov'),
      visit('gt_adm_v1paid', {
        register_id: 'gt-v1paid__none',
        override_reason: 'Касса закрыта, пациент по записи',
      })));
  });

  // Фискальная смена — модуль «ККМ» (kkm). У старого списка без ключа
  // «ККМ» выключена (modulesV2() её не добавляет); самый дорогой вариант
  // пути — тот же документ с ключом «kkm» в старом списке: rawHave
  // разбирает список и modules_v, а граф зависимостей — «Кассу».
  const openKkmGt = (uid, clinic, id) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.set(doc(db, 'kkm_shifts', id), {
      clinic_id: clinic, register_id: gtReg(clinic), status: 'open',
      opened_by: uid, opened_at: serverTimestamp(),
    });
    b.set(doc(db, 'kkm_locks', gtReg(clinic)), {
      clinic_id: clinic, open_kkm_shift_id: id,
      updated_by: uid, updated_at: serverTimestamp(),
    });
    return b.commit();
  };

  it('открытие фискальной смены пакетом с замком (старый список с «ККМ»)', async () => {
    await assertSucceeds(openKkmGt('gt_rec_v1kkm', 'gt-v1kkm', 'a2-gt-kkm'));
  });

  it('у старого списка без ключа «kkm» фискальная смена закрыта', async () => {
    // Зеркало — тест выше: тот же пакет у того же вида документа с ключом.
    await assertFails(openKkmGt('gt_rec_v1paid', 'gt-v1paid', 'a2-gt-kkm-off'));
  });

  it('привязка чека ККМ к платежу и к возврату (старый список с «ККМ»)', async () => {
    // Бухгалтер: payments.create у него нет — права проверяются второй
    // веткой (kkm.manage), это самый длинный вариант fiscalAttachUpdate.
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'payments', 'a2-gt-kkm-pay'), {
        clinic_id: 'gt-v1kkm', patient_name: 'Петров', total: 350,
        items: [{ service: 'ОАК', price: 350, qty: 1 }], method: 'cash',
        status: 'paid', day: dayKey(), created_by: 'gt_rec_v1kkm',
        ...gtInShift('gt-v1kkm'),
      });
      await setDoc(doc(db, 'payment_refunds', 'a2-gt-kkm-rf'), {
        clinic_id: 'gt-v1kkm', payment_id: 'a2-gt-kkm-pay', amount: 100,
        cash_amount: 100, card_amount: 0, transfer_amount: 0,
        reason: 'частичный возврат', refund_day: dayKey(),
        created_by: 'gt_rec_v1kkm', ...gtInShift('gt-v1kkm'),
      });
    });
    await assertSucceeds(updateDoc(
      doc(ctx('gt_acc_v1kkm'), 'payments', 'a2-gt-kkm-pay'), {
        fiscal_number: 'ККМ-1', fiscal_attached_by: 'gt_acc_v1kkm',
        fiscal_attached_at: serverTimestamp(),
      }));
    await assertSucceeds(updateDoc(
      doc(ctx('gt_acc_v1kkm'), 'payment_refunds', 'a2-gt-kkm-rf'), {
        fiscal_number: 'В-1', fiscal_attached_by: 'gt_acc_v1kkm',
        fiscal_attached_at: serverTimestamp(),
      }));
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Исправления после независимой проверки (волна 5): RV-1, RV-2, RV-3 и
// исполнитель начисления. Своя клиника clinic-r5 — чтобы чужие блоки файла
// не трогали её кассу, приёмы и начисления.
// ─────────────────────────────────────────────────────────────────────────────
const R5 = 'clinic-r5';
const R5_REG = `${R5}__main`;
const R5_SH = 'r5-sh';
const r5InShift = { register_id: R5_REG, shift_id: R5_SH };
const R5_STAFF = {
  // Наборы прав — ровно role_catalog.dart (ROLE_* выше).
  r5Cashier: { clinic_id: R5, role: 'Кассир', permissions: ROLE_CASHIER },
  r5Acc: { clinic_id: R5, role: 'Главный бухгалтер', permissions: ROLE_ACCOUNTANT },
  r5Doc: { clinic_id: R5, role: 'Врач', permissions: ROLE_DOCTOR },
  r5Lab: { clinic_id: R5, role: 'Лаборант', permissions: [] },
  // Уволенный: за отработанный период процент ему по-прежнему положен.
  r5Fired: { clinic_id: R5, role: 'Врач', disabled: true, permissions: ROLE_DOCTOR },
};

/**
 * Местный день клиники — Бишкек, UTC+6 круглый год (kClinicUtcOffset в
 * lib/core/auth/clinic_types.dart) — со сдвигом в днях. dayKey() выше —
 * день UTC: от 18:00 до полуночи по Бишкеку он на сутки отстаёт, и тест
 * «вчера» по нему был бы то позавчера, то вчера в зависимости от часа.
 */
const bishkekDayKey = (offsetDays = 0) => {
  const d = new Date(Date.now() + 6 * 3600e3);
  d.setUTCDate(d.getUTCDate() + offsetDays);
  return d.toISOString().slice(0, 10);
};

describe('Волна 5: клиника clinic-r5', () => {
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const [uid, data] of Object.entries(R5_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      await setDoc(doc(db, 'cash_shifts', R5_SH), {
        clinic_id: R5, register_id: R5_REG, day: dayKey(), opening_amount: 0,
        status: 'open', opened_by: 'r5Cashier',
      });
      await setDoc(doc(db, 'cash_registers', R5_REG), {
        clinic_id: R5, name: 'Основная касса', open_shift_id: R5_SH,
        last_counted: null, last_closed_shift_id: null,
      });
    });
  });

  // RV-1. РАНЬШЕ платёж мог нести И visit_id, И invoice_id: payLinksOk
  // проверял обе ссылки независимо, и один платёж на 2500 закрывал приём за
  // 2500 и ЛЮБОЙ открытый счёт клиники на 2500. В кассе одна сумма вместо
  // двух; долг по счёту исчезал без права payments.discount и без следа в
  // возвратах и скидках. Клиент обе ссылки не передаёт никогда.
  describe('Один платёж — либо приём, либо счёт, не оба сразу (RV-1)', () => {
    const visit = () => ({
      clinic_id: R5, patient_id: 'r5-pat', patient_name: 'Пациент Р5',
      mrn: 'R5-1', queue_number: 1, status: 'awaiting_payment', day: dayKey(),
      created_by: 'r5Cashier', service_id: 'svc-uzi', service_name: 'УЗИ',
      service_price: 2500,
    });
    const invoice = () => ({
      clinic_id: R5, patient_name: 'Должник Р5',
      items: [{ service: 'Курс', price: 2500, qty: 1 }], total: 2500,
      gross_total: 2500, status: 'open', day: dayKey(), paid_amount: 0,
      created_by: 'r5Cashier', created_at: new Date(), ...r5InShift,
    });
    const pay = (over) => ({
      clinic_id: R5, patient_name: 'Пациент Р5',
      items: [{ service: 'УЗИ', price: 2500, qty: 1 }], total: 2500,
      method: 'cash', status: 'paid', day: dayKey(), created_by: 'r5Cashier',
      created_at: serverTimestamp(), ...r5InShift, ...over,
    });
    const invoicePaid = (payId) => ({
      paid_amount: 2500, last_payment_id: payId, status: 'paid',
      settle_payment_id: payId, settled_by: 'r5Cashier',
      settled_at: serverTimestamp(),
    });
    // Пакет, как его собрал бы клиент, если бы передал обе ссылки.
    const payBoth = (payId, visitId, invId) => {
      const db = ctx('r5Cashier');
      const b = writeBatch(db);
      b.set(doc(db, 'payments', payId), pay({ visit_id: visitId, invoice_id: invId }));
      b.update(doc(db, 'visits', visitId), { status: 'paid', payment_id: payId });
      b.update(doc(db, 'invoices', invId), invoicePaid(payId));
      return b.commit();
    };

    before(async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        const db = c.firestore();
        for (const id of ['r5-vis-both', 'r5-vis-only']) {
          await setDoc(doc(db, 'visits', id), visit());
        }
        for (const id of ['r5-inv-both', 'r5-inv-only']) {
          await setDoc(doc(db, 'invoices', id), invoice());
        }
      });
    });

    it('платёж с приёмом и счётом сразу — отказ: долг по счёту не гасится заодно', async () => {
      await assertFails(payBoth('r5-pay-both', 'r5-vis-both', 'r5-inv-both'));
      // Ничего не записано: приём ждёт оплаты, долг по счёту на месте.
      // withSecurityRulesDisabled не возвращает значение колбэка.
      let v;
      let i;
      await testEnv.withSecurityRulesDisabled(async (c) => {
        v = (await getDoc(doc(c.firestore(), 'visits', 'r5-vis-both'))).data();
        i = (await getDoc(doc(c.firestore(), 'invoices', 'r5-inv-both'))).data();
      });
      assert.equal(v.status, 'awaiting_payment');
      assert.equal(i.status, 'open');
      assert.equal(i.paid_amount, 0);
    });

    it('зеркало: тот же приём одним платежом — да, тот же счёт отдельным платежом — да', async () => {
      // Тот же кассир, те же суммы и документы: отказ выше — именно из-за
      // двух ссылок, а не из-за прав, смены или суммы.
      await assertSucceeds(payVisitBatch('r5Cashier', 'r5-vis-both', 'r5-pay-vis',
        pay({ visit_id: 'r5-vis-both' })));
      const db = ctx('r5Cashier');
      const b = writeBatch(db);
      b.set(doc(db, 'payments', 'r5-pay-inv'), pay({
        invoice_id: 'r5-inv-both',
        items: [{ service: 'Оплата по счёту', price: 2500, qty: 1 }],
      }));
      b.update(doc(db, 'invoices', 'r5-inv-both'), invoicePaid('r5-pay-inv'));
      await assertSucceeds(b.commit());
    });

    it('платёж за приём не закрывает счёт, а платёж по счёту — приём', async () => {
      // Платёж только с visit_id не годится для правки счёта: счёт
      // принимает лишь платёж ПО НЕМУ (invoice_id) и без приёма.
      const db = ctx('r5Cashier');
      const b = writeBatch(db);
      b.set(doc(db, 'payments', 'r5-pay-x'), pay({ visit_id: 'r5-vis-only' }));
      b.update(doc(db, 'visits', 'r5-vis-only'), { status: 'paid', payment_id: 'r5-pay-x' });
      b.update(doc(db, 'invoices', 'r5-inv-only'), invoicePaid('r5-pay-x'));
      await assertFails(b.commit());
      const b2 = writeBatch(db);
      b2.set(doc(db, 'payments', 'r5-pay-y'), pay({ invoice_id: 'r5-inv-only' }));
      b2.update(doc(db, 'invoices', 'r5-inv-only'), invoicePaid('r5-pay-y'));
      b2.update(doc(db, 'visits', 'r5-vis-only'), { status: 'paid', payment_id: 'r5-pay-y' });
      await assertFails(b2.commit());
    });
  });

  // RV-2. РАНЬШЕ выплатной расход проверял только «начисление до пакета не
  // оплачено, после — оплачено». Для каждого из N расходов в ОДНОМ пакете
  // оба условия одинаково верны: по начислению на 10 000 из кассы уходило
  // N × 10 000, а начисление выглядело как одна выплата. Теперь id расхода
  // выплаты — «<начисление>__payout», то есть расход на начисление один.
  describe('Выплата: один расход на одно начисление (RV-2)', () => {
    const RUN1 = `${R5}__r5Doc__2026-06-01_2026-06-30`;
    const RUN2 = `${R5}__r5Lab__2026-06-01_2026-06-30`;
    const payout = (runId, over = {}) => ({
      clinic_id: R5, amount: 10000, category: 'Зарплата (процент)',
      method: 'cash', day: dayKey(), payroll_run_id: runId,
      created_by: 'r5Acc', created_at: serverTimestamp(), ...r5InShift, ...over,
    });
    // Пакет выплаты: расходы [id, документ] + отметка «выплачено».
    const payoutBatch = (expenses, runId, uid = 'r5Acc') => {
      const db = ctx(uid);
      const b = writeBatch(db);
      for (const [id, data] of expenses) b.set(doc(db, 'cash_expenses', id), data);
      b.update(doc(db, 'payroll_runs', runId), {
        paid_at: serverTimestamp(), paid_by: uid,
      });
      return b.commit();
    };
    // Расходы начисления — в обход правил (withSecurityRulesDisabled не
    // возвращает значение колбэка, поэтому — через переменную).
    const expensesOf = async (runId) => {
      let ids;
      await testEnv.withSecurityRulesDisabled(async (c) => {
        ids = (await getDocs(query(collection(c.firestore(), 'cash_expenses'),
          where('payroll_run_id', '==', runId)))).docs.map((d) => d.id);
      });
      return ids;
    };

    before(async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        const db = c.firestore();
        for (const [id, performer] of [[RUN1, 'r5Doc'], [RUN2, 'r5Lab']]) {
          await setDoc(doc(db, 'payroll_runs', id), {
            clinic_id: R5, performer_id: performer, performer_name: performer,
            from_iso: '2026-06-01', to_iso: '2026-06-30', revenue: 50000,
            percent: 20, amount: 10000, created_by: 'r5Acc',
          });
        }
      });
    });

    it('два расхода по одному начислению одним пакетом — отказ', async () => {
      await assertFails(payoutBatch([
        [payoutId(RUN1), payout(RUN1)],
        ['r5-ex-extra', payout(RUN1)],
      ], RUN1));
      // Пять расходов переводом (ящик не ограничивает) — тоже.
      await assertFails(payoutBatch(
        [1, 2, 3, 4, 5].map((n) => [`r5-ex-tr-${n}`, payout(RUN1, { method: 'transfer' })]),
        RUN1));
      assert.deepEqual(await expensesOf(RUN1), []);
    });

    it('расход выплаты с чужим id — отказ', async () => {
      // Произвольный id, id ДРУГОГО начисления и id без суффикса.
      await assertFails(payoutBatch([['r5-ex-random', payout(RUN1)]], RUN1));
      await assertFails(payoutBatch([[payoutId(RUN2), payout(RUN1)]], RUN1));
      await assertFails(payoutBatch([[RUN1, payout(RUN1)]], RUN1));
    });

    it('зеркало: один расход с id начисления — да; повтор того же id — отказ', async () => {
      await assertSucceeds(payoutBatch([[payoutId(RUN1), payout(RUN1)]], RUN1));
      // Повтор после сбоя связи или со второго устройства — тот же id: это
      // правка существующего расхода, а начисление уже отмечено.
      await assertFails(payoutBatch([[payoutId(RUN1), payout(RUN1)]], RUN1));
      assert.deepEqual(await expensesOf(RUN1), [payoutId(RUN1)]);
    });

    it('тот же id дважды в одном пакете — один документ, одна сумма', async () => {
      // Детерминированный id и есть защита: две записи одного id в пакете
      // — один документ (вторая перезаписывает первую), из кассы уходит
      // одна сумма начисления, а не две.
      await assertSucceeds(payoutBatch([
        [payoutId(RUN2), payout(RUN2)],
        [payoutId(RUN2), payout(RUN2, { method: 'transfer' })],
      ], RUN2));
      assert.deepEqual(await expensesOf(RUN2), [payoutId(RUN2)]);
    });

    it('обычный расход по-прежнему с обычным id (не на «__payout»)', async () => {
      // Детерминированный id требуется только у выплаты по начислению.
      await assertSucceeds(setDoc(doc(ctx('r5Cashier'), 'cash_expenses', 'r5-ex-plain'), {
        clinic_id: R5, amount: 300, category: 'Хозтовары', method: 'cash',
        day: dayKey(), created_by: 'r5Cashier', created_at: serverTimestamp(),
        ...r5InShift,
      }));
    });
  });

  // RV-3. РАНЬШЕ день открываемой смены проверялся окном isCurrentDay —
  // [сегодня − 3; сегодня + 1] суток UTC. Кассир 1–3 числа открывал смену
  // днём 29-го прошлого месяца, и через неё платежи, расходы и изъятия шли
  // днём уже сданного месяца (день документа держится от дня смены). Клиент
  // открывает смену только при связи и всегда днём устройства, поэтому
  // окно сужено до «местное сегодня или вчера» (Бишкек, UTC+6). «Вчера» —
  // это компьютер с поясом UTC: с 00:00 до 06:00 по Бишкеку его дата ещё
  // вчерашняя.
  describe('Смена открывается только местным днём: сегодня или вчера (RV-3)', () => {
    const reg = (code) => `${R5}__${code}`;
    const openBatch = (sid, regId, day) => {
      const db = ctx('r5Cashier');
      const b = writeBatch(db);
      b.set(doc(db, 'cash_shifts', sid), {
        clinic_id: R5, register_id: regId, day, opening_amount: 0,
        status: 'open', opened_by: 'r5Cashier', opened_at: serverTimestamp(),
      });
      b.update(doc(db, 'cash_registers', regId), {
        open_shift_id: sid, updated_at: serverTimestamp(), updated_by: 'r5Cashier',
      });
      return b.commit();
    };

    before(async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        const db = c.firestore();
        for (const code of ['dm3', 'dm2', 'd0', 'dm1', 'dp1']) {
          await setDoc(doc(db, 'cash_registers', reg(code)), {
            clinic_id: R5, name: `Касса ${code}`, open_shift_id: null,
            last_counted: null, last_closed_shift_id: null,
          });
        }
      });
    });

    it('смена днём −3 и −2 по Бишкеку — отказ', async () => {
      await assertFails(openBatch('r5-sh-m3', reg('dm3'), bishkekDayKey(-3)));
      await assertFails(openBatch('r5-sh-m2', reg('dm2'), bishkekDayKey(-2)));
      // Зеркало на той же кассе: сегодня — да. Отказ выше — из-за дня.
      await assertSucceeds(openBatch('r5-sh-m2-ok', reg('dm2'), bishkekDayKey()));
    });

    it('сегодня по Бишкеку — да', async () => {
      await assertSucceeds(openBatch('r5-sh-0', reg('d0'), bishkekDayKey()));
    });

    it('вчера по Бишкеку — да (компьютер с поясом UTC после полуночи)', async () => {
      await assertSucceeds(openBatch('r5-sh-m1', reg('dm1'), bishkekDayKey(-1)));
    });

    it('завтра по Бишкеку — отказ; день не датой — отказ', async () => {
      await assertFails(openBatch('r5-sh-p1', reg('dp1'), bishkekDayKey(1)));
      await assertFails(openBatch('r5-sh-bad', reg('dp1'), '2026-13-45'));
      await assertFails(openBatch('r5-sh-null', reg('dp1'), null));
      await assertSucceeds(openBatch('r5-sh-p1-ok', reg('dp1'), bishkekDayKey()));
    });

    it('деньги днём −3 через смену не провести: открыть её нельзя', async () => {
      // Сценарий находки целиком: смену «задним днём» не открыть, а в
      // открытую сегодня смену документ днём −3 не идёт.
      await assertFails(openBatch('r5-sh-m3b', reg('dm3'), dayKey(-3)));
      await assertFails(setDoc(doc(ctx('r5Cashier'), 'payments', 'r5-pay-m3'), {
        clinic_id: R5, patient_name: 'Пациент', items: [], total: 700,
        method: 'cash', status: 'paid', day: dayKey(-3), created_by: 'r5Cashier',
        created_at: serverTimestamp(), ...r5InShift,
      }));
    });
  });

  // Исполнитель начисления — сотрудник ЭТОЙ клиники. РАНЬШЕ performer_id
  // был любой строкой: id начисления уникален только по паре «исполнитель +
  // период», и начисление на вымышленного исполнителя проходило.
  describe('Начисление — только на сотрудника своей клиники', () => {
    const FROM = '2026-05-01';
    const TO = '2026-05-31';
    const runId = (p) => `${R5}__${p}__${FROM}_${TO}`;
    const run = (performer, over = {}) => ({
      clinic_id: R5, performer_id: performer, performer_name: performer,
      from_iso: FROM, to_iso: TO, revenue: 50000, percent: 20, amount: 10000,
      created_by: 'r5Acc', created_at: serverTimestamp(), ...over,
    });
    const create = (performer) =>
      setDoc(doc(ctx('r5Acc'), 'payroll_runs', runId(performer)), run(performer));

    it('исполнитель из чужой клиники или несуществующий — отказ', async () => {
      await assertFails(create('cashierA'));
      await assertFails(create('r5-ghost'));
    });

    it('зеркало: сотрудник своей клиники — да, уволенный — тоже', async () => {
      await assertSucceeds(create('r5Doc'));
      await assertSucceeds(create('r5Fired'));
    });
  });

  // Волна 6, X6. Захват id выплаты. Id расхода выплаты предсказуем:
  // «<клиника>__<исполнитель>__<с>_<по>__payout» (payoutExpenseId). РАНЬШЕ
  // ветка ОБЫЧНОГО расхода принимала любой id, и любой держатель
  // payments.create (кассир) мог провести обычный расход с id будущей
  // выплаты. После этого законная выплата по начислению отклонялась
  // НАВСЕГДА: set по занятому id — это правка, правка расхода — только
  // сторно, а другого id правило выплаты не допускает. Проверяющий волны 5
  // подтвердил это на эмуляторе: захват прошёл, выплата — PERMISSION_DENIED.
  describe('Обычный расход не занимает id выплаты (X6)', () => {
    const RUN3 = `${R5}__r5Doc__2026-07-01_2026-07-31`;
    const plain = (over = {}) => ({
      clinic_id: R5, amount: 300, category: 'Хозтовары', method: 'cash',
      day: dayKey(), created_by: 'r5Cashier', created_at: serverTimestamp(),
      ...r5InShift, ...over,
    });
    const plainAs = (id, over) =>
      setDoc(doc(ctx('r5Cashier'), 'cash_expenses', id), plain(over));
    // Законная выплата: расход с id начисления + отметка «выплачено»
    // одним пакетом, как пишет PayrollRepository._payOut.
    const payout = (runId) => {
      const db = ctx('r5Acc');
      const b = writeBatch(db);
      b.set(doc(db, 'cash_expenses', payoutId(runId)), {
        clinic_id: R5, amount: 10000, category: 'Зарплата (процент)',
        method: 'cash', day: dayKey(), payroll_run_id: runId,
        created_by: 'r5Acc', created_at: serverTimestamp(), ...r5InShift,
      });
      b.update(doc(db, 'payroll_runs', runId), {
        paid_at: serverTimestamp(), paid_by: 'r5Acc',
      });
      return b.commit();
    };
    // Документ в обход правил (withSecurityRulesDisabled не возвращает
    // значение колбэка, поэтому — через переменную).
    const expenseData = async (id) => {
      let d;
      await testEnv.withSecurityRulesDisabled(async (c) => {
        d = (await getDoc(doc(c.firestore(), 'cash_expenses', id))).data();
      });
      return d;
    };

    before(async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await setDoc(doc(c.firestore(), 'payroll_runs', RUN3), {
          clinic_id: R5, performer_id: 'r5Doc', performer_name: 'r5Doc',
          from_iso: '2026-07-01', to_iso: '2026-07-31', revenue: 50000,
          percent: 20, amount: 10000, created_by: 'r5Acc',
        });
      });
    });

    it('обычный расход с id «<начисление>__payout» — отказ', async () => {
      await assertFails(plainAs(payoutId(RUN3)));
      // Любой id с этим окончанием — не только id существующего начисления:
      // начисление могут завести и после захвата.
      await assertFails(plainAs(`${R5}__r5Lab__2026-07-01_2026-07-31__payout`));
      await assertFails(plainAs('r5-anything__payout'));
      // Статья выплаты без ссылки на начисление — это не ветка выплаты, и
      // занять её id обычным расходом тоже нельзя.
      await assertFails(plainAs(payoutId(RUN3), { category: 'Зарплата (процент)' }));
      assert.equal(await expenseData(payoutId(RUN3)), undefined);
    });

    it('зеркало: тот же расход с обычным id — да', async () => {
      // Тот же кассир, те же поля: отказ выше — именно из-за id.
      await assertSucceeds(plainAs('r5-x6-plain'));
      // «__payout» не в конце — это не id выплаты.
      await assertSucceeds(plainAs('r5-x6__payout-note'));
    });

    it('законная выплата по начислению после попытки захвата — да', async () => {
      // Сценарий находки целиком: захват не прошёл — выплата проходит, и
      // расход под id выплаты — именно выплата, а не чужой расход.
      await assertFails(plainAs(payoutId(RUN3)));
      await assertSucceeds(payout(RUN3));
      const d = await expenseData(payoutId(RUN3));
      assert.equal(d.payroll_run_id, RUN3);
      assert.equal(d.category, 'Зарплата (процент)');
      assert.equal(d.created_by, 'r5Acc');
    });
  });
});

// Пределы правил на путях волны 5: документ клиники старой схемы (самый
// дорогой). Открытие смены теперь сверяет день по поясу клиники
// (shiftOpenDayOk), начисление — профиль исполнителя (ещё одно чтение).
describe('Пределы правил: открытие смены и начисление (волна 5)', () => {
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'cash_registers', 'gt-v1paid__r5'), {
        clinic_id: 'gt-v1paid', name: 'Касса Р5', open_shift_id: null,
        last_counted: 500, last_closed_shift_id: 'gt-v1paid-r5-prev',
      });
    });
  });

  it('открытие смены вчерашним днём с причиной расхождения пакетом с замком', async () => {
    // Самая длинная ветка shiftTakesLock: остаток не равен пересчёту, и
    // правило дочитывает причину.
    const db = ctx('gt_rec_v1paid');
    const b = writeBatch(db);
    b.set(doc(db, 'cash_shifts', 'gt-v1paid-r5-open'), {
      clinic_id: 'gt-v1paid', register_id: 'gt-v1paid__r5',
      day: bishkekDayKey(-1), opening_amount: 450,
      opening_reason: 'Размен выдан утром, 50 сом в сейфе', status: 'open',
      opened_by: 'gt_rec_v1paid', opened_at: serverTimestamp(),
    });
    b.update(doc(db, 'cash_registers', 'gt-v1paid__r5'), {
      open_shift_id: 'gt-v1paid-r5-open', updated_at: serverTimestamp(),
      updated_by: 'gt_rec_v1paid',
    });
    await assertSucceeds(b.commit());
  });

  it('начисление процента сотруднику своей клиники', async () => {
    await assertSucceeds(setDoc(doc(ctx('gt_dir_v1paid'), 'payroll_runs',
      'gt-v1paid__gt_rec_v1paid__2026-04-01_2026-04-30'), {
      clinic_id: 'gt-v1paid', performer_id: 'gt_rec_v1paid',
      performer_name: 'Ресепшен', from_iso: '2026-04-01', to_iso: '2026-04-30',
      revenue: 50000, percent: 10, amount: 5000, created_by: 'gt_dir_v1paid',
      created_at: serverTimestamp(),
    }));
  });

  // Волна 6, X6: ветка обычного расхода стала на одно условие длиннее
  // (id не оканчивается на «__payout»). Обычный расход раньше в пределах не
  // мерился вовсе — только выплата. День −1 в смене, открытой сегодня, —
  // самый длинный вариант сверки дня со сменой.
  it('обычный расход кассы в смене днём −1 (клиника старой схемы)', async () => {
    await assertSucceeds(setDoc(doc(ctx('gt_rec_v1paid'), 'cash_expenses',
      'x6-gt-exp-shift'), {
      clinic_id: 'gt-v1paid', amount: 300, category: 'Хозтовары',
      description: 'Бумага для принтера', method: 'card', day: dayKey(-1),
      created_by: 'gt_rec_v1paid', created_at: serverTimestamp(),
      ...gtInShift('gt-v1paid'),
    }));
  });

  it('обычный расход исключением «без смены» (клиника старой схемы)', async () => {
    await assertSucceeds(setDoc(doc(ctx('gt_adm_v1paid'), 'cash_expenses',
      'x6-gt-exp-override'), {
      clinic_id: 'gt-v1paid', amount: 300, category: 'Хозтовары',
      method: 'cash', day: dayKey(-3), created_by: 'gt_adm_v1paid',
      created_at: serverTimestamp(), register_id: gtReg('gt-v1paid'),
      override_reason: 'Касса закрыта, срочная покупка расходников',
    }));
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Модуль «ККМ» (kkm, K7). У клиники нет кассового аппарата — ККМ нигде: ни
// фискальных смен, ни замка, ни номера чека у платежа и возврата. Раньше всё
// это было частью «Кассы», и клиника без аппарата получала ККМ вместе с
// кассой. Каждый отказ здесь — с зеркалом: тот же пакет у клиники с модулем
// проходит, то есть отказ — из-за модуля, а не из-за фикстуры.
//
// Своя четвёрка клиник: чужие блоки файла не трогают их кассы и замки.
// ─────────────────────────────────────────────────────────────────────────────
describe('Модуль «ККМ»: без аппарата ККМ закрыта, с аппаратом — как раньше', () => {
  // Полный состав схемы 2 без «ККМ» — так выглядит клиника «Цадмир» в проде.
  const KOFF = 'k7-nokkm';
  // Тот же состав плюс «ККМ».
  const KON = 'k7-kkm';
  // «ККМ» выбрана, а «Касса» выключена: зависимость.
  const KNOCASH = 'k7-kkm-nocash';
  const K7_CLINICS = {
    [KOFF]: { name: 'Без ККМ', modules_v: 2, modules: ALL_MODULES },
    [KON]: { name: 'С ККМ', modules_v: 2, modules: [...ALL_MODULES, 'kkm'] },
    [KNOCASH]: {
      name: 'ККМ без кассы',
      modules_v: 2,
      modules: [...ALL_MODULES.filter((m) => m !== 'payments'), 'kkm'],
    },
  };
  // Роли — ровно role_catalog.dart (ROLE_* выше).
  const cashier = (c) => `k7_cash_${c}`;
  const accountant = (c) => `k7_acc_${c}`;
  const reg = (c) => `${c}__main`;
  const reg2 = (c) => `${c}__k2`;
  const sh = (c) => `${c}-sh`;
  const inShift = (c) => ({ register_id: reg(c), shift_id: sh(c) });

  const pay = (c, over = {}) => ({
    clinic_id: c, patient_name: 'Иванов',
    items: [{ service: 'ОАК', price: 350, qty: 1 }], total: 350,
    method: 'cash', cash_amount: 350, card_amount: 0, transfer_amount: 0,
    status: 'paid', day: dayKey(), created_by: cashier(c),
    created_at: new Date(), ...inShift(c), ...over,
  });
  const lock = (uid, c, sid) => ({
    clinic_id: c, open_kkm_shift_id: sid,
    updated_by: uid, updated_at: serverTimestamp(),
  });
  // Открытие — пакетом с замком основной кассы (её замок свободен).
  const openKkm = (uid, c, id) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.set(doc(db, 'kkm_shifts', id), {
      clinic_id: c, register_id: reg(c), status: 'open',
      opened_by: uid, opened_at: serverTimestamp(),
    });
    b.set(doc(db, 'kkm_locks', reg(c)), lock(uid, c, id));
    return b.commit();
  };
  // Закрытие смены второй кассы с освобождением её замка.
  const closeKkm = (uid, c) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    b.update(doc(db, 'kkm_shifts', `${c}-k2-open`), {
      status: 'closed', closed_by: uid, closed_at: serverTimestamp(),
      z_number: 'Z-1', z_totals: { cash: 350, card: 0, refunds: 0 },
    });
    b.set(doc(db, 'kkm_locks', reg2(c)), lock(uid, c, null));
    return b.commit();
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx0) => {
      const db = ctx0.firestore();
      for (const [c, data] of Object.entries(K7_CLINICS)) {
        await setDoc(doc(db, 'clinics', c), data);
        await setDoc(doc(db, 'staff', cashier(c)), {
          clinic_id: c, role: 'Кассир', permissions: ROLE_CASHIER,
        });
        await setDoc(doc(db, 'staff', accountant(c)), {
          clinic_id: c, role: 'Главный бухгалтер', permissions: ROLE_ACCOUNTANT,
        });
        await setDoc(doc(db, 'cash_shifts', sh(c)), {
          clinic_id: c, register_id: reg(c), day: dayKey(), opening_amount: 0,
          status: 'open', opened_by: cashier(c),
        });
        await setDoc(doc(db, 'cash_registers', reg(c)), {
          clinic_id: c, name: 'Основная касса', open_shift_id: sh(c),
          last_counted: null, last_closed_shift_id: null,
        });
        // Вторая касса с открытой фискальной сменой под замком — для
        // чтения и закрытия; замок основной кассы свободен — для открытия.
        await setDoc(doc(db, 'cash_registers', reg2(c)), {
          clinic_id: c, name: 'Касса 2', open_shift_id: null,
        });
        await setDoc(doc(db, 'kkm_shifts', `${c}-k2-open`), {
          clinic_id: c, register_id: reg2(c), status: 'open',
          opened_by: cashier(c), opened_at: new Date(Date.now() - 3600e3),
        });
        await setDoc(doc(db, 'kkm_locks', reg2(c)), {
          clinic_id: c, open_kkm_shift_id: `${c}-k2-open`,
          updated_by: cashier(c), updated_at: new Date(Date.now() - 3600e3),
        });
        // Платежи и возврат без номера чека; возвращённый — для чека
        // возврата; ещё один — для обычного возврата без ККМ.
        await setDoc(doc(db, 'payments', `${c}-pay`), pay(c));
        await setDoc(doc(db, 'payments', `${c}-pay-back`), pay(c, {
          status: 'refunded', refunded_amount: 350, refund_day: dayKey(),
        }));
        await setDoc(doc(db, 'payments', `${c}-pay-refund`), pay(c));
        await setDoc(doc(db, 'payment_refunds', `${c}-rf`), {
          clinic_id: c, payment_id: `${c}-pay-back`, amount: 350,
          cash_amount: 350, card_amount: 0, transfer_amount: 0,
          reason: 'ошибочно проведён', refund_day: dayKey(),
          created_by: cashier(c), ...inShift(c),
        });
        // Смена отдельной кассы — для закрытия со снимком.
        await setDoc(doc(db, 'cash_shifts', `${c}-close`), {
          clinic_id: c, register_id: `${c}__close`, day: dayKey(),
          opening_amount: 500, status: 'open', opened_by: cashier(c),
        });
        await setDoc(doc(db, 'cash_registers', `${c}__close`), {
          clinic_id: c, name: 'Касса закрытия', open_shift_id: `${c}-close`,
          last_counted: 500, last_closed_shift_id: 'x',
        });
      }
    });
  });

  it('фискальную смену не открыть без модуля; с модулем — открывается', async () => {
    await assertFails(openKkm(cashier(KOFF), KOFF, 'k7-open-off'));
    await assertSucceeds(openKkm(cashier(KON), KON, 'k7-open-on'));
  });

  it('фискальные смены и замок не читаются без модуля', async () => {
    await assertFails(getDoc(doc(ctx(cashier(KOFF)), 'kkm_shifts', `${KOFF}-k2-open`)));
    await assertFails(getDoc(doc(ctx(accountant(KOFF)), 'kkm_locks', reg2(KOFF))));
    await assertFails(getDocs(query(collection(ctx(cashier(KOFF)), 'kkm_shifts'),
      where('clinic_id', '==', KOFF))));
    // Несуществующий замок своей кассы — «нет» с модулем, отказ без него.
    await assertFails(getDoc(doc(ctx(cashier(KOFF)), 'kkm_locks', `${KOFF}__none`)));
    await assertSucceeds(getDoc(doc(ctx(cashier(KON)), 'kkm_shifts', `${KON}-k2-open`)));
    await assertSucceeds(getDoc(doc(ctx(accountant(KON)), 'kkm_locks', reg2(KON))));
    await assertSucceeds(getDocs(query(collection(ctx(cashier(KON)), 'kkm_shifts'),
      where('clinic_id', '==', KON))));
    const none = await assertSucceeds(
      getDoc(doc(ctx(cashier(KON)), 'kkm_locks', `${KON}__none`)));
    assert.equal(none.exists(), false);
  });

  it('фискальную смену не закрыть без модуля; с модулем — закрывается', async () => {
    await assertFails(closeKkm(cashier(KOFF), KOFF));
    await assertSucceeds(closeKkm(cashier(KON), KON));
  });

  it('номер чека ККМ к платежу — только с модулем', async () => {
    const attach = (c, uid) => updateDoc(doc(ctx(uid), 'payments', `${c}-pay`), {
      fiscal_number: 'ККМ-7', fiscal_attached_by: uid,
      fiscal_attached_at: serverTimestamp(),
    });
    // И кассир, и ведущий ККМ (бухгалтер без права кассы).
    await assertFails(attach(KOFF, cashier(KOFF)));
    await assertFails(attach(KOFF, accountant(KOFF)));
    await assertSucceeds(attach(KON, accountant(KON)));
  });

  it('номер чека возврата у платежа — только с модулем', async () => {
    const attach = (c) => updateDoc(doc(ctx(cashier(c)), 'payments', `${c}-pay-back`), {
      fiscal_refund_number: 'ККМ-В-7', fiscal_attached_by: cashier(c),
    });
    await assertFails(attach(KOFF));
    await assertSucceeds(attach(KON));
  });

  it('номер чека к документу возврата — только с модулем', async () => {
    const attach = (c) => updateDoc(doc(ctx(accountant(c)), 'payment_refunds', `${c}-rf`), {
      fiscal_number: 'В-7', fiscal_attached_by: accountant(c),
      fiscal_attached_at: serverTimestamp(),
    });
    await assertFails(attach(KOFF));
    await assertSucceeds(attach(KON));
  });

  it('«ККМ» без «Кассы» не работает (зависимость модулей)', async () => {
    // Зеркало — KON: тот же пакет, тот же состав, но с «Кассой».
    await assertFails(openKkm(cashier(KNOCASH), KNOCASH, 'k7-open-nocash'));
    await assertFails(getDoc(doc(ctx(cashier(KNOCASH)), 'kkm_shifts', `${KNOCASH}-k2-open`)));
  });

  it('без модуля касса работает: оплата, возврат, закрытие смены', async () => {
    // Оплата без номера чека — главное, ради чего модуль выключают.
    await assertSucceeds(setDoc(doc(ctx(cashier(KOFF)), 'payments', 'k7-new-pay'), {
      ...pay(KOFF), created_at: serverTimestamp(),
    }));
    // Возврат новой схемы (документ + правка платежа) — модуль «ККМ» на
    // этом пути не проверяется вовсе.
    const refundId = 'k7-refund-off';
    await assertSucceeds(refundBatch(cashier(KOFF), `${KOFF}-pay-refund`, refundId, {
      clinic_id: KOFF, payment_id: `${KOFF}-pay-refund`, amount: 100,
      cash_amount: 100, card_amount: 0, transfer_amount: 0,
      reason: 'часть услуги не оказана', refund_day: dayKey(),
      created_by: cashier(KOFF), created_at: serverTimestamp(), ...inShift(KOFF),
    }, {
      refunded_amount: 100, last_refund_id: refundId,
      refunded_by: cashier(KOFF), refunded_at: serverTimestamp(),
    }));
  });

  it('снимок смены без ключа fiscal принимается — и с ним тоже', async () => {
    // Клиника без «ККМ» пишет снимок без «чеков без номера» («не
    // применяется», а не 0); с модулем — с ними, как раньше.
    const close = (c, withFiscal) => {
      const nums = { opening: 500, counted: 500, expected: 500 };
      const { fiscal, ...noFiscal } = shiftReport(nums);
      assert.ok(fiscal);
      const db = ctx(cashier(c));
      const b = writeBatch(db);
      b.update(doc(db, 'cash_shifts', `${c}-close`), closeShiftPatch(cashier(c), nums, {
        report: withFiscal ? shiftReport(nums) : noFiscal,
      }));
      b.update(doc(db, 'cash_registers', `${c}__close`), {
        open_shift_id: null, last_counted: 500, last_closed_shift_id: `${c}-close`,
        updated_by: cashier(c), updated_at: serverTimestamp(),
      });
      return b.commit();
    };
    await assertSucceeds(close(KOFF, false));
    await assertSucceeds(close(KON, true));
  });
});

// ── Волна 8: направления клиники, фиксированная цена услуги, оплата в
// Регистратуре ─────────────────────────────────────────────────────────────
//
// Направления были тремя константами в коде — клиника не могла убрать
// «Анализы» и завести «Вакцинацию». Теперь это справочник клиники
// `referral_kinds`, который ведёт держатель services.manage. Тесты — обе
// стороны: кто должен писать — пишет, кто не должен — нет, чтение есть у
// всех сотрудников своей клиники (врач, регистратор), у чужой — нет.
describe('Волна 8: направления, цена услуги, оплата в Регистратуре', () => {
  const R8A = 'r8-a';
  const R8B = 'r8-b';
  // Роли — ровно role_catalog.dart (ROLE_* выше). services.manage — только у
  // Ресепшена и супер-админа.
  const R8_STAFF = {
    r8_super: { clinic_id: R8A, role: 'Супер-админ', is_superuser: true, permissions: [] },
    r8_reception: { clinic_id: R8A, role: 'Ресепшен', permissions: ROLE_RECEPTION },
    r8_cashier: { clinic_id: R8A, role: 'Кассир', permissions: ROLE_CASHIER },
    r8_doctor: { clinic_id: R8A, role: 'Врач', permissions: ROLE_DOCTOR },
    r8_director: { clinic_id: R8A, role: 'Директор', permissions: ROLE_DIRECTOR },
    r8_admin: { clinic_id: R8A, role: 'Администратор', permissions: ROLE_ADMINISTRATOR },
    r8_registrar: { clinic_id: R8A, role: 'Регистратор', permissions: ROLE_REGISTRAR },
    r8_superB: { clinic_id: R8B, role: 'Супер-админ', is_superuser: true, permissions: [] },
    r8_receptionB: { clinic_id: R8B, role: 'Ресепшен', permissions: ROLE_RECEPTION },
    // Владелец платформы с домашней клиникой r8-a.
    r8_platform: {
      clinic_id: R8A, role: 'Владелец платформы',
      is_superuser: true, is_platform_admin: true, permissions: [],
    },
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const [uid, data] of Object.entries(R8_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      for (const cl of [R8A, R8B]) {
        await setDoc(doc(db, 'clinics', cl), {
          name: `Клиника ${cl}`, modules_v: 2, modules: ALL_MODULES,
        });
      }
      // Сохранённое направление клиники A — для чтения, правки и удаления.
      await setDoc(doc(db, 'referral_kinds', `${R8A}__fibroscan`), {
        clinic_id: R8A, key: 'fibroscan', name: 'Фиброскан', active: true,
        order: 0, target_module: 'fibroscan', created_by: 'r8_super',
      });
      await setDoc(doc(db, 'referral_kinds', `${R8B}__custom`), {
        clinic_id: R8B, key: 'custom', name: 'Свои услуги', active: true,
        order: 5, created_by: 'r8_superB',
      });
      // Старая услуга с битой ценой (вписана руками в консоли).
      await setDoc(doc(db, 'services', 'r8-svc-legacy'), {
        clinic_id: R8A, name: 'Старая услуга', price: 0, active: true,
      });
      await setDoc(doc(db, 'services', 'r8-svc-ok'), {
        clinic_id: R8A, name: 'Прививка', price: 900, active: true,
        referral: 'vaccination',
      });
    });
  });

  /** Новое направление так, как его пишет ReferralKindsRepository. */
  const kind = (uid, clinic, key, over = {}) => ({
    clinic_id: clinic, key, name: 'Вакцинация', active: true, order: 1,
    created_by: uid, created_at: serverTimestamp(), ...over,
  });
  const putKind = (uid, clinic, key, over = {}, id = `${clinic}__${key}`) =>
    setDoc(doc(ctx(uid), 'referral_kinds', id), kind(uid, clinic, key, over));

  describe('Справочник направлений: кто пишет', () => {
    it('супер-админ и Ресепшен клиники создают направление', async () => {
      await assertSucceeds(putKind('r8_super', R8A, 'vaccination'));
      await assertSucceeds(putKind('r8_reception', R8A, 'test', { name: 'Тест', order: 2 }));
      // С разделом — фиброскан.
      await assertSucceeds(putKind('r8_reception', R8A, 'fibro2', {
        name: 'Эластометрия', target_module: 'fibroscan',
      }));
      // Без раздела явным null — тоже можно.
      await assertSucceeds(putKind('r8_reception', R8A, 'medication', {
        name: 'Лекарство', target_module: null,
      }));
    });

    it('Кассир, Врач, Директор, Администратор, Регистратор — отказ', async () => {
      for (const uid of ['r8_cashier', 'r8_doctor', 'r8_director', 'r8_admin', 'r8_registrar']) {
        await assertFails(putKind(uid, R8A, `deny-${uid.replace('r8_', '')}`));
      }
      // Зеркало: тот же документ Ресепшен пишет — отказ выше именно из-за
      // права, а не из-за формы документа.
      await assertSucceeds(putKind('r8_reception', R8A, 'deny-mirror'));
    });

    it('супер-админ ЧУЖОЙ клиники — отказ (A→B и B→A)', async () => {
      await assertFails(putKind('r8_superB', R8A, 'from-b'));
      await assertFails(putKind('r8_super', R8B, 'from-a'));
      // Зеркало: в своей клинике оба пишут.
      await assertSucceeds(putKind('r8_superB', R8B, 'own-b'));
      await assertSucceeds(putKind('r8_super', R8A, 'own-a'));
    });

    it('владелец платформы пишет только в домашнюю клинику', async () => {
      await assertSucceeds(putKind('r8_platform', R8A, 'plat-home'));
      await assertFails(putKind('r8_platform', R8B, 'plat-away'));
    });
  });

  describe('Справочник направлений: поля', () => {
    const bad = [
      ['ключ с заглавной', 'Vacc', {}],
      ['ключ с пробелом', 'va cc', {}],
      ['ключ кириллицей', 'вакцина', {}],
      ['ключ длиннее 40', 'k'.repeat(41), {}],
      ['пустое имя', 'b-empty', { name: '   ' }],
      ['имя длиннее 80', 'b-long', { name: 'Я'.repeat(81) }],
      // Предел — по сырой строке: 80 букв, обложенные пробелами, раньше
      // проходили (длина мерилась после trim()).
      ['80 букв, обложенные пробелами', 'b-pad', { name: `${' '.repeat(500)}${'Я'.repeat(80)}` }],
      ['имя не строка', 'b-num', { name: 42 }],
      ['active строкой', 'b-act', { active: 'yes' }],
      ['order отрицательный', 'b-ord', { order: -1 }],
      ['order дробный', 'b-frac', { order: 1.5 }],
      ['order строкой', 'b-ords', { order: '1' }],
      ['раздел без экрана приёма', 'b-mod', { target_module: 'payments' }],
      ['лишнее поле (цена)', 'b-extra', { price: 500 }],
      ['автор — другой сотрудник', 'b-author', { created_by: 'r8_cashier' }],
      ['время создания — не серверное', 'b-time', { created_at: new Date(2020, 0, 1) }],
    ];
    for (const [title, key, over] of bad) {
      it(`${title} — отказ`, async () => {
        await assertFails(putKind('r8_reception', R8A, key, over));
      });
    }

    it('имя ровно 80 знаков — можно (зеркало предела)', async () => {
      await assertSucceeds(putKind('r8_reception', R8A, 'b-80', { name: 'Я'.repeat(80) }));
    });

    it('id не равен clinic__key — отказ', async () => {
      await assertFails(putKind('r8_reception', R8A, 'idkey', {}, `${R8A}__other`));
      await assertFails(putKind('r8_reception', R8A, 'idkey', {}, 'idkey'));
      // Зеркало: правильный id.
      await assertSucceeds(putKind('r8_reception', R8A, 'idkey'));
    });

    it('без ключа или без порядка — отказ', async () => {
      const db = ctx('r8_reception');
      const { order, ...noOrder } = kind('r8_reception', R8A, 'noorder');
      assert.equal(order, 1);
      await assertFails(setDoc(doc(db, 'referral_kinds', `${R8A}__noorder`), noOrder));
      const { key, ...noKey } = kind('r8_reception', R8A, 'nokey');
      assert.equal(key, 'nokey');
      await assertFails(setDoc(doc(db, 'referral_kinds', `${R8A}__nokey`), noKey));
    });
  });

  describe('Справочник направлений: правка, удаление, чтение', () => {
    const edit = (uid, patch, id = `${R8A}__fibroscan`) =>
      updateDoc(doc(ctx(uid), 'referral_kinds', id), {
        ...patch, updated_by: uid, updated_at: serverTimestamp(),
      });

    it('переименование, порядок, скрытие — Ресепшен и супер-админ', async () => {
      await assertSucceeds(edit('r8_reception', { name: 'Фиброскан печени' }));
      await assertSucceeds(edit('r8_super', { order: 3 }));
      await assertSucceeds(edit('r8_reception', { active: false }));
      await assertSucceeds(edit('r8_reception', { active: true }));
      await assertSucceeds(edit('r8_reception', { target_module: 'analyses' }));
    });

    it('правку подписывают своим uid и временем сервера', async () => {
      const ref = doc(ctx('r8_reception'), 'referral_kinds', `${R8A}__fibroscan`);
      // Чужой uid, без подписи, старая дата — отказ.
      await assertFails(updateDoc(ref, {
        name: 'Подпись чужая', updated_by: 'r8_cashier', updated_at: serverTimestamp(),
      }));
      // Без подписи: в документе осталась бы подпись ПРЕДЫДУЩЕЙ правки —
      // здесь супер-админа, то есть правка Ресепшена записалась бы на него.
      await assertSucceeds(updateDoc(doc(ctx('r8_super'), 'referral_kinds', `${R8A}__fibroscan`), {
        order: 0, updated_by: 'r8_super', updated_at: serverTimestamp(),
      }));
      await assertFails(updateDoc(ref, { name: 'Без подписи', updated_at: serverTimestamp() }));
      await assertFails(updateDoc(ref, {
        name: 'Старая дата', updated_by: 'r8_reception', updated_at: new Date(2020, 0, 1),
      }));
      // Зеркало: своя подпись и время сервера.
      await assertSucceeds(updateDoc(ref, {
        name: 'Фиброскан', updated_by: 'r8_reception', updated_at: serverTimestamp(),
      }));
    });

    it('ключ, клиника и автор создания неизменны', async () => {
      await assertFails(edit('r8_reception', { key: 'fibro' }));
      await assertFails(edit('r8_reception', { clinic_id: R8B }));
      await assertFails(edit('r8_reception', { created_by: 'r8_reception' }));
    });

    it('правка с битым полем — отказ', async () => {
      await assertFails(edit('r8_reception', { name: '' }));
      await assertFails(edit('r8_reception', { order: -2 }));
      await assertFails(edit('r8_reception', { active: 'нет' }));
      await assertFails(edit('r8_reception', { target_module: 'kkm' }));
      await assertFails(edit('r8_reception', { note: 'лишнее' }));
    });

    it('без права или из чужой клиники — отказ', async () => {
      for (const uid of ['r8_cashier', 'r8_doctor', 'r8_director', 'r8_admin', 'r8_registrar']) {
        await assertFails(edit(uid, { name: 'Чужая правка' }));
      }
      await assertFails(edit('r8_superB', { name: 'Чужая правка' }));
      await assertFails(edit('r8_platform', { name: 'Чужая правка' }, `${R8B}__custom`));
      // Зеркало: тот же патч от Ресепшена своей клиники.
      await assertSucceeds(edit('r8_reception', { name: 'Фиброскан' }));
    });

    it('удаления нет — даже у супер-админа и владельца платформы', async () => {
      await assertFails(deleteDoc(doc(ctx('r8_super'), 'referral_kinds', `${R8A}__fibroscan`)));
      await assertFails(deleteDoc(doc(ctx('r8_platform'), 'referral_kinds', `${R8A}__fibroscan`)));
      await assertFails(deleteDoc(doc(ctx('r8_reception'), 'referral_kinds', `${R8A}__fibroscan`)));
    });

    it('читают врач и регистратор своей клиники, список — тоже', async () => {
      await assertSucceeds(getDoc(doc(ctx('r8_doctor'), 'referral_kinds', `${R8A}__fibroscan`)));
      await assertSucceeds(getDoc(doc(ctx('r8_registrar'), 'referral_kinds', `${R8A}__fibroscan`)));
      await assertSucceeds(getDocs(query(
        collection(ctx('r8_registrar'), 'referral_kinds'), where('clinic_id', '==', R8A),
      )));
    });

    it('чужая клиника не читает; владелец платформы читает любую', async () => {
      await assertFails(getDoc(doc(ctx('r8_superB'), 'referral_kinds', `${R8A}__fibroscan`)));
      await assertFails(getDocs(query(
        collection(ctx('r8_receptionB'), 'referral_kinds'), where('clinic_id', '==', R8A),
      )));
      await assertSucceeds(getDoc(doc(ctx('r8_platform'), 'referral_kinds', `${R8B}__custom`)));
    });
  });

  describe('Прайс: цена фиксированная и настоящая', () => {
    const svc = (uid, over = {}) => ({
      clinic_id: R8A, name: 'Вакцина от гепатита B', price: 1200, active: true,
      referral: 'vaccination', created_by: uid, created_at: serverTimestamp(),
      ...over,
    });
    const put = (uid, id, over) => setDoc(doc(ctx(uid), 'services', id), svc(uid, over));

    it('услуга с ценой > 0 создаётся (с направлением и без)', async () => {
      await assertSucceeds(put('r8_reception', 'r8-s1'));
      await assertSucceeds(put('r8_super', 'r8-s2', { referral: null }));
      const noRef = svc('r8_reception');
      delete noRef.referral;
      await assertSucceeds(setDoc(doc(ctx('r8_reception'), 'services', 'r8-s3'), noRef));
    });

    it('цена 0, минус, строкой, без цены, слишком большая — отказ', async () => {
      await assertFails(put('r8_reception', 'r8-b1', { price: 0 }));
      await assertFails(put('r8_reception', 'r8-b2', { price: -100 }));
      await assertFails(put('r8_reception', 'r8-b3', { price: '1200' }));
      await assertFails(put('r8_reception', 'r8-b4', { price: 1000000000 }));
      const noPrice = svc('r8_reception');
      delete noPrice.price;
      await assertFails(setDoc(doc(ctx('r8_reception'), 'services', 'r8-b5'), noPrice));
    });

    it('пустое имя, битое направление, active строкой — отказ', async () => {
      await assertFails(put('r8_reception', 'r8-b6', { name: '  ' }));
      await assertFails(put('r8_reception', 'r8-b7', { referral: 'k'.repeat(41) }));
      await assertFails(put('r8_reception', 'r8-b8', { referral: 7 }));
      await assertFails(put('r8_reception', 'r8-b9', { active: 'да' }));
    });

    it('Кассир прайс не ведёт — даже с верной ценой', async () => {
      await assertFails(put('r8_cashier', 'r8-b10'));
    });

    it('правка: цена > 0 — да, 0 или строкой — нет', async () => {
      const upd = (uid, id, patch) => updateDoc(doc(ctx(uid), 'services', id), {
        ...patch, updated_by: uid, updated_at: serverTimestamp(),
      });
      await assertSucceeds(upd('r8_reception', 'r8-svc-ok', { price: 950, referral: 'vaccination' }));
      await assertFails(upd('r8_reception', 'r8-svc-ok', { price: 0 }));
      await assertFails(upd('r8_reception', 'r8-svc-ok', { price: '950' }));
      await assertFails(upd('r8_reception', 'r8-svc-ok', { name: '' }));
      // Старую услугу с битой ценой можно отключить, не чиня цену…
      await assertSucceeds(upd('r8_reception', 'r8-svc-legacy', { active: false }));
      // …и переименовать (цена не затронута), но записать битую цену
      // заново — нет.
      await assertSucceeds(upd('r8_reception', 'r8-svc-legacy', { name: 'Старая услуга (архив)' }));
      await assertFails(upd('r8_reception', 'r8-svc-legacy', { price: -1 }));
      await assertSucceeds(upd('r8_reception', 'r8-svc-legacy', { price: 400 }));
    });
  });

  describe('Оплата в Регистратуре — настройка владельца платформы', () => {
    const setMode = (uid, clinic, mode) => updateDoc(doc(ctx(uid), 'clinics', clinic), {
      reception_payment: mode, updated_by: uid, updated_at: serverTimestamp(),
    });

    it('владелец платформы ставит «при регистрации» и «через кассу»', async () => {
      await assertSucceeds(setMode('r8_platform', R8B, 'at_registration'));
      await assertSucceeds(setMode('r8_platform', R8B, 'cashier'));
      await assertSucceeds(setMode('r8_platform', R8A, 'at_registration'));
    });

    it('супер-админ клиники сам себе режим не меняет', async () => {
      await assertFails(setMode('r8_super', R8A, 'cashier'));
      await assertFails(setMode('r8_superB', R8B, 'at_registration'));
    });

    it('чужое значение — отказ даже владельцу', async () => {
      await assertFails(setMode('r8_platform', R8B, 'instant'));
      await assertFails(setMode('r8_platform', R8B, true));
      await assertFails(setMode('r8_platform', R8B, ''));
    });

    it('новая клиника с режимом — только из двух значений', async () => {
      const db = ctx('r8_platform');
      await assertFails(setDoc(doc(db, 'clinics', 'r8-new-bad'), {
        name: 'Новая', modules_v: 2, modules: ALL_MODULES, reception_payment: 'cash',
      }));
      await assertSucceeds(setDoc(doc(db, 'clinics', 'r8-new-ok'), {
        name: 'Новая', modules_v: 2, modules: ALL_MODULES,
        reception_payment: 'at_registration',
      }));
    });
  });

  // «Оплата без подтверждений» (reception_auto_pay): правилами не читается и
  // в clinicFieldsOk не проверяется — это решение о том, КАК Регистратура
  // показывает оплату (без окна «Чек», смена открывается сама), а не о
  // праве провести деньги: деньги и смена идут через те же правила, что и
  // вручную, а клиент читает только явное true (мусор = выключено). Граница
  // — кто пишет: только владелец платформы. Правила для поля не менялись;
  // тест — сторож того, что так и осталось.
  describe('Оплата без подтверждений — настройка владельца платформы', () => {
    const setAuto = (uid, clinic, on) => updateDoc(doc(ctx(uid), 'clinics', clinic), {
      reception_auto_pay: on, updated_by: uid, updated_at: serverTimestamp(),
    });

    it('владелец платформы включает и выключает — и своей, и чужой клинике', async () => {
      await assertSucceeds(setAuto('r8_platform', R8A, true));
      await assertSucceeds(setAuto('r8_platform', R8A, false));
      await assertSucceeds(setAuto('r8_platform', R8B, true));
      await assertSucceeds(setAuto('r8_platform', R8B, false));
    });

    it('супер-админ клиники, Ресепшен и Кассир сами себе не включают', async () => {
      await assertFails(setAuto('r8_super', R8A, true));
      await assertFails(setAuto('r8_superB', R8B, true));
      await assertFails(setAuto('r8_reception', R8A, true));
      await assertFails(setAuto('r8_cashier', R8A, true));
      // И выключить за владельца — тоже нет.
      await assertFails(setAuto('r8_super', R8A, false));
    });
  });

  describe('Приём: снимок названия направления', () => {
    it('приём с referral и referral_name записывается', async () => {
      await assertSucceeds(setDoc(doc(ctx('r8_registrar'), 'visits', 'r8-v1'), {
        clinic_id: R8A, mrn: 'R8-1', patient_name: 'Иванов И.', birth_year: 1980,
        referral: 'vaccination', referral_name: 'Вакцинация',
        status: 'awaiting_payment', queue_number: 1, day: dayKey(),
        created_by: 'r8_registrar', created_at: serverTimestamp(),
      }));
    });

    // Снимок пишется при записи и не переписывается сменой статуса: иначе
    // «переименование не переписывает историю» держалось бы на клиенте.
    it('смена статуса не переписывает направление и его снимок', async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        for (const id of ['r8-v2', 'r8-v3', 'r8-v4']) {
          await setDoc(doc(c.firestore(), 'visits', id), {
            clinic_id: R8A, mrn: 'R8-2', patient_name: 'Петров П.', birth_year: 1975,
            referral: 'vaccination', referral_name: 'Вакцинация',
            status: 'awaiting_payment', queue_number: 2, day: dayKey(),
            created_by: 'r8_registrar',
          });
        }
      });
      const db = ctx('r8_registrar');
      await assertFails(updateDoc(doc(db, 'visits', 'r8-v2'), {
        status: 'cancelled', cancel_reason: 'Ушёл', referral_name: 'Прививка',
      }));
      await assertFails(updateDoc(doc(db, 'visits', 'r8-v3'), {
        status: 'cancelled', cancel_reason: 'Ушёл', referral: 'test',
      }));
      // Зеркало: та же отмена без правки направления проходит.
      await assertSucceeds(updateDoc(doc(db, 'visits', 'r8-v4'), {
        status: 'cancelled', cancel_reason: 'Ушёл',
      }));
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// ФАЗА 0 «ИБН СИНА» (docs/ibn_sina/PLAN.md: «Фаза 0», 3.2, 3.5).
//
// До второй живой клиники закрываются дыры, через которые одна клиника могла
// навредить другой или сама себе без следа: чужое зеркало исполнителей,
// «оплаченное» назначение без денег, физическое удаление справочников, склада
// и сотрудников, время журнала аудита от клиента. И доказывается изоляция:
// каждая коллекция правил, каждая роль, обе стороны.
//
// Роли берутся ПРЯМО из lib/core/auth/role_catalog.dart, а не копией: тест,
// роль которого разошлась с каталогом, проверяет несуществующего сотрудника
// (references/checks.md, «Роль не та, что в названии»).
// ─────────────────────────────────────────────────────────────────────────────

/** Строки без комментариев `// …` (в правилах и Dart-каталоге `//` вне
 *  комментариев не встречается). */
const stripLineComments = (t) => t
  .split('\n')
  .map((l) => { const i = l.indexOf('//'); return i < 0 ? l : l.slice(0, i); })
  .join('\n');

/** kRolePermissions из role_catalog.dart: «Название роли» → коды прав. */
function parseRoleCatalog(text) {
  const t = stripLineComments(text.replace(/\r\n/g, '\n'));
  const names = {};
  for (const m of t.matchAll(/const String (role\w+) = '([^']+)';/g)) names[m[1]] = m[2];
  const start = t.indexOf('kRolePermissions = <String, List<String>>{');
  if (start < 0) throw new Error('kRolePermissions не найден в role_catalog.dart');
  const body = t.slice(start, t.indexOf('\n};', start));
  const out = {};
  for (const m of body.matchAll(/(role\w+):\s*<String>\[([\s\S]*?)\]/g)) {
    if (!names[m[1]]) throw new Error(`роль ${m[1]} без названия в role_catalog.dart`);
    out[names[m[1]]] = [...m[2].matchAll(/'([^']+)'/g)].map((x) => x[1]);
  }
  return out;
}
const CATALOG_ROLES = parseRoleCatalog(
  readFileSync('../../lib/core/auth/role_catalog.dart', 'utf8'),
);
/** Все ключи модулей (kMod* из clinic_types.dart) — клиника «всё включено». */
const ALL_MODULE_KEYS = [
  ...readFileSync('../../lib/core/auth/clinic_types.dart', 'utf8')
    .matchAll(/const String kMod\w+ = '([a-z_]+)';/g),
].map((m) => m[1]);
/**
 * Все модули, КРОМЕ «Лабораторного процесса» — клиника, как «Цадмир
 * (основная)». С фазы 3 модуль меняет маршрут назначения (номер
 * исследования), форму результата (статусы) и выдачу бланка: тесты прежних
 * правил (фаза 0 и раньше) проверяют клинику без него — иначе «материал
 * взят» без номера отказывал бы по причине, которой эти тесты не заявляют.
 */
const NON_LAB_MODULE_KEYS = ALL_MODULE_KEYS.filter((m) => m !== 'lab_workflow');

/** Коллекции, которые описывает firestore.rules: `match /имя/{…} {`. */
function ruleCollections(rulesText) {
  const t = stripLineComments(rulesText.replace(/\r\n/g, '\n'));
  return [...t.matchAll(/match\s+\/(\w+)\/\{[^}]*\}\s*\{/g)].map((m) => m[1]);
}
const RULES_SRC = readFileSync(RULES_PATH, 'utf8');

/** Профиль сотрудника роли из каталога. */
const catalogStaff = (clinic, role, extra = {}) => ({
  clinic_id: clinic,
  role,
  full_name: `${role} ${clinic}`,
  permissions: CATALOG_ROLES[role],
  is_superuser: role === 'Супер-админ',
  disabled: false,
  ...extra,
});

describe('Фаза 0: разбор каталога ролей для фикстур', () => {
  it('роли и права прочитаны из role_catalog.dart, а не придуманы', () => {
    const roles = Object.keys(CATALOG_ROLES);
    assert.ok(roles.length >= 10, `разобрано всего ${roles.length} ролей — сломан разбор`);
    for (const r of ['Супер-админ', 'Регистратор', 'Кассир', 'Лаборант', 'Врач',
      'Медсестра', 'Кладовщик', 'Ресепшен', 'Директор', 'Администратор',
      'Главный бухгалтер']) {
      assert.ok(r in CATALOG_ROLES, `нет роли «${r}»`);
    }
    assert.deepEqual(CATALOG_ROLES['Супер-админ'], []);
    assert.ok(CATALOG_ROLES['Кассир'].includes('payments.create'));
    assert.ok(!CATALOG_ROLES['Регистратор'].includes('payments.create'));
    assert.ok(ALL_MODULE_KEYS.includes('payments') && ALL_MODULE_KEYS.includes('kkm'));
  });
});

describe('Фаза 0 «Ибн Сина»: дыры правил закрыты до второй клиники', () => {
  const A = 'p0-a';
  const B = 'p0-b';
  const N = 'p0-nocash';
  const P0_STAFF = {
    p0_superA: catalogStaff(A, 'Супер-админ'),
    p0_superB: catalogStaff(B, 'Супер-админ'),
    p0_doctorA: catalogStaff(A, 'Врач'),
    p0_doctorB: catalogStaff(B, 'Врач'),
    p0_nurseA: catalogStaff(A, 'Медсестра'),
    p0_nurseB: catalogStaff(B, 'Медсестра'),
    p0_labA: catalogStaff(A, 'Лаборант'),
    p0_labN: catalogStaff(N, 'Лаборант'),
    p0_regA: catalogStaff(A, 'Регистратор'),
    p0_receptionA: catalogStaff(A, 'Ресепшен'),
    p0_storeA: catalogStaff(A, 'Кладовщик'),
    p0_cashierA: catalogStaff(A, 'Кассир'),
    // Профиль в клинике A, а зеркало осталось за клиникой B (перевод
    // владельцем без правки зеркала).
    p0_movedA: catalogStaff(A, 'Врач'),
    p0_platform: {
      ...catalogStaff(A, 'Супер-админ'),
      role: 'Владелец платформы', is_platform_admin: true,
    },
  };
  const sv = serverTimestamp;

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const [uid, data] of Object.entries(P0_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      for (const cl of [A, B]) {
        await setDoc(doc(db, 'clinics', cl), {
          name: `Клиника ${cl}`, active: true, modules_v: 2, modules: NON_LAB_MODULE_KEYS,
        });
      }
      await setDoc(doc(db, 'clinics', N), {
        name: 'Без кассы', active: true, modules_v: 2,
        modules: NON_LAB_MODULE_KEYS.filter(
          (m) => !['payments', 'debts', 'payroll', 'kkm', 'finance'].includes(m),
        ),
      });
      // Зеркала исполнителей.
      const mirror = (clinic, role) => ({
        ...(clinic ? { clinic_id: clinic } : {}),
        full_name: role, role, disabled: false,
      });
      await setDoc(doc(db, 'specialists', 'p0_doctorA'), mirror(A, 'Врач'));
      await setDoc(doc(db, 'specialists', 'p0_doctorB'), mirror(B, 'Врач'));
      // Старое зеркало без клиники — так его оставляли updateRole/setDisabled.
      await setDoc(doc(db, 'specialists', 'p0_labA'), mirror(null, 'Лаборант'));
      await setDoc(doc(db, 'specialists', 'p0_movedA'), mirror(B, 'Врач'));
      // Приёмы для назначений.
      // У оплаченного приёма — свой платёж (payment_id), как его пишет
      // оплата приёма: «материал взят» сверяет и платёж (не возвращён ли).
      const visit = (clinic, patient, status, payId) => ({
        clinic_id: clinic, patient_id: patient, patient_name: 'Иванов',
        mrn: '1', status, day: dayKey(), queue_number: 1, created_by: 'x',
        ...(payId ? { payment_id: payId } : {}),
      });
      const visitPay = (clinic, visitId, status = 'paid', over = {}) => ({
        clinic_id: clinic, visit_id: visitId, status, total: 1000,
        refunded_amount: status === 'refunded' ? 1000 : 0, ...over,
      });
      await setDoc(doc(db, 'visits', 'p0-v-paid'), visit(A, 'pa1', 'paid', 'p0-pay-paid'));
      await setDoc(doc(db, 'payments', 'p0-pay-paid'), visitPay(A, 'p0-v-paid'));
      await setDoc(doc(db, 'visits', 'p0-v-done'), visit(A, 'pa1', 'done', 'p0-pay-done'));
      await setDoc(doc(db, 'payments', 'p0-pay-done'), visitPay(A, 'p0-v-done'));
      await setDoc(doc(db, 'visits', 'p0-v-wait'), visit(A, 'pa1', 'awaiting_payment'));
      await setDoc(doc(db, 'visits', 'p0-v-other'), visit(A, 'pa2', 'paid', 'p0-pay-other'));
      await setDoc(doc(db, 'payments', 'p0-pay-other'), visitPay(A, 'p0-v-other'));
      await setDoc(doc(db, 'visits', 'p0-v-paidB'), visit(B, 'pa1', 'paid', 'p0-pay-paidB'));
      await setDoc(doc(db, 'payments', 'p0-pay-paidB'), visitPay(B, 'p0-v-paidB'));
      // Деньги за приём вернули полностью: платёж refunded, приём — paid/done
      // (у приёма перехода «возвращён» нет).
      await setDoc(doc(db, 'visits', 'p0-v-refunded'), visit(A, 'pa1', 'paid', 'p0-pay-refunded'));
      await setDoc(doc(db, 'payments', 'p0-pay-refunded'), visitPay(A, 'p0-v-refunded', 'refunded'));
      await setDoc(doc(db, 'visits', 'p0-v-done-refunded'), visit(A, 'pa1', 'done', 'p0-pay-done-refunded'));
      await setDoc(doc(db, 'payments', 'p0-pay-done-refunded'), visitPay(A, 'p0-v-done-refunded', 'refunded'));
      // Частичный возврат: статус платежа остаётся paid.
      await setDoc(doc(db, 'visits', 'p0-v-partial'), visit(A, 'pa1', 'paid', 'p0-pay-partial'));
      await setDoc(doc(db, 'payments', 'p0-pay-partial'), visitPay(A, 'p0-v-partial', 'paid', { refunded_amount: 300 }));
      // Приём ссылается на ЧУЖОЙ платёж: другого приёма или другой клиники.
      await setDoc(doc(db, 'visits', 'p0-v-wrongpay'), visit(A, 'pa1', 'paid', 'p0-pay-other'));
      await setDoc(doc(db, 'visits', 'p0-v-foreignpay'), visit(A, 'pa1', 'paid', 'p0-pay-foreign'));
      await setDoc(doc(db, 'payments', 'p0-pay-foreign'), visitPay(B, 'p0-v-foreignpay'));
      // Приём «оплачен», а платежа нет вовсе (документ не найден).
      await setDoc(doc(db, 'visits', 'p0-v-ghostpay'), visit(A, 'pa1', 'paid', 'p0-pay-ghost'));
      const order = (clinic, visitId, status = 'ordered') => ({
        clinic_id: clinic, patient_id: 'pa1', patient_name: 'Иванов',
        kind: 'analysis', analysis_type_name: 'АЛТ', status, day: dayKey(),
        ...(visitId ? { visit_id: visitId } : {}),
      });
      const orders = {
        'p0-o-paid': order(A, 'p0-v-paid'),
        'p0-o-done': order(A, 'p0-v-done'),
        'p0-o-wait': order(A, 'p0-v-wait'),
        'p0-o-novisit': order(A, null),
        'p0-o-otherpat': order(A, 'p0-v-other'),
        'p0-o-foreign': order(A, 'p0-v-paidB'),
        'p0-o-repoint': order(A, 'p0-v-wait'),
        'p0-o-refunded': order(A, 'p0-v-refunded'),
        'p0-o-done-refunded': order(A, 'p0-v-done-refunded'),
        'p0-o-partial': order(A, 'p0-v-partial'),
        'p0-o-wrongpay': order(A, 'p0-v-wrongpay'),
        'p0-o-foreignpay': order(A, 'p0-v-foreignpay'),
        'p0-o-ghostpay': order(A, 'p0-v-ghostpay'),
        'p0-o-legacy': order(A, 'p0-v-wait', 'paid'),
        'p0-o-legacy2': order(A, null, 'paid'),
        'p0-o-n1': order(N, null),
      };
      for (const [id, data] of Object.entries(orders)) {
        await setDoc(doc(db, 'orders', id), data);
      }
      // Справочники и склад клиники A — для «удалить нельзя, архив можно».
      const docs = {
        products: { 'p0-prod': { clinic_id: A, name: 'Пробирка', stock: 3 } },
        stock_movements: { 'p0-mv': { clinic_id: A, product_id: 'p0-prod', qty: 1, kind: 'in' } },
        stock_batches: { 'p0-bt': { clinic_id: A, product_id: 'p0-prod', qty: 3, remaining: 3 } },
        suppliers: { 'p0-sup': { clinic_id: A, name: 'ООО Реагент' } },
        cabinets: { 'p0-cab': { clinic_id: A, name: 'Кабинет 1' } },
        services: { 'p0-svc': { clinic_id: A, name: 'Приём', price: 1000, active: true } },
        service_materials: {
          'p0-sm': { clinic_id: A, service_id: 'p0-svc', product_id: 'p0-prod', qty_per_service: 1 },
        },
        analysis_types: { 'p0-at': { clinic_id: A, name: 'АЛТ', result_type: 'quantitative', active: true } },
        icd_codes: { 'p0-icd': { clinic_id: A, code: 'B18.2', name: 'Хронический гепатит C' } },
        product_categories: { 'p0-pc': { clinic_id: A, name: 'Реагенты' } },
        expense_categories: { 'p0-ec': { clinic_id: A, name: 'Канцелярия' } },
        fibroscan_refs: { 'p0-fr': { clinic_id: A, stage: 'F2', lsm_from: 7 } },
      };
      for (const [coll, byId] of Object.entries(docs)) {
        for (const [id, data] of Object.entries(byId)) {
          await setDoc(doc(db, coll, id), data);
        }
      }
    });
  });

  describe('specialists: зеркало пишется только для СВОЕГО сотрудника', () => {
    const mirror = (clinic, role, over = {}) => ({
      clinic_id: clinic, full_name: role, role, disabled: false,
      updated_at: sv(), ...over,
    });

    it('супер-админ клиники А не переписывает зеркало врача клиники Б (А→Б и Б→А)', async () => {
      // Раньше правило сверяло только НОВЫЙ clinic_id: супер А одним
      // set(merge) уводил врача Б в свою клинику.
      await assertFails(setDoc(doc(ctx('p0_superA'), 'specialists', 'p0_doctorB'),
        mirror(A, 'Врач', { full_name: 'Захвачен' }), { merge: true }));
      await assertFails(updateDoc(doc(ctx('p0_superA'), 'specialists', 'p0_doctorB'),
        { full_name: 'Захвачен' }));
      await assertFails(setDoc(doc(ctx('p0_superB'), 'specialists', 'p0_doctorA'),
        mirror(B, 'Врач', { full_name: 'Захвачен' }), { merge: true }));
      await assertFails(updateDoc(doc(ctx('p0_superB'), 'specialists', 'p0_doctorA'),
        { disabled: true }));
      // Зеркало: свой супер правит своё — тем же документом.
      await assertSucceeds(setDoc(doc(ctx('p0_superA'), 'specialists', 'p0_doctorA'),
        mirror(A, 'Врач', { full_name: 'Врач А.' }), { merge: true }));
      await assertSucceeds(updateDoc(doc(ctx('p0_superB'), 'specialists', 'p0_doctorB'),
        { full_name: 'Врач Б.', updated_at: sv() }));
    });

    it('зеркало, числящееся за клиникой Б, супер А не перепишет даже у своего сотрудника', async () => {
      // Проверка resource.data.clinic_id: существующая запись чужой
      // клиники — не его, кто бы ни был в профиле. Такое расхождение
      // разбирает владелец платформы.
      await assertFails(setDoc(doc(ctx('p0_superA'), 'specialists', 'p0_movedA'),
        mirror(A, 'Врач'), { merge: true }));
      await assertSucceeds(setDoc(doc(ctx('p0_platform'), 'specialists', 'p0_movedA'),
        mirror(A, 'Врач'), { merge: true }));
    });

    it('зеркало сотрудника чужой клиники не «занять» заранее', async () => {
      // Без сверки с профилем staff супер А создавал зеркало медсестры Б
      // в своей клинике — и супер Б потом не мог записать своё.
      await assertFails(setDoc(doc(ctx('p0_superA'), 'specialists', 'p0_nurseB'),
        mirror(A, 'Медсестра')));
      await assertSucceeds(setDoc(doc(ctx('p0_superB'), 'specialists', 'p0_nurseB'),
        mirror(B, 'Медсестра')));
      await assertSucceeds(setDoc(doc(ctx('p0_superA'), 'specialists', 'p0_nurseA'),
        mirror(A, 'Медсестра')));
    });

    it('зеркало несуществующего сотрудника не создаётся', async () => {
      await assertFails(setDoc(doc(ctx('p0_superA'), 'specialists', 'p0_ghost'),
        mirror(A, 'Врач')));
    });

    it('старое зеркало без клиники лечит свой супер, чужой — нет', async () => {
      await assertFails(setDoc(doc(ctx('p0_superB'), 'specialists', 'p0_labA'),
        mirror(B, 'Лаборант'), { merge: true }));
      await assertSucceeds(setDoc(doc(ctx('p0_superA'), 'specialists', 'p0_labA'),
        mirror(A, 'Лаборант'), { merge: true }));
    });

    it('владелец платформы ведёт зеркала любой клиники, как раньше', async () => {
      await assertSucceeds(updateDoc(doc(ctx('p0_platform'), 'specialists', 'p0_doctorB'),
        { full_name: 'Врач Б (владелец)', updated_at: sv() }));
    });

    it('зеркало не удаляет никто — уволенного отключают', async () => {
      await assertFails(deleteDoc(doc(ctx('p0_superA'), 'specialists', 'p0_doctorA')));
      await assertFails(deleteDoc(doc(ctx('p0_platform'), 'specialists', 'p0_doctorA')));
      await assertSucceeds(updateDoc(doc(ctx('p0_superA'), 'specialists', 'p0_doctorA'),
        { disabled: true, updated_at: sv() }));
    });
  });

  describe('orders: «оплачено» — это оплаченный приём, а не слово в заказе', () => {
    const move = (uid, id, patch) => updateDoc(doc(ctx(uid), 'orders', id), patch);

    it('в «оплачено» не войти никому — ни лаборанту, ни супер-админу, ни владельцу', async () => {
      for (const uid of ['p0_labA', 'p0_regA', 'p0_superA', 'p0_platform']) {
        await assertFails(move(uid, 'p0-o-paid', { status: 'paid' }));
      }
    });

    it('в работу — только через «материал взят»; оплату не пропустить', async () => {
      await assertFails(move('p0_labA', 'p0-o-paid', { status: 'in_progress' }));
      await assertSucceeds(move('p0_labA', 'p0-o-paid', { status: 'collected' }));
      await assertSucceeds(move('p0_labA', 'p0-o-paid', { status: 'in_progress' }));
      await assertSucceeds(move('p0_labA', 'p0-o-paid', {
        status: 'resulted', result_id: 'an-p0',
      }));
    });

    it('«материал взят» — только у оплаченного приёма того же пациента своей клиники', async () => {
      await assertFails(move('p0_labA', 'p0-o-wait', { status: 'collected' }));
      await assertFails(move('p0_labA', 'p0-o-novisit', { status: 'collected' }));
      await assertFails(move('p0_labA', 'p0-o-otherpat', { status: 'collected' }));
      await assertFails(move('p0_labA', 'p0-o-foreign', { status: 'collected' }));
      // Владелец платформы и супер-админ оплату не обходят.
      await assertFails(move('p0_platform', 'p0-o-wait', { status: 'collected' }));
      await assertFails(move('p0_superA', 'p0-o-wait', { status: 'collected' }));
      // Зеркало: приём уже завершён (после оплаты) — материал берут.
      await assertSucceeds(move('p0_labA', 'p0-o-done', { status: 'collected' }));
    });

    it('деньги за приём вернули — материал не берут, хотя приём «оплачен»', async () => {
      // Найдено проверкой фазы 0: правило смотрело только на статус приёма,
      // а полный возврат меняет статус ПЛАТЕЖА (refunded), не приёма.
      await assertFails(move('p0_labA', 'p0-o-refunded', { status: 'collected' }));
      await assertFails(move('p0_labA', 'p0-o-done-refunded', { status: 'collected' }));
      await assertFails(move('p0_superA', 'p0-o-refunded', { status: 'collected' }));
      // Отмена такого назначения — по-прежнему можно.
      await assertSucceeds(move('p0_labA', 'p0-o-done-refunded', {
        status: 'cancelled', cancel_reason: 'Деньги возвращены',
      }));
      // Зеркало: частичный возврат статус платежа не меняет — материал берут
      // (какие строки возвращены, станет известно с items[] возврата).
      await assertSucceeds(move('p0_labA', 'p0-o-partial', { status: 'collected' }));
    });

    it('платёж приёма — того же приёма и своей клиники, и он существует', async () => {
      // Приём ссылается на платёж ДРУГОГО приёма — им не «оплатить».
      await assertFails(move('p0_labA', 'p0-o-wrongpay', { status: 'collected' }));
      // Платёж чужой клиники.
      await assertFails(move('p0_labA', 'p0-o-foreignpay', { status: 'collected' }));
      // Платежа нет — ошибка вычисления, то есть отказ.
      await assertFails(move('p0_labA', 'p0-o-ghostpay', { status: 'collected' }));
    });

    it('клиника без «Кассы»: материал берут сразу, приём не нужен', async () => {
      await assertSucceeds(move('p0_labN', 'p0-o-n1', { status: 'collected' }));
    });

    it('приём, платёж и услугу назначения не перевесить', async () => {
      // «Оплатить» заказ чужим оплаченным приёмом одним шагом нельзя и без
      // закрепления: orderPaidUp смотрит приём ДО правки. Закрепление нужно,
      // чтобы приём нельзя было подменить ни одним переходом вообще —
      // иначе связь «назначение → приём» в отчётах переписывалась бы
      // заодно с отменой.
      await assertFails(move('p0_labA', 'p0-o-repoint', {
        status: 'collected', visit_id: 'p0-v-paid',
      }));
      await assertFails(move('p0_labA', 'p0-o-repoint', {
        status: 'cancelled', cancel_reason: 'Пациент ушёл', visit_id: 'p0-v-paid',
      }));
      await assertFails(move('p0_labA', 'p0-o-repoint', {
        status: 'cancelled', payment_id: 'p0-pay-paid',
      }));
      await assertFails(move('p0_labA', 'p0-o-repoint', {
        status: 'cancelled', service_id: 'svc-other',
      }));
      await assertSucceeds(move('p0_labA', 'p0-o-repoint', {
        status: 'cancelled', cancel_reason: 'Пациент ушёл',
      }));
    });

    it('старый статус «оплачено»: только выход по прежнему маршруту', async () => {
      await assertFails(move('p0_labA', 'p0-o-legacy', { status: 'collected' }));
      await assertFails(move('p0_labA', 'p0-o-legacy', { status: 'resulted' }));
      await assertSucceeds(move('p0_labA', 'p0-o-legacy', { status: 'in_progress' }));
      await assertSucceeds(move('p0_labA', 'p0-o-legacy2', {
        status: 'cancelled', cancel_reason: 'Назначено ошибочно',
      }));
    });
  });

  describe('справочники, склад и сотрудники не удаляются — их архивируют', () => {
    // [коллекция, документ, кто ведёт, правка-архив]
    const CASES = [
      ['products', 'p0-prod', 'p0_storeA', { archived: true }],
      ['stock_movements', 'p0-mv', 'p0_superA', { note: 'Исправлено встречным движением' }],
      ['stock_batches', 'p0-bt', 'p0_storeA', { remaining: 0 }],
      ['suppliers', 'p0-sup', 'p0_storeA', { archived: true }],
      ['cabinets', 'p0-cab', 'p0_receptionA', { active: false }],
      ['services', 'p0-svc', 'p0_receptionA', { active: false }],
      ['service_materials', 'p0-sm', 'p0_receptionA', {
        archived: true, archive_reason: 'Норма заведена ошибочно',
        archived_by: 'p0_receptionA', archived_at: serverTimestamp(),
      }],
      ['analysis_types', 'p0-at', 'p0_receptionA', {
        archived: true, active: false, archive_reason: 'Дубликат вида',
        archived_by: 'p0_receptionA', archived_at: serverTimestamp(),
      }],
      ['icd_codes', 'p0-icd', 'p0_receptionA', { active: false }],
      ['product_categories', 'p0-pc', 'p0_storeA', { archived: true }],
      ['expense_categories', 'p0-ec', 'p0_cashierA', { archived: true }],
      ['staff', 'p0_nurseA', 'p0_superA', {
        disabled: true, updated_by: 'p0_superA', updated_at: serverTimestamp(),
      }],
    ];
    // Увольнение сотрудника с фазы 5б — с видом и причиной и записью
    // журнала тем же пакетом (PHASE5_TZ 4.2).
    const archiveWrite = async (manager, coll, id, archive) => {
      if (coll !== 'staff') return updateDoc(doc(ctx(manager), coll, id), archive);
      const me = await storedDoc('staff', manager);
      return staffWrite(manager, id, {
        ...archive, ...blockFields(manager, (me.full_name ?? '').trim(),
          me.is_superuser === true, 'deactivated'),
      });
    };
    for (const [coll, id, manager, archive] of CASES) {
      it(`${coll}: ни супер-админ, ни владелец, ни ведущий не удаляют; архив правкой — да`, async () => {
        for (const uid of ['p0_superA', 'p0_platform', manager]) {
          await assertFails(deleteDoc(doc(ctx(uid), coll, id)));
        }
        await assertSucceeds(archiveWrite(manager, coll, id, archive));
      });
    }

    it('fibroscan_refs: удаление пока оставлено (решение «Проверки плана», п. 23)', async () => {
      // Пороги считают стадию фиброза, поля active у них нет; архив, который
      // не выбывает из расчёта, дал бы неверную стадию. Отдельная задача.
      // Чужая клиника не удаляет и здесь.
      await assertFails(deleteDoc(doc(ctx('p0_superB'), 'fibroscan_refs', 'p0-fr')));
      await assertSucceeds(deleteDoc(doc(ctx('p0_receptionA'), 'fibroscan_refs', 'p0-fr')));
    });
  });

  describe('журнал аудита: время записи — серверное', () => {
    const entry = (who, clinic, over = {}) => ({
      clinic_id: clinic, module: 'staff', entity: 'staff', entity_id: 'x',
      action: 'update', summary: 'Права изменены', created_by: who, ...over,
    });
    const put = (uid, id, data) => setDoc(doc(ctx(uid), 'audit', id), data);

    it('время клиента, строка или его отсутствие — отказ; серверное — да', async () => {
      await assertFails(put('p0_nurseB', 'p0-au-past', entry('p0_nurseB', B, {
        created_at: Timestamp.fromDate(new Date(Date.now() - 30 * DAY_MS)),
      })));
      await assertFails(put('p0_nurseB', 'p0-au-now', entry('p0_nurseB', B, {
        created_at: Timestamp.now(),
      })));
      await assertFails(put('p0_nurseB', 'p0-au-str', entry('p0_nurseB', B, {
        created_at: dayKey(),
      })));
      await assertFails(put('p0_nurseB', 'p0-au-none', entry('p0_nurseB', B)));
      await assertSucceeds(put('p0_nurseB', 'p0-au-ok', entry('p0_nurseB', B, {
        created_at: sv(),
      })));
    });

    it('владелец платформы в журнал ЧУЖОЙ клиники — тоже только серверное время', async () => {
      await assertFails(put('p0_platform', 'p0-au-pl-past', entry('p0_platform', B, {
        created_at: Timestamp.fromDate(new Date(Date.now() - DAY_MS)),
      })));
      await assertSucceeds(put('p0_platform', 'p0-au-pl-ok', entry('p0_platform', B, {
        created_at: sv(),
      })));
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// ИЗОЛЯЦИЯ ДВУХ КЛИНИК — сценарий 14 плана «Ибн Сина».
//
// Две клиники «всё включено» (iso-a — как «Цадмир (основная)», iso-b — как
// «Ибн Сина»), в каждой — сотрудник КАЖДОЙ роли каталога. Для КАЖДОЙ
// коллекции firestore.rules и в обе стороны:
//  * любой сотрудник другой клиники не читает документ (get), не получает
//    список (list по clinic_id), не создаёт документ этой клиники, не правит,
//    не «уводит» к себе (clinic_id) и не удаляет;
//  * сотрудник своей клиники читает, создаёт и правит ТЕМ ЖЕ запросом —
//    зеркало, без которого отказ выше мог бы быть отказом «не по той
//    причине» (неполная фикстура, references/checks.md).
//
// СТОРОЖ: список коллекций берётся из текста firestore.rules. Новая
// коллекция без строки в таблице ISO роняет тест — «забыли проверить
// изоляцию» нельзя пропустить молча. Владелец платформы сюда не входит: он
// читает все клиники по замыслу (sameClinic() || isPlatform()), пишет только
// в домашней — это проверяют свои тесты.
// ─────────────────────────────────────────────────────────────────────────────
describe('Изоляция двух клиник: «Цадмир (основная)» ↔ «Ибн Сина» (сценарий 14)', () => {
  const SIDES = { a: 'iso-a', b: 'iso-b' };
  // Один экземпляр Firestore на сотрудника. ctx() заводит НОВОЕ приложение
  // на каждый вызов, а здесь их тысячи (41 коллекция × 2 стороны × 11 ролей ×
  // 6 запросов): без кэша прогон падал на нехватке памяти node.
  const isoDbs = new Map();
  const isoDb = (uid) => {
    if (!isoDbs.has(uid)) isoDbs.set(uid, ctx(uid));
    return isoDbs.get(uid);
  };
  const SIDE_NAME = { a: '«Цадмир»', b: '«Ибн Сина»' };
  const sideOf = (c) => (c === SIDES.a ? 'a' : 'b');
  const T = dayKey();
  const ROLES = Object.keys(CATALOG_ROLES);
  const SLUG = {
    'Супер-админ': 'super', 'Ресепшен': 'reception', 'Директор': 'director',
    'Главный бухгалтер': 'accountant', 'Администратор': 'admin',
    'Регистратор': 'registrar', 'Кассир': 'cashier', 'Лаборант': 'lab',
    'Врач': 'doctor', 'Медсестра': 'nurse', 'Кладовщик': 'store',
    'Заведующий лабораторией': 'labhead',
  };
  const uidOf = (side, role) => `iso_${side}_${SLUG[role] ?? `r${ROLES.indexOf(role)}`}`;
  const uidIn = (c, role) => uidOf(sideOf(c), role);
  const REG = (c) => `${c}__main`;
  const SH = (c) => `${c}-sh`;
  const inShift = (c) => ({ register_id: REG(c), shift_id: SH(c) });
  const pid = (c) => `iso-pat-${c}`;
  const sv = serverTimestamp;
  const ISO_YEAR = new Date().getUTCFullYear();
  const ISO_COLLECTED = Timestamp.fromDate(new Date(Date.now() - 3600e3));
  const set = (coll, id, data, merge = false) => ({ op: 'set', coll, id, data, merge });
  const upd = (coll, id, data) => ({ op: 'update', coll, id, data });
  // Фаза 5б: запись профиля — с записью журнала клиники jc в том же пакете.
  let isoAuditN = 0;
  const isoStaffWrites = (jc, u, action, id, data, changes = {}) => {
    isoAuditN += 1;
    const au = `iso-au5b-${isoAuditN}`;
    return [
      action === 'create' ? set('staff', id, { ...data, change_id: au })
        : upd('staff', id, { ...data, change_id: au }),
      set('audit', au, {
        clinic_id: jc, module: 'staff', entity: 'staff', entity_id: id, action, changes,
        created_by: u, created_at: sv(),
      }),
    ];
  };

  // Фаза 5д: запись роли клиники c — с записью журнала ролей.
  const isoRoleWrites = (c, u, action, rid, data) => {
    isoAuditN += 1;
    const au = `iso-au5d-${RUN_5B}-${isoAuditN}`;
    return [
      action === 'create' ? set('roles', rid, { ...data, change_id: au })
        : upd('roles', rid, { ...data, change_id: au }),
      set('audit', au, {
        clinic_id: c, module: 'roles', entity: 'role', entity_id: rid, action,
        created_by: u, created_at: sv(),
      }),
    ];
  };
  // Фаза 5д: запись настроек клиники c — с записью журнала настроек.
  const isoSettingsWrites = (c, u, action, data) => {
    isoAuditN += 1;
    const au = `iso-au5d-${RUN_5B}-${isoAuditN}`;
    return [
      action === 'create' ? set('clinic_settings', c, { ...data, change_id: au })
        : upd('clinic_settings', c, { ...data, change_id: au }),
      set('audit', au, {
        clinic_id: c, module: 'clinic_settings', entity: 'clinic_settings', entity_id: c,
        action, created_by: u, created_at: sv(),
      }),
    ];
  };

  const refundDoc = (c, u, payId) => ({
    clinic_id: c, payment_id: payId, amount: 100, cash_amount: 100,
    card_amount: 0, transfer_amount: 0, reason: 'Ошибочно проведён',
    refund_day: T, created_by: u, created_at: sv(), ...inShift(c),
  });
  const refundWrites = (c, u, payId, rid) => [
    set('payment_refunds', rid, refundDoc(c, u, payId)),
    upd('payments', payId, {
      refunded_amount: 100, last_refund_id: rid, refunded_cash: 100,
      refunded_card: 0, refunded_transfer: 0, refunded_by: u, refunded_at: sv(),
    }),
  ];
  const openShiftWrites = (c, u, sid, rid) => [
    set('cash_shifts', sid, {
      clinic_id: c, register_id: rid, day: T, opening_amount: 0,
      status: 'open', opened_by: u, opened_at: sv(),
    }),
    upd('cash_registers', rid, { open_shift_id: sid, updated_by: u, updated_at: sv() }),
  ];
  const kkmOpenWrites = (c, u, sid, rid, lockOp) => [
    set('kkm_shifts', sid, {
      clinic_id: c, register_id: rid, status: 'open', opened_at: sv(), opened_by: u,
    }),
    lockOp('kkm_locks', rid, {
      clinic_id: c, open_kkm_shift_id: sid, updated_at: sv(), updated_by: u,
    }),
  ];
  const storno = (u) => ({
    voided: true, void_reason: 'Ошибочная запись', voided_by: u, voided_at: sv(),
  });

  // Коллекция → как её проверять. id — документ клиники (по умолчанию
  // iso-<коллекция>-<клиника>), seed — его данные (null — заведён ниже как
  // инфраструктура), reader — роль, которая читает и получает список, create /
  // update — роль и записи (пакетом), которыми СВОЯ клиника работает; ровно
  // эти записи, адресованные чужой клинике, пробует каждый сотрудник другой.
  // list: false — у коллекции нет поля clinic_id или список закрыт всем
  // сотрудникам клиник; steal: false — clinic_id нет в документе.
  const ISO = {
    patients: {
      seed: (c) => ({ clinic_id: c, last_name: 'Иванов', first_name: 'Пётр' }),
      reader: 'Регистратор',
      create: { by: 'Регистратор', writes: (c) => [set('patients', `iso-pat-new-${c}`, {
        clinic_id: c, last_name: 'Новый', first_name: 'Пациент',
      })] },
      update: { by: 'Регистратор', writes: (c) => [upd('patients', docId('patients', c), {
        phone: '+996555000001',
      })] },
    },
    visits: {
      seed: (c) => ({
        clinic_id: c, mrn: '1', patient_id: pid(c), patient_name: 'Иванов',
        status: 'awaiting_payment', day: T, queue_number: 1, created_by: 'x',
      }),
      reader: 'Регистратор',
      create: { by: 'Регистратор', writes: (c, u) => [set('visits', `iso-vis-new-${c}`, {
        clinic_id: c, mrn: '2', patient_id: pid(c), patient_name: 'Петров',
        status: 'awaiting_payment', day: T, queue_number: 2, created_by: u,
      })] },
      update: { by: 'Регистратор', writes: (c) => [upd('visits', docId('visits', c), {
        status: 'cancelled', cancel_reason: 'Пациент ушёл',
      })] },
    },
    encounters: {
      seed: (c) => ({ clinic_id: c, status: 'draft', patient_id: pid(c), day: T, created_by: 'x' }),
      reader: 'Врач',
      create: { by: 'Врач', writes: (c, u) => [set('encounters', `iso-enc-new-${c}`, {
        clinic_id: c, status: 'draft', patient_id: pid(c), day: T, created_by: u,
      })] },
      update: { by: 'Врач', writes: (c) => [upd('encounters', docId('encounters', c), {
        complaints: 'Слабость',
      })] },
    },
    attachments: {
      seed: (c) => ({
        clinic_id: c, patient_id: pid(c), storage_path: `clinics/${c}/a.pdf`,
        deleted: false, file_name: 'a.pdf',
      }),
      reader: 'Врач',
      create: { by: 'Регистратор', writes: (c) => [set('attachments', `iso-att-new-${c}`, {
        clinic_id: c, patient_id: pid(c), storage_path: `clinics/${c}/b.pdf`,
        deleted: false, file_name: 'b.pdf',
      })] },
      update: { by: 'Врач', writes: (c, u) => [upd('attachments', docId('attachments', c), {
        deleted: true, deleted_reason: 'Загружено ошибочно', deleted_by: u, deleted_at: sv(),
      })] },
    },
    // Обе клиники таблицы — «всё включено», то есть и «Лабораторный
    // процесс» (фаза 3): материал берут с номером исследования из счётчика
    // тем же пакетом, результат рождается по назначению со статусом, бланк
    // выдаётся тем же пакетом, что шаг счётчика бланков. Прежние формы
    // этих записей между клиникой без модуля и лабораторией проверяет блок
    // «Фаза 3 «Ибн Сина»» (изоляция в обе стороны).
    orders: {
      seed: (c) => ({
        clinic_id: c, status: 'ordered', patient_id: pid(c), patient_name: 'Иванов',
        visit_id: `iso-vpaid-${c}`, kind: 'analysis', analysis_type_name: 'АЛТ', day: T,
      }),
      reader: 'Лаборант',
      create: { by: 'Врач', writes: (c) => [set('orders', `iso-ord-new-${c}`, {
        clinic_id: c, status: 'ordered', patient_id: pid(c), patient_name: 'Иванов',
        kind: 'analysis', analysis_type_name: 'АСТ', day: T,
      })] },
      update: { by: 'Лаборант', writes: (c, u) => [
        set('counters', `${c}__lab-${ISO_YEAR}`, { seq: 1, last_order_id: docId('orders', c) }),
        upd('orders', docId('orders', c), {
          status: 'collected', study_no: 1, study_year: ISO_YEAR, collected_by: u,
          collected_by_name: `Лаборант ${c}`, collected_at: sv(),
        }),
      ] },
    },
    analyses: {
      seed: (c) => ({
        clinic_id: c, patient_id: pid(c), analysis_type_name: 'АЛТ', result: '40', date: T,
        status: 'draft', order_id: `iso-ord-col-${c}`, study_no: 7, study_year: ISO_YEAR,
        collected_at: ISO_COLLECTED, created_by: 'x', created_at: Timestamp.now(),
      }),
      // Назначение со взятым материалом — по нему вносится результат.
      extra: (c) => [['orders', `iso-ord-col-${c}`, {
        clinic_id: c, status: 'collected', patient_id: pid(c), patient_name: 'Иванов',
        kind: 'analysis', analysis_type_name: 'АСТ', day: T, study_no: 7,
        study_year: ISO_YEAR, collected_at: ISO_COLLECTED, collected_by: 'x',
      }]],
      reader: 'Лаборант',
      // Фаза 4 (Q2): новый результат тем же пакетом занимает замок
      // назначения result_id.
      create: { by: 'Лаборант', writes: (c, u) => [set('analyses', `iso-an-new-${c}`, {
        clinic_id: c, patient_id: pid(c), analysis_type_name: 'АСТ', result: '30', date: T,
        status: 'draft', order_id: `iso-ord-col-${c}`, study_no: 7, study_year: ISO_YEAR,
        collected_at: ISO_COLLECTED, created_by: u, created_at: sv(),
      }), upd('orders', `iso-ord-col-${c}`, {
        status: 'in_progress', result_id: `iso-an-new-${c}`,
      })] },
      // Правка значений результата лаборатории — с собой в value_editors
      // (ревью фазы 3: «четыре глаза» против каждого, кто вносил).
      update: { by: 'Лаборант', writes: (c, u) => [upd('analyses', docId('analyses', c), {
        result: '41', value_editors: arrayUnion(u),
      })] },
    },
    fibroscan: {
      seed: (c) => ({ clinic_id: c, patient_id: pid(c), lsm_kpa: 6.1 }),
      reader: 'Врач',
      create: { by: 'Врач', writes: (c) => [set('fibroscan', `iso-fib-new-${c}`, {
        clinic_id: c, patient_id: pid(c), lsm_kpa: 7.2,
      })] },
      update: { by: 'Врач', writes: (c) => [upd('fibroscan', docId('fibroscan', c), { lsm_kpa: 6.2 })] },
    },
    products: {
      seed: (c) => ({ clinic_id: c, name: 'Пробирка', stock: 10 }),
      reader: 'Кладовщик',
      create: { by: 'Кладовщик', writes: (c) => [set('products', `iso-prod-new-${c}`, {
        clinic_id: c, name: 'Шприц',
      })] },
      update: { by: 'Кладовщик', writes: (c) => [upd('products', docId('products', c), {
        name: 'Пробирка ЭДТА',
      })] },
    },
    stock_movements: {
      seed: (c) => ({ clinic_id: c, product_id: 'pr', qty: 1, kind: 'in', date: T }),
      reader: 'Кладовщик',
      create: { by: 'Кладовщик', writes: (c) => [set('stock_movements', `iso-mv-new-${c}`, {
        clinic_id: c, product_id: 'pr', qty: 2, kind: 'in', date: T,
      })] },
      update: { by: 'Супер-админ', writes: (c) => [upd('stock_movements', docId('stock_movements', c), {
        note: 'Исправлено',
      })] },
    },
    stock_batches: {
      seed: (c) => ({ clinic_id: c, product_id: 'pr', qty: 5, remaining: 5, date: T }),
      reader: 'Кладовщик',
      create: { by: 'Кладовщик', writes: (c) => [set('stock_batches', `iso-bt-new-${c}`, {
        clinic_id: c, product_id: 'pr', qty: 3, remaining: 3, date: T,
      })] },
      update: { by: 'Кладовщик', writes: (c) => [upd('stock_batches', docId('stock_batches', c), {
        remaining: 4,
      })] },
    },
    payments: {
      seed: (c) => ({
        clinic_id: c, patient_name: 'Иванов',
        items: [{ service: 'Приём', price: 1000, qty: 1 }], total: 1000,
        method: 'cash', cash_amount: 1000, card_amount: 0, transfer_amount: 0,
        status: 'paid', day: T, created_by: 'x', created_at: Timestamp.now(),
        ...inShift(c),
      }),
      reader: 'Кассир',
      create: { by: 'Кассир', writes: (c, u) => [set('payments', `iso-pay-new-${c}`, {
        clinic_id: c, patient_name: 'Петров',
        items: [{ service: 'Справка', price: 500, qty: 1 }], total: 500,
        method: 'cash', cash_amount: 500, card_amount: 0, transfer_amount: 0,
        status: 'paid', day: T, created_by: u, created_at: sv(), ...inShift(c),
      })] },
      // Единственная правка платежа — возврат, пакетом с документом возврата.
      update: { by: 'Кассир', writes: (c, u) =>
        refundWrites(c, u, docId('payments', c), `iso-rf-${c}`) },
    },
    payment_refunds: {
      seed: (c) => ({
        clinic_id: c, payment_id: `iso-pay-old-${c}`, amount: 50, cash_amount: 50,
        card_amount: 0, transfer_amount: 0, reason: 'Ошибка', refund_day: T,
        created_by: 'x', ...inShift(c),
      }),
      reader: 'Кассир',
      create: { by: 'Кассир', writes: (c, u) =>
        refundWrites(c, u, `iso-pay2-${c}`, `iso-rf2-${c}`) },
      // Единственная правка возврата — номер чека ККМ (модуль «ККМ» включён).
      update: { by: 'Кассир', writes: (c, u) => [upd('payment_refunds', docId('payment_refunds', c), {
        fiscal_number: 'ФН-0001', fiscal_attached_by: u, fiscal_attached_at: sv(),
      })] },
    },
    suppliers: {
      seed: (c) => ({ clinic_id: c, name: 'ООО Реагент' }),
      reader: 'Кладовщик',
      create: { by: 'Кладовщик', writes: (c) => [set('suppliers', `iso-sup-new-${c}`, {
        clinic_id: c, name: 'ИП Склад',
      })] },
      update: { by: 'Кладовщик', writes: (c) => [upd('suppliers', docId('suppliers', c), {
        phone: '+996555000002',
      })] },
    },
    devices: {
      seed: (c) => ({ clinic_id: c, name: 'Анализатор' }),
      reader: 'Кладовщик',
      create: { by: 'Кладовщик', writes: (c) => [set('devices', `iso-dev-new-${c}`, {
        clinic_id: c, name: 'Фиброскан',
      })] },
      update: { by: 'Кладовщик', writes: (c) => [upd('devices', docId('devices', c), { serial: 'SN-1' })] },
    },
    cabinets: {
      seed: (c) => ({ clinic_id: c, name: 'Кабинет 1' }),
      reader: 'Медсестра',
      create: { by: 'Ресепшен', writes: (c) => [set('cabinets', `iso-cab-new-${c}`, {
        clinic_id: c, name: 'Кабинет 2',
      })] },
      update: { by: 'Ресепшен', writes: (c) => [upd('cabinets', docId('cabinets', c), {
        name: 'Кабинет 1А',
      })] },
    },
    emergency_notices: {
      seed: (c) => ({
        clinic_id: c, status: 'draft', patient_id: pid(c), icd_code: 'B18.2',
        detected_at: Timestamp.now(),
      }),
      reader: 'Врач',
      create: { by: 'Врач', writes: (c) => [set('emergency_notices', `iso-en-new-${c}`, {
        clinic_id: c, status: 'draft', patient_id: pid(c), icd_code: 'B17.1',
        detected_at: Timestamp.now(),
      })] },
      update: { by: 'Врач', writes: (c) => [upd('emergency_notices', docId('emergency_notices', c), {
        status: 'sent', sent_to_name: 'ЦГСЭН',
      })] },
    },
    treatment_courses: {
      seed: (c) => ({
        clinic_id: c, status: 'planned', patient_id: pid(c), weeks: 12,
        regimen: 'SOF/VEL', start_iso: T,
      }),
      reader: 'Врач',
      create: { by: 'Врач', writes: (c) => [set('treatment_courses', `iso-tc-new-${c}`, {
        clinic_id: c, status: 'planned', patient_id: pid(c), weeks: 12,
        regimen: 'SOF/DCV', start_iso: T,
      })] },
      update: { by: 'Врач', writes: (c) => [upd('treatment_courses', docId('treatment_courses', c), {
        status: 'active',
      })] },
    },
    payroll_runs: {
      id: (c) => `${c}__${uidIn(c, 'Врач')}__2026-08-01_2026-08-31`,
      seed: (c) => ({
        clinic_id: c, performer_id: uidIn(c, 'Врач'), from_iso: '2026-08-01',
        to_iso: '2026-08-31', percent: 10, amount: 5000, created_by: 'x',
      }),
      reader: 'Главный бухгалтер',
      create: { by: 'Главный бухгалтер', writes: (c, u) => [set('payroll_runs',
        `${c}__${uidIn(c, 'Лаборант')}__2026-09-01_2026-09-30`, {
          clinic_id: c, performer_id: uidIn(c, 'Лаборант'), from_iso: '2026-09-01',
          to_iso: '2026-09-30', percent: 10, amount: 3000, created_by: u,
        })] },
      update: { by: 'Главный бухгалтер', writes: (c, u) => [upd('payroll_runs', docId('payroll_runs', c), {
        paid_at: sv(), paid_by: u,
      })] },
    },
    invoices: {
      seed: (c) => ({
        clinic_id: c, status: 'open', total: 900, items: [], day: T,
        created_by: 'x', paid_amount: 0,
      }),
      reader: 'Кассир',
      create: { by: 'Кассир', writes: (c, u) => [set('invoices', `iso-inv-new-${c}`, {
        clinic_id: c, patient_name: 'Петров', items: [], total: 900, status: 'open',
        day: T, created_by: u, created_at: sv(), paid_amount: 0, ...inShift(c),
      })] },
      // Аннулирование — под правом скидки (Администратор).
      update: { by: 'Администратор', writes: (c, u) => [upd('invoices', docId('invoices', c), {
        status: 'cancelled', cancel_reason: 'Выставлен ошибочно',
        cancelled_by: u, cancelled_at: sv(),
      })] },
    },
    services: {
      seed: (c) => ({ clinic_id: c, name: 'Приём', price: 1000, active: true }),
      reader: 'Регистратор',
      create: { by: 'Ресепшен', writes: (c) => [set('services', `iso-svc-new-${c}`, {
        clinic_id: c, name: 'УЗИ', price: 1500, active: true,
      })] },
      update: { by: 'Ресепшен', writes: (c) => [upd('services', docId('services', c), { price: 1100 })] },
    },
    service_materials: {
      seed: (c) => ({ clinic_id: c, service_id: 's1', product_id: 'pr', qty_per_service: 1 }),
      reader: 'Ресепшен',
      create: { by: 'Ресепшен', writes: (c) => [set('service_materials', `iso-sm-new-${c}`, {
        clinic_id: c, service_id: 's2', product_id: 'pr', qty_per_service: 2,
      })] },
      update: { by: 'Ресепшен', writes: (c) => [upd('service_materials', docId('service_materials', c), {
        qty_per_service: 3,
      })] },
    },
    cash_shifts: {
      id: (c) => SH(c),
      seed: null,
      reader: 'Кассир',
      // Открытие — только пакетом с замком кассы.
      create: { by: 'Кассир', writes: (c, u) => openShiftWrites(c, u, `${c}-sh2`, `${c}__iso2`) },
      // Закрытие той же смены — со снимком и освобождением замка.
      update: { by: 'Кассир', writes: (c, u) => [
        upd('cash_shifts', `${c}-sh2`, closeShiftPatch(u)),
        upd('cash_registers', `${c}__iso2`, {
          open_shift_id: null, last_counted: 0, last_closed_shift_id: `${c}-sh2`,
          updated_by: u, updated_at: sv(),
        }),
      ] },
    },
    cash_registers: {
      id: (c) => REG(c),
      seed: null,
      reader: 'Кассир',
      // Вторую кассу заводит супер-админ.
      create: { by: 'Супер-админ', writes: (c) => [set('cash_registers', `${c}__iso3`, {
        clinic_id: c, name: 'Касса 3', open_shift_id: null,
      })] },
      // Правка кассы — только замок, пакетом с открытием смены.
      update: { by: 'Кассир', writes: (c, u) => openShiftWrites(c, u, `${c}-sh4`, `${c}__iso4`) },
    },
    cash_adjustments: {
      seed: (c) => ({
        clinic_id: c, type: 'deposit', amount: 100, method: 'cash', reason: 'Размен',
        day: T, created_by: 'x', ...inShift(c),
      }),
      reader: 'Кассир',
      create: { by: 'Кассир', writes: (c, u) => [set('cash_adjustments', `iso-adj-new-${c}`, {
        clinic_id: c, type: 'deposit', amount: 200, method: 'cash', reason: 'Размен денег',
        day: T, created_by: u, created_at: sv(), ...inShift(c),
      })] },
      update: null, // неизменны для всех
    },
    kkm_shifts: {
      seed: (c) => ({ clinic_id: c, register_id: `${c}__old`, status: 'open', opened_by: 'x' }),
      reader: 'Кассир',
      create: { by: 'Кассир', writes: (c, u) => kkmOpenWrites(c, u, `${c}-kkm`, REG(c), set) },
      update: { by: 'Кассир', writes: (c, u) => [
        upd('kkm_shifts', `${c}-kkm`, {
          status: 'closed', closed_at: sv(), closed_by: u, z_number: '0001',
          z_totals: { cash: 0, card: 0, refunds: 0 },
        }),
        upd('kkm_locks', REG(c), { open_kkm_shift_id: null, updated_at: sv(), updated_by: u }),
      ] },
    },
    kkm_locks: {
      id: (c) => `${c}__kl`,
      seed: (c) => ({ clinic_id: c, open_kkm_shift_id: null, updated_by: 'x' }),
      reader: 'Кассир',
      create: { by: 'Кассир', writes: (c, u) => kkmOpenWrites(c, u, `${c}-kkm2`, `${c}__kl2`, set) },
      update: { by: 'Кассир', writes: (c, u) => kkmOpenWrites(c, u, `${c}-kkm3`, `${c}__kl`, upd) },
    },
    cash_withdrawals: {
      seed: (c) => ({
        clinic_id: c, amount: 100, reason: 'Инкассация', day: T, created_by: 'x', ...inShift(c),
      }),
      reader: 'Кассир',
      create: { by: 'Кассир', writes: (c, u) => [set('cash_withdrawals', `iso-wd-new-${c}`, {
        clinic_id: c, amount: 50, reason: 'Инкассация', day: T, created_by: u,
        created_at: sv(), ...inShift(c),
      })] },
      update: { by: 'Главный бухгалтер', writes: (c, u) => [upd('cash_withdrawals',
        docId('cash_withdrawals', c), storno(u))] },
    },
    cash_expenses: {
      seed: (c) => ({
        clinic_id: c, amount: 100, category: 'Канцелярия', method: 'cash', day: T,
        created_by: 'x', ...inShift(c),
      }),
      reader: 'Кассир',
      create: { by: 'Кассир', writes: (c, u) => [set('cash_expenses', `iso-ex-new-${c}`, {
        clinic_id: c, amount: 70, category: 'Хозтовары', method: 'cash', day: T,
        created_by: u, created_at: sv(), ...inShift(c),
      })] },
      update: { by: 'Главный бухгалтер', writes: (c, u) => [upd('cash_expenses',
        docId('cash_expenses', c), storno(u))] },
    },
    counters: {
      id: (c) => `${c}__patients`,
      seed: () => ({ seq: 10 }),
      reader: 'Регистратор',
      list: false,
      steal: false,
      create: { by: 'Регистратор', writes: (c) => [set('counters', `${c}__queue-iso`, { seq: 1 })] },
      update: { by: 'Регистратор', writes: (c) => [upd('counters', `${c}__patients`, { seq: 11 })] },
    },
    specialists: {
      id: (c) => uidIn(c, 'Врач'),
      seed: (c) => ({ clinic_id: c, full_name: 'Врач', role: 'Врач', disabled: false }),
      reader: 'Кассир',
      create: { by: 'Супер-админ', writes: (c) => [set('specialists', uidIn(c, 'Медсестра'), {
        clinic_id: c, full_name: 'Медсестра', role: 'Медсестра', disabled: false,
      })] },
      update: { by: 'Супер-админ', writes: (c) => [upd('specialists', uidIn(c, 'Врач'), {
        full_name: 'Врач (обновлено)', updated_at: sv(),
      })] },
    },
    document_issues: {
      seed: (c) => ({ clinic_id: c, number: '2026-000001', issued_by: 'x', kind: 'analysis' }),
      // Утверждённый результат по версии норм — его бланк и выдаётся.
      extra: (c) => [['analyses', `iso-an-appr-${c}`, {
        clinic_id: c, patient_id: pid(c), analysis_type_name: 'Коагулограмма',
        analysis_type_id: `iso-at-ver-${c}`, template_version: 1, status: 'approved',
        result: '', date: T, created_by: 'x',
      }]],
      reader: 'Лаборант',
      create: { by: 'Лаборант', writes: (c, u) => [
        set('counters', `${c}__docs-${ISO_YEAR}`, { seq: 1 }),
        set('document_issues', `${c}__docs-${ISO_YEAR}__1`, {
          clinic_id: c, number: `${ISO_YEAR}-000001`, seq: 1, year: ISO_YEAR,
          kind: 'issue', analysis_id: `iso-an-appr-${c}`, patient_id: pid(c),
          revision: 1, format: 'pdf', layout_version: 1,
          snapshot: { title: 'Коагулограмма' }, issued_by: u,
          issued_by_name: `Лаборант ${c}`, issued_at: sv(),
        }),
        // Фаза 4 (Q3): маркер «по результату бланк выдан» — тем же пакетом.
        set('lab_issue_markers', `iso-an-appr-${c}`, {
          clinic_id: c, analysis_id: `iso-an-appr-${c}`,
          issue_id: `${c}__docs-${ISO_YEAR}__1`, number: `${ISO_YEAR}-000001`,
          created_at: sv(), created_by: u,
        }),
      ] },
      update: null,
    },
    // Маркеры «по результату бланк выдан» (фаза 4, Q3). Маркер рождается
    // только тем же пакетом, что выдача: своё создание проверено строкой
    // document_issues (маркер в её пакете) и блоком фазы 4а; здесь чужие
    // пробуют создать маркер, прочитать, «увести» и стереть. Правки нет ни
    // у кого.
    lab_issue_markers: {
      seed: (c) => ({
        clinic_id: c, analysis_id: 'iso-lim-x', issue_id: `${c}__docs-${ISO_YEAR}__77`,
        number: `${ISO_YEAR}-000077`, created_by: 'x', created_at: Timestamp.now(),
      }),
      reader: 'Лаборант',
      create: null,
      update: null,
    },
    // Журнал доступа к медданным (фаза 3): пишет любой сотрудник о себе,
    // читает держатель audit.read; правки нет ни у кого.
    access_log: {
      seed: (c) => ({ clinic_id: c, uid: 'x', patient_id: pid(c), action: 'view', at: Timestamp.now() }),
      reader: 'Директор',
      create: { by: 'Медсестра', writes: (c, u) => [set('access_log', `iso-al-new-${c}`, {
        clinic_id: c, uid: u, patient_id: pid(c), action: 'view', at: sv(),
      })] },
      update: null,
    },
    client_errors: {
      seed: (c) => ({ clinic_id: c, uid: 'x', message: 'boom' }),
      reader: 'Супер-админ',
      create: { by: 'Медсестра', writes: (c, u) => [set('client_errors', `iso-ce-new-${c}`, {
        clinic_id: c, uid: u, message: 'Сбой экрана',
      })] },
      update: null,
    },
    staff: {
      id: (c) => uidIn(c, 'Медсестра'),
      seed: null,
      reader: 'Супер-админ',
      // С фазы 5б — пакетом «профиль + запись журнала» (PHASE5_TZ 4.2):
      // журнал клиники профиля, change_id — id этой записи. Чужой пишет тот
      // же пакет, что свой, — как пишет клиент.
      create: { by: 'Супер-админ', writes: (c, u) => isoStaffWrites(c, u, 'create',
        `iso_${sideOf(c)}_new`, {
          clinic_id: c, full_name: 'Новый сотрудник', role: 'Медсестра',
          permissions: CATALOG_ROLES['Медсестра'], is_superuser: false, disabled: false,
        }) },
      update: { by: 'Супер-админ', writes: (c, u) => isoStaffWrites(c, u, 'update',
        uidIn(c, 'Медсестра'), { full_name: 'Медсестра (обновлено)' }) },
      // «Увод» к себе — тоже с журналом клиники, КУДА уводят, и верной парой
      // clinic_id: отказ — из-за того, что профиль чужой.
      stealWrites: (c, u, thief) => isoStaffWrites(thief, u, 'update', uidIn(c, 'Медсестра'),
        { clinic_id: thief }, { clinic_id: { from: c, to: thief } }),
    },
    // История входов (фаза 5в): запись — сам о своём входе, id — uid__auth_time
    // (тестовый токен — auth_time 0); читают супер своей клиники и сам; правки
    // нет ни у кого. Чужой пишет тот же вход с клиникой жертвы — отказ.
    login_events: {
      seed: (c) => ({
        uid: 'x', clinic_id: c, auth_time: 1, at: Timestamp.now(), outcome: 'ok',
        user_agent: 'Mozilla/5.0', build_id: 'b1', platform: 'web',
      }),
      reader: 'Супер-админ',
      create: { by: 'Медсестра', writes: (c, u) => [set('login_events', `${u}__0`, {
        uid: u, clinic_id: c, auth_time: 0, at: sv(), outcome: 'ok',
        user_agent: 'Mozilla/5.0', build_id: 'b1', platform: 'web',
      })] },
      update: null,
    },
    // Фото и факсимиле (фаза 5в): id — uid сотрудника; фото пишет супер своей
    // клиники, читает любой работающий сотрудник своей. Чужая клиника — ни
    // прочитать, ни написать фото, ни «увести» (клиника — из профиля).
    staff_media: {
      id: (c) => uidIn(c, 'Врач'),
      seed: (c) => ({
        clinic_id: c, photo_png: 'iVBORw0KGgo=', signature_png: 'iVBORw0KGgo=',
        updated_by: 'x', updated_at: Timestamp.now(),
      }),
      reader: 'Лаборант',
      create: { by: 'Супер-админ', writes: (c, u) => [set('staff_media', uidIn(c, 'Медсестра'), {
        clinic_id: c, photo_png: 'iVBORw0KGgo=', updated_by: u, updated_at: sv(),
      })] },
      update: { by: 'Супер-админ', writes: (c, u) => [upd('staff_media', uidIn(c, 'Врач'), {
        photo_png: 'iVBORw0KGgoAAAA=', updated_by: u, updated_at: sv(),
      })] },
    },
    // Роли клиники (фаза 5д): id — '<клиника>__<ключ>'; читает и пишет супер
    // своей клиники, каждая запись — с журналом (module 'roles'). Чужой пишет
    // тот же пакет, что свой; «увод» — правка clinic_id (id его не пускает).
    roles: {
      id: (c) => `${c}__iso_role`,
      seed: (c) => ({
        clinic_id: c, key: 'iso_role', name: 'Роль изоляции', permissions: ['patients.read'],
        base_role: null, archived: false, change_id: 'x', created_by: 'x',
        created_at: Timestamp.now(),
      }),
      reader: 'Супер-админ',
      create: { by: 'Супер-админ', writes: (c, u) => isoRoleWrites(c, u, 'create', `${c}__iso_new`, {
        clinic_id: c, key: 'iso_new', name: 'Новая роль', permissions: ['patients.read', 'visits.read'],
        base_role: 'Регистратор', archived: false, created_by: u, created_at: sv(),
        updated_by: u, updated_at: sv(),
      }) },
      update: { by: 'Супер-админ', writes: (c, u) => isoRoleWrites(c, u, 'update', `${c}__iso_role`, {
        name: 'Роль изоляции (правка)', updated_by: u, updated_at: sv(),
      }) },
    },
    audit: {
      seed: (c) => ({ clinic_id: c, created_by: 'x', action: 'create', created_at: Timestamp.now() }),
      reader: 'Директор',
      create: { by: 'Медсестра', writes: (c, u) => [set('audit', `iso-au-new-${c}`, {
        clinic_id: c, module: 'patients', entity: 'patient', action: 'update',
        created_by: u, created_at: sv(),
      })] },
      update: null,
    },
    analysis_types: {
      seed: (c) => ({ clinic_id: c, name: 'АЛТ', result_type: 'quantitative', active: true }),
      reader: 'Медсестра',
      create: { by: 'Ресепшен', writes: (c) => [set('analysis_types', `iso-at-new-${c}`, {
        clinic_id: c, name: 'АСТ', result_type: 'quantitative', active: true,
      })] },
      update: { by: 'Ресепшен', writes: (c) => [upd('analysis_types', docId('analysis_types', c), {
        unit: 'Ед/л',
      })] },
    },
    // Утверждённые версии норм (фаза 2): создаёт заведующий лабораторией
    // своей клиники одним пакетом с переводом вида на номер версии; правки
    // нет ни у кого. Виды для версий заводятся в before (extra): у
    // iso-at-ver-* уже есть v1, iso-at-ver2-* — черновик под v1.
    analysis_type_versions: {
      id: (c) => `iso-at-ver-${c}__v1`,
      seed: (c) => ({
        clinic_id: c, analysis_type_id: `iso-at-ver-${c}`, version: 1,
        snapshot: { name: 'Коагулограмма', result_type: 'panel' },
        ref_source: 'Инструкция к набору реагентов', ref_source_kind: 'reagent_insert',
        change_note: '', approved_by: 'x', approved_by_name: 'Заведующий',
        approved_at: Timestamp.now(),
      }),
      extra: (c) => [
        ['analysis_types', `iso-at-ver-${c}`, {
          clinic_id: c, name: 'Коагулограмма', result_type: 'panel', active: true,
          current_version: 1, current_version_id: `iso-at-ver-${c}__v1`,
        }],
        ['analysis_types', `iso-at-ver2-${c}`, {
          clinic_id: c, name: 'Печёночный тест', result_type: 'panel', active: true,
        }],
      ],
      reader: 'Медсестра',
      create: { by: 'Заведующий лабораторией', writes: (c, u) => [
        set('analysis_type_versions', `iso-at-ver2-${c}__v1`, {
          clinic_id: c, analysis_type_id: `iso-at-ver2-${c}`, version: 1,
          snapshot: { name: 'Печёночный тест', result_type: 'panel' },
          ref_source: 'Руководство к анализатору', ref_source_kind: 'analyzer_manual',
          change_note: '', approved_by: u,
          approved_by_name: `Заведующий лабораторией ${c}`, // = catalogStaff.full_name
          approved_at: sv(),
        }),
        upd('analysis_types', `iso-at-ver2-${c}`, {
          current_version: 1, current_version_id: `iso-at-ver2-${c}__v1`,
          updated_by: u, updated_at: sv(),
        }),
      ] },
      update: null, // неизменны для всех
    },
    icd_codes: {
      seed: (c) => ({ clinic_id: c, code: 'B18.2', name: 'Хронический вирусный гепатит C' }),
      reader: 'Медсестра',
      create: { by: 'Ресепшен', writes: (c) => [set('icd_codes', `iso-icd-new-${c}`, {
        clinic_id: c, code: 'K74.6', name: 'Цирроз печени',
      })] },
      update: { by: 'Ресепшен', writes: (c) => [upd('icd_codes', docId('icd_codes', c), {
        name: 'Хр. гепатит C',
      })] },
    },
    referral_kinds: {
      id: (c) => `${c}__iso`,
      seed: (c) => ({
        clinic_id: c, key: 'iso', name: 'Анализы', active: true, order: 0, created_by: 'x',
      }),
      reader: 'Медсестра',
      create: { by: 'Ресепшен', writes: (c, u) => [set('referral_kinds', `${c}__iso2`, {
        clinic_id: c, key: 'iso2', name: 'Вакцинация', active: true, order: 1,
        created_by: u, created_at: sv(),
      })] },
      update: { by: 'Ресепшен', writes: (c, u) => [upd('referral_kinds', `${c}__iso`, {
        name: 'Анализы крови', updated_by: u, updated_at: sv(),
      })] },
    },
    fibroscan_refs: {
      seed: (c) => ({ clinic_id: c, stage: 'F2', lsm_from: 7 }),
      reader: 'Медсестра',
      create: { by: 'Ресепшен', writes: (c) => [set('fibroscan_refs', `iso-fr-new-${c}`, {
        clinic_id: c, stage: 'F3', lsm_from: 9.5,
      })] },
      update: { by: 'Ресепшен', writes: (c) => [upd('fibroscan_refs', docId('fibroscan_refs', c), {
        lsm_from: 7.1,
      })] },
      // Единственный справочник, где удаление пока оставлено (п. 23 «Проверки
      // плана»): своя клиника удаляет, чужая — нет.
      del: 'Ресепшен',
    },
    product_categories: {
      seed: (c) => ({ clinic_id: c, name: 'Реагенты' }),
      reader: 'Медсестра',
      create: { by: 'Кладовщик', writes: (c) => [set('product_categories', `iso-pc-new-${c}`, {
        clinic_id: c, name: 'Расходники',
      })] },
      update: { by: 'Кладовщик', writes: (c) => [upd('product_categories',
        docId('product_categories', c), { name: 'Реагенты и наборы' })] },
    },
    expense_categories: {
      seed: (c) => ({ clinic_id: c, name: 'Канцелярия' }),
      reader: 'Медсестра',
      create: { by: 'Кассир', writes: (c) => [set('expense_categories', `iso-ec-new-${c}`, {
        clinic_id: c, name: 'Хозтовары',
      })] },
      update: { by: 'Кассир', writes: (c) => [upd('expense_categories',
        docId('expense_categories', c), { name: 'Канцтовары' })] },
    },
    clinics: {
      id: (c) => c,
      seed: null,
      reader: 'Медсестра',
      // Реестр клиник ведёт только владелец платформы; список закрыт всем
      // сотрудникам клиник, своя клиника читает только свой документ.
      list: false,
      steal: false,
      create: null,
      update: null,
    },
    // Реквизиты и логотип для чека и бланка (фаза 1): id — id клиники.
    // Заранее не заводятся: свой сотрудник читает ещё не созданные
    // настройки («не заданы», а не отказ), потом свой супер-админ их
    // заводит и правит; чужие — ни читать, ни писать, ни «увести».
    clinic_settings: {
      id: (c) => c,
      seed: null,
      reader: 'Медсестра',
      // С фазы 5д — пакетом с записью журнала настроек (ТЗ 4.5).
      create: { by: 'Супер-админ', writes: (c, u) => isoSettingsWrites(c, u, 'create', {
        clinic_id: c, legal_name: 'Клиника', short_code: 'ISO',
        created_by: u, created_at: sv(), updated_by: u, updated_at: sv(),
      }) },
      update: { by: 'Супер-админ', writes: (c, u) => isoSettingsWrites(c, u, 'update', {
        legal_name: 'Клиника (реквизиты)', updated_by: u, updated_at: sv(),
      }) },
    },
  };
  function docId(coll, c) {
    return ISO[coll].id ? ISO[coll].id(c) : `iso-${coll}-${c}`;
  }

  /** Записи — одним пакетом (одиночная запись — пакет из одной). */
  const commit = (uid, writes) => {
    const db = isoDb(uid);
    const b = writeBatch(db);
    for (const w of writes) {
      const ref = doc(db, w.coll, w.id);
      if (w.op === 'set') b.set(ref, w.data, w.merge ? { merge: true } : {});
      else b.update(ref, w.data);
    }
    return b.commit();
  };
  const denied = async (what, p) => {
    try { await assertFails(p); } catch (e) {
      throw new Error(`${what}: ожидался ОТКАЗ, а запрос прошёл (${e.message})`);
    }
  };
  const allowed = async (what, p) => {
    try { await assertSucceeds(p); } catch (e) {
      throw new Error(`${what}: ожидалось «разрешено», а пришёл отказ (${e.message})`);
    }
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      const db = cx.firestore();
      for (const [side, c] of Object.entries(SIDES)) {
        await setDoc(doc(db, 'clinics', c), {
          name: `Изоляция ${side}`, active: true, modules_v: 2, modules: ALL_MODULE_KEYS,
        });
        for (const role of ROLES) {
          await setDoc(doc(db, 'staff', uidOf(side, role)), catalogStaff(c, role));
        }
        // Касса с открытой сменой (на ней держатся деньги) и свободные кассы
        // для открытия смены и фискальной смены.
        await setDoc(doc(db, 'cash_shifts', SH(c)), {
          clinic_id: c, register_id: REG(c), day: T, opening_amount: 0,
          status: 'open', opened_by: 'x',
        });
        await setDoc(doc(db, 'cash_registers', REG(c)), {
          clinic_id: c, name: 'Основная касса', open_shift_id: SH(c),
          last_counted: null, last_closed_shift_id: null,
        });
        for (const r of ['iso2', 'iso4', 'kl', 'kl2']) {
          await setDoc(doc(db, 'cash_registers', `${c}__${r}`), {
            clinic_id: c, name: `Касса ${r}`, open_shift_id: null,
            last_counted: null, last_closed_shift_id: null,
          });
        }
        // Оплаченный приём — для «материал взят»; платёж — для возврата.
        await setDoc(doc(db, 'visits', `iso-vpaid-${c}`), {
          clinic_id: c, mrn: '1', patient_id: pid(c), patient_name: 'Иванов',
          status: 'paid', payment_id: `iso-vpaid-pay-${c}`, day: T, queue_number: 9,
          created_by: 'x',
        });
        await setDoc(doc(db, 'payments', `iso-vpaid-pay-${c}`), {
          ...ISO.payments.seed(c), visit_id: `iso-vpaid-${c}`,
        });
        await setDoc(doc(db, 'payments', `iso-pay2-${c}`), ISO.payments.seed(c));
        for (const [coll, spec] of Object.entries(ISO)) {
          // Документы, на которые опирается строка таблицы (вид версии норм).
          for (const [xc, xid, xdata] of spec.extra?.(c) ?? []) {
            await setDoc(doc(db, xc, xid), xdata);
          }
          if (!spec.seed) continue;
          await setDoc(doc(db, coll, docId(coll, c)), spec.seed(c));
        }
      }
    });
  });

  it('сторож: в таблице изоляции — КАЖДАЯ коллекция firestore.rules', () => {
    const inRules = ruleCollections(RULES_SRC);
    assert.ok(inRules.length >= 40,
      `разобрано всего ${inRules.length} коллекций правил — сломан разбор`);
    const missing = inRules.filter((c) => !(c in ISO));
    const extra = Object.keys(ISO).filter((c) => !inRules.includes(c));
    assert.deepEqual(missing, [],
      `нет проверки изоляции для: ${missing.join(', ')} — допишите строку в ISO `
      + '(test/rules/rules.test.js), иначе новая коллекция уйдёт в прод непроверенной');
    assert.deepEqual(extra, [],
      `в ISO есть коллекции, которых нет в правилах: ${extra.join(', ')}`);
  });

  it('сторож видит то, что охраняет: новая коллекция без строки в таблице', () => {
    const spoiled = RULES_SRC.replace('    match /clinics/{id} {',
      '    match /new_things/{id} {\n      allow read: if isActive();\n    }\n'
      + '    match /clinics/{id} {');
    assert.notEqual(spoiled, RULES_SRC, 'фрагмент для порчи не найден');
    const inSpoiled = ruleCollections(spoiled);
    assert.ok(inSpoiled.includes('new_things'));
    assert.ok(inSpoiled.filter((c) => !(c in ISO)).includes('new_things'));
    // Закомментированный match коллекцией не считается.
    assert.ok(!ruleCollections('// match /ghost/{id} {\n').includes('ghost'));
  });

  for (const coll of Object.keys(ISO).sort()) {
    for (const [victimSide, attackerSide] of [['a', 'b'], ['b', 'a']]) {
      const victim = SIDES[victimSide];
      const thief = SIDES[attackerSide];
      it(`${coll}: ${SIDE_NAME[attackerSide]} не видит и не пишет ${SIDE_NAME[victimSide]}, `
        + `${SIDE_NAME[victimSide]} работает у себя`, async () => {
        const spec = ISO[coll];
        const id = docId(coll, victim);
        const attackers = ROLES.map((r) => [r, uidOf(attackerSide, r)]);
        const own = (role) => uidOf(victimSide, role);
        const tag = (r, op) => `${coll} · ${SIDE_NAME[attackerSide]} «${r}» · ${op}`;

        // 1. Чужие: чтение, список, удаление, создание.
        await Promise.all(attackers.flatMap(([r, u]) => [
          denied(tag(r, 'get'), getDoc(doc(isoDb(u), coll, id))),
          ...(spec.list === false ? [] : [denied(tag(r, 'list'), getDocs(
            query(collection(isoDb(u), coll), where('clinic_id', '==', victim))))]),
          denied(tag(r, 'delete'), deleteDoc(doc(isoDb(u), coll, id))),
          denied(tag(r, 'create'), commit(u, spec.create
            ? spec.create.writes(victim, u)
            : [set(coll, `iso-probe-${coll}-${victim}`, { clinic_id: victim, probe: 1 })])),
        ]));

        // 2. Своя клиника читает, получает список и создаёт.
        await allowed(`${coll} · свой «${spec.reader}» · get`,
          getDoc(doc(isoDb(own(spec.reader)), coll, id)));
        if (spec.list !== false) {
          await allowed(`${coll} · свой «${spec.reader}» · list`, getDocs(query(
            collection(isoDb(own(spec.reader)), coll), where('clinic_id', '==', victim))));
        }
        if (spec.create) {
          await allowed(`${coll} · свой «${spec.create.by}» · create`,
            commit(own(spec.create.by), spec.create.writes(victim, own(spec.create.by))));
        }

        // 3. Чужие: правка тем же запросом и «увод» документа к себе.
        await Promise.all(attackers.flatMap(([r, u]) => [
          denied(tag(r, 'update'), commit(u, spec.update
            ? spec.update.writes(victim, u)
            : [upd(coll, id, { probe: 1 })])),
          ...(spec.steal === false ? [] : [denied(tag(r, 'steal'),
            commit(u, spec.stealWrites ? spec.stealWrites(victim, u, thief)
              : [upd(coll, id, { clinic_id: thief })]))]),
        ]));

        // 4. Своя клиника правит.
        if (spec.update) {
          await allowed(`${coll} · свой «${spec.update.by}» · update`,
            commit(own(spec.update.by), spec.update.writes(victim, own(spec.update.by))));
        }
        // 5. Удаление — только там, где оно ещё оставлено, и только своим.
        if (spec.del) {
          await allowed(`${coll} · свой «${spec.del}» · delete`,
            deleteDoc(doc(isoDb(own(spec.del)), coll, id)));
        }
      });
    }
  }

  // Изоляция через ССЫЛКИ: документ своей клиники, указывающий на чужой.
  describe('ссылки на чужую клинику', () => {
    it('платёж своей клиники не проводится через кассу и смену чужой', async () => {
      const u = uidOf('b', 'Кассир');
      const pay = (shift) => ({
        clinic_id: SIDES.b, patient_name: 'Петров',
        items: [{ service: 'Справка', price: 300, qty: 1 }], total: 300,
        method: 'cash', cash_amount: 300, card_amount: 0, transfer_amount: 0,
        status: 'paid', day: T, created_by: u, created_at: serverTimestamp(), ...shift,
      });
      await assertFails(setDoc(doc(isoDb(u), 'payments', 'iso-xref-pay1'), pay(inShift(SIDES.a))));
      await assertSucceeds(setDoc(doc(isoDb(u), 'payments', 'iso-xref-pay2'), pay(inShift(SIDES.b))));
    });

    it('начисление своей клиники на сотрудника чужой — отказ', async () => {
      const u = uidOf('b', 'Главный бухгалтер');
      const run = (performer) => setDoc(doc(isoDb(u), 'payroll_runs',
        `${SIDES.b}__${performer}__2026-10-01_2026-10-31`), {
        clinic_id: SIDES.b, performer_id: performer, from_iso: '2026-10-01',
        to_iso: '2026-10-31', percent: 10, amount: 1000, created_by: u,
      });
      await assertFails(run(uidOf('a', 'Врач')));
      await assertSucceeds(run(uidOf('b', 'Врач')));
    });

    it('назначение своей клиники не «оплачивается» приёмом чужой', async () => {
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        const db = cx.firestore();
        for (const [id, visitId] of [['iso-xref-o1', `iso-vpaid-${SIDES.a}`],
          ['iso-xref-o2', 'iso-xref-vb']]) {
          await setDoc(doc(db, 'orders', id), {
            clinic_id: SIDES.b, status: 'ordered', patient_id: pid(SIDES.a),
            patient_name: 'Иванов', visit_id: visitId, kind: 'analysis',
            analysis_type_name: 'АЛТ', day: T,
          });
        }
        // Тот же пациент записан и в клинике Б (зеркало: оплаченный приём Б).
        await setDoc(doc(db, 'visits', 'iso-xref-vb'), {
          clinic_id: SIDES.b, mrn: '1', patient_id: pid(SIDES.a), patient_name: 'Иванов',
          status: 'paid', payment_id: 'iso-xref-vb-pay', day: T, queue_number: 9,
          created_by: 'x',
        });
        await setDoc(doc(db, 'payments', 'iso-xref-vb-pay'), {
          ...ISO.payments.seed(SIDES.b), visit_id: 'iso-xref-vb',
        });
      });
      const lab = uidOf('b', 'Лаборант');
      // Клиники таблицы — с «Лабораторным процессом»: материал берут с
      // номером исследования из счётчика тем же пакетом (фаза 3).
      const ctr = `${SIDES.b}__lab-${ISO_YEAR}`;
      let seq = 0;
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        seq = (await getDoc(doc(cx.firestore(), 'counters', ctr))).data()?.seq ?? 0;
      });
      const collect = (orderId) => commit(lab, [
        set('counters', ctr, { seq: seq + 1, last_order_id: orderId }),
        upd('orders', orderId, {
          status: 'collected', study_no: seq + 1, study_year: ISO_YEAR,
          collected_by: lab, collected_by_name: `Лаборант ${SIDES.b}`, collected_at: sv(),
        }),
      ]);
      await assertFails(collect('iso-xref-o1'));
      await assertSucceeds(collect('iso-xref-o2'));
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// ФАЗА 1 «ИБН СИНА»: регистратура и касса на несколько анализов
// (docs/ibn_sina/PLAN.md: 2.3, 2.4, 3.1, 3.2, 3.5, «Фаза 1»).
//
// Посещение из нескольких услуг (visits.items) за модулем lab_reception,
// виды анализов в прайсе, настройки клиники (clinic_settings) и два флага
// кассы владельца платформы. Главное условие фазы: «Цадмир (основная)» не
// меняется — у неё нет ни модуля, ни флагов. Поэтому каждый новый отказ
// здесь стоит рядом с зеркалом «у клиники без модуля / без флага — как
// раньше», и наоборот.
//
// Клиники и сотрудники — свои (префикс p1-): флаги на клиниках, где
// держится остальной файл, перевернули бы чужие тесты. Роли — из
// role_catalog.dart (catalogStaff).
// ─────────────────────────────────────────────────────────────────────────────
describe('Фаза 1 «Ибн Сина»: регистратура и касса на несколько анализов', () => {
  const LAB = 'p1-lab'; // «Ибн Сина»: модуль lab_reception, касса открыта
  const LIVE = 'p1-live'; // как «Цадмир»: без модуля и без флагов, касса открыта
  const LABC = 'p1-lab-closed'; // «Ибн Сина»: касса закрыта, исключение выключено
  const LIVEC = 'p1-live-closed'; // как «Цадмир»: касса закрыта, флагов нет
  const OVT = 'p1-ov-true'; // касса закрыта, cash_override_allowed: true явно
  const PRC = 'p1-priced'; // касса закрыта, register_priced_when_cash_closed: true
  const NOREC = 'p1-norec'; // lab_reception без «Регистратуры»
  const RECLAB = 'p1-reclab'; // «Регистратура» + lab_reception, без «Кассы»
  const V1 = 'p1-v1'; // старый список модулей (самый дорогой документ) + lab_reception
  const FLAGS = 'p1-flags'; // запись флагов владельцем платформы
  const WITH_LAB = [...new Set([...ALL_MODULE_KEYS, 'lab_reception'])];
  const NO_LAB = ALL_MODULE_KEYS.filter((m) => m !== 'lab_reception');
  const regOf = (c) => `${c}__main`;
  const shiftOf = (c) => `${c}-sh`;
  const inShiftOf = (c) => ({ register_id: regOf(c), shift_id: shiftOf(c) });
  const sv = serverTimestamp;
  const OV = 'Касса закрыта, пациент уезжает в район';

  const P1_STAFF = {
    p1_regL: catalogStaff(LAB, 'Регистратор'),
    p1_recL: catalogStaff(LAB, 'Ресепшен'),
    p1_cashL: catalogStaff(LAB, 'Кассир'),
    p1_superL: catalogStaff(LAB, 'Супер-админ'),
    p1_regZ: catalogStaff(LIVE, 'Регистратор'),
    p1_cashZ: catalogStaff(LIVE, 'Кассир'),
    p1_superZ: catalogStaff(LIVE, 'Супер-админ'),
    p1_superLC: catalogStaff(LABC, 'Супер-админ'),
    p1_admLC: catalogStaff(LABC, 'Администратор'),
    p1_regLC: catalogStaff(LABC, 'Регистратор'),
    p1_superZC: catalogStaff(LIVEC, 'Супер-админ'),
    p1_admZC: catalogStaff(LIVEC, 'Администратор'),
    p1_regZC: catalogStaff(LIVEC, 'Регистратор'),
    p1_superT: catalogStaff(OVT, 'Супер-админ'),
    p1_regP: catalogStaff(PRC, 'Регистратор'),
    p1_cashP: catalogStaff(PRC, 'Кассир'),
    p1_superP: catalogStaff(PRC, 'Супер-админ'),
    p1_recV1: catalogStaff(V1, 'Ресепшен'),
  };
  const platformIn = (home) => ({
    ...catalogStaff(home, 'Супер-админ'), role: 'Владелец платформы', is_platform_admin: true,
  });
  P1_STAFF.p1_platZ = platformIn(LIVE);
  P1_STAFF.p1_platNR = platformIn(NOREC);
  P1_STAFF.p1_platRL = platformIn(RECLAB);

  // Пять анализов, у «Ревмотестов» — несколько видов и количество 2.
  const ITEMS5 = [
    { service_id: 'svc-oak', name: 'ОАК', price: 350, qty: 1, analysis_type_ids: ['at-oak'] },
    { service_id: 'svc-glu', name: 'Глюкоза крови', price: 200, qty: 1, analysis_type_ids: ['at-glu'] },
    { service_id: 'svc-alt', name: 'АЛТ', price: 250, qty: 1 },
    { service_id: 'svc-ast', name: 'АСТ', price: 250, qty: 1 },
    {
      service_id: 'svc-rheu', name: 'Ревмотесты', price: 900, qty: 2,
      analysis_type_ids: ['at-crp', 'at-rf', 'at-aslo'],
      referral: 'lab', referral_name: 'Лаборатория',
    },
  ];
  const OLD_ITEMS = [{ service_id: 'svc-fib', name: 'Фиброскан', price: 2500, qty: 1 }];
  const many = (n) => Array.from({ length: n }, (_, i) => ({
    service_id: `svc-${i}`, name: `Анализ ${i + 1}`, price: 100, qty: 1,
  }));
  const sumOf = (items) => items.reduce((a, it) => a + it.price * it.qty, 0);
  const itemsVisit = (c, uid, items = ITEMS5, over = {}) => ({
    clinic_id: c, mrn: 'P1-1', patient_id: `p1-pat-${c}`, patient_name: 'Асанова А.',
    birth_year: 1984, items, service_name: 'ОАК, Глюкоза крови +3',
    service_price: sumOf(items), status: 'awaiting_payment', queue_number: 1,
    day: dayKey(), created_by: uid, created_at: sv(), ...over,
  });
  const oldVisit = (c, uid, over = {}) => ({
    clinic_id: c, mrn: 'P1-2', patient_id: `p1-pat2-${c}`, patient_name: 'Бакиров Б.',
    birth_year: 1970, service_id: 'svc-fib', service_name: 'Фиброскан',
    service_price: 2500, status: 'awaiting_payment', queue_number: 2,
    day: dayKey(), created_by: uid, created_at: sv(), ...over,
  });
  // Оплата посещения из строк — ОДИН платёж, строка чека на строку
  // посещения (C3): тот же paysVisit / paysBack, что у приёма с одной услугой.
  const payLines = (items) => items.map((it) => ({
    service: it.name, price: it.price, qty: it.qty, service_id: it.service_id,
  }));
  const visitPayment = (c, uid, vid, items, over = {}) => ({
    clinic_id: c, patient_id: `p1-pat-${c}`, patient_name: 'Асанова А.', mrn: 'P1-1',
    visit_id: vid, items: payLines(items), total: sumOf(items), method: 'cash',
    cash_amount: sumOf(items), card_amount: 0, transfer_amount: 0, status: 'paid',
    day: dayKey(), created_by: uid, created_at: sv(), ...inShiftOf(c), ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      const db = cx.firestore();
      for (const [uid, data] of Object.entries(P1_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      const clinics = {
        [LAB]: { modules: WITH_LAB, cash_override_allowed: false },
        [LIVE]: { modules: NO_LAB },
        [LABC]: { modules: WITH_LAB, cash_override_allowed: false },
        [LIVEC]: { modules: NO_LAB },
        [OVT]: { modules: NO_LAB, cash_override_allowed: true },
        [PRC]: {
          modules: WITH_LAB, cash_override_allowed: false,
          register_priced_when_cash_closed: true,
        },
        [NOREC]: { modules: ['patients', 'lab_reception'] },
        [RECLAB]: { modules: ['patients', 'reception', 'lab_reception'] },
        [FLAGS]: { modules: NO_LAB },
      };
      for (const [c, extra] of Object.entries(clinics)) {
        await setDoc(doc(db, 'clinics', c), {
          name: `Клиника ${c}`, active: true, modules_v: 2, ...extra,
        });
      }
      // Старый документ клиники — как у действующих клиник в проде (без
      // modules_v, срок оплаты), плюс модуль строк.
      await setDoc(doc(db, 'clinics', V1), {
        name: 'Старый список + строки', active: true,
        modules: [...V1_MODULES, 'lab_reception'], paid_until: tsIn(30),
      });
      // Открытая касса — LAB, LIVE, V1; закрытая (замок пуст) — остальные.
      for (const c of [LAB, LIVE, V1]) {
        await setDoc(doc(db, 'cash_shifts', shiftOf(c)), {
          clinic_id: c, register_id: regOf(c), day: dayKey(), opening_amount: 0,
          status: 'open', opened_by: 'x',
        });
        await setDoc(doc(db, 'cash_registers', regOf(c)), {
          clinic_id: c, name: 'Основная касса', open_shift_id: shiftOf(c),
          last_counted: null, last_closed_shift_id: null,
        });
      }
      for (const c of [LABC, LIVEC, OVT, PRC]) {
        await setDoc(doc(db, 'cash_registers', regOf(c)), {
          clinic_id: c, name: 'Основная касса', open_shift_id: null,
          last_counted: null, last_closed_shift_id: null,
        });
        // Приём «ждёт оплаты» и проведённый платёж — для оплаты и возврата
        // исключением при закрытой кассе.
        await setDoc(doc(db, 'visits', `p1-ov-v-${c}`), {
          ...oldVisit(c, 'x', { service_price: 500 }), created_at: Timestamp.now(),
        });
        await setDoc(doc(db, 'payments', `p1-ov-paid-${c}`), {
          clinic_id: c, patient_name: 'Бакиров Б.',
          items: [{ service: 'Приём', price: 500, qty: 1 }], total: 500,
          method: 'cash', cash_amount: 500, card_amount: 0, transfer_amount: 0,
          status: 'paid', day: dayKey(), created_by: 'x', created_at: Timestamp.now(),
          register_id: regOf(c), shift_id: `${c}-old-sh`,
        });
      }
      // Посещения из строк, записанные раньше: смена статуса и оплата.
      for (const id of ['p1-v-pin1', 'p1-v-pin2', 'p1-v-short']) {
        await setDoc(doc(db, 'visits', id), {
          ...itemsVisit(LAB, 'p1_regL'), created_at: Timestamp.now(),
        });
      }
    });
  });

  describe('посещение из нескольких услуг (visits.items)', () => {
    it('регистратор «Ибн Сина» записывает 5 анализов, кассир берёт деньги одним платежом со строками', async () => {
      await assertSucceeds(setDoc(doc(ctx('p1_regL'), 'visits', 'p1-v-l1'),
        itemsVisit(LAB, 'p1_regL', ITEMS5, { register_id: regOf(LAB) })));
      await assertSucceeds(payVisitBatch('p1_cashL', 'p1-v-l1', 'p1-pay-l1',
        visitPayment(LAB, 'p1_cashL', 'p1-v-l1', ITEMS5)));
    });

    it('оплата при регистрации: Ресепшен записывает посещение и тут же проводит оплату (два шага, как клиент)', async () => {
      await assertSucceeds(setDoc(doc(ctx('p1_recL'), 'visits', 'p1-v-l2'),
        itemsVisit(LAB, 'p1_recL', ITEMS5, { register_id: regOf(LAB) })));
      await assertSucceeds(payVisitBatch('p1_recL', 'p1-v-l2', 'p1-pay-l2',
        visitPayment(LAB, 'p1_recL', 'p1-v-l2', ITEMS5, {
          method: 'mixed', splits: { cash: 1000, card: 1850 },
          cash_amount: 1000, card_amount: 1850,
        })));
    });

    // Запись и оплата ОДНИМ пакетом правилами не предусмотрены и для
    // посещения из строк: приём рождается только «ждёт оплаты» (S1), а
    // пакет судится по итоговому состоянию документа — «оплачен» уже на
    // создании. Клиент «оплаты при регистрации» пишет два шага (тест выше):
    // посещение «ждёт оплаты» без платежа — законное состояние, а не
    // фиктивная оплата.
    it('«запись + оплата» одним пакетом не проходит: приём рождается «ждёт оплаты» (S1)', async () => {
      const db = ctx('p1_recL');
      const b = writeBatch(db);
      b.set(doc(db, 'visits', 'p1-v-l3'),
        itemsVisit(LAB, 'p1_recL', ITEMS5, { register_id: regOf(LAB) }));
      b.set(doc(db, 'payments', 'p1-pay-l3'), visitPayment(LAB, 'p1_recL', 'p1-v-l3', ITEMS5));
      b.update(doc(db, 'visits', 'p1-v-l3'), { status: 'paid', payment_id: 'p1-pay-l3' });
      await assertFails(b.commit());
    });

    it('прежний приём с одной услугой записывается и оплачивается как раньше — в «Цадмир» и в «Ибн Сина»', async () => {
      for (const [c, reg, cash] of [[LIVE, 'p1_regZ', 'p1_cashZ'], [LAB, 'p1_regL', 'p1_cashL']]) {
        const vid = `p1-v-old-${c}`;
        await assertSucceeds(setDoc(doc(ctx(reg), 'visits', vid),
          oldVisit(c, reg, { register_id: regOf(c) })));
        await assertSucceeds(payVisitBatch(cash, vid, `p1-pay-old-${c}`,
          visitPayment(c, cash, vid, OLD_ITEMS)));
      }
      // items: null — тоже прежний приём.
      await assertSucceeds(setDoc(doc(ctx('p1_regZ'), 'visits', 'p1-v-old-null'),
        oldVisit(LIVE, 'p1_regZ', { register_id: regOf(LIVE), items: null })));
    });

    it('«Цадмир» без модуля: посещение из строк не записать прямым запросом — ни регистратору, ни супер-админу, ни владельцу платформы', async () => {
      for (const uid of ['p1_regZ', 'p1_superZ', 'p1_platZ']) {
        await assertFails(setDoc(doc(ctx(uid), 'visits', `p1-v-z-${uid}`),
          itemsVisit(LIVE, uid, ITEMS5, { register_id: regOf(LIVE) })));
      }
      // Зеркало: та же роль, тот же документ — в клинике с модулем.
      await assertSucceeds(setDoc(doc(ctx('p1_regL'), 'visits', 'p1-v-l-mirror'),
        itemsVisit(LAB, 'p1_regL', ITEMS5, { register_id: regOf(LAB) })));
    });

    it('модуль без «Регистратуры» строк не открывает (lab_reception требует reception)', async () => {
      // Владелец платформы проходит moduleOn('reception') всегда — поэтому
      // отказ ниже именно из-за зависимости модуля строк, а не из-за
      // закрытой регистратуры. Кассы у обеих клиник нет: цена не мешает.
      await assertFails(setDoc(doc(ctx('p1_platNR'), 'visits', 'p1-v-nr'),
        itemsVisit(NOREC, 'p1_platNR')));
      await assertSucceeds(setDoc(doc(ctx('p1_platRL'), 'visits', 'p1-v-rl'),
        itemsVisit(RECLAB, 'p1_platRL')));
    });

    it('строк 41, не список, пустой список, с service_id, без сводки или сводка длиннее 200 — отказ; 40 — проходит', async () => {
      const put = (id, over, items = ITEMS5) => setDoc(doc(ctx('p1_regL'), 'visits', id),
        itemsVisit(LAB, 'p1_regL', items, { register_id: regOf(LAB), ...over }));
      await assertFails(put('p1-v-b41', {}, many(41)));
      await assertSucceeds(put('p1-v-ok40', {}, many(40)));
      await assertFails(put('p1-v-bstr', { items: 'ОАК, Глюкоза' }));
      await assertFails(put('p1-v-bmap', { items: { a: 1 } }));
      await assertFails(put('p1-v-bempty', { items: [], service_price: 0 }));
      await assertFails(put('p1-v-bsid', { service_id: 'svc-oak' }));
      const noName = itemsVisit(LAB, 'p1_regL', ITEMS5, { register_id: regOf(LAB) });
      delete noName.service_name;
      await assertFails(setDoc(doc(ctx('p1_regL'), 'visits', 'p1-v-bnoname'), noName));
      await assertFails(put('p1-v-bname0', { service_name: '' }));
      await assertFails(put('p1-v-bname', { service_name: 'А'.repeat(201) }));
      await assertSucceeds(put('p1-v-name200', { service_name: 'А'.repeat(200) }));
      // Итог — честное число, как у прежнего приёма.
      await assertFails(put('p1-v-bprice', { service_price: '2850' }));
      await assertFails(put('p1-v-bneg', { service_price: -1 }));
      // Рождается только «ждёт оплаты» (S1) — и со строками.
      await assertFails(put('p1-v-bpaid', { status: 'paid' }));
    });

    it('смена статуса не переписывает строки: отмена, оплата, вызов в кабинет — отказ с правкой items; без неё — проходит', async () => {
      const reg = ctx('p1_regL');
      await assertFails(updateDoc(doc(reg, 'visits', 'p1-v-pin1'), {
        status: 'cancelled', cancel_reason: 'Ушёл', items: ITEMS5.slice(0, 2),
      }));
      await assertFails(updateDoc(doc(reg, 'visits', 'p1-v-pin1'), {
        status: 'cancelled', cancel_reason: 'Ушёл', items: deleteField(),
      }));
      // Вызов в кабинет — своя узкая правка, строки ею не трогаются.
      await assertFails(updateDoc(doc(reg, 'visits', 'p1-v-pin1'), {
        cabinet_id: 'cab-1', cabinet_name: 'Процедурный', items: ITEMS5.slice(0, 1),
      }));
      await assertSucceeds(updateDoc(doc(reg, 'visits', 'p1-v-pin1'), {
        cabinet_id: 'cab-1', cabinet_name: 'Процедурный', called_at: sv(),
        called_by: 'p1_regL',
      }));
      await assertSucceeds(updateDoc(doc(reg, 'visits', 'p1-v-pin1'), {
        status: 'cancelled', cancel_reason: 'Ушёл',
      }));
      // Оплата: полная сумма, но строки посещения «урезаны» тем же пакетом.
      await assertFails(payVisitBatch('p1_cashL', 'p1-v-pin2', 'p1-pay-pin2',
        visitPayment(LAB, 'p1_cashL', 'p1-v-pin2', ITEMS5), { items: ITEMS5.slice(0, 2) }));
      await assertSucceeds(payVisitBatch('p1_cashL', 'p1-v-pin2', 'p1-pay-pin2',
        visitPayment(LAB, 'p1_cashL', 'p1-v-pin2', ITEMS5)));
    });

    it('платёж меньше итога строк — отказ (paysBack не менялся): меньшая сумма только скидкой', async () => {
      await assertFails(payVisitBatch('p1_cashL', 'p1-v-short', 'p1-pay-short',
        visitPayment(LAB, 'p1_cashL', 'p1-v-short', ITEMS5.slice(0, 4))));
      await assertSucceeds(payVisitBatch('p1_cashL', 'p1-v-short', 'p1-pay-short2',
        visitPayment(LAB, 'p1_cashL', 'p1-v-short', ITEMS5)));
    });

    it('пределы: посещение из 40 строк записывается и оплачивается у клиники со старым списком модулей', async () => {
      const items = many(40);
      await assertSucceeds(setDoc(doc(ctx('p1_recV1'), 'visits', 'p1-v-v1'),
        itemsVisit(V1, 'p1_recV1', items, { register_id: regOf(V1) })));
      await assertSucceeds(payVisitBatch('p1_recV1', 'p1-v-v1', 'p1-pay-v1',
        visitPayment(V1, 'p1_recV1', 'p1-v-v1', items, {
          method: 'mixed', splits: { cash: 2000, card: 2000 },
          cash_amount: 2000, card_amount: 2000, day: dayKey(-1),
        })));
    });
  });

  describe('прайс: виды анализов и вид услуги (services)', () => {
    const svc = (over = {}) => ({ clinic_id: LAB, name: 'ОАК', price: 350, active: true, ...over });
    const put = (id, over) => setDoc(doc(ctx('p1_recL'), 'services', id), svc(over));
    const upd = (id, patch) => updateDoc(doc(ctx('p1_recL'), 'services', id), patch);
    const ids = (n) => Array.from({ length: n }, (_, i) => `at-${i}`);

    it('вид услуги из перечня и список видов анализов до 20 — проходят', async () => {
      for (const kind of ['analysis', 'consultation', 'procedure', 'other']) {
        await assertSucceeds(put(`p1-s-${kind}`, { kind, analysis_type_ids: ['at-oak'] }));
      }
      await assertSucceeds(put('p1-s-20', { kind: 'analysis', analysis_type_ids: ids(20) }));
      await assertSucceeds(put('p1-s-null', { kind: null, analysis_type_ids: null }));
      await assertSucceeds(put('p1-s-none', {}));
    });

    it('вид не из перечня, не строкой, 21 вид анализа, список строкой — отказ', async () => {
      await assertFails(put('p1-s-b1', { kind: 'surgery' }));
      await assertFails(put('p1-s-b2', { kind: 1 }));
      await assertFails(put('p1-s-b3', { kind: '' }));
      await assertFails(put('p1-s-b4', { analysis_type_ids: ids(21) }));
      await assertFails(put('p1-s-b5', { analysis_type_ids: 'at-oak' }));
      await assertFails(put('p1-s-b6', { analysis_type_ids: { a: 'at-oak' } }));
      // Прайс по-прежнему ведёт только services.manage.
      await assertFails(setDoc(doc(ctx('p1_regL'), 'services', 'p1-s-b7'),
        svc({ kind: 'analysis', analysis_type_ids: ['at-oak'] })));
    });

    it('правка: вид и список проверяются так же', async () => {
      await assertFails(upd('p1-s-analysis', { kind: 'lab' }));
      await assertFails(upd('p1-s-analysis', { analysis_type_ids: ids(21) }));
      await assertSucceeds(upd('p1-s-analysis', { kind: 'procedure' }));
      await assertSucceeds(upd('p1-s-analysis', { analysis_type_ids: ['at-1', 'at-2', 'at-3'] }));
    });
  });

  describe('настройки клиники (clinic_settings)', () => {
    const settings = (c, uid, over = {}) => ({
      clinic_id: c, legal_name: 'ОсОО «Клиника»', inn: '01234567891234',
      license_no: 'ЛС-0001', address: 'г. Бишкек, ул. Примерная, 1',
      phones: ['+996 555 000 001', '+996 312 000 002'], email: 'info@example.kg',
      logo_png: `iVBORw0KGgo${'A'.repeat(100)}`, head_name: 'Руководитель Р.',
      director_name: 'Директор Д.', lab_name: 'Клинико-диагностическая лаборатория',
      short_code: 'IBN', four_eyes: true, receipt_footer: 'Спасибо!',
      created_by: uid, created_at: sv(), updated_by: uid, updated_at: sv(), ...over,
    });
    // С фазы 5д — пакетом с записью журнала настроек (settingsWrite).
    const setS = (uid, c, over) => settingsWrite(uid, c, settings(c, uid, over), { create: true });
    const updS = (uid, c, patch) => settingsWrite(uid, c, {
      updated_by: uid, updated_at: sv(), ...patch,
    });
    const getS = (uid, c) => getDoc(doc(ctx(uid), 'clinic_settings', c));

    it('завести: регистратор, кассир и чужой супер-админ — отказ; свой супер-админ — да', async () => {
      await assertFails(setS('p1_regL', LAB));
      await assertFails(setS('p1_cashL', LAB));
      await assertFails(setS('p1_superZ', LAB));
      // Подложить свои реквизиты чужой клинике — тоже нет.
      await assertFails(setS('p1_superL', LIVE));
      await assertSucceeds(setS('p1_superL', LAB));
    });

    it('читают свои сотрудники; чужой супер-админ и чужой регистратор — нет', async () => {
      await assertSucceeds(getS('p1_regL', LAB));
      await assertSucceeds(getS('p1_cashL', LAB));
      await assertSucceeds(getDocs(query(collection(ctx('p1_cashL'), 'clinic_settings'),
        where('clinic_id', '==', LAB))));
      await assertFails(getS('p1_superZ', LAB));
      await assertFails(getS('p1_regZ', LAB));
      await assertFails(getDocs(query(collection(ctx('p1_superZ'), 'clinic_settings'),
        where('clinic_id', '==', LAB))));
    });

    it('правка: свой супер-админ — да; регистратор, кассир, чужой супер-админ — нет', async () => {
      await assertSucceeds(updS('p1_superL', LAB, { legal_name: 'ОсОО «Ибн Сина»' }));
      await assertFails(updS('p1_regL', LAB, { legal_name: 'Чужое' }));
      await assertFails(updS('p1_cashL', LAB, { legal_name: 'Чужое' }));
      await assertFails(updS('p1_superZ', LAB, { legal_name: 'Чужое' }));
    });

    it('владелец платформы читает и пишет настройки любой клиники', async () => {
      await assertSucceeds(getS('p1_platZ', LAB));
      await assertSucceeds(updS('p1_platZ', LAB, { receipt_footer: 'Будьте здоровы' }));
      await assertSucceeds(setS('p1_platZ', OVT));
    });

    it('настроек нет: свой сотрудник узнаёт «не заданы», а не получает отказ; чужой — отказ', async () => {
      const snap = await assertSucceeds(getS('p1_regZ', LIVE));
      assert.equal(snap.exists(), false);
      await assertFails(getS('p1_regL', LIVE));
    });

    it('ключи и размеры: логотип, код, ИНН, телефоны, «четыре глаза», подвал чека', async () => {
      const u = 'p1_superL';
      await assertFails(updS(u, LAB, { logo_png: 'A'.repeat(280001) }));
      await assertSucceeds(updS(u, LAB, { logo_png: 'A'.repeat(280000) }));
      // Грант медданных владельцу — будущая фаза, сейчас ключ чужой.
      await assertFails(updS(u, LAB, { platform_medical_read_until: Timestamp.now() }));
      await assertFails(updS(u, LAB, { stamp_png: 'AAAA' }));
      for (const bad of ['ib', 'I', 'IBNSINA', 'IB-1', 12]) {
        await assertFails(updS(u, LAB, { short_code: bad }));
      }
      await assertSucceeds(updS(u, LAB, { short_code: 'IS01' }));
      await assertFails(updS(u, LAB, { inn: 'ИНН123' }));
      await assertFails(updS(u, LAB, { inn: '1'.repeat(21) }));
      await assertFails(updS(u, LAB, { inn: 1234567 }));
      await assertSucceeds(updS(u, LAB, { inn: '1'.repeat(20) }));
      await assertFails(updS(u, LAB, { phones: ['1', '2', '3', '4', '5', '6'] }));
      await assertFails(updS(u, LAB, { phones: ['+996 555 000 001', '9'.repeat(41)] }));
      await assertFails(updS(u, LAB, { phones: ['1', '2', '3', '4', 996555] }));
      await assertFails(updS(u, LAB, { phones: '+996 555 000 001' }));
      await assertSucceeds(updS(u, LAB, { phones: ['1', '2', '3', '4', '9'.repeat(40)] }));
      await assertFails(updS(u, LAB, { four_eyes: 'да' }));
      await assertSucceeds(updS(u, LAB, { four_eyes: false }));
      await assertFails(updS(u, LAB, { receipt_footer: 'Я'.repeat(301) }));
      await assertFails(updS(u, LAB, { legal_name: 'Я'.repeat(201) }));
      await assertFails(updS(u, LAB, { legal_name: 7 }));
    });

    it('кто и когда — вошедший и время сервера; клиника и автор создания неизменны', async () => {
      const u = 'p1_superL';
      await assertFails(settingsWrite(u, LAB, {
        legal_name: 'Х', updated_by: 'p1_regL', updated_at: sv(),
      }));
      await assertFails(settingsWrite(u, LAB, {
        legal_name: 'Х', updated_by: u, updated_at: Timestamp.fromDate(new Date(2020, 0, 1)),
      }));
      await assertFails(settingsWrite(u, LAB, { legal_name: 'Х' }));
      await assertFails(updS(u, LAB, { clinic_id: LIVE }));
      await assertFails(updS(u, LAB, { created_by: 'p1_regL' }));
      // Создание: clinic_id не равен id документа, чужой автор — отказ.
      await assertFails(setS('p1_platZ', PRC, { clinic_id: LIVE }));
      await assertFails(setS('p1_platZ', PRC, { created_by: 'p1_superP' }));
      await assertSucceeds(setS('p1_platZ', PRC));
    });

    it('удалить настройки нельзя никому', async () => {
      await assertFails(deleteDoc(doc(ctx('p1_superL'), 'clinic_settings', LAB)));
      await assertFails(deleteDoc(doc(ctx('p1_platZ'), 'clinic_settings', LAB)));
    });
  });

  describe('флаги кассы в clinics (cash_override_allowed, register_priced_when_cash_closed)', () => {
    // С фазы 5б флаги кассы пишутся пакетом с записью журнала клиники
    // (clinicWrite): отказы ниже — из-за типа и автора, а не из-за журнала.
    const setFlags = (uid, c, patch) => clinicWrite(uid, c, {
      ...patch, updated_by: uid, updated_at: sv(),
    });

    it('ставит только владелец платформы, только bool', async () => {
      await assertSucceeds(setFlags('p1_platZ', FLAGS, { cash_override_allowed: false }));
      await assertSucceeds(setFlags('p1_platZ', FLAGS, { register_priced_when_cash_closed: true }));
      await assertSucceeds(setFlags('p1_platZ', FLAGS, {
        cash_override_allowed: true, register_priced_when_cash_closed: false,
      }));
      await assertFails(setFlags('p1_platZ', FLAGS, { cash_override_allowed: 'false' }));
      await assertFails(setFlags('p1_platZ', FLAGS, { cash_override_allowed: null }));
      await assertFails(setFlags('p1_platZ', FLAGS, { register_priced_when_cash_closed: 1 }));
      // Супер-админ клиники себе исключение не возвращает и платную запись
      // при закрытой кассе не включает.
      await assertFails(setFlags('p1_superL', LAB, { cash_override_allowed: true }));
      await assertFails(setFlags('p1_superL', LAB, { register_priced_when_cash_closed: true }));
    });

    it('новая клиника с флагами — только bool', async () => {
      const db = ctx('p1_platZ');
      await assertSucceeds(setDoc(doc(db, 'clinics', 'p1-new-ok'), {
        name: 'Новая', modules_v: 2, modules: WITH_LAB,
        cash_override_allowed: false, register_priced_when_cash_closed: true,
      }));
      await assertFails(setDoc(doc(db, 'clinics', 'p1-new-bad'), {
        name: 'Новая', modules_v: 2, modules: WITH_LAB, cash_override_allowed: 'нет',
      }));
    });
  });

  // Сценарий 7 владельца: «если касса закрыта, система не должна разрешать
  // проведение платежей и завершение финансовых операций». Одни и те же
  // запросы — в трёх клиниках с закрытой кассой, различие ТОЛЬКО во флаге.
  describe('касса закрыта: исключение «без смены» по флагу клиники (сценарий 7)', () => {
    const ops = (c, u) => ({
      'платёж': () => setDoc(doc(ctx(u), 'payments', `p1-ov-pay-${c}-${u}`), {
        clinic_id: c, patient_name: 'Бакиров Б.',
        items: [{ service: 'Справка', price: 500, qty: 1 }], total: 500,
        method: 'cash', cash_amount: 500, card_amount: 0, transfer_amount: 0,
        status: 'paid', day: dayKey(), created_by: u, created_at: sv(),
        register_id: regOf(c), override_reason: OV,
      }),
      'оплата приёма': () => payVisitBatch(u, `p1-ov-v-${c}`, `p1-ov-vpay-${c}-${u}`, {
        clinic_id: c, patient_name: 'Бакиров Б.', visit_id: `p1-ov-v-${c}`,
        items: [{ service: 'Фиброскан', price: 500, qty: 1 }], total: 500,
        method: 'cash', cash_amount: 500, card_amount: 0, transfer_amount: 0,
        status: 'paid', day: dayKey(), created_by: u, created_at: sv(),
        register_id: regOf(c), override_reason: OV,
      }),
      'возврат': () => {
        const db = ctx(u);
        const b = writeBatch(db);
        const rid = `p1-ov-rf-${c}-${u}`;
        b.set(doc(db, 'payment_refunds', rid), {
          clinic_id: c, payment_id: `p1-ov-paid-${c}`, amount: 100, cash_amount: 100,
          card_amount: 0, transfer_amount: 0, reason: 'Ошибочно проведён',
          refund_day: dayKey(), created_by: u, created_at: sv(),
          register_id: regOf(c), override_reason: OV,
        });
        b.update(doc(db, 'payments', `p1-ov-paid-${c}`), {
          refunded_amount: 100, last_refund_id: rid, refunded_cash: 100,
          refunded_card: 0, refunded_transfer: 0, refunded_by: u, refunded_at: sv(),
        });
        return b.commit();
      },
      'счёт (долг)': () => setDoc(doc(ctx(u), 'invoices', `p1-ov-inv-${c}-${u}`), {
        clinic_id: c, patient_name: 'Бакиров Б.', items: [], total: 900, status: 'open',
        day: dayKey(), created_by: u, created_at: sv(), paid_amount: 0,
        register_id: regOf(c), override_reason: OV,
      }),
      'расход': () => setDoc(doc(ctx(u), 'cash_expenses', `p1-ov-ex-${c}-${u}`), {
        clinic_id: c, amount: 70, category: 'Хозтовары', method: 'cash', day: dayKey(),
        created_by: u, created_at: sv(), register_id: regOf(c), override_reason: OV,
      }),
      'изъятие': () => setDoc(doc(ctx(u), 'cash_withdrawals', `p1-ov-wd-${c}-${u}`), {
        clinic_id: c, amount: 50, reason: 'Инкассация', day: dayKey(), created_by: u,
        created_at: sv(), register_id: regOf(c), override_reason: OV,
      }),
      'платная запись приёма': () => setDoc(doc(ctx(u), 'visits', `p1-ov-vc-${c}-${u}`),
        oldVisit(c, u, { register_id: regOf(c), override_reason: OV })),
    });
    // Внесение (cash_adjustments, deposit) исключения «без смены» не имеет
    // вовсе (depositOk → lockedShiftOk) — флаг его не касается.

    it('cash_override_allowed = false: супер-админ «Ибн Сина» с причиной от 10 знаков — отказ во всём', async () => {
      for (const [what, op] of Object.entries(ops(LABC, 'p1_superLC'))) {
        try { await assertFails(op()); } catch (e) {
          throw new Error(`${what}: ожидался отказ (${e.message})`);
        }
      }
    });

    it('cash_override_allowed = false: держатель cash.override (Администратор) — тоже отказ', async () => {
      const o = ops(LABC, 'p1_admLC');
      await assertFails(o['платёж']());
      await assertFails(o['оплата приёма']());
      await assertFails(o['платная запись приёма']());
    });

    it('поля нет («Цадмир»): исключение с причиной работает как раньше — во всём', async () => {
      for (const [what, op] of Object.entries(ops(LIVEC, 'p1_superZC'))) {
        try { await assertSucceeds(op()); } catch (e) {
          throw new Error(`${what}: ожидалось «разрешено» (${e.message})`);
        }
      }
      await assertSucceeds(ops(LIVEC, 'p1_admZC')['платёж']());
    });

    it('cash_override_allowed = true задан явно — как без поля', async () => {
      const o = ops(OVT, 'p1_superT');
      await assertSucceeds(o['платёж']());
      await assertSucceeds(o['возврат']());
      await assertSucceeds(o['платная запись приёма']());
    });
  });

  describe('касса закрыта: платная запись по флагу register_priced_when_cash_closed', () => {
    it('флаг true: регистратор записывает платное посещение без смены — со строками и с одной услугой', async () => {
      await assertSucceeds(setDoc(doc(ctx('p1_regP'), 'visits', 'p1-pc-items'),
        itemsVisit(PRC, 'p1_regP')));
      await assertSucceeds(setDoc(doc(ctx('p1_regP'), 'visits', 'p1-pc-old'),
        oldVisit(PRC, 'p1_regP', { register_id: regOf(PRC) })));
    });

    it('запись по флагу — не исключение: с причиной (без права cash.override или при выключенном исключении) — отказ', async () => {
      await assertFails(setDoc(doc(ctx('p1_regP'), 'visits', 'p1-pc-reason'),
        oldVisit(PRC, 'p1_regP', { override_reason: OV })));
      await assertFails(setDoc(doc(ctx('p1_superP'), 'visits', 'p1-pc-reason2'),
        oldVisit(PRC, 'p1_superP', { override_reason: OV })));
      // Причина НЕ строкой — тоже причина: ветка флага её не принимает
      // (раньше «не строка» уходила в ветку флага и записывалась).
      for (const [i, bad] of [[1, 12345678901], [2, true], [3, { why: OV }], [4, [OV]]]) {
        await assertFails(setDoc(doc(ctx('p1_regP'), 'visits', `p1-pc-reason-t${i}`),
          oldVisit(PRC, 'p1_regP', { register_id: regOf(PRC), override_reason: bad })));
      }
      // Зеркало: явный null — «без причины», запись по флагу проходит.
      await assertSucceeds(setDoc(doc(ctx('p1_regP'), 'visits', 'p1-pc-reason-null'),
        oldVisit(PRC, 'p1_regP', { register_id: regOf(PRC), override_reason: null })));
    });

    it('без флага платная запись при закрытой кассе — отказ, как раньше («Ибн Сина» и «Цадмир»)', async () => {
      await assertFails(setDoc(doc(ctx('p1_regLC'), 'visits', 'p1-pc-lc-items'),
        itemsVisit(LABC, 'p1_regLC', ITEMS5, { register_id: regOf(LABC) })));
      await assertFails(setDoc(doc(ctx('p1_regLC'), 'visits', 'p1-pc-lc-old'),
        oldVisit(LABC, 'p1_regLC', { register_id: regOf(LABC) })));
      await assertFails(setDoc(doc(ctx('p1_regZC'), 'visits', 'p1-pc-zc-old'),
        oldVisit(LIVEC, 'p1_regZC', { register_id: regOf(LIVEC) })));
      // Зеркало: приём без услуги кассы не требует — как раньше.
      const free = oldVisit(LIVEC, 'p1_regZC');
      delete free.service_id;
      delete free.service_name;
      delete free.service_price;
      await assertSucceeds(setDoc(doc(ctx('p1_regZC'), 'visits', 'p1-pc-zc-free'), free));
    });

    it('деньги по такому посещению — только в открытую смену', async () => {
      const pay = (u, over) => payVisitBatch(u, 'p1-pc-items', `p1-pc-pay-${u}`,
        visitPayment(PRC, u, 'p1-pc-items', ITEMS5, { shift_id: null, ...over }));
      // Смены нет: кассир — отказ; супер-админ исключением — отказ
      // (исключение у этой клиники выключено).
      await assertFails(pay('p1_cashP', {}));
      await assertFails(pay('p1_superP', { override_reason: OV }));
      // Кассир открыл смену — та же оплата проходит.
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        const db = cx.firestore();
        await setDoc(doc(db, 'cash_shifts', shiftOf(PRC)), {
          clinic_id: PRC, register_id: regOf(PRC), day: dayKey(), opening_amount: 0,
          status: 'open', opened_by: 'p1_cashP',
        });
        await updateDoc(doc(db, 'cash_registers', regOf(PRC)), { open_shift_id: shiftOf(PRC) });
      });
      await assertSucceeds(pay('p1_cashP', { shift_id: shiftOf(PRC) }));
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Отчёт 15 «Прибыльность услуг»: чтения вклада.
//
// Загрузчик (lib/features/finance/data/service_kpi_load.dart) решает ДО
// запроса, какие из четырёх коллекций читать (planServiceKpi), и читает
// каждую ровно так: collection(X).where('clinic_id', '==', клиника)
// .limit(kPeriodScanCeiling + 1). Правила ради отчёта не менялись, поэтому
// прод обязан пустить ровно то, что план называет «читать»: иначе владелец
// видит «не загрузилось» вместо вклада, а отказ уходит в журнал ошибок как
// сбой. И наоборот — тому, кому план читать не велит, правила обязаны
// отказать: план только «не спрашивать того, чего не дадут», граница здесь.
//
// Для каждой строки таблицы ниже — что решает план (комментарий) и что
// обязаны сделать правила. Каждый отказ имеет зеркало с тем же запросом и
// одним изменённым условием (роль, клиника, модуль), поэтому отказ — именно
// из-за проверяемого условия, а не из-за формы фикстуры.
//
// Фикстуры — свои клиники k15-*: база эмулятора общая со всем файлом и со
// storage.test.js. Наборы прав — ровно lib/core/auth/role_catalog.dart
// (ROLE_* выше); профили — как пишет StaffRepository.createStaff (ставка —
// setSalaryPercent), клиника — как ClinicsRepository.create + setModules,
// норма — ServiceMaterialsRepository.add, партия — приход
// WarehouseRepository, услуга — ServicesRepository.add.
// ─────────────────────────────────────────────────────────────────────────────
describe('Отчёт 15: чтения вклада', () => {
  const K15A = 'k15-a'; // все модули, оплачена
  const K15B = 'k15-b'; // вторая клиника, все модули
  const K15NOCOST = 'k15-nocost'; // выключены «Нормы расхода и себестоимость»
  // Выключен «Склад», а переключатель «Норм» остался включённым — ровно так
  // остаётся после выключения склада (зависимые владелец не трогает).
  const K15NOINV = 'k15-noinv';
  const K15LATE = 'k15-late'; // оплата истекла: режим «только просмотр»
  const K15OFF = 'k15-off'; // приостановлена владельцем платформы
  const K15_CLINICS = [K15A, K15B, K15NOCOST, K15NOINV, K15LATE, K15OFF];

  // kPeriodScanCeiling (lib/core/constants/period_scan.dart) + 1 — лимит,
  // с которым загрузчик узнаёт «прочитано не всё».
  const KPI_LIMIT = 5001;
  const KPI_COLLECTIONS = ['service_materials', 'stock_batches', 'staff', 'services'];

  // kAllModules (lib/core/auth/clinic_types.dart) — ALL_MODULES выше плюс
  // «ККМ» и «Финансы»: без «Финансов» отчётов у клиники нет вовсе.
  const K15_MODULES = [...ALL_MODULES, 'kkm', 'finance'];
  const ROLE_STOREKEEPER = ['inventory.read', 'inventory.manage', 'inventory.write_off'];

  const clinicDoc = (name, modules, over = {}) => ({
    name,
    type: 'hepatology',
    subtitle: 'Гепатологический центр',
    modules,
    modules_v: 2,
    modules_at: serverTimestamp(),
    active: true,
    paid_until: tsIn(30),
    created_at: serverTimestamp(),
    created_by: 'k15_platform',
    ...over,
  });

  const K15_CLINIC_DOCS = {
    [K15A]: clinicDoc('Клиника А (отчёт 15)', K15_MODULES),
    [K15B]: clinicDoc('Клиника Б (отчёт 15)', K15_MODULES),
    [K15NOCOST]: clinicDoc('Без норм расхода',
      K15_MODULES.filter((m) => m !== 'service_costing')),
    [K15NOINV]: clinicDoc('Без склада',
      K15_MODULES.filter((m) => m !== 'inventory')),
    [K15LATE]: clinicDoc('Оплата истекла', K15_MODULES, { paid_until: tsIn(-10) }),
    [K15OFF]: clinicDoc('Приостановлена', K15_MODULES, { active: false }),
  };

  /** Профиль так, как его пишет StaffRepository.createStaff. */
  const profile = (uid, clinic, role, permissions, over = {}) => ({
    full_name: `Сотрудник ${uid}`,
    email: `${uid}@k15.kg`,
    role,
    permissions,
    is_superuser: false,
    disabled: false,
    clinic_id: clinic,
    created_at: serverTimestamp(),
    created_by: 'k15_root',
    ...over,
  });

  const K15_STAFF = {
    k15_dir: profile('k15_dir', K15A, 'Директор', ROLE_DIRECTOR),
    // Директор ДО миграции финансовых прав (как directorOldA выше): только
    // dashboard.view — ветка плана и правила staff без payroll.manage.
    k15_dir_dash: profile('k15_dir_dash', K15A, 'Директор', ['dashboard.view', 'payments.read']),
    k15_acc: profile('k15_acc', K15A, 'Главный бухгалтер', ROLE_ACCOUNTANT),
    k15_store: profile('k15_store', K15A, 'Кладовщик', ROLE_STOREKEEPER),
    k15_cash: profile('k15_cash', K15A, 'Кассир', ROLE_CASHIER),
    // Кассир, у которого в СОХРАНЁННЫХ правах осталась одна касса (так
    // выглядит профиль с расхождением прав и роли, см. withStalePermissions).
    // В каталоге ролей такого набора нет; он нужен, чтобы проверить ветку
    // плана `can('payments.create')` отдельно от `services.read`.
    k15_payonly: profile('k15_payonly', K15A, 'Кассир', ['payments.create']),
    // Врач со ставкой — его ставку и читает отчёт (setSalaryPercent).
    k15_doc: profile('k15_doc', K15A, 'Врач', ROLE_DOCTOR, {
      salary_percent: 20, updated_by: 'k15_root', updated_at: serverTimestamp(),
    }),
    k15_root: profile('k15_root', K15A, 'Супер-админ', [], { is_superuser: true }),
    k15_dirB: profile('k15_dirB', K15B, 'Директор', ROLE_DIRECTOR),
    k15_rootB: profile('k15_rootB', K15B, 'Супер-админ', [], { is_superuser: true }),
    k15_dir_nocost: profile('k15_dir_nocost', K15NOCOST, 'Директор', ROLE_DIRECTOR),
    k15_dir_noinv: profile('k15_dir_noinv', K15NOINV, 'Директор', ROLE_DIRECTOR),
    k15_dir_late: profile('k15_dir_late', K15LATE, 'Директор', ROLE_DIRECTOR),
    k15_dir_off: profile('k15_dir_off', K15OFF, 'Директор', ROLE_DIRECTOR),
    // Владелец платформы — как в README → Bootstrap: оба флага.
    k15_platform: profile('k15_platform', K15A, 'Супер-админ', [], {
      is_superuser: true, is_platform_admin: true,
    }),
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const [id, data] of Object.entries(K15_CLINIC_DOCS)) {
        await setDoc(doc(db, 'clinics', id), data);
      }
      for (const [uid, data] of Object.entries(K15_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      for (const cl of K15_CLINICS) {
        // Норма — ServiceMaterialsRepository.add.
        await setDoc(doc(db, 'service_materials', `${cl}-norm`), {
          clinic_id: cl,
          service_id: `${cl}-svc`,
          service_name: 'Фиброскан',
          product_id: `${cl}-gel`,
          product_name: 'Гель для УЗИ',
          qty_per_service: 20,
          unit: 'мл',
          created_by: 'k15_root',
          created_at: serverTimestamp(),
        });
        // Партия — приход WarehouseRepository (isIn).
        await setDoc(doc(db, 'stock_batches', `${cl}-batch`), {
          clinic_id: cl,
          product_id: `${cl}-gel`,
          qty: 5000,
          remaining: 4000,
          unit_cost: 0.7,
          expiry: '2027-12-31',
          supplier: 'Поставщик',
          date: dayKey(-5),
          created_by: 'k15_store',
          created_at: serverTimestamp(),
        });
        // Услуга — ServicesRepository.add.
        await setDoc(doc(db, 'services', `${cl}-svc`), {
          clinic_id: cl,
          name: 'Фиброскан',
          price: 2500,
          active: true,
          created_by: 'k15_root',
          created_at: serverTimestamp(),
        });
      }
    });
  });

  /** Ровно запрос FirestoreServiceKpiReader.query. */
  const kpiQuery = (uid, collectionName, clinic) => getDocs(query(
    collection(ctx(uid), collectionName),
    where('clinic_id', '==', clinic),
    limit(KPI_LIMIT),
  ));

  /**
   * Проверяет все четыре чтения: true — правила обязаны пустить (и вернуть
   * документы именно этой клиники), false — обязаны отказать.
   */
  const expectReads = async (uid, clinic, expected) => {
    for (const col of KPI_COLLECTIONS) {
      assert.ok(col in expected, `в ожидании нет коллекции ${col}`);
      if (expected[col]) {
        const snap = await assertSucceeds(kpiQuery(uid, col, clinic));
        // Пустой ответ здесь значил бы, что фикстура не дошла до запроса, и
        // «разрешено» проверяло бы пустую коллекцию.
        assert.ok(snap.size > 0, `${uid} → ${col}@${clinic}: пусто`);
        assert.ok(
          snap.docs.every((d) => d.data().clinic_id === clinic),
          `${uid} → ${col}@${clinic}: документ чужой клиники`,
        );
      } else {
        await assertFails(kpiQuery(uid, col, clinic));
      }
    }
  };

  const ALL = {
    service_materials: true, stock_batches: true, staff: true, services: true,
  };
  const NONE = {
    service_materials: false, stock_batches: false, staff: false, services: false,
  };

  describe('план «читать» — правила пускают', () => {
    it('директор (dashboard.view): нормы, партии, ставки, прайс', async () => {
      // План: всё loaded (inventory.read, dashboard.view, services.read).
      await expectReads('k15_dir', K15A, ALL);
    });

    it('директор только с dashboard.view: ставки — да, склад и прайс — нет', async () => {
      // План: rates loaded (dashboard.view), norms/prices denied (нет
      // inventory.read), catalog denied (нет services.read/payments.create).
      await expectReads('k15_dir_dash', K15A, {
        service_materials: false, stock_batches: false, staff: true, services: false,
      });
    });

    it('главный бухгалтер (payroll.manage без dashboard.view): всё', async () => {
      // План: ставки — по payroll.manage; склад и прайс — свои права.
      await expectReads('k15_acc', K15A, ALL);
    });

    it('супер-админ клиники: всё', async () => {
      await expectReads('k15_root', K15A, ALL);
    });

    it('ставка врача доходит до отчёта: salary_percent в выборке staff', async () => {
      const snap = await assertSucceeds(kpiQuery('k15_dir', 'staff', K15A));
      const docRow = snap.docs.find((d) => d.id === 'k15_doc');
      assert.ok(docRow, 'врача нет в выборке staff');
      assert.equal(docRow.data().salary_percent, 20);
    });

    it('владелец платформы в ДРУГОЙ клинике (ClinicScope.current = её id): всё', async () => {
      // План: is_superuser → все права; isPlatformAdmin → ставки. Правила:
      // isPlatform() на чтение, moduleOn владельца не ограничивает.
      await expectReads('k15_platform', K15B, ALL);
    });

    it('оплата истекла (только просмотр): чтения отчёта остаются', async () => {
      // План про оплату не знает и велит читать — значит, правила обязаны
      // пускать на чтение и после paid_until + 3 дня.
      await expectReads('k15_dir_late', K15LATE, ALL);
    });
  });

  describe('план «нет доступа» — правила отказывают (и пускают нужное)', () => {
    it('кладовщик (inventory.read): нормы и партии — да, ставки и прайс — нет', async () => {
      // План: norms/prices loaded, rates denied, catalog denied.
      await expectReads('k15_store', K15A, {
        service_materials: true, stock_batches: true, staff: false, services: false,
      });
    });

    it('кассир: прайс — да, партии и ставки — нет', async () => {
      // План: catalog loaded; prices и rates denied; norms denied (нормы
      // без цен склада ничего не дают). Правила нормы ему ОТКРЫВАЮТ — по
      // services.read: план здесь осознанно уже правил, отказа он не
      // получит, потому что не спрашивает.
      await expectReads('k15_cash', K15A, {
        service_materials: true, stock_batches: false, staff: false, services: true,
      });
    });

    it('только payments.create: прайс — да, остальное — нет', async () => {
      // Ветка плана can('payments.create') для прайса — ровно второе
      // условие правила services; норм без services.read/inventory.read нет.
      await expectReads('k15_payonly', K15A, {
        service_materials: false, stock_batches: false, staff: false, services: true,
      });
    });

    it('врач: ни одного из четырёх чтений', async () => {
      // План: всё denied. Свой профиль врач читает по id, но не списком.
      await expectReads('k15_doc', K15A, NONE);
    });
  });

  describe('чужая клиника — отказ в обе стороны', () => {
    it('директор клиники Б не читает клинику А', async () => {
      await expectReads('k15_dirB', K15A, NONE);
    });

    it('директор клиники А не читает клинику Б', async () => {
      await expectReads('k15_dir', K15B, NONE);
    });

    it('супер-админ клиники Б не читает клинику А', async () => {
      // is_superuser — власть ВНУТРИ своей клиники, не над клиниками.
      await expectReads('k15_rootB', K15A, NONE);
    });

    it('зеркало: каждый читает СВОЮ клинику', async () => {
      await expectReads('k15_dirB', K15B, ALL);
      await expectReads('k15_rootB', K15B, ALL);
    });
  });

  describe('модули клиники', () => {
    it('«Нормы расхода» выключены: нормы — отказ, остальное читается', async () => {
      // План: norms/prices moduleOff (партии без норм не читаются, хотя
      // правила их пускают), rates и catalog loaded.
      await expectReads('k15_dir_nocost', K15NOCOST, {
        service_materials: false, stock_batches: true, staff: true, services: true,
      });
    });

    it('«Склад» выключен: партии — отказ, и нормы тоже (зависимость)', async () => {
      // Переключатель норм в документе включён, но без склада правила
      // (moduleDepsOk) его не признают — как и клиент (effectiveModules),
      // поэтому план и здесь говорит moduleOff, а не «читать».
      await expectReads('k15_dir_noinv', K15NOINV, {
        service_materials: false, stock_batches: false, staff: true, services: true,
      });
    });

    it('зеркало: тот же директор при включённых модулях читает нормы и партии', async () => {
      await expectReads('k15_dir', K15A, ALL);
    });

    it('владелец платформы модулем не ограничен — moduleOff плана не отказ правил', async () => {
      // Клиент берёт модули из документа выбранной клиники и норм не
      // читает (moduleOff — «у клиники этого нет»); правила владельцу
      // прочитали бы. Расхождение в безопасную сторону: меньше, чем можно.
      await expectReads('k15_platform', K15NOCOST, ALL);
      await expectReads('k15_platform', K15NOINV, ALL);
    });
  });

  describe('приостановленная клиника', () => {
    it('директор приостановленной клиники не читает ничего из четырёх', async () => {
      await expectReads('k15_dir_off', K15OFF, NONE);
    });

    it('зеркало: владелец платформы приостановленную клинику читает', async () => {
      await expectReads('k15_platform', K15OFF, ALL);
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// ФАЗА 2 «ИБН СИНА»: конструктор бланков и утверждение норм
// (docs/ibn_sina/PLAN.md: 2.1 вариант 2, 2.5, 2.7, 3.1, 3.2, 3.5, «Фаза 2»;
// контракты L1–L5 фазы 2).
//
// Шаблон бланка — тот же вид анализа (analysis_types) с необязательными
// полями. Нормы действуют только из УТВЕРЖДЁННОЙ версии
// (analysis_type_versions): её создаёт держатель ЯВНОГО lab.refs.approve в
// клинике с lab_workflow, одним пакетом с переводом вида на её номер.
// Результат ссылается на вид и версию (analysis_type_id, template_version).
// Главное условие фазы: «Цадмир (основная)» не меняется — у неё нет
// lab_workflow, её виды и результаты старой формы пишутся как раньше.
// Поэтому каждый новый отказ стоит рядом с зеркалом «кому нужно —
// разрешено» тем же запросом с одним изменённым условием.
//
// Клиники и сотрудники — свои (префикс p2-). Каждый тест утверждения — на
// своём виде: номер версии растёт, и общий вид связал бы тесты порядком.
// Шаблоны в фикстурах — без единиц и норм: нормы не придумываются даже в
// тестах.
// ─────────────────────────────────────────────────────────────────────────────
describe('Фаза 2 «Ибн Сина»: конструктор бланков и утверждение норм', () => {
  const LAB = 'p2-lab'; // «Ибн Сина»: «Анализы» + lab_workflow
  const OTHER = 'p2-other'; // вторая лаборатория, та же схема
  const LIVE = 'p2-live'; // как «Цадмир (основная)»: «Анализы», без lab_workflow
  const NOAN = 'p2-noan'; // lab_workflow включён, «Анализы» выключены
  const WITH_LW = [...new Set([...ALL_MODULE_KEYS, 'lab_workflow'])];
  const NO_LW = ALL_MODULE_KEYS.filter((m) => !['lab_workflow', 'lab_reception'].includes(m));
  const sv = serverTimestamp;
  const T = dayKey();

  // Заведующий — фикстурой ROLE_LAB_HEAD (зеркало role_catalog.dart, его
  // сверяет тест «L4» ниже), а не catalogStaff: тесты правил не должны
  // молча проверять другой набор прав, если каталог разойдётся с контрактом.
  const head = (c, extra = {}) => ({
    clinic_id: c, role: 'Заведующий лабораторией', full_name: `Заведующий ${c}`,
    permissions: ROLE_LAB_HEAD, is_superuser: false, disabled: false, ...extra,
  });
  const platformIn = (home, extra = {}) => ({
    ...catalogStaff(home, 'Супер-админ'), role: 'Владелец платформы',
    is_platform_admin: true, ...extra,
  });
  const P2_STAFF = {
    p2_head: head(LAB),
    p2_headOther: head(OTHER),
    p2_headLive: head(LIVE),
    p2_headNoAn: head(NOAN),
    p2_headOff: head(LAB, { disabled: true }),
    p2_super: catalogStaff(LAB, 'Супер-админ'),
    // Супер-админ, выдавший себе явный код: это смена прав (журнал), и
    // тогда он утверждает — как любой держатель кода.
    p2_superCode: catalogStaff(LAB, 'Супер-админ', { permissions: ['lab.refs.approve'] }),
    p2_platform: platformIn(LAB),
    p2_platformCode: platformIn(LAB, { permissions: ['lab.refs.approve'] }),
    p2_platformLive: platformIn(LIVE, { permissions: ['lab.refs.approve'] }),
    p2_lab: catalogStaff(LAB, 'Лаборант'),
    p2_labLive: catalogStaff(LIVE, 'Лаборант'),
    p2_reception: catalogStaff(LAB, 'Ресепшен'),
    p2_receptionLive: catalogStaff(LIVE, 'Ресепшен'),
    p2_nurse: catalogStaff(LAB, 'Медсестра'),
    p2_nurseOther: catalogStaff(OTHER, 'Медсестра'),
  };

  // Снимок шаблона — без единиц и норм.
  const snapshotOf = (name) => ({
    name, result_type: 'panel', code: 'COAG', sections: ['Гемостаз'],
    components: [{
      code: 'PT', name: 'Протромбиновое время', section: 'Гемостаз', order: 1,
      value_type: 'number',
    }],
  });
  const versionDoc = (c, typeId, n, uid, over = {}) => ({
    clinic_id: c, analysis_type_id: typeId, version: n,
    snapshot: snapshotOf('Коагулограмма'),
    ref_source: 'Инструкция к набору реагентов, лот 0001',
    ref_source_kind: 'reagent_insert', change_note: '',
    // Имя — ровно full_name профиля вошедшего: правила сверяют его с живым
    // профилем (как created_by_name журнала).
    approved_by: uid, approved_by_name: P2_STAFF[uid]?.full_name ?? 'Заведующий лабораторией',
    approved_at: sv(), ...over,
  });
  /** Пакет утверждения: версия N вида + перевод вида на неё. */
  const approve = (uid, c, typeId, n, {
    over = {}, typePatch = {}, vid = `${typeId}__v${n}`, withType = true, withVersion = true,
  } = {}) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    if (withVersion) {
      b.set(doc(db, 'analysis_type_versions', vid), versionDoc(c, typeId, n, uid, over));
    }
    if (withType) {
      b.update(doc(db, 'analysis_types', typeId), {
        current_version: n, current_version_id: `${typeId}__v${n}`,
        updated_by: uid, updated_at: sv(), ...typePatch,
      });
    }
    return b.commit();
  };
  const draftType = (c, name = 'Коагулограмма') => ({
    clinic_id: c, name, result_type: 'panel', options: [], active: true,
    code: 'COAG', components: [{ code: 'PT', name: 'Протромбиновое время' }],
    created_by: 'x', created_at: Timestamp.now(),
  });
  const approvedType = (c, typeId, n = 1) => ({
    ...draftType(c), current_version: n, current_version_id: `${typeId}__v${n}`,
  });
  const seededVersion = (c, typeId, n = 1) => ({
    ...versionDoc(c, typeId, n, 'x'), approved_at: Timestamp.now(),
  });
  // Черновики «Ибн Сина» — по одному на тест утверждения.
  const LAB_DRAFTS = [
    'p2-at-v1', 'p2-at-id', 'p2-at-by', 'p2-at-at', 'p2-at-key', 'p2-at-kind',
    'p2-at-src', 'p2-at-notype', 'p2-at-nover', 'p2-at-super', 'p2-at-plat',
    'p2-at-platcode', 'p2-at-labt', 'p2-at-foreign', 'p2-at-off', 'p2-at-patch',
    'p2-at-snap', 'p2-at-modlive', 'p2-at-sizes', 'p2-at-hdr', 'p2-at-note',
  ];
  // Виды «Ибн Сина» с уже утверждённой v1.
  const LAB_APPROVED = ['p2-at-v2', 'p2-at-reuse', 'p2-at-frozen', 'p2-at-res', 'p2-at-approved'];

  const result = (c, uid, over = {}) => ({
    clinic_id: c, patient_id: `p2-pat-${c}`, patient_name: 'Асанова А.',
    analysis_type_name: 'Коагулограмма', date: T, result: '', created_by: uid,
    created_at: sv(), ...over,
  });
  const voidPatch = (uid) => ({
    voided: true, void_reason: 'Внесено ошибочно', voided_by: uid, voided_at: sv(),
  });
  // С фазы 3 результат в клинике с lab_workflow рождается со статусом
  // процесса и только по назначению со взятым материалом (P3). Проверки
  // связи с видом и версией (L5) от этого не меняются — меняется форма
  // новой записи лаборатории.
  const P2_COLLECTED_AT = Timestamp.fromDate(new Date(Date.now() - 3600e3));
  const P2_YEAR = new Date().getUTCFullYear();
  const labNew = (u, over = {}) => result(LAB, u, {
    status: 'draft', order_id: 'p2-ord-col', study_no: 1, study_year: P2_YEAR,
    collected_at: P2_COLLECTED_AT, ...over,
  });
  // С фазы 4 новый результат лаборатории ТЕМ ЖЕ пакетом занимает замок
  // назначения result_id (Q2): один действующий результат на назначение.
  // Поэтому у каждой успешной записи — своё назначение (p2-ord-c<k>), а
  // отказы ниже приходят с правильной правкой назначения — по своей
  // причине, а не по замку.
  const labPut = (u, id, orderId, over = {}) => {
    const db = ctx(u);
    const b = writeBatch(db);
    b.set(doc(db, 'analyses', id), labNew(u, { order_id: orderId, ...over }));
    b.update(doc(db, 'orders', orderId), { status: 'in_progress', result_id: id });
    return b.commit();
  };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      const db = cx.firestore();
      for (const [uid, data] of Object.entries(P2_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      for (const oid of ['p2-ord-col', 'p2-ord-c1', 'p2-ord-c2', 'p2-ord-c3', 'p2-ord-c4']) {
        await setDoc(doc(db, 'orders', oid), {
          clinic_id: LAB, patient_id: `p2-pat-${LAB}`, patient_name: 'Асанова А.',
          kind: 'analysis', analysis_type_name: 'Коагулограмма', status: 'collected',
          day: T, study_no: 1, study_year: P2_YEAR, collected_at: P2_COLLECTED_AT,
          collected_by: 'x',
        });
      }
      const clinics = {
        [LAB]: WITH_LW,
        [OTHER]: WITH_LW,
        [LIVE]: NO_LW,
        [NOAN]: WITH_LW.filter((m) => !['analyses', 'orders', 'fibrosis_indices'].includes(m)),
      };
      for (const [c, modules] of Object.entries(clinics)) {
        await setDoc(doc(db, 'clinics', c), {
          name: `Клиника ${c}`, active: true, modules_v: 2, modules,
        });
      }
      for (const id of LAB_DRAFTS) await setDoc(doc(db, 'analysis_types', id), draftType(LAB));
      for (const id of LAB_APPROVED) {
        await setDoc(doc(db, 'analysis_types', id), approvedType(LAB, id));
        await setDoc(doc(db, 'analysis_type_versions', `${id}__v1`), seededVersion(LAB, id));
      }
      await setDoc(doc(db, 'analysis_types', 'p2-at-other'), approvedType(OTHER, 'p2-at-other'));
      await setDoc(doc(db, 'analysis_type_versions', 'p2-at-other__v1'),
        seededVersion(OTHER, 'p2-at-other'));
      await setDoc(doc(db, 'analysis_types', 'p2-at-other-draft'), draftType(OTHER));
      await setDoc(doc(db, 'analysis_types', 'p2-at-noan'), draftType(NOAN));
      // «Цадмир»: вид старой формы (как пишет AnalysisTypesRepository.add) и
      // черновик, который заведующий там утвердить не может.
      await setDoc(doc(db, 'analysis_types', 'p2-at-live'), {
        clinic_id: LIVE, name: 'Показатель Ц', result_type: 'quantitative',
        options: [], unit: 'ед.', ref_low: 1, ref_high: 2, active: true,
        created_by: 'x', created_at: Timestamp.now(),
      });
      // Черновики «Цадмир» — по одному на тест: общий вид связал бы тесты
      // порядком (проверка поломкой это поймала — без модуля первый тест
      // утверждал v1, и второй отказывал уже из-за занятого номера).
      await setDoc(doc(db, 'analysis_types', 'p2-at-live-draft'), draftType(LIVE));
      await setDoc(doc(db, 'analysis_types', 'p2-at-live-draft2'), draftType(LIVE));
      // Результаты.
      const seeded = (c, over = {}) => ({ ...result(c, 'x', over), created_at: Timestamp.now() });
      await setDoc(doc(db, 'analyses', 'p2-an-linked'),
        seeded(LAB, { analysis_type_id: 'p2-at-res', template_version: 1, result: '1' }));
      await setDoc(doc(db, 'analyses', 'p2-an-draft'),
        seeded(LAB, { analysis_type_id: 'p2-at-res', template_version: null, result: '1' }));
      await setDoc(doc(db, 'analyses', 'p2-an-legacy'), seeded(LIVE, { result: '40' }));
      await setDoc(doc(db, 'analyses', 'p2-an-legacy2'), seeded(LIVE, { result: '40' }));
      await setDoc(doc(db, 'analyses', 'p2-an-legacy-lab'), seeded(LAB, { result: '40' }));
      // Название вида — поле analysis_type (как пишет AnalysesRepository).
      await setDoc(doc(db, 'analyses', 'p2-an-live-typed'), seeded(LIVE, {
        analysis_type: 'Глюкоза', analysis_type_id: 'p2-at-live', result: '7',
      }));
      await setDoc(doc(db, 'analyses', 'p2-an-live-untyped'),
        seeded(LIVE, { analysis_type: 'Глюкоза', result: '7' }));
    });
  });

  describe('L4: роль «Заведующий лабораторией» и явное право lab.refs.approve', () => {
    it('ROLE_LAB_HEAD — ровно roleLabHead из role_catalog.dart; явный код — только у неё', () => {
      const cat = CATALOG_ROLES['Заведующий лабораторией'];
      assert.ok(cat, 'в role_catalog.dart нет роли «Заведующий лабораторией» (контракт L4)');
      assert.deepEqual([...cat].sort(), [...ROLE_LAB_HEAD].sort(),
        'фикстура ROLE_LAB_HEAD и каталог разошлись: тесты проверяли бы несуществующего сотрудника');
      // Фаза 3 (P3): проверку и утверждение результатов правила требуют
      // явным кодом — у заведующего они есть, у лаборанта нет.
      assert.ok(cat.includes('analyses.verify') && cat.includes('analyses.approve'),
        'analyses.verify / analyses.approve — у заведующего (фаза 3)');
      const holders = Object.entries(CATALOG_ROLES)
        .filter(([, perms]) => perms.includes('lab.refs.approve')).map(([r]) => r);
      assert.deepEqual(holders, ['Заведующий лабораторией'],
        'lab.refs.approve у роли, которая нормы утверждать не должна');
      for (const code of ['analyses.verify', 'analyses.approve']) {
        const who = Object.entries(CATALOG_ROLES)
          .filter(([, perms]) => perms.includes(code)).map(([r]) => r);
        assert.deepEqual(who, ['Заведующий лабораторией'],
          `${code} у роли, которая результаты утверждать не должна (лаборант — нет)`);
      }
    });
  });

  describe('L3: утверждение версии норм (analysis_type_versions)', () => {
    it('заведующий утверждает v1 одним пакетом с переводом вида', async () => {
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-v1', 1));
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        const db = cx.firestore();
        const t = (await getDoc(doc(db, 'analysis_types', 'p2-at-v1'))).data();
        assert.equal(t.current_version, 1);
        assert.equal(t.current_version_id, 'p2-at-v1__v1');
        const v = (await getDoc(doc(db, 'analysis_type_versions', 'p2-at-v1__v1'))).data();
        assert.equal(v.approved_by, 'p2_head');
        assert.equal(v.clinic_id, LAB);
      });
    });

    it('v2 после v1 — да; пропуск номера (v3 после v1) — нет', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-v2', 3));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-v2', 2));
    });

    it('номер не переиспользуется: v1 при утверждённой v1 — отказ', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-reuse', 1));
      await assertFails(approve('p2_head', LAB, 'p2-at-reuse', 1, { withType: false }));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-reuse', 2));
    });

    it('id версии — ровно <вид>__v<N>', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-id', 1, { vid: 'p2-at-id__v01' }));
      await assertFails(approve('p2_head', LAB, 'p2-at-id', 1, { vid: 'p2-at-id-v1' }));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-id', 1));
    });

    it('утвердивший — только сам вошедший', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-by', 1, { over: { approved_by: 'p2_lab' } }));
      await assertFails(approve('p2_head', LAB, 'p2-at-by', 1, { over: { approved_by_name: '' } }));
      await assertFails(approve('p2_head', LAB, 'p2-at-by', 1, { over: { approved_by_name: '   ' } }));
      // Чужое ФИО в версии — отказ: «Утвердил(а)» на бланке читает человек.
      await assertFails(approve('p2_head', LAB, 'p2-at-by', 1, {
        over: { approved_by_name: 'Врач Другой' },
      }));
      await assertFails(approve('p2_head', LAB, 'p2-at-by', 1, {
        over: { approved_by_name: 'Заведующий p2-other' },
      }));
      // Своё ФИО — да (то же, что в профиле; клиент пишет full_name.trim()).
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-by', 1, {
        over: { approved_by_name: P2_STAFF.p2_head.full_name },
      }));
    });

    it('время утверждения — серверное, не клиента', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-at', 1, { over: { approved_at: Timestamp.now() } }));
      await assertFails(approve('p2_head', LAB, 'p2-at-at', 1, { over: { approved_at: T } }));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-at', 1));
    });

    it('набор ключей версии закрыт', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-key', 1, { over: { status: 'approved' } }));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-key', 1));
    });

    it('вид источника — из закрытого списка; бумажный бланк источником не считается', async () => {
      for (const kind of ['paper_form', 'Бланк лаборатории', '', 'guidelines']) {
        await assertFails(approve('p2_head', LAB, 'p2-at-kind', 1, { over: { ref_source_kind: kind } }));
      }
      // Каждый из четырёх видов принимается (v1…v4 — по номеру на вид).
      const kinds = ['reagent_insert', 'analyzer_manual', 'guideline', 'lab_validation'];
      for (let i = 0; i < kinds.length; i++) {
        await assertSucceeds(approve('p2_head', LAB, 'p2-at-kind', i + 1,
          { over: { ref_source_kind: kinds[i] } }));
      }
    });

    it('источник нормы обязателен: от 3 до 300 символов', async () => {
      for (const src of ['ab', '      ', 'И'.repeat(301), 5, null]) {
        await assertFails(approve('p2_head', LAB, 'p2-at-src', 1, { over: { ref_source: src } }));
      }
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-src', 1, { over: { ref_source: 'Лот' } }));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-src', 2,
        { over: { ref_source: 'И'.repeat(300), change_note: 'Новый лот реагента' } }));
    });

    // Версия неизменна и видна в истории: примечание, записанное не строкой
    // или в мегабайт, исправить потом нечем. Проверка в versionCreateOk
    // работала, но ни один тест её не держал — снятие её оставляло набор
    // зелёным (проверка поломкой ревью фазы 2, X2).
    it('примечание к версии — строка не длиннее 500 символов', async () => {
      for (const note of ['X'.repeat(501), 5, true, null, ['Новый лот']]) {
        await assertFails(approve('p2_head', LAB, 'p2-at-note', 1, { over: { change_note: note } }));
      }
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-note', 1,
        { over: { change_note: 'X'.repeat(500) } }));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-note', 2, { over: { change_note: '' } }));
    });

    it('версия без перевода вида в том же пакете — отказ', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-notype', 1, { withType: false }));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-notype', 1));
    });

    it('перевод вида на номер без документа версии — отказ (заведующий, справочник, супер-админ)', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-nover', 1, { withVersion: false }));
      const bump = { current_version: 1, current_version_id: 'p2-at-nover__v1' };
      await assertFails(updateDoc(doc(ctx('p2_reception'), 'analysis_types', 'p2-at-nover'), bump));
      await assertFails(updateDoc(doc(ctx('p2_super'), 'analysis_types', 'p2-at-nover'), bump));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-nover', 1));
    });

    it('супер-админ без явного кода — отказ; тот же супер с кодом — да', async () => {
      await assertFails(approve('p2_super', LAB, 'p2-at-super', 1));
      await assertSucceeds(approve('p2_superCode', LAB, 'p2-at-super', 1));
    });

    it('владелец платформы без явного кода — отказ', async () => {
      await assertFails(approve('p2_platform', LAB, 'p2-at-plat', 1));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-plat', 1));
    });

    it('владелец платформы с кодом не освобождён от модуля: у его клиники без lab_workflow — отказ', async () => {
      await assertFails(approve('p2_platformLive', LIVE, 'p2-at-live-draft', 1));
      await assertSucceeds(approve('p2_platformCode', LAB, 'p2-at-platcode', 1));
    });

    it('лаборант — отказ', async () => {
      await assertFails(approve('p2_lab', LAB, 'p2-at-labt', 1));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-labt', 1));
    });

    it('заведующий ЧУЖОЙ клиники не утверждает вид этой клиники', async () => {
      await assertFails(approve('p2_headOther', OTHER, 'p2-at-foreign', 1));
      await assertFails(approve('p2_headOther', LAB, 'p2-at-foreign', 1));
      await assertSucceeds(approve('p2_headOther', OTHER, 'p2-at-other-draft', 1));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-foreign', 1));
    });

    it('«Цадмир»: без lab_workflow — отказ даже держателю явного кода', async () => {
      await assertFails(approve('p2_headLive', LIVE, 'p2-at-live-draft2', 1));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-modlive', 1));
    });

    it('lab_workflow без «Анализов» — отказ (вариант 2 PLAN 2.1)', async () => {
      await assertFails(approve('p2_headNoAn', NOAN, 'p2-at-noan', 1));
    });

    it('отключённый заведующий — отказ', async () => {
      await assertFails(approve('p2_headOff', LAB, 'p2-at-off', 1));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-off', 1));
    });

    it('пакет утверждения меняет в виде только номер версии', async () => {
      for (const typePatch of [
        { name: 'Другое название' },
        { components: [] },
        { updated_by: 'p2_lab' },
        { updated_at: Timestamp.now() },
      ]) {
        await assertFails(approve('p2_head', LAB, 'p2-at-patch', 1, { typePatch }));
      }
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-patch', 1));
    });

    it('снимок шаблона — карта', async () => {
      await assertFails(approve('p2_head', LAB, 'p2-at-snap', 1, { over: { snapshot: 'Коагулограмма' } }));
      await assertSucceeds(approve('p2_head', LAB, 'p2-at-snap', 1));
    });

    it('версию не правит и не удаляет никто', async () => {
      const ref = (uid) => doc(ctx(uid), 'analysis_type_versions', 'p2-at-frozen__v1');
      for (const uid of ['p2_head', 'p2_super', 'p2_superCode', 'p2_platform', 'p2_platformCode']) {
        await assertFails(updateDoc(ref(uid), { change_note: 'исправлено' }));
        await assertFails(setDoc(ref(uid), versionDoc(LAB, 'p2-at-frozen', 1, uid)));
        await assertFails(deleteDoc(ref(uid)));
      }
      await assertSucceeds(getDoc(ref('p2_head')));
    });

    it('версии читают свои и владелец платформы; чужая клиника — нет', async () => {
      const v = (uid, id) => doc(ctx(uid), 'analysis_type_versions', id);
      const listOf = (uid, c) => getDocs(query(collection(ctx(uid), 'analysis_type_versions'),
        where('clinic_id', '==', c)));
      await assertSucceeds(getDoc(v('p2_nurse', 'p2-at-res__v1')));
      await assertSucceeds(getDoc(v('p2_lab', 'p2-at-res__v1')));
      await assertSucceeds(listOf('p2_lab', LAB));
      await assertFails(getDoc(v('p2_nurseOther', 'p2-at-res__v1')));
      await assertFails(listOf('p2_nurseOther', LAB));
      await assertSucceeds(getDoc(v('p2_nurseOther', 'p2-at-other__v1')));
      await assertSucceeds(getDoc(v('p2_platform', 'p2-at-other__v1')));
      await assertSucceeds(listOf('p2_platform', OTHER));
    });
  });

  describe('L2: поля шаблона бланка в analysis_types', () => {
    const fullTemplate = (c, uid, over = {}) => ({
      clinic_id: c, name: 'Анализ мочи', result_type: 'panel', options: [], active: true,
      code: 'URINE', paper_title: 'Анализ мочи', material: 'Моча',
      sections: ['Физико-химические свойства', 'Микроскопия осадка'],
      header_fields: ['referred_by', 'institution', 'registered_at', 'material', 'method', 'analyzer'],
      signers: ['Исполнитель', 'Утвердил'],
      components: [
        { code: 'COLOR', name: 'Цвет', section: 'Физико-химические свойства', order: 1, value_type: 'text' },
        {
          code: 'PROT', name: 'Белок', section: 'Физико-химические свойства', order: 2,
          value_type: 'posneg', options: ['+', '−'], normal_options: [],
        },
        {
          code: 'LEU', name: 'Лейкоциты', section: 'Микроскопия осадка', order: 3,
          value_type: 'semi_quant', options: ['единичные', 'немного', 'много'],
          paper_label: '',
        },
      ],
      created_by: uid, created_at: sv(), ...over,
    });

    it('справочник (catalog.manage) заводит черновик шаблона со всеми полями', async () => {
      await assertSucceeds(setDoc(doc(ctx('p2_reception'), 'analysis_types', 'p2-at-tpl1'),
        fullTemplate(LAB, 'p2_reception')));
      await assertSucceeds(setDoc(doc(ctx('p2_head'), 'analysis_types', 'p2-at-tpl2'),
        fullTemplate(LAB, 'p2_head')));
    });

    // id черновика бланка — '<клиника>__<код>' (labBlankDocId). Без сверки
    // префикса справочник чужой клиники «занимал» id раньше хозяина, и
    // пакет «Заполнить черновики бланков» у хозяина отклонялся целиком.
    it('id черновика бланка <клиника>__<код> заводит только своя клиника', async () => {
      // Чужая клиника занимает id «Ибн Сина» — отказ (A→B и B→A).
      await assertFails(setDoc(doc(ctx('p2_headOther'), 'analysis_types', `${LAB}__SQ1`),
        fullTemplate(OTHER, 'p2_headOther', { code: 'SQ1' })));
      await assertFails(setDoc(doc(ctx('p2_reception'), 'analysis_types', `${OTHER}__SQ1`),
        fullTemplate(LAB, 'p2_reception', { code: 'SQ1' })));
      // «Цадмир» guessable: 'default'-подобный id живой клиники — тоже нет.
      await assertFails(setDoc(doc(ctx('p2_reception'), 'analysis_types', `${LIVE}__SQ1`),
        fullTemplate(LAB, 'p2_reception', { code: 'SQ1' })));
      // Зеркало: свой префикс — да, у обеих клиник.
      await assertSucceeds(setDoc(doc(ctx('p2_reception'), 'analysis_types', `${LAB}__SQ1`),
        fullTemplate(LAB, 'p2_reception', { code: 'SQ1' })));
      await assertSucceeds(setDoc(doc(ctx('p2_headOther'), 'analysis_types', `${OTHER}__SQ1`),
        fullTemplate(OTHER, 'p2_headOther', { code: 'SQ1' })));
    });

    it('черновик не рождается «утверждённым» — ни у кого', async () => {
      for (const uid of ['p2_reception', 'p2_super', 'p2_head', 'p2_platform']) {
        await assertFails(setDoc(doc(ctx(uid), 'analysis_types', `p2-at-born-${uid}`),
          fullTemplate(LAB, uid, { current_version: 1, current_version_id: `p2-at-born-${uid}__v1` })));
        await assertFails(setDoc(doc(ctx(uid), 'analysis_types', `p2-at-born-${uid}`),
          fullTemplate(LAB, uid, { current_version_id: `p2-at-born-${uid}__v1` })));
      }
      await assertSucceeds(setDoc(doc(ctx('p2_reception'), 'analysis_types', 'p2-at-born-ok'),
        fullTemplate(LAB, 'p2_reception')));
    });

    it('правка справочника номер версии не ставит и не снимает', async () => {
      const ref = (uid) => doc(ctx(uid), 'analysis_types', 'p2-at-approved');
      for (const uid of ['p2_reception', 'p2_super', 'p2_head', 'p2_platform']) {
        await assertFails(updateDoc(ref(uid), { current_version: 2 }));
        await assertFails(updateDoc(ref(uid), { current_version_id: 'p2-at-approved__v9' }));
        await assertFails(updateDoc(ref(uid), {
          current_version: deleteField(), current_version_id: deleteField(),
        }));
      }
      // Черновик утверждённого вида править можно: версия от этого не
      // меняется, уже внесённые результаты держатся своей версии.
      await assertSucceeds(updateDoc(ref('p2_reception'), {
        paper_title: 'Коагулограмма №', updated_by: 'p2_reception', updated_at: sv(),
      }));
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        const t = (await getDoc(doc(cx.firestore(), 'analysis_types', 'p2-at-approved'))).data();
        assert.equal(t.current_version, 1);
      });
    });

    it('ключи шапки — только из kLabHeaderFields', async () => {
      const ref = doc(ctx('p2_reception'), 'analysis_types', 'p2-at-hdr');
      await assertFails(updateDoc(ref, { header_fields: ['referred_by', 'patient_phone'] }));
      await assertFails(updateDoc(ref, { header_fields: ['referred_by', 1] }));
      await assertSucceeds(updateDoc(ref, {
        header_fields: ['referred_by', 'institution', 'registered_at', 'material', 'method', 'analyzer'],
      }));
    });

    it('типы и размеры полей шаблона', async () => {
      const ref = doc(ctx('p2_reception'), 'analysis_types', 'p2-at-sizes');
      const bad = [
        { code: '' }, { code: 'X'.repeat(21) }, { code: 12 },
        { paper_title: 'X'.repeat(201) }, { paper_title: 5 },
        { material: 'X'.repeat(101) }, { material: ['Моча'] },
        { sections: 'Гемостаз' }, { sections: Array(21).fill('Раздел') },
        { sections: ['X'.repeat(101)] }, { sections: ['Раздел', 7] },
        { sections: ['Раздел\nвторая строка'] }, { sections: [null] },
        { signers: 'Исполнитель' }, { signers: Array(5).fill('Подпись') },
        { signers: ['X'.repeat(61)] }, { signers: [true] },
        { header_fields: 'material' }, { header_fields: Array(13).fill('material') },
        { components: {} }, { components: Array(81).fill({ code: 'C', name: 'Показатель' }) },
      ];
      for (const patch of bad) {
        await assertFails(updateDoc(ref, patch));
      }
      const good = [
        { code: 'X'.repeat(20) }, { paper_title: 'X'.repeat(200) }, { material: 'X'.repeat(100) },
        { sections: Array(20).fill('X'.repeat(100)) }, { signers: Array(4).fill('X'.repeat(60)) },
        { header_fields: Array(12).fill('material') },
        { components: Array(80).fill({ code: 'C', name: 'Показатель' }) },
        { code: null, paper_title: deleteField() },
      ];
      for (const patch of good) {
        await assertSucceeds(updateDoc(ref, patch));
      }
    });

    // Те же пределы при СОЗДАНИИ вида. Раньше их держали только тесты
    // правки (updateDoc), и снятие проверки шаблона из allow create
    // оставляло весь набор зелёным (проверка поломкой ревью фазы 2, X1):
    // держатель справочника (это и Ресепшен) заводил бы бланк с ключом
    // шапки 'patient_phone' (на печати пропал бы молча), разделом в
    // 10 000 символов на каждом бланке или сотней показателей.
    it('типы и размеры полей шаблона — и при создании вида', async () => {
      const bad = [
        { header_fields: ['referred_by', 'patient_phone'] }, { header_fields: ['referred_by', 1] },
        { header_fields: Array(13).fill('material') },
        { code: '' }, { code: 'X'.repeat(21) }, { paper_title: 'X'.repeat(201) },
        { material: 'X'.repeat(101) },
        { sections: ['X'.repeat(101)] }, { sections: Array(21).fill('Раздел') },
        { sections: ['Раздел\nвторая строка'] },
        { signers: [true] }, { signers: ['X'.repeat(61)] }, { signers: Array(5).fill('Подпись') },
        { components: Array(81).fill({ code: 'C', name: 'Показатель' }) },
      ];
      for (const patch of bad) {
        await assertFails(setDoc(doc(ctx('p2_reception'), 'analysis_types', 'p2-at-cr-bad'),
          fullTemplate(LAB, 'p2_reception', patch)));
      }
      // Зеркало: то же у самого предела — заводится.
      const good = [
        { header_fields: Array(12).fill('material') },
        { code: 'X'.repeat(20), paper_title: 'X'.repeat(200), material: 'X'.repeat(100) },
        { sections: Array(20).fill('X'.repeat(100)), signers: Array(4).fill('X'.repeat(60)) },
        { components: Array(80).fill({ code: 'C', name: 'Показатель' }) },
      ];
      for (let i = 0; i < good.length; i++) {
        await assertSucceeds(setDoc(doc(ctx('p2_reception'), 'analysis_types', `p2-at-cr-good${i}`),
          fullTemplate(LAB, 'p2_reception', good[i])));
      }
    });

    it('«Цадмир»: вид старой формы заводится, правится, архивируется и заполняется списком — как раньше', async () => {
      const u = 'p2_receptionLive';
      const db = ctx(u);
      await assertSucceeds(setDoc(doc(db, 'analysis_types', 'p2-at-live-new'), {
        clinic_id: LIVE, name: 'Показатель Н', result_type: 'quantitative', options: [],
        unit: 'ед.', ref_low: 1, ref_high: 2, active: true, created_by: u, created_at: sv(),
      }));
      const ref = doc(db, 'analysis_types', 'p2-at-live');
      // Правка «целиком» с очисткой (AnalysisTypesRepository.update, clearMissing).
      await assertSucceeds(updateDoc(ref, {
        name: 'Показатель Ц', result_type: 'qualitative', options: ['+', '-'],
        unit: deleteField(), ref_low: deleteField(), ref_high: deleteField(),
        updated_by: u, updated_at: sv(),
      }));
      await assertSucceeds(updateDoc(ref, { active: false, updated_by: u, updated_at: sv() }));
      await assertSucceeds(updateDoc(ref, {
        archived: true, active: false, archive_reason: 'Не выполняется',
        archived_by: u, archived_at: sv(), updated_by: u, updated_at: sv(),
      }));
      await assertSucceeds(updateDoc(ref, {
        archived: false, active: true, archive_reason: deleteField(),
        archived_by: deleteField(), archived_at: deleteField(), updated_by: u, updated_at: sv(),
      }));
      // «Заполнить из стандартного списка» (seedDefaults): строки и панель.
      const b = writeBatch(db);
      for (const name of ['Показатель 1', 'Показатель 2']) {
        b.set(doc(collection(db, 'analysis_types')), {
          clinic_id: LIVE, name, result_type: 'quantitative', options: [], active: true,
          created_by: u, created_at: sv(),
        });
      }
      b.set(doc(collection(db, 'analysis_types')), {
        clinic_id: LIVE, name: 'Панель (панель)', result_type: 'panel', options: [],
        components: Array.from({ length: 20 }, (_, i) => ({ code: `C${i}`, name: `Показатель ${i}` })),
        active: true, created_by: u, created_at: sv(),
      });
      await assertSucceeds(b.commit());
      // Удаления нет — ни у «Цадмир», ни у лаборатории.
      await assertFails(deleteDoc(ref));
      await assertFails(deleteDoc(doc(ctx('p2_reception'), 'analysis_types', 'p2-at-tpl1')));
      await assertFails(deleteDoc(doc(ctx('p2_super'), 'analysis_types', 'p2-at-tpl1')));
    });
  });

  describe('L5: результат ссылается на вид и утверждённую версию (analyses)', () => {
    it('«Цадмир»: результат старой формы создаётся, правится и гасится как раньше', async () => {
      const u = 'p2_labLive';
      const ref = doc(ctx(u), 'analyses', 'p2-an-live1');
      await assertSucceeds(setDoc(ref, result(LIVE, u, { result: '40' })));
      await assertSucceeds(updateDoc(ref, { result: '41', updated_by: u, updated_at: sv() }));
      await assertSucceeds(updateDoc(ref, voidPatch(u)));
      // Погашенная запись заморожена — как и раньше.
      await assertFails(updateDoc(ref, { result: '42' }));
    });

    it('«Цадмир»: новый результат несёт analysis_type_id — без версии норм', async () => {
      const u = 'p2_labLive';
      await assertSucceeds(setDoc(doc(ctx(u), 'analyses', 'p2-an-live2'),
        result(LIVE, u, { analysis_type_id: 'p2-at-live', result: '5' })));
      await assertFails(setDoc(doc(ctx(u), 'analyses', 'p2-an-live3'),
        result(LIVE, u, { analysis_type_id: 5, result: '5' })));
    });

    it('«Цадмир» не ссылается на версию норм другой клиники', async () => {
      const u = 'p2_labLive';
      await assertFails(setDoc(doc(ctx(u), 'analyses', 'p2-an-live4'),
        result(LIVE, u, { analysis_type_id: 'p2-at-res', template_version: 1 })));
      await assertSucceeds(setDoc(doc(ctx(u), 'analyses', 'p2-an-live4'),
        result(LIVE, u, { analysis_type_id: 'p2-at-res' })));
    });

    it('лаборатория: без утверждённой версии (null) и по версии своей клиники — да', async () => {
      const u = 'p2_lab';
      await assertSucceeds(labPut(u, 'p2-an-lab1', 'p2-ord-c1',
        { analysis_type_id: 'p2-at-v1', template_version: null }));
      await assertSucceeds(labPut(u, 'p2-an-lab2', 'p2-ord-c2',
        { analysis_type_id: 'p2-at-res', template_version: 1 }));
    });

    it('версия чужой клиники, несуществующая, без вида или не целым — отказ', async () => {
      const u = 'p2_lab';
      for (const over of [
        { analysis_type_id: 'p2-at-other', template_version: 1 },
        { analysis_type_id: 'p2-at-res', template_version: 7 },
        { template_version: 1 },
        { analysis_type_id: 'p2-at-res', template_version: '1' },
        { analysis_type_id: 'p2-at-res', template_version: 1.5 },
        { analysis_type_id: 5, template_version: 1 },
      ]) {
        await assertFails(labPut(u, 'p2-an-lab3', 'p2-ord-c3', over));
      }
      await assertSucceeds(labPut(u, 'p2-an-lab3', 'p2-ord-c3',
        { analysis_type_id: 'p2-at-res', template_version: 1 }));
    });

    it('фаза 3: в лаборатории результат прежней формы (без статуса) больше не создаётся', async () => {
      // Тот же документ, что прошёл бы до фазы 3, — теперь отказ: новый
      // результат лаборатории идёт через процесс (draft → … → approved).
      const u = 'p2_lab';
      await assertFails(setDoc(doc(ctx(u), 'analyses', 'p2-an-lab4'),
        result(LAB, u, { analysis_type_id: 'p2-at-res', template_version: 1 })));
      await assertSucceeds(labPut(u, 'p2-an-lab4', 'p2-ord-c4',
        { analysis_type_id: 'p2-at-res', template_version: 1 }));
    });

    it('связь результата с видом и версией после записи не меняется', async () => {
      const u = 'p2_lab';
      const ref = doc(ctx(u), 'analyses', 'p2-an-linked');
      for (const patch of [
        { template_version: 2 }, { template_version: null }, { template_version: deleteField() },
        { analysis_type_id: 'p2-at-v2' }, { analysis_type_id: deleteField() },
      ]) {
        await assertFails(updateDoc(ref, patch));
      }
      await assertSucceeds(updateDoc(ref, { result: '2', updated_by: u, updated_at: sv() }));
      await assertSucceeds(updateDoc(ref, voidPatch(u)));
    });

    it('черновик без версии правкой «утверждённым» не становится', async () => {
      const u = 'p2_lab';
      const ref = doc(ctx(u), 'analyses', 'p2-an-draft');
      await assertFails(updateDoc(ref, { template_version: 1 }));
      // Снять ключ — тоже нет: без ключа клиент считает запись «старой» и
      // печатает её номерным бланком, хотя норм не было (analysisLinkKept).
      await assertFails(updateDoc(ref, { template_version: deleteField() }));
      await assertSucceeds(updateDoc(ref, { result: '3', updated_by: u, updated_at: sv() }));
    });

    it('старая запись: вид проставить можно (один раз), версию — нет', async () => {
      const live = (id) => doc(ctx('p2_labLive'), 'analyses', id);
      await assertSucceeds(updateDoc(live('p2-an-legacy'), { analysis_type_id: 'p2-at-live' }));
      await assertFails(updateDoc(live('p2-an-legacy'), { analysis_type_id: 'p2-at-live-draft' }));
      await assertFails(updateDoc(live('p2-an-legacy2'), { analysis_type_id: 5 }));
      // Ключ версии на старую запись не ставится даже null: клиент различает
      // «ключа нет» (старая запись — флаги как раньше) и null (внесено по
      // шаблону без утверждённых норм — флаг снят, печать черновиком). Первая
      // версия правил их не различала, и правка {template_version: null}
      // превращала живой результат «Цадмир» в черновик.
      await assertFails(updateDoc(live('p2-an-legacy2'), { result: '41', template_version: null }));
      await assertSucceeds(updateDoc(live('p2-an-legacy2'), { result: '41' }));
      const lab = doc(ctx('p2_lab'), 'analyses', 'p2-an-legacy-lab');
      await assertFails(updateDoc(lab, { analysis_type_id: 'p2-at-res', template_version: 1 }));
      await assertSucceeds(updateDoc(lab, { analysis_type_id: 'p2-at-res' }));
    });

    it('у записи со связью по id название вида не меняется (старая вкладка после выкатки)', async () => {
      const u = 'p2_labLive';
      const typed = doc(ctx(u), 'analyses', 'p2-an-live-typed');
      // Ровно правка старого клиента «Изменить запись»: название и результат.
      await assertFails(updateDoc(typed, {
        analysis_type: 'АЛТ', result: '35', updated_by: u, updated_at: sv(),
      }));
      await assertFails(updateDoc(typed, { analysis_type: deleteField() }));
      // Зеркало: та же правка без смены названия (так пишет новый клиент —
      // прежнее название целиком) проходит.
      await assertSucceeds(updateDoc(typed, {
        analysis_type: 'Глюкоза', result: '8', updated_by: u, updated_at: sv(),
      }));
      // Старая запись без id: название правится, как до фазы 2.
      await assertSucceeds(updateDoc(doc(ctx(u), 'analyses', 'p2-an-live-untyped'), {
        analysis_type: 'АЛТ', result: '35', updated_by: u, updated_at: sv(),
      }));
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// ФАЗА 3 «ИБН СИНА»: процесс исследования, утверждение результатов, выдача
// бланка, журнал доступа (docs/ibn_sina/PLAN.md: 2.5, 2.6, 2.8, 3.1–3.5,
// «Фаза 3»; общие контракты P1–P5).
//
// Всё новое — за модулем «Лабораторный процесс» (lab_workflow). Главное
// условие фазы: «Цадмир (основная)» (без модуля) пишет результаты, берёт
// материал и печатает номерные бланки ровно как раньше. Поэтому рядом с
// каждым новым отказом — зеркало «кому нужно — разрешено» тем же запросом с
// одним изменённым условием, и рядом с каждой новой веткой — «у клиники без
// модуля по-прежнему».
//
// Клиники и сотрудники — свои (префикс p3-). Роли — из role_catalog.dart
// (catalogStaff); заведующий — фикстурой ROLE_LAB_HEAD (её сверяет тест
// «L4»). Нормы в фикстурах не придумываются: значения без норм и флагов.
// ─────────────────────────────────────────────────────────────────────────────
describe('Фаза 3 «Ибн Сина»: процесс исследования, утверждение, бланки, журнал доступа', () => {
  const LAB = 'p3-lab'; // «Ибн Сина»: всё, включая lab_workflow; настроек клиники нет
  const LAB4 = 'p3-lab-4e'; // clinic_settings.four_eyes: true
  const LABNF = 'p3-lab-nf'; // clinic_settings есть, поля four_eyes нет
  const LABOFF = 'p3-lab-off'; // clinic_settings.four_eyes: false
  const LABNC = 'p3-lab-nocash'; // лаборатория без «Кассы»
  const LIVE = 'p3-live'; // как «Цадмир (основная)»: без lab_workflow
  const OTHER = 'p3-other'; // вторая лаборатория — изоляция
  const NO_CASH = ['payments', 'debts', 'payroll', 'kkm', 'finance'];
  const T = dayKey();
  const Y = new Date().getUTCFullYear();
  const sv = serverTimestamp;
  const COLLECTED = Timestamp.fromDate(new Date(Date.now() - 2 * 3600e3));
  const regOf = (c) => `${c}__main`;
  const shiftOf = (c) => `${c}-sh`;

  const head = (c, extra = {}) => ({
    clinic_id: c, role: 'Заведующий лабораторией', full_name: `Заведующий ${c}`,
    permissions: ROLE_LAB_HEAD, is_superuser: false, disabled: false, ...extra,
  });
  const platformIn = (home, extra = {}) => ({
    ...catalogStaff(home, 'Супер-админ'), role: 'Владелец платформы',
    is_platform_admin: true, ...extra,
  });
  const P3_STAFF = {
    p3_reg: catalogStaff(LAB, 'Регистратор'),
    p3_rec: catalogStaff(LAB, 'Ресепшен'),
    p3_cash: catalogStaff(LAB, 'Кассир'),
    p3_lab: catalogStaff(LAB, 'Лаборант'),
    p3_lab2: catalogStaff(LAB, 'Лаборант', { full_name: 'Лаборант Второй' }),
    p3_labDis: catalogStaff(LAB, 'Лаборант', { disabled: true }),
    p3_doc: catalogStaff(LAB, 'Врач'),
    p3_nurse: catalogStaff(LAB, 'Медсестра'),
    p3_dir: catalogStaff(LAB, 'Директор'),
    p3_head: head(LAB, {
      full_name: 'Заведующая Ибн Сина', position: 'Заведующая лабораторией',
    }),
    p3_head2: head(LAB, { full_name: 'Заведующий Второй' }),
    // Должность в профиле с пробелами по краям: клиент пишет trim().
    p3_headSp: head(LAB, { full_name: '  Заведующий С Пробелами ', position: '  Врач-лаборант ' }),
    // Только одно из двух явных прав — для «проверить и утвердить» нужны оба.
    p3_headV: head(LAB, {
      full_name: 'Проверяющий', permissions: ROLE_LAB_HEAD.filter((p) => p !== 'analyses.approve'),
    }),
    p3_headA: head(LAB, {
      full_name: 'Утверждающий', permissions: ROLE_LAB_HEAD.filter((p) => p !== 'analyses.verify'),
    }),
    p3_super: catalogStaff(LAB, 'Супер-админ'),
    // Супер-админ, выдавший себе явные коды: это смена прав (журнал), и
    // тогда он утверждает, как любой держатель кода.
    p3_superCode: catalogStaff(LAB, 'Супер-админ', {
      full_name: 'Супер С Кодом', permissions: ['analyses.verify', 'analyses.approve'],
    }),
    p3_platform: platformIn(LAB, { full_name: 'Владелец' }),
    p3_platformCode: platformIn(LAB, {
      full_name: 'Владелец С Кодом', permissions: ['analyses.verify', 'analyses.approve'],
    }),
    p3_platformLive: platformIn(LIVE, { full_name: 'Владелец Цадмир' }),
    p3_head4: head(LAB4),
    p3_headNF: head(LABNF),
    p3_headOff: head(LABOFF),
    p3_labNC: catalogStaff(LABNC, 'Лаборант'),
    p3_labLive: catalogStaff(LIVE, 'Лаборант'),
    p3_regLive: catalogStaff(LIVE, 'Регистратор'),
    p3_headLive: head(LIVE),
    p3_labOther: catalogStaff(OTHER, 'Лаборант'),
    p3_headOther: head(OTHER),
    // Врач, которому галочкой оставили только фиброскан и картотеку: сам
    // результат анализа ему закрыт — и снимок бланка тоже (ревью фазы 3).
    p3_fib: catalogStaff(LAB, 'Врач', {
      full_name: 'Врач Фиброскан', permissions: ['fibroscan.read', 'patients.read'],
    }),
  };
  const NAME = Object.fromEntries(Object.entries(P3_STAFF).map(([u, s]) => [u, s.full_name]));

  /** Записи одним пакетом: [op, коллекция, id, данные]. */
  const batch = (uid, writes) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    for (const [op, coll, id, data] of writes) {
      const r = doc(db, coll, id);
      if (op === 'set') b.set(r, data); else b.update(r, data);
    }
    return b.commit();
  };
  /** Текущее значение счётчика — тесты не связаны друг с другом порядком. */
  const seqOf = async (id) => {
    let s = 0;
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      s = (await getDoc(doc(cx.firestore(), 'counters', id))).data()?.seq ?? 0;
    });
    return s;
  };
  const readDoc = async (coll, id) => {
    let d = null;
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      d = (await getDoc(doc(cx.firestore(), coll, id))).data() ?? null;
    });
    return d;
  };

  // ── Фикстуры: посещения, назначения, результаты ──────────────────────────
  const order = (c, over = {}) => ({
    clinic_id: c, status: 'ordered', patient_id: 'p3-pat', patient_name: 'Асанова А.',
    kind: 'analysis', analysis_type_id: 'p3-at', analysis_type_name: 'Коагулограмма',
    day: T, visit_id: 'p3-v-paid', created_by: 'p3_reg', ...over,
  });
  const collectedOrder = (c, n, over = {}) => order(c, {
    status: 'collected', study_no: n, study_year: Y, collected_at: COLLECTED,
    collected_by: 'p3_lab', collected_by_name: NAME.p3_lab, ...over,
  });
  /** Результат лаборатории — по назначению p3-o-col (номер 101). */
  const res = (uid, over = {}) => ({
    clinic_id: LAB, patient_id: 'p3-pat', patient_name: 'Асанова А.',
    analysis_type_name: 'Коагулограмма', analysis_type_id: 'p3-at', template_version: 1,
    date: T, results: [{ code: 'PT', value: 12 }], status: 'draft',
    order_id: 'p3-o-col', visit_id: 'p3-v-paid', study_no: 101, study_year: Y,
    collected_at: COLLECTED, created_by: uid, created_at: sv(), ...over,
  });
  const performed = (uid) => ({
    status: 'done', performed_by: uid, performed_by_name: NAME[uid], performed_at: sv(),
  });
  const verifyPatch = (uid, over = {}) => ({
    status: 'verified', verified_by: uid, verified_by_name: NAME[uid], verified_at: sv(),
    ...over,
  });
  const approvePatch = (uid, over = {}) => ({
    status: 'approved', approved_by: uid, approved_by_name: NAME[uid],
    ...(P3_STAFF[uid]?.position ? { approved_position: P3_STAFF[uid].position } : {}),
    approved_at: sv(), ...over,
  });
  const voidPatch = (uid, reason = 'Внесено ошибочно, исправлено новой записью') => ({
    voided: true, void_reason: reason, voided_by: uid, voided_at: sv(),
  });
  /** Засеянный результат в статусе status (в обход правил). */
  const seedRes = (c, status, over = {}) => ({
    clinic_id: c, patient_id: 'p3-pat', patient_name: 'Асанова А.',
    analysis_type_name: 'Коагулограмма', date: T, results: [{ code: 'PT', value: 12 }],
    status, order_id: 'p3-o-col', visit_id: 'p3-v-paid', study_no: 101, study_year: Y,
    collected_at: COLLECTED, created_by: 'p3_lab', created_at: Timestamp.now(),
    ...(status !== 'draft' ? {
      performed_by: 'p3_lab', performed_by_name: NAME.p3_lab, performed_at: Timestamp.now(),
    } : {}),
    ...(['verified', 'approved'].includes(status) ? {
      verified_by: 'p3_head2', verified_by_name: NAME.p3_head2, verified_at: Timestamp.now(),
    } : {}),
    ...(status === 'approved' ? {
      approved_by: 'p3_head', approved_by_name: NAME.p3_head,
      approved_position: P3_STAFF.p3_head.position, approved_at: Timestamp.now(),
    } : {}),
    ...over,
  });
  const APPROVED_TPL = { analysis_type_id: 'p3-at', template_version: 1 };

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      const db = cx.firestore();
      for (const [uid, data] of Object.entries(P3_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      const clinics = {
        [LAB]: ALL_MODULE_KEYS,
        [LAB4]: ALL_MODULE_KEYS,
        [LABNF]: ALL_MODULE_KEYS,
        [LABOFF]: ALL_MODULE_KEYS,
        [LABNC]: ALL_MODULE_KEYS.filter((m) => !NO_CASH.includes(m)),
        [LIVE]: NON_LAB_MODULE_KEYS.filter((m) => m !== 'lab_reception'),
        [OTHER]: ALL_MODULE_KEYS,
      };
      for (const [c, modules] of Object.entries(clinics)) {
        await setDoc(doc(db, 'clinics', c), {
          name: `Клиника ${c}`, active: true, modules_v: 2, modules,
        });
      }
      const settings = (c, over) => ({
        clinic_id: c, legal_name: `Клиника ${c}`, created_by: 'x',
        created_at: Timestamp.now(), updated_by: 'x', updated_at: Timestamp.now(), ...over,
      });
      await setDoc(doc(db, 'clinic_settings', LAB4), settings(LAB4, { four_eyes: true }));
      await setDoc(doc(db, 'clinic_settings', LABNF), settings(LABNF, {}));
      await setDoc(doc(db, 'clinic_settings', LABOFF), settings(LABOFF, { four_eyes: false }));
      // Открытая касса — у лаборатории и у «Цадмир».
      for (const c of [LAB, LIVE, OTHER]) {
        await setDoc(doc(db, 'cash_shifts', shiftOf(c)), {
          clinic_id: c, register_id: regOf(c), day: T, opening_amount: 0,
          status: 'open', opened_by: 'x',
        });
        await setDoc(doc(db, 'cash_registers', regOf(c)), {
          clinic_id: c, name: 'Основная касса', open_shift_id: shiftOf(c),
          last_counted: null, last_closed_shift_id: null,
        });
      }
      // Вид с утверждённой версией норм (без единиц и норм в снимке).
      for (const [c, t] of [[LAB, 'p3-at'], [OTHER, 'p3-at-o']]) {
        await setDoc(doc(db, 'analysis_types', t), {
          clinic_id: c, name: 'Коагулограмма', result_type: 'panel', active: true,
          code: 'COAG', components: [{ code: 'PT', name: 'Протромбиновое время' }],
          current_version: 1, current_version_id: `${t}__v1`,
        });
        await setDoc(doc(db, 'analysis_type_versions', `${t}__v1`), {
          clinic_id: c, analysis_type_id: t, version: 1,
          snapshot: { name: 'Коагулограмма', result_type: 'panel' },
          ref_source: 'Инструкция к набору реагентов, лот 0001',
          ref_source_kind: 'reagent_insert', change_note: '', approved_by: 'x',
          approved_by_name: 'Заведующий', approved_at: Timestamp.now(),
        });
      }
      // Приёмы и их платежи: оплаченный и неоплаченный.
      const visit = (c, status, payId) => ({
        clinic_id: c, mrn: 'P3-1', patient_id: 'p3-pat', patient_name: 'Асанова А.',
        status, day: T, queue_number: 1, created_by: 'x',
        ...(payId ? { payment_id: payId } : {}),
      });
      const pay = (c, vid) => ({
        clinic_id: c, visit_id: vid, status: 'paid', total: 1000, refunded_amount: 0,
      });
      for (const [c, v, p] of [[LAB, 'p3-v-paid', 'p3-pay-paid'],
        [LIVE, 'p3-v-live', 'p3-pay-live'], [OTHER, 'p3-v-other', 'p3-pay-other']]) {
        await setDoc(doc(db, 'visits', v), visit(c, 'paid', p));
        await setDoc(doc(db, 'payments', p), pay(c, v));
      }
      await setDoc(doc(db, 'visits', 'p3-v-wait'), visit(LAB, 'awaiting_payment'));
      // Назначения: «назначено» — для взятия материала (по одному на тест).
      for (let i = 1; i <= 16; i++) {
        await setDoc(doc(db, 'orders', `p3-o-c${i}`), order(LAB));
      }
      await setDoc(doc(db, 'orders', 'p3-o-wait'), order(LAB, { visit_id: 'p3-v-wait' }));
      const noVisit = { visit_id: null };
      await setDoc(doc(db, 'orders', 'p3-o-nc'), order(LABNC, noVisit));
      for (let i = 1; i <= 3; i++) {
        await setDoc(doc(db, 'orders', `p3-o-live${i}`), order(LIVE, { visit_id: 'p3-v-live' }));
      }
      await setDoc(doc(db, 'orders', 'p3-o-other'), order(OTHER, { visit_id: 'p3-v-other' }));
      // Материал взят: по ним вносят результаты.
      await setDoc(doc(db, 'orders', 'p3-o-col'), collectedOrder(LAB, 101));
      await setDoc(doc(db, 'orders', 'p3-o-col2'), collectedOrder(LAB, 102));
      await setDoc(doc(db, 'orders', 'p3-o-col3'), collectedOrder(LAB, 103));
      await setDoc(doc(db, 'orders', 'p3-o-colx'), collectedOrder(LAB, 104));
      // «В работе» с черновиком — замок result_id на нём (фаза 4, Q2): так
      // назначение оставляет клиент, сохранивший черновик.
      await setDoc(doc(db, 'orders', 'p3-o-ip1'), collectedOrder(LAB, 201, {
        status: 'in_progress', result_id: 'p3-a-ipdraft',
      }));
      // Фаза 4 (Q2): один действующий результат на назначение — у каждого
      // теста, создающего результат, своё назначение со взятым материалом.
      for (let i = 2; i <= 6; i++) {
        await setDoc(doc(db, 'orders', `p3-o-n${i}`), collectedOrder(LAB, 101));
      }
      await setDoc(doc(db, 'orders', 'p3-o-ip2'), collectedOrder(LAB, 202, { status: 'in_progress' }));
      await setDoc(doc(db, 'orders', 'p3-o-ordered'), order(LAB));
      // Материал взят, назначение отменено — результата по нему нет.
      await setDoc(doc(db, 'orders', 'p3-o-cancelled'), collectedOrder(LAB, 108, { status: 'cancelled' }));
      await setDoc(doc(db, 'orders', 'p3-o-otherpat'), collectedOrder(LAB, 105, { patient_id: 'p3-pat-x' }));
      await setDoc(doc(db, 'orders', 'p3-o-foreign'), collectedOrder(OTHER, 106));
      await setDoc(doc(db, 'orders', 'p3-o-livecol'), collectedOrder(LIVE, 107, { visit_id: 'p3-v-live' }));
      // «Четыре глаза» против всех, кто вносил значения (ревью фазы 3).
      for (const [id, n] of [['p3-o-ve1', 301], ['p3-o-ve2', 302], ['p3-o-ve3', 303]]) {
        await setDoc(doc(db, 'orders', id), collectedOrder(LAB, n));
      }
      // Результаты в каждом статусе.
      const results = {
        'p3-a-d1': seedRes(LAB, 'draft'),
        'p3-a-d2': seedRes(LAB, 'draft'),
        'p3-a-d3': seedRes(LAB, 'draft'),
        // Черновик ТОГО ЖЕ назначения p3-o-ip1 — «результат внесён» им не закрыть.
        'p3-a-ipdraft': seedRes(LAB, 'draft', { order_id: 'p3-o-ip1', study_no: 201 }),
        // Заведующий внёс цифры (исполнитель), лаборант — автор записи.
        'p3-a-done-hc': seedRes(LAB, 'done', {
          performed_by: 'p3_head', performed_by_name: NAME.p3_head,
        }),
        // Заведующий завёл запись, исполнитель — лаборант.
        'p3-a-done-cr': seedRes(LAB, 'done', { created_by: 'p3_head' }),
        // Заключение до утверждения написал другой держатель approve.
        'p3-a-ver-concl': seedRes(LAB, 'verified', {
          conclusion: 'Без особенностей', conclusion_by: 'p3_head2',
          conclusion_at: Timestamp.now(),
        }),
        'p3-a-done1': seedRes(LAB, 'done'),
        'p3-a-done2': seedRes(LAB, 'done'),
        'p3-a-done3': seedRes(LAB, 'done'),
        'p3-a-done4': seedRes(LAB, 'done'),
        'p3-a-done5': seedRes(LAB, 'done'),
        'p3-a-done6': seedRes(LAB, 'done'),
        'p3-a-done-sp': seedRes(LAB, 'done'),
        'p3-a-done-np': seedRes(LAB, 'done'),
        'p3-a-done-h': seedRes(LAB, 'done', {
          performed_by: 'p3_head', performed_by_name: NAME.p3_head,
        }),
        'p3-a-ver1': seedRes(LAB, 'verified'),
        'p3-a-ver2': seedRes(LAB, 'verified'),
        'p3-a-ver3': seedRes(LAB, 'verified'),
        'p3-a-ver4': seedRes(LAB, 'verified'),
        'p3-a-ver5': seedRes(LAB, 'verified'),
        'p3-a-appr1': seedRes(LAB, 'approved', APPROVED_TPL),
        'p3-a-appr2': seedRes(LAB, 'approved', APPROVED_TPL),
        'p3-a-appr3': seedRes(LAB, 'approved', APPROVED_TPL),
        'p3-a-appr-dup': seedRes(LAB, 'approved', APPROVED_TPL),
        'p3-a-appr-dup2': seedRes(LAB, 'approved', APPROVED_TPL),
        // Фаза 4 (Q3): один номер бланка на результат — каждой успешной
        // выдаче в P4 свой утверждённый результат.
        ...Object.fromEntries(Array.from({ length: 8 }, (_, i) => [
          `p3-a-apprI${i + 1}`, seedRes(LAB, 'approved', APPROVED_TPL),
        ])),
        'p3-a-appr-void': seedRes(LAB, 'approved', APPROVED_TPL),
        'p3-a-appr-nov': seedRes(LAB, 'approved', { analysis_type_id: 'p3-at', template_version: null }),
        'p3-a-appr-old': seedRes(LAB, 'approved'), // без ключа версии
        'p3-a-voided': seedRes(LAB, 'approved', { ...APPROVED_TPL, voided: true, void_reason: 'Ошибка' }),
        'p3-a-done-tpl': seedRes(LAB, 'done', APPROVED_TPL),
        'p3-a-ver-tpl': seedRes(LAB, 'verified', APPROVED_TPL),
        'p3-a-d-tpl': seedRes(LAB, 'draft', APPROVED_TPL),
        'p3-a-4e': seedRes(LAB4, 'done', { performed_by: 'p3_head4', performed_by_name: NAME.p3_head4 }),
        'p3-a-4e-appr': seedRes(LAB4, 'approved', APPROVED_TPL),
        'p3-a-4e-appr2': seedRes(LAB4, 'approved', APPROVED_TPL),
        'p3-a-nf': seedRes(LABNF, 'done', { performed_by: 'p3_headNF', performed_by_name: NAME.p3_headNF }),
        'p3-a-off': seedRes(LABOFF, 'done', { performed_by: 'p3_headOff', performed_by_name: NAME.p3_headOff }),
        'p3-a-other-done': seedRes(OTHER, 'done'),
        'p3-a-other-appr': seedRes(OTHER, 'approved', { analysis_type_id: 'p3-at-o', template_version: 1 }),
        // Результат лаборатории без статуса — внесён до модуля.
        'p3-a-legacy': {
          clinic_id: LAB, patient_id: 'p3-pat', analysis_type_name: 'АЛТ', result: '40',
          date: T, created_by: 'x',
        },
        // «Цадмир»: прежняя форма.
        'p3-a-live': {
          clinic_id: LIVE, patient_id: 'p3-pat', full_name: 'Асанова А.', birth_year: 1984,
          analysis_type: 'АЛТ', result: '40', date: T, created_by: 'x',
        },
      };
      for (const [id, data] of Object.entries(results)) {
        await setDoc(doc(db, 'analyses', id), data);
      }
      // Прежняя запись реестра со ссылкой на утверждённый результат: от
      // выдачи лаборатории она отличается ТОЛЬКО видом записи — дубликат на
      // неё не печатается именно из-за вида (и зеркало с kind 'issue').
      for (const [id, kind] of [['p3-di-old2', 'analysis_result'], ['p3-di-old2i', 'issue']]) {
        await setDoc(doc(db, 'document_issues', id), {
          clinic_id: LAB, number: `${Y}-000098`, kind, analysis_id: 'p3-a-appr1',
          patient_id: 'p3-pat', issued_by: 'x',
        });
      }
      // Записи реестра ФОРМЫ выдачи лаборатории (id '<клиника>__docs-<год>__<seq>',
      // номер — по seq): 90001 — прежнего вида, 90002 — выдача, 90003 —
      // выдача с номером не по seq, 90005 — выдача по НЕутверждённому
      // результату (ревью фазы 3: дубликат печатается только с настоящей
      // выдачи — reprintOf).
      const dnum = (n) => `${Y}-${String(n).padStart(6, '0')}`;
      for (const [n, kind, number, an] of [
        [90001, 'analysis_result', dnum(90001), 'p3-a-appr1'],
        [90002, 'issue', dnum(90002), 'p3-a-appr1'],
        [90003, 'issue', dnum(90004), 'p3-a-appr1'],
        [90005, 'issue', dnum(90005), 'p3-a-done-tpl'],
      ]) {
        await setDoc(doc(db, 'document_issues', `${LAB}__docs-${Y}__${n}`), {
          clinic_id: LAB, number, seq: n, year: Y, kind, analysis_id: an,
          patient_id: 'p3-pat', issued_by: 'x', snapshot: {},
        });
      }
      // Выдача с номером по seq, но id НЕ формы выдачи (заведена прежней
      // веткой, пока у клиники не было модуля) — дубликат на неё отказ
      // ровно по форме id (мутант F10 при ревью выживал: прежняя фикстура
      // отказывала по номеру).
      await setDoc(doc(db, 'document_issues', 'p3-di-old3i'), {
        clinic_id: LAB, number: dnum(90006), seq: 90006, year: Y, kind: 'issue',
        analysis_id: 'p3-a-appr1', patient_id: 'p3-pat', issued_by: 'x', snapshot: {},
      });
      // Прежняя запись реестра (дубликат на неё не печатается).
      await setDoc(doc(db, 'document_issues', 'p3-di-old'), {
        clinic_id: LAB, number: `${Y}-000099`, kind: 'analysis_result',
        entity: 'analysis', entity_id: 'p3-a-appr1', issued_by: 'x',
      });
      // Журнал доступа — запись для чтения.
      await setDoc(doc(db, 'access_log', 'p3-al-seed'), {
        clinic_id: LAB, uid: 'p3_lab', patient_id: 'p3-pat', action: 'view', at: Timestamp.now(),
      });
    });
  });

  // ── P1 ───────────────────────────────────────────────────────────────────
  describe('P1: регистрация создаёт назначения тем же пакетом', () => {
    const items = (n) => Array.from({ length: n }, (_, i) => ({
      service_id: `p3-svc-${i}`, name: `Анализ ${i + 1}`, price: 100, qty: 1,
      analysis_type_ids: [`p3-at-${i}`],
    }));
    const newVisit = (uid, n = 2, over = {}) => ({
      clinic_id: LAB, mrn: 'P3-2', patient_id: 'p3-pat2', patient_name: 'Бакиров Б.',
      birth_year: 1970, items: items(n), service_name: `Анализ 1 +${n - 1}`,
      service_price: 100 * n, status: 'awaiting_payment', queue_number: 5, day: T,
      register_id: regOf(LAB), created_by: uid, created_at: sv(), ...over,
    });
    const newOrder = (uid, vid, i, over = {}) => ({
      clinic_id: LAB, status: 'ordered', patient_id: 'p3-pat2', patient_name: 'Бакиров Б.',
      visit_id: vid, analysis_type_id: `p3-at-${i}`, analysis_type_name: `Анализ ${i + 1}`,
      service_id: `p3-svc-${i}`, kind: 'analysis', day: T, created_by: uid,
      created_at: sv(), ...over,
    });
    // Ровно транзакция VisitRepository.create в лаборатории: талон из
    // счётчика очереди дня, посещение и его назначения.
    const register = async (uid, vid, n = 2, orderOver = {}, visitOver = {}) => {
      const q = `${LAB}__queue-${T}`;
      const s = (await seqOf(q)) + 1;
      return batch(uid, [
        ['set', 'counters', q, { seq: s }],
        ['set', 'visits', vid, newVisit(uid, n, { queue_number: s, ...visitOver })],
        ...Array.from({ length: n }, (_, i) =>
          ['set', 'orders', `${vid}-o${i}`, newOrder(uid, vid, i, orderOver)]),
      ]);
    };

    it('регистратор и Ресепшен записывают посещение и его назначения одним пакетом', async () => {
      await assertSucceeds(register('p3_reg', 'p3-v-new1'));
      await assertSucceeds(register('p3_rec', 'p3-v-new2'));
    });

    it('40 строк — 40 назначений одним пакетом с посещением', async () => {
      // Предел обращений к документам на пакет (20) и предел выражений —
      // на документ; назначения читают один и тот же приём.
      await assertSucceeds(register('p3_reg', 'p3-v-new40', 40));
    });

    it('назначение к приёму, записанному раньше, — отказ; без приёма — как раньше', async () => {
      // Раньше назначение на уже оплаченный приём «оплачивалось» им: к
      // оплаченному ОАК дописывали биохимию, и материал брали без денег.
      const db = ctx('p3_reg');
      await assertFails(setDoc(doc(db, 'orders', 'p3-o-late'),
        newOrder('p3_reg', 'p3-v-paid', 0, { patient_id: 'p3-pat' })));
      // Врач назначает без приёма — можно; материал по такому назначению в
      // клинике с кассой не взять (orderPaidUp).
      await assertSucceeds(setDoc(doc(ctx('p3_doc'), 'orders', 'p3-o-free'),
        newOrder('p3_doc', null, 0, { visit_id: null, patient_id: 'p3-pat' })));
    });

    it('назначение к приёму другого пациента или к приёму вне пакета — отказ', async () => {
      await assertFails(register('p3_reg', 'p3-v-bad1', 1, { patient_id: 'p3-pat-x' }));
      await assertFails(batch('p3_reg', [
        ['set', 'orders', 'p3-v-ghost-o0', newOrder('p3_reg', 'p3-v-ghost', 0)],
      ]));
      await assertSucceeds(register('p3_reg', 'p3-v-ok1', 1));
    });

    it('назначение рождается без номера исследования, взятия и результата', async () => {
      for (const over of [
        { study_no: 1 }, { study_year: Y }, { collected_at: sv() },
        { collected_by: 'p3_reg' }, { result_id: 'p3-a-d1' },
      ]) {
        await assertFails(register('p3_reg', 'p3-v-bad2', 1, over));
      }
      await assertSucceeds(register('p3_reg', 'p3-v-bad2', 1));
    });

    it('автор и время назначения — вошедший и сервер', async () => {
      await assertFails(register('p3_reg', 'p3-v-bad3', 1, { created_by: 'p3_rec' }));
      await assertFails(register('p3_reg', 'p3-v-bad3', 1, { created_at: Timestamp.now() }));
      await assertSucceeds(register('p3_reg', 'p3-v-bad3', 1));
    });

    it('кассир назначения не создаёт (нет orders.write)', async () => {
      const free = (uid) => setDoc(doc(ctx(uid), 'orders', `p3-o-free-${uid}`),
        newOrder(uid, null, 0, { visit_id: null, patient_id: 'p3-pat' }));
      await assertFails(free('p3_cash'));
      await assertSucceeds(free('p3_lab'));
    });

    it('«Цадмир»: запись приёма и назначение к оплаченному приёму — как раньше', async () => {
      // Ровно транзакция VisitRepository.create: талон из счётчика очереди
      // дня (ветка регистратуры счётчиков, её фаза 3 сузила) + приём.
      const q = `${LIVE}__queue-${T}`;
      const n = (await seqOf(q)) + 1;
      await assertSucceeds(batch('p3_regLive', [
        ['set', 'counters', q, { seq: n }],
        ['set', 'visits', 'p3-v-live-new', {
          clinic_id: LIVE, mrn: '9', patient_id: 'p3-pat', patient_name: 'Асанова А.',
          service_id: 'svc-x', service_name: 'Приём', service_price: 1500,
          status: 'awaiting_payment', queue_number: n, day: T, register_id: regOf(LIVE),
          created_by: 'p3_regLive', created_at: sv(),
        }],
      ]));
      // Назначение к уже оплаченному приёму — прежний путь «Цадмир».
      await assertSucceeds(setDoc(doc(ctx('p3_regLive'), 'orders', 'p3-o-live-new'),
        order(LIVE, { visit_id: 'p3-v-live', created_by: 'p3_regLive' })));
      // Ключи номера исследования прежняя ветка не принимает ни у кого.
      await assertFails(setDoc(doc(ctx('p3_regLive'), 'orders', 'p3-o-live-new2'),
        order(LIVE, { visit_id: 'p3-v-live', study_no: 5 })));
    });
  });

  // ── P2 ───────────────────────────────────────────────────────────────────
  describe('P2: взятие материала — номер исследования из счётчика', () => {
    const CTR = `${LAB}__lab-${Y}`;
    // Счётчик называет назначение, которому выдан номер (last_order_id) —
    // ровно как пишет клиент (planOrderCollection).
    const collect = (uid, orderId, n, {
      over = {}, ctr = { seq: n, last_order_id: orderId }, ctrId = CTR,
    } = {}) =>
      batch(uid, [
        ['set', 'counters', ctrId, ctr],
        ['update', 'orders', orderId, {
          status: 'collected', study_no: n, study_year: Y, collected_by: uid,
          collected_by_name: NAME[uid], collected_at: sv(), ...over,
        }],
      ]);

    it('лаборант берёт материал: счётчик +1 и номер в назначении одним пакетом', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(collect('p3_lab', 'p3-o-c1', n));
      const o = await readDoc('orders', 'p3-o-c1');
      assert.equal(o.study_no, n);
      assert.equal(o.study_year, Y);
      assert.equal(o.collected_by, 'p3_lab');
      // Регистратор (orders.write) — тоже: материал берут и на стойке.
      await assertSucceeds(collect('p3_reg', 'p3-o-c2', n + 1));
    });

    it('без шага счётчика, повтор или пропуск номера — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      // Счётчик не тронут.
      await assertFails(batch('p3_lab', [['update', 'orders', 'p3-o-c3', {
        status: 'collected', study_no: n, study_year: Y, collected_by: 'p3_lab',
        collected_by_name: NAME.p3_lab, collected_at: sv(),
      }]]));
      // Номер уже выданный (повтор) и номер через один (пропуск).
      await assertFails(collect('p3_lab', 'p3-o-c3', n, { over: { study_no: n - 1 } }));
      await assertFails(collect('p3_lab', 'p3-o-c3', n, { over: { study_no: n + 1 } }));
      // Счётчик прыжком.
      await assertFails(collect('p3_lab', 'p3-o-c3', n + 1));
      // Номер не числом.
      await assertFails(collect('p3_lab', 'p3-o-c3', n, { over: { study_no: String(n) } }));
      await assertSucceeds(collect('p3_lab', 'p3-o-c3', n));
    });

    it('«материал взят» без номера — в лаборатории отказ; в клинике без модуля — как раньше', async () => {
      await assertFails(updateDoc(doc(ctx('p3_lab'), 'orders', 'p3-o-c4'), { status: 'collected' }));
      await assertSucceeds(updateDoc(doc(ctx('p3_labLive'), 'orders', 'p3-o-live1'),
        { status: 'collected' }));
    });

    it('кто и когда взял — вошедший, сервер, ФИО из профиля; год — текущий', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertFails(collect('p3_lab', 'p3-o-c5', n, { over: { collected_by: 'p3_lab2' } }));
      await assertFails(collect('p3_lab', 'p3-o-c5', n, { over: { collected_at: Timestamp.now() } }));
      await assertFails(collect('p3_lab', 'p3-o-c5', n, { over: { collected_by_name: 'Другой' } }));
      // Год не текущий — и счётчик того года.
      const old = `${LAB}__lab-2020`;
      await assertFails(collect('p3_lab', 'p3-o-c5', 1, {
        over: { study_year: 2020 }, ctrId: old, ctr: { seq: 1, last_order_id: 'p3-o-c5' },
      }));
      await assertSucceeds(collect('p3_lab', 'p3-o-c5', n));
    });

    it('взятие материала не ставит замок result_id (интеграция фазы 4а)', async () => {
      // Раньше ветка «материал взят» result_id не проверяла: взятие ставило
      // назначению ссылку на несуществующий результат, и по назначению
      // больше не создавался ни один результат (замок не снять).
      const n = (await seqOf(CTR)) + 1;
      await assertFails(collect('p3_lab', 'p3-o-c12', n, { over: { result_id: 'p3-ghost' } }));
      await assertFails(collect('p3_lab', 'p3-o-c12', n, { over: { result_id: 'p3-a-ipdraft' } }));
      await assertSucceeds(collect('p3_lab', 'p3-o-c12', n));
      const o = await readDoc('orders', 'p3-o-c12');
      assert.equal(o.result_id, undefined);
      // Назначение не заперто: черновик по нему — да.
      await assertSucceeds(batch('p3_lab', [
        ['set', 'analyses', 'p3-a-c12', res('p3_lab', {
          order_id: 'p3-o-c12', study_no: n, study_year: Y, collected_at: o.collected_at,
          value_editors: ['p3_lab'],
        })],
        ['update', 'orders', 'p3-o-c12', { status: 'in_progress', result_id: 'p3-a-c12' }],
      ]));
    });

    it('неоплаченный приём — материал не берут и с номером; лаборатория без кассы — берут', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertFails(collect('p3_lab', 'p3-o-wait', n));
      const nc = `${LABNC}__lab-${Y}`;
      await assertSucceeds(collect('p3_labNC', 'p3-o-nc', (await seqOf(nc)) + 1, { ctrId: nc }));
    });

    it('счётчик исследований: кассир, чужая клиника, клиника без модуля — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      // Назначение с номером n уже лежит (в обход правил): шаг на него
      // проходит проверку «кому выдан», и отказ ниже — именно по праву.
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        await setDoc(doc(cx.firestore(), 'orders', 'p3-o-ctrprobe'), collectedOrder(LAB, n));
      });
      const step = { seq: n, last_order_id: 'p3-o-ctrprobe' };
      // Кассир: ни orders.write, ни analyses.write.
      await assertFails(setDoc(doc(ctx('p3_cash'), 'counters', CTR), step));
      // Лаборант другой лаборатории.
      await assertFails(setDoc(doc(ctx('p3_labOther'), 'counters', CTR), step));
      // «Цадмир»: модуля нет — счётчика исследований нет ни у кого.
      await assertFails(setDoc(doc(ctx('p3_labLive'), 'counters', `${LIVE}__lab-${Y}`), { seq: 1 }));
      await assertFails(setDoc(doc(ctx('p3_regLive'), 'counters', `${LIVE}__lab-${Y}`), { seq: 1 }));
      // Чужое назначение лаборант другой клиники не «берёт» и своим счётчиком.
      const o = `${OTHER}__lab-${Y}`;
      await assertFails(collect('p3_labOther', 'p3-o-c6', (await seqOf(o)) + 1, { ctrId: o }));
      // Зеркало: свой лаборант, тот же шаг.
      await assertSucceeds(setDoc(doc(ctx('p3_lab'), 'counters', CTR), step));
    });

    // Проверка интеграции фазы 3: один шаг счётчика и ДВА назначения с этим
    // номером одним пакетом проходили — номер одного исследования вставал
    // на пробирки двух пациентов.
    it('один шаг счётчика — одно назначение: второе с тем же номером — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      const collected = (uid) => ({
        status: 'collected', study_no: n, study_year: Y, collected_by: uid,
        collected_by_name: NAME[uid], collected_at: sv(),
      });
      await assertFails(batch('p3_lab', [
        ['set', 'counters', CTR, { seq: n, last_order_id: 'p3-o-c9' }],
        ['update', 'orders', 'p3-o-c9', collected('p3_lab')],
        ['update', 'orders', 'p3-o-c10', collected('p3_lab')],
      ]));
      // Счётчик называет другое назначение пакета — тоже отказ.
      await assertFails(batch('p3_lab', [
        ['set', 'counters', CTR, { seq: n, last_order_id: 'p3-o-c10' }],
        ['update', 'orders', 'p3-o-c9', collected('p3_lab')],
      ]));
      // Зеркало: тот же пакет с одним назначением.
      await assertSucceeds(collect('p3_lab', 'p3-o-c9', n));
      const c = await readDoc('counters', CTR);
      assert.equal(c.seq, n);
      assert.equal(c.last_order_id, 'p3-o-c9');
    });

    it('шаг счётчика исследований без назначения с этим номером — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      // Ни на кого.
      await assertFails(setDoc(doc(ctx('p3_lab'), 'counters', CTR), { seq: n }));
      // На назначение, у которого номера нет (материал не взят).
      await assertFails(setDoc(doc(ctx('p3_lab'), 'counters', CTR),
        { seq: n, last_order_id: 'p3-o-c11' }));
      // На несуществующее.
      await assertFails(setDoc(doc(ctx('p3_lab'), 'counters', CTR),
        { seq: n, last_order_id: 'p3-o-ghost' }));
      // Зеркало: шаг вместе с назначением, которому номер выдан.
      await assertSucceeds(collect('p3_lab', 'p3-o-c11', n));
    });

    it('номер, год и взятие после взятия неизменны', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(collect('p3_lab', 'p3-o-c7', n));
      const ref = doc(ctx('p3_lab'), 'orders', 'p3-o-c7');
      for (const over of [
        { study_no: n + 100 }, { study_year: Y - 1 }, { collected_by: 'p3_lab2' },
        { collected_at: Timestamp.now() }, { analysis_type_id: 'p3-at-x' },
      ]) {
        await assertFails(updateDoc(ref, { status: 'in_progress', ...over }));
      }
      await assertSucceeds(updateDoc(ref, { status: 'in_progress' }));
    });

    it('«результат внесён» — только вместе с выполненным результатом этого назначения', async () => {
      const ref = doc(ctx('p3_lab'), 'orders', 'p3-o-ip1');
      // Замок назначения — на его черновике (фаза 4): черновик ЭТОГО
      // назначения — ещё не результат (прежде здесь стоял черновик другого
      // назначения, и отказ шёл по order_id, а не по статусу — найдено
      // проверкой интеграции фазы 3).
      await assertFails(updateDoc(ref, { status: 'resulted' }));
      // Чужой результат (другого назначения, уже существующий) — не его,
      // и замок на него не переставить.
      await assertFails(updateDoc(ref, { status: 'resulted', result_id: 'p3-a-done1' }));
      // Черновик стал «готово» — тем же пакетом назначение закрывается
      // (замок прежний).
      await assertSucceeds(batch('p3_lab', [
        ['update', 'analyses', 'p3-a-ipdraft', performed('p3_lab')],
        ['update', 'orders', 'p3-o-ip1', { status: 'resulted' }],
      ]));
      // Из «материал взят» — сразу результатом, тоже одним пакетом.
      await assertSucceeds(batch('p3_lab', [
        ['set', 'analyses', 'p3-a-col2', res('p3_lab', {
          ...performed('p3_lab'), order_id: 'p3-o-col2', study_no: 102,
        })],
        ['update', 'orders', 'p3-o-col2', { status: 'resulted', result_id: 'p3-a-col2' }],
      ]));
    });

    it('чужая клиника не берёт материал у назначения лаборатории (А→Б и Б→А)', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertFails(collect('p3_labOther', 'p3-o-c8', n));
      const o = `${OTHER}__lab-${Y}`;
      await assertFails(collect('p3_lab', 'p3-o-other', (await seqOf(o)) + 1, { ctrId: o }));
      await assertSucceeds(collect('p3_lab', 'p3-o-c8', n));
    });

    // Ревью фазы 3 (мутант MX2 выживал): шаг счётчика исследований,
    // назвавший ЧУЖОЕ назначение с тем же номером и годом, проходил бы без
    // сверки клиники — номер пропадал бы без взятия.
    it('шаг счётчика исследований на назначение чужой клиники с тем же номером — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        await setDoc(doc(cx.firestore(), 'orders', 'p3-o-ctr-other'),
          collectedOrder(OTHER, n, { visit_id: 'p3-v-other' }));
        await setDoc(doc(cx.firestore(), 'orders', 'p3-o-ctr-own'), collectedOrder(LAB, n));
      });
      await assertFails(setDoc(doc(ctx('p3_lab'), 'counters', CTR),
        { seq: n, last_order_id: 'p3-o-ctr-other' }));
      // Зеркало: то же назначение своей клиники.
      await assertSucceeds(setDoc(doc(ctx('p3_lab'), 'counters', CTR),
        { seq: n, last_order_id: 'p3-o-ctr-own' }));
    });

    // Ревью фазы 3: правило чтения счётчика исследований не проверял ни один
    // тест, а транзакция взятия (OrdersRepository) читает его первой —
    // сломанное правило роняло бы каждое взятие материала у лаборатории.
    it('счётчик исследований читают лаборант и заведующий своей клиники — и в транзакции', async () => {
      if ((await seqOf(CTR)) === 0) {
        await testEnv.withSecurityRulesDisabled(async (cx) => {
          await setDoc(doc(cx.firestore(), 'counters', CTR), { seq: 1, last_order_id: 'x' });
        });
      }
      await assertSucceeds(getDoc(doc(ctx('p3_lab'), 'counters', CTR)));
      await assertSucceeds(getDoc(doc(ctx('p3_head'), 'counters', CTR)));
      await assertSucceeds(getDoc(doc(ctx('p3_reg'), 'counters', CTR)));
      const db = ctx('p3_lab');
      await assertSucceeds(runTransaction(db, async (tx) => {
        const snap = await tx.get(doc(db, 'counters', CTR));
        assert.ok(snap.exists());
      }));
      // Кассир — да: у него orders.read (оплата приёма по назначениям).
      await assertSucceeds(getDoc(doc(ctx('p3_cash'), 'counters', CTR)));
      // Без orders.read и analyses.read (врач с одним фибросканом), другая
      // лаборатория и «Цадмир» — нет.
      await assertFails(getDoc(doc(ctx('p3_fib'), 'counters', CTR)));
      await assertFails(getDoc(doc(ctx('p3_labOther'), 'counters', CTR)));
      await assertFails(getDoc(doc(ctx('p3_labLive'), 'counters', CTR)));
      const other = ctx('p3_labOther');
      await assertFails(runTransaction(other, async (tx) => {
        await tx.get(doc(other, 'counters', CTR));
      }));
    });

    it('«Цадмир»: маршрут назначения прежний — взят, в работе, результат', async () => {
      const ref = doc(ctx('p3_labLive'), 'orders', 'p3-o-live2');
      await assertSucceeds(updateDoc(ref, { status: 'collected' }));
      await assertSucceeds(updateDoc(ref, { status: 'in_progress' }));
      await assertSucceeds(updateDoc(ref, { status: 'resulted', result_id: 'an-live-x' }));
      // А ключ номера исследования в прежней ветке закреплён.
      await assertFails(updateDoc(doc(ctx('p3_labLive'), 'orders', 'p3-o-live3'),
        { status: 'collected', study_no: 1 }));
    });
  });

  // ── P3 ───────────────────────────────────────────────────────────────────
  describe('P3: статусы результата, проверка, утверждение, «четыре глаза»', () => {
    const up = (uid, id, patch) => updateDoc(doc(ctx(uid), 'analyses', id), patch);
    const put = (uid, id, data) => setDoc(doc(ctx(uid), 'analyses', id), data);
    // С фазы 4 (Q2) результат лаборатории рождается ТОЛЬКО вместе с
    // замком назначения: тем же пакетом назначению ставится result_id = id
    // результата — ровно пакет клиента (planOrderStep, create: true):
    // черновик уводит «материал взят» в работу, «готово» закрывает.
    // lock — правка назначения без смены статуса (только замок): отказы
    // ниже приходят по своей причине, а не по маршруту назначения.
    const create = (uid, id, data, { lock = false } = {}) => batch(uid, [
      ['set', 'analyses', id, data],
      ['update', 'orders', data.order_id, lock ? { result_id: id } : {
        status: data.status === 'done' ? 'resulted' : 'in_progress', result_id: id,
      }],
    ]);

    it('лаборант вносит черновик (назначение — «в работе» тем же пакетом) и переводит в «выполнен»', async () => {
      await assertSucceeds(batch('p3_lab', [
        ['set', 'analyses', 'p3-a-new1', res('p3_lab', { order_id: 'p3-o-col3', study_no: 103 })],
        ['update', 'orders', 'p3-o-col3', { status: 'in_progress', result_id: 'p3-a-new1' }],
      ]));
      await assertSucceeds(up('p3_lab', 'p3-a-new1', {
        ...performed('p3_lab'), results: [{ code: 'PT', value: 13 }],
        value_editors: arrayUnion('p3_lab'),
      }));
    });

    it('сразу «выполнен»: исполнитель — сам вошедший, время сервера, ФИО из профиля', async () => {
      const r2 = (over) => res('p3_lab', { ...performed('p3_lab'), order_id: 'p3-o-n2', ...over });
      for (const over of [
        { performed_by: 'p3_lab2' }, { performed_at: Timestamp.now() },
        { performed_by_name: 'Другой' }, { performed_by_name: '' },
      ]) {
        await assertFails(create('p3_lab', 'p3-a-new2', r2(over)));
      }
      const noName = r2({});
      delete noName.performed_by_name;
      await assertFails(create('p3_lab', 'p3-a-new2', noName));
      await assertSucceeds(create('p3_lab', 'p3-a-new2', r2({})));
    });

    it('без назначения, без взятого материала, чужой пациент, номер, приём, время или вид — отказ', async () => {
      const r3 = (over) => res('p3_lab', { order_id: 'p3-o-n3', ...over });
      const noOrder = r3({});
      delete noOrder.order_id;
      await assertFails(put('p3_lab', 'p3-a-new3', noOrder));
      // Назначения чужой клиники и несуществующего лаборант не правит —
      // результат пишется без правки назначения (отказ и по замку).
      await assertFails(put('p3_lab', 'p3-a-new3', r3({ order_id: 'p3-o-foreign', study_no: 106 })));
      await assertFails(put('p3_lab', 'p3-a-new3', r3({ order_id: 'p3-o-ghost' })));
      for (const over of [
        // Материал не взят: поля номера и взятия скопированы из назначения
        // (их там нет) — отказ только по статусу назначения (прежде отказ шёл
        // по несовпадению номера; проверка интеграции фазы 3).
        { order_id: 'p3-o-ordered', study_no: null, study_year: null, collected_at: null },
        // Материал взят, назначение отменено.
        { order_id: 'p3-o-cancelled', study_no: 108 },
        { order_id: 'p3-o-otherpat', study_no: 105 }, // другой пациент
        { study_no: 999 }, { study_year: Y - 1 }, { visit_id: 'p3-v-wait' },
        { collected_at: Timestamp.fromDate(new Date(Date.now() - 86400e3)) },
        { analysis_type_id: 'p3-at-o' },
      ]) {
        // Замок назначения ставится правильно (правка без смены статуса) —
        // отказ только по проверяемому условию результата.
        await assertFails(create('p3_lab', 'p3-a-new3', r3(over), { lock: true }));
      }
      // Время взятия — с допуском в секунду (миллисекунды на web).
      await assertSucceeds(create('p3_lab', 'p3-a-new3', r3({
        collected_at: Timestamp.fromMillis(COLLECTED.toMillis()),
      })));
    });

    it('результат не рождается проверенным, утверждённым, с заключением или погашенным', async () => {
      for (const over of [
        { status: 'verified' }, { status: 'approved' }, { status: 'cancelled' },
        { approved_by: 'p3_lab' }, { verified_by: 'p3_lab' },
        { conclusion: 'Норма', conclusion_by: 'p3_lab', conclusion_at: sv() },
        { voided: true, void_reason: 'x' },
      ]) {
        await assertFails(create('p3_lab', 'p3-a-new4', res('p3_lab', { order_id: 'p3-o-n4', ...over }),
          { lock: true }));
      }
      await assertSucceeds(create('p3_lab', 'p3-a-new4', res('p3_lab', { order_id: 'p3-o-n4', voided: false })));
    });

    it('автор записи — вошедший, время — сервер; комментарий лаборанта — с его подписью', async () => {
      const r5 = (over) => res('p3_lab', { order_id: 'p3-o-n5', ...over });
      await assertFails(create('p3_lab', 'p3-a-new5', r5({ created_by: 'p3_lab2' })));
      await assertFails(create('p3_lab', 'p3-a-new5', r5({ created_at: Timestamp.now() })));
      await assertFails(create('p3_lab', 'p3-a-new5', r5({
        lab_comment: 'Гемолиз', lab_comment_by: 'p3_lab2', lab_comment_at: sv(),
      })));
      await assertFails(create('p3_lab', 'p3-a-new5', r5({ lab_comment: 'Гемолиз' })));
      await assertSucceeds(create('p3_lab', 'p3-a-new5', r5({
        lab_comment: 'Гемолиз', lab_comment_by: 'p3_lab', lab_comment_at: sv(),
      })));
    });

    it('регистратор и врач результат не вносят', async () => {
      const r6 = (uid) => res(uid, { order_id: 'p3-o-n6' });
      await assertFails(create('p3_reg', 'p3-a-new6', r6('p3_reg')));
      await assertFails(create('p3_doc', 'p3-a-new6', r6('p3_doc')));
      await assertSucceeds(create('p3_lab', 'p3-a-new6', r6('p3_lab')));
    });

    it('из «выполнен» назад нельзя; правка в «выполнен» переподписывает исполнителя', async () => {
      await assertFails(up('p3_lab', 'p3-a-done3', { status: 'draft' }));
      // Значения поменял второй лаборант — исполнитель он, а не прежний.
      await assertFails(up('p3_lab2', 'p3-a-done3', { results: [{ code: 'PT', value: 14 }] }));
      await assertSucceeds(up('p3_lab2', 'p3-a-done3', {
        ...performed('p3_lab2'), results: [{ code: 'PT', value: 14 }],
        value_editors: arrayUnion('p3_lab2'),
      }));
      // Черновик правится черновиком без исполнителя.
      await assertFails(up('p3_lab', 'p3-a-d3', {
        results: [{ code: 'PT', value: 11 }], performed_by: 'p3_lab',
      }));
      await assertSucceeds(up('p3_lab', 'p3-a-d3', {
        results: [{ code: 'PT', value: 11 }], value_editors: arrayUnion('p3_lab'),
      }));
    });

    it('личность записи не меняется: пациент, назначение, номер, автор', async () => {
      for (const patch of [
        { patient_id: 'p3-pat-x' }, { order_id: 'p3-o-col2' }, { study_no: 1 },
        { study_year: Y - 1 }, { visit_id: null }, { created_by: 'p3_lab2' },
        { analysis_type_id: 'p3-at-o' }, { template_version: 2 },
      ]) {
        await assertFails(up('p3_lab', 'p3-a-d2', patch));
      }
      await assertSucceeds(up('p3_lab', 'p3-a-d2', {
        results: [{ code: 'PT', value: 10 }], value_editors: arrayUnion('p3_lab'),
      }));
    });

    it('лаборант не проверяет и не утверждает', async () => {
      await assertFails(up('p3_lab', 'p3-a-done4', verifyPatch('p3_lab')));
      await assertFails(up('p3_lab', 'p3-a-ver5', approvePatch('p3_lab')));
      await assertFails(up('p3_lab', 'p3-a-done4', {
        ...verifyPatch('p3_lab'), ...approvePatch('p3_lab'),
      }));
    });

    it('заведующий проверяет (подпись его, значения не трогаются) и утверждает', async () => {
      await assertFails(up('p3_head2', 'p3-a-done1', verifyPatch('p3_head2', { verified_by: 'p3_head' })));
      await assertFails(up('p3_head2', 'p3-a-done1', verifyPatch('p3_head2', { verified_at: Timestamp.now() })));
      await assertFails(up('p3_head2', 'p3-a-done1', verifyPatch('p3_head2', { verified_by_name: 'Другой' })));
      await assertFails(up('p3_head2', 'p3-a-done1', verifyPatch('p3_head2', {
        results: [{ code: 'PT', value: 99 }],
      })));
      await assertSucceeds(up('p3_head2', 'p3-a-done1', verifyPatch('p3_head2')));
      // Утверждение: подпись, ФИО и должность — из профиля.
      await assertFails(up('p3_head', 'p3-a-done1', approvePatch('p3_head', { approved_by: 'p3_head2' })));
      await assertFails(up('p3_head', 'p3-a-done1', approvePatch('p3_head', { approved_at: Timestamp.now() })));
      await assertFails(up('p3_head', 'p3-a-done1', approvePatch('p3_head', { approved_by_name: 'Главврач' })));
      await assertFails(up('p3_head', 'p3-a-done1', approvePatch('p3_head', { approved_position: 'Главный врач' })));
      await assertFails(up('p3_head', 'p3-a-done1', approvePatch('p3_head', {
        results: [{ code: 'PT', value: 99 }],
      })));
      await assertSucceeds(up('p3_head', 'p3-a-done1', approvePatch('p3_head')));
    });

    it('«Проверить и утвердить» одним шагом — нужны оба явных права', async () => {
      const both = (uid) => ({ ...verifyPatch(uid), ...approvePatch(uid) });
      await assertFails(up('p3_headA', 'p3-a-done2', both('p3_headA')));
      await assertFails(up('p3_headV', 'p3-a-done2', both('p3_headV')));
      // Проверить, не подписав проверку, — нельзя.
      await assertFails(up('p3_head', 'p3-a-done2', approvePatch('p3_head')));
      await assertSucceeds(up('p3_head', 'p3-a-done2', both('p3_head')));
      // Держатель одного approve утверждает уже проверенное.
      await assertSucceeds(up('p3_headA', 'p3-a-ver5', approvePatch('p3_headA')));
    });

    it('ФИО и должность утверждающего — из профиля без крайних пробелов (как пишет клиент)', async () => {
      const both = {
        ...verifyPatch('p3_headSp'), ...approvePatch('p3_headSp'),
        verified_by_name: 'Заведующий С Пробелами', approved_by_name: 'Заведующий С Пробелами',
        approved_position: 'Врач-лаборант',
      };
      await assertFails(up('p3_headSp', 'p3-a-done-sp', { ...both, approved_position: '  Врач-лаборант ' }));
      await assertFails(up('p3_headSp', 'p3-a-done-sp', { ...both, approved_position: null }));
      await assertSucceeds(up('p3_headSp', 'p3-a-done-sp', both));
      // Должности в профиле нет — клиент пишет null (или не пишет вовсе).
      await assertSucceeds(up('p3_head2', 'p3-a-done-np', {
        ...verifyPatch('p3_head2'), ...approvePatch('p3_head2'), approved_position: null,
      }));
    });

    it('черновик по взятому материалу: назначение «в работе» с result_id тем же пакетом', async () => {
      // Ровно пакет клиента (planOrderStep): у «материал взят» → «в работе»
      // назначение получает ссылку на черновик.
      await assertSucceeds(batch('p3_lab', [
        ['set', 'analyses', 'p3-a-colx', res('p3_lab', { order_id: 'p3-o-colx', study_no: 104 })],
        ['update', 'orders', 'p3-o-colx', {
          status: 'in_progress', result_id: 'p3-a-colx', clinic_id: LAB,
          updated_by: 'p3_lab', updated_at: sv(),
        }],
      ]));
    });

    it('заключение пишет только утверждающий — до утверждения или в нём', async () => {
      const concl = (uid, over = {}) => ({
        conclusion: 'Без особенностей', conclusion_by: uid, conclusion_at: sv(), ...over,
      });
      // Лаборант — ни в черновике, ни в проверенном.
      await assertFails(up('p3_lab', 'p3-a-d1', concl('p3_lab')));
      await assertFails(up('p3_lab', 'p3-a-ver2', concl('p3_lab')));
      // Проверяющий без approve — тоже нет.
      await assertFails(up('p3_headV', 'p3-a-ver2', concl('p3_headV')));
      // Чужая подпись под заключением — нет.
      await assertFails(up('p3_head', 'p3-a-ver2', concl('p3_head', { conclusion_by: 'p3_head2' })));
      await assertSucceeds(up('p3_head', 'p3-a-ver2', concl('p3_head')));
      // В записи утверждения — тоже можно.
      await assertSucceeds(up('p3_head', 'p3-a-ver1', {
        ...approvePatch('p3_head'), ...concl('p3_head', { conclusion: 'Показатели в норме' }),
      }));
    });

    it('«четыре глаза»: исполнитель не утверждает свой результат', async () => {
      const both = (uid) => ({ ...verifyPatch(uid), ...approvePatch(uid) });
      // Настроек клиники нет — у лаборатории «четыре глаза» включены.
      await assertFails(up('p3_head', 'p3-a-done-h', both('p3_head')));
      // four_eyes: true и настройки без поля — тоже включены.
      await assertFails(up('p3_head4', 'p3-a-4e', both('p3_head4')));
      await assertFails(up('p3_headNF', 'p3-a-nf', both('p3_headNF')));
      // Явное four_eyes: false — исполнитель утверждает сам.
      await assertSucceeds(up('p3_headOff', 'p3-a-off', both('p3_headOff')));
      // Зеркало: другой заведующий утверждает тот же результат.
      await assertSucceeds(up('p3_head2', 'p3-a-done-h', both('p3_head2')));
    });

    // Проверка интеграции фазы 3: правка одного комментария переподписывала
    // исполнителя, и заведующий, внёсший цифры, утверждал их сам после
    // комментария лаборанта.
    it('«четыре глаза»: комментарий лаборанта исполнителя не меняет, автор записи тоже не утверждает', async () => {
      const note = (uid) => ({
        lab_comment: 'Гемолиз +', lab_comment_by: uid, lab_comment_at: sv(),
        updated_by: uid, updated_at: sv(),
      });
      // Переподписать исполнителя одним комментарием — нельзя.
      await assertFails(up('p3_lab', 'p3-a-done-hc', { ...note('p3_lab'), ...performed('p3_lab') }));
      // Только переподпись, без значений — тоже нельзя.
      await assertFails(up('p3_lab', 'p3-a-done-hc', performed('p3_lab')));
      // Комментарий без переподписи — можно; исполнитель прежний.
      await assertSucceeds(up('p3_lab', 'p3-a-done-hc', note('p3_lab')));
      assert.equal((await readDoc('analyses', 'p3-a-done-hc')).performed_by, 'p3_head');
      const both = (uid) => ({ ...verifyPatch(uid), ...approvePatch(uid) });
      await assertFails(up('p3_head', 'p3-a-done-hc', both('p3_head')));
      // Автор записи — тоже «вносил»: исполнитель другой, а утвердить нельзя.
      await assertFails(up('p3_head', 'p3-a-done-cr', both('p3_head')));
      // Зеркало: другой заведующий утверждает обе.
      await assertSucceeds(up('p3_head2', 'p3-a-done-hc', both('p3_head2')));
      await assertSucceeds(up('p3_head2', 'p3-a-done-cr', both('p3_head2')));
    });

    // Ревью фазы 3: черновик правился без подписи — заведующий вписывал
    // цифры в черновик лаборанта, лаборант без правки нажимал «Готово», и
    // заведующий проходил «четыре глаза» и утверждал свои же цифры. Теперь
    // каждый, кто вносил значения, — в value_editors.
    it('«четыре глаза»: вписавший значения в черновик не утверждает их (value_editors)', async () => {
      const both = (uid) => ({ ...verifyPatch(uid), ...approvePatch(uid) });
      const vals = (v) => ({ results: [{ code: 'PT', value: v }] });
      await assertSucceeds(create('p3_lab', 'p3-a-ve1', res('p3_lab', {
        order_id: 'p3-o-ve1', study_no: 301, value_editors: ['p3_lab'],
      })));
      // Значения без себя в списке, с чужим uid, с вычеркнутым лаборантом — отказ.
      await assertFails(up('p3_head', 'p3-a-ve1', vals(77)));
      await assertFails(up('p3_head', 'p3-a-ve1', { ...vals(77), value_editors: arrayUnion('p3_head2') }));
      await assertFails(up('p3_head', 'p3-a-ve1', { ...vals(77), value_editors: ['p3_head'] }));
      await assertFails(up('p3_head', 'p3-a-ve1', {
        ...vals(77), value_editors: arrayUnion('p3_head', 'p3_head2'),
      }));
      // Заведующий вписывает цифры — вместе с собой в списке.
      await assertSucceeds(up('p3_head', 'p3-a-ve1', { ...vals(77), value_editors: arrayUnion('p3_head') }));
      assert.deepEqual((await readDoc('analyses', 'p3-a-ve1')).value_editors, ['p3_lab', 'p3_head']);
      // Лаборант без правки значений — «Готово» (исполнитель он).
      await assertSucceeds(up('p3_lab', 'p3-a-ve1', performed('p3_lab')));
      // Заведующий — не исполнитель и не автор, но вписывал: не утверждает.
      await assertFails(up('p3_head', 'p3-a-ve1', both('p3_head')));
      // Зеркало: другой заведующий утверждает.
      await assertSucceeds(up('p3_head2', 'p3-a-ve1', both('p3_head2')));
    });

    it('«четыре глаза»: исполнителя не переподписать мимо значений; updated_by — вошедший', async () => {
      const both = (uid) => ({ ...verifyPatch(uid), ...approvePatch(uid) });
      // Заведующий завёл и внёс значения «готово» сам.
      await assertSucceeds(create('p3_head', 'p3-a-ve2', res('p3_head', {
        ...performed('p3_head'), order_id: 'p3-o-ve2', study_no: 302, value_editors: ['p3_head'],
      })));
      // Лаборант переподписывает правкой даты или другого поля — отказ.
      await assertFails(up('p3_lab', 'p3-a-ve2', { ...performed('p3_lab'), date: '2026-01-01' }));
      await assertFails(up('p3_lab', 'p3-a-ve2', { ...performed('p3_lab'), patient_name: 'Иная' }));
      // Чужое имя в updated_by — отказ.
      await assertFails(up('p3_lab', 'p3-a-ve2', {
        lab_comment: 'Гемолиз', lab_comment_by: 'p3_lab', lab_comment_at: sv(),
        updated_by: 'p3_head', updated_at: sv(),
      }));
      // Правка значений — переподпись, и лаборант в списке.
      await assertSucceeds(up('p3_lab', 'p3-a-ve2', {
        ...performed('p3_lab'), results: [{ code: 'PT', value: 15 }],
        value_editors: arrayUnion('p3_lab'), updated_by: 'p3_lab', updated_at: sv(),
      }));
      assert.equal((await readDoc('analyses', 'p3-a-ve2')).performed_by, 'p3_lab');
      // Исполнитель теперь лаборант, но заведующий вносил — не утверждает.
      await assertFails(up('p3_head', 'p3-a-ve2', both('p3_head')));
      await assertSucceeds(up('p3_head2', 'p3-a-ve2', both('p3_head2')));
    });

    it('при создании в value_editors — только сам автор', async () => {
      const r3 = (ve) => res('p3_lab', { order_id: 'p3-o-ve3', study_no: 303, value_editors: ve });
      await assertFails(create('p3_lab', 'p3-a-ve3', r3(['p3_lab', 'p3_head'])));
      await assertFails(create('p3_lab', 'p3-a-ve3', r3(['p3_head'])));
      await assertFails(create('p3_lab', 'p3-a-ve3', r3('p3_lab')));
      await assertSucceeds(create('p3_lab', 'p3-a-ve3', r3(['p3_lab'])));
    });

    it('заключение после утверждения подписано утверждающим', async () => {
      // Заключение другого держателя approve утверждающий переподписывает
      // тем же шагом, иначе — отказ.
      await assertFails(up('p3_head', 'p3-a-ver-concl', approvePatch('p3_head')));
      await assertSucceeds(up('p3_head', 'p3-a-ver-concl', {
        ...approvePatch('p3_head'), conclusion: 'Без особенностей',
        conclusion_by: 'p3_head', conclusion_at: sv(),
      }));
    });

    it('супер-админ и владелец платформы без явного кода — отказ; с кодом — да', async () => {
      await assertFails(up('p3_super', 'p3-a-done5', verifyPatch('p3_super')));
      await assertFails(up('p3_platform', 'p3-a-done5', verifyPatch('p3_platform')));
      await assertFails(up('p3_super', 'p3-a-ver3', approvePatch('p3_super')));
      await assertFails(up('p3_platform', 'p3-a-ver3', approvePatch('p3_platform')));
      await assertSucceeds(up('p3_superCode', 'p3-a-done5', verifyPatch('p3_superCode')));
      await assertSucceeds(up('p3_superCode', 'p3-a-ver3', approvePatch('p3_superCode')));
      await assertSucceeds(up('p3_platformCode', 'p3-a-ver4', approvePatch('p3_platformCode')));
    });

    it('утверждённый результат неизменен — ни значения, ни статус, ни подписи', async () => {
      for (const uid of ['p3_lab', 'p3_head', 'p3_super', 'p3_platformCode']) {
        for (const patch of [
          { results: [{ code: 'PT', value: 50 }] }, { status: 'verified' }, { status: 'done' },
          { conclusion: 'Иное', conclusion_by: uid, conclusion_at: sv() },
          { approved_by: uid }, { lab_comment: 'x', lab_comment_by: uid, lab_comment_at: sv() },
        ]) {
          await assertFails(up(uid, 'p3-a-appr2', patch));
        }
      }
    });

    it('утверждённый гасится только с причиной и держателем analyses.approve', async () => {
      await assertFails(up('p3_lab', 'p3-a-appr3', voidPatch('p3_lab')));
      await assertFails(up('p3_super', 'p3-a-appr3', voidPatch('p3_super')));
      await assertFails(up('p3_head', 'p3-a-appr3', voidPatch('p3_head', '')));
      await assertSucceeds(up('p3_head', 'p3-a-appr3', voidPatch('p3_head')));
      // Погашенное заморожено целиком.
      await assertFails(up('p3_head', 'p3-a-appr3', { void_reason: 'Другая причина' }));
    });

    it('черновик и выполненный гасит тот, кто вносит; после гашения — ничего', async () => {
      await assertSucceeds(up('p3_lab', 'p3-a-done6', voidPatch('p3_lab')));
      await assertFails(up('p3_head', 'p3-a-done6', verifyPatch('p3_head')));
    });

    it('запись лаборатории без статуса (до модуля) правится, но в процесс не переводится', async () => {
      await assertFails(up('p3_lab', 'p3-a-legacy', { status: 'approved' }));
      await assertFails(up('p3_lab', 'p3-a-legacy', { status: 'done', ...performed('p3_lab') }));
      await assertFails(up('p3_head', 'p3-a-legacy', { approved_by: 'p3_head' }));
      await assertSucceeds(up('p3_lab', 'p3-a-legacy', { result: '41' }));
    });

    it('«Цадмир»: результат прежней формы создаётся, правится и гасится как раньше', async () => {
      const ref = doc(ctx('p3_labLive'), 'analyses', 'p3-a-live-new');
      // Прежний клиент пишет и order_id — это не ключ процесса.
      await assertSucceeds(setDoc(ref, {
        clinic_id: LIVE, patient_id: 'p3-pat', full_name: 'Асанова А.', birth_year: 1984,
        analysis_type: 'АСТ', result: '30', order_id: 'p3-o-live1', date: T,
        created_by: 'p3_labLive', created_at: sv(),
      }));
      await assertSucceeds(updateDoc(ref, {
        result: '31', updated_by: 'p3_labLive', updated_at: sv(),
      }));
      await assertSucceeds(updateDoc(ref, voidPatch('p3_labLive')));
      await assertSucceeds(updateDoc(doc(ctx('p3_labLive'), 'analyses', 'p3-a-live'), { result: '42' }));
    });

    it('«Цадмир»: ключи процесса не пишет никто — ни создание, ни правка', async () => {
      const live = (over) => ({
        clinic_id: LIVE, patient_id: 'p3-pat', analysis_type: 'АСТ', result: '30', date: T,
        created_by: 'p3_labLive', ...over,
      });
      for (const over of [
        { status: 'approved' }, { status: 'draft' }, { approved_by: 'p3_labLive' },
        { performed_by: 'p3_labLive' }, { study_no: 1 }, { conclusion: 'x' },
      ]) {
        await assertFails(setDoc(doc(ctx('p3_labLive'), 'analyses', 'p3-a-live-bad'), live(over)));
        await assertFails(updateDoc(doc(ctx('p3_labLive'), 'analyses', 'p3-a-live'), over));
      }
      // Заведующий «Цадмир» с явными кодами: ветки лаборатории там нет.
      await assertFails(setDoc(doc(ctx('p3_headLive'), 'analyses', 'p3-a-live-bad'),
        { ...res('p3_headLive'), clinic_id: LIVE, order_id: 'p3-o-livecol', study_no: 107,
          visit_id: 'p3-v-live', analysis_type_id: null, template_version: null }));
      await assertSucceeds(setDoc(doc(ctx('p3_labLive'), 'analyses', 'p3-a-live-bad'), live({})));
    });

    it('чужая клиника: ни внести, ни проверить, ни утвердить, ни погасить (А→Б и Б→А)', async () => {
      await assertFails(put('p3_labOther', 'p3-a-x1', res('p3_labOther')));
      await assertFails(up('p3_headOther', 'p3-a-done-tpl', verifyPatch('p3_headOther')));
      await assertFails(up('p3_headOther', 'p3-a-ver-tpl', approvePatch('p3_headOther')));
      await assertFails(up('p3_headOther', 'p3-a-appr1', voidPatch('p3_headOther')));
      await assertFails(up('p3_head', 'p3-a-other-done', verifyPatch('p3_head')));
      await assertFails(up('p3_head', 'p3-a-other-appr', voidPatch('p3_head')));
      // Зеркало: своя проверка того же.
      await assertSucceeds(up('p3_head', 'p3-a-done-tpl', verifyPatch('p3_head')));
    });

    it('отключённый сотрудник не вносит и не правит', async () => {
      await assertFails(put('p3_labDis', 'p3-a-x2', res('p3_labDis')));
      await assertFails(up('p3_labDis', 'p3-a-d-tpl', { results: [] }));
    });
  });

  // ── P4 ───────────────────────────────────────────────────────────────────
  describe('P4: бланк пациенту — номер только из счётчика, тем же пакетом', () => {
    const CTR = `${LAB}__docs-${Y}`;
    const num = (n) => `${Y}-${String(n).padStart(6, '0')}`;
    const issueDoc = (uid, n, anId, over = {}) => ({
      clinic_id: LAB, number: num(n), seq: n, year: Y, kind: 'issue', analysis_id: anId,
      patient_id: 'p3-pat', revision: 1, format: 'pdf', layout_version: 1,
      snapshot: {
        clinic: { name: 'Ибн Сина' }, patient: { name: 'Асанова А.', sex: 'F' },
        study_no: 101, values: [{ code: 'PT', value: 12 }],
        signers: [{ role: 'Утвердил', name: NAME.p3_head }], template: { code: 'COAG', version: 1 },
      },
      issued_by: uid, issued_by_name: NAME[uid], issued_at: sv(), ...over,
    });
    // С фазы 4 (Q3) выдача создаёт тем же пакетом маркер результата
    // lab_issue_markers/<результат> — один номер бланка на результат.
    // Поэтому у каждой успешной выдачи ниже свой утверждённый результат
    // (p3-a-apprI<k>), а отказы приходят с правильным маркером — по своей
    // причине.
    const marker = (uid, anId, iid, number, c = LAB) => ['set', 'lab_issue_markers', anId, {
      clinic_id: c, analysis_id: anId, issue_id: iid, number, created_at: sv(), created_by: uid,
    }];
    const issue = (uid, anId, { n, over = {}, ctr, id } = {}) => batch(uid, [
      ['set', 'counters', CTR, ctr ?? { seq: n }],
      ['set', 'document_issues', id ?? `${CTR}__${n}`, issueDoc(uid, n, anId, over)],
      marker(uid, anId, id ?? `${CTR}__${n}`, over.number ?? num(n)),
    ]);
    const dup = (uid, ref, k, over = {}) => setDoc(doc(ctx(uid), 'document_issues', `${ref}__dup${k}`), {
      clinic_id: LAB, number: over.number ?? 'x', kind: 'reprint', ref_issue_id: ref,
      analysis_id: 'p3-a-appr-dup', patient_id: 'p3-pat', format: 'pdf', layout_version: 1,
      issued_by: uid, issued_by_name: NAME[uid], issued_at: sv(), ...over,
    });

    it('утверждённый результат выдаётся: запись о выдаче и шаг счётчика одним пакетом', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p3_lab', 'p3-a-apprI1', { n }));
      // Врач тоже печатает бланк (analyses.read).
      await assertSucceeds(issue('p3_doc', 'p3-a-apprI2', { n: n + 1 }));
      const d = await readDoc('document_issues', `${CTR}__${n}`);
      assert.equal(d.number, num(n));
    });

    it('номер не по счётчику, повтор и пропуск номера — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      // Счётчик не шагнул (маркер — тем же пакетом, как положено).
      await assertFails(batch('p3_lab', [
        ['set', 'document_issues', `${CTR}__${n}`, issueDoc('p3_lab', n, 'p3-a-apprI3')],
        marker('p3_lab', 'p3-a-apprI3', `${CTR}__${n}`, num(n)),
      ]));
      // Повтор: номер, уже выданный (запись есть — это правка, а правки нет).
      await assertFails(issue('p3_lab', 'p3-a-apprI3', { n: n - 1, ctr: { seq: n } }));
      await assertFails(issue('p3_lab', 'p3-a-apprI3', { n, id: `${CTR}__${n - 1}` }));
      // Номер не тот, что дал счётчик (через один, и строкой не того номера).
      await assertFails(issue('p3_lab', 'p3-a-apprI3', { n: n + 1, ctr: { seq: n } }));
      await assertFails(issue('p3_lab', 'p3-a-apprI3', { n, over: { number: num(n + 1) } }));
      await assertFails(issue('p3_lab', 'p3-a-apprI3', { n, over: { number: `${Y}-${n}` } }));
      await assertSucceeds(issue('p3_lab', 'p3-a-apprI3', { n }));
    });

    it('прежний путь в лаборатории закрыт: шаг счётчика без выдачи и add() с любым номером', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertFails(setDoc(doc(ctx('p3_lab'), 'counters', CTR), { seq: n }));
      await assertFails(setDoc(doc(ctx('p3_lab'), 'document_issues', 'p3-di-any'), {
        clinic_id: LAB, number: '2026-000042', kind: 'analysis_result', entity: 'analysis',
        entity_id: 'p3-a-appr1', issued_by: 'p3_lab', issued_at: sv(),
      }));
      // Регистратор не крутит номер бланка и прежней веткой счётчиков.
      await assertFails(setDoc(doc(ctx('p3_reg'), 'counters', CTR), { seq: n }));
    });

    it('выдаётся только утверждённое по утверждённой версии норм и не погашенное', async () => {
      const n = (await seqOf(CTR)) + 1;
      for (const an of ['p3-a-d-tpl', 'p3-a-done-tpl', 'p3-a-ver-tpl', 'p3-a-voided',
        'p3-a-appr-nov', 'p3-a-appr-old', 'p3-a-ghost']) {
        await assertFails(issue('p3_lab', an, { n }));
      }
      // Пациент записи о выдаче — пациент результата.
      await assertFails(issue('p3_lab', 'p3-a-apprI4', { n, over: { patient_id: 'p3-pat-x' } }));
      await assertSucceeds(issue('p3_lab', 'p3-a-apprI4', { n }));
    });

    it('результат чужой клиники не выдаётся (и чужая клиника не выдаёт наш)', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertFails(issue('p3_lab', 'p3-a-other-appr', { n }));
      // Б→А: вторая лаборатория своим счётчиком выдаёт наш результат.
      const octr = `${OTHER}__docs-${Y}`;
      const on = (await seqOf(octr)) + 1;
      const otherIssue = (anId) => batch('p3_labOther', [
        ['set', 'counters', octr, { seq: on }],
        ['set', 'document_issues', `${octr}__${on}`, {
          ...issueDoc('p3_labOther', on, anId), clinic_id: OTHER,
        }],
        marker('p3_labOther', anId, `${octr}__${on}`, num(on), OTHER),
      ]);
      await assertFails(otherIssue('p3-a-apprI5'));
      // Зеркала: каждая выдаёт свой.
      await assertSucceeds(otherIssue('p3-a-other-appr'));
      await assertSucceeds(issue('p3_lab', 'p3-a-apprI5', { n }));
    });

    it('запись о выдаче: год, редакция, формат, снимок, ключи, кто и когда', async () => {
      const n = (await seqOf(CTR)) + 1;
      for (const over of [
        { revision: 2 }, { format: 'docx' }, { layout_version: 0 }, { layout_version: '1' },
        { snapshot: 'текст' }, { extra: 1 }, { issued_by: 'p3_doc' },
        { issued_at: Timestamp.now() }, { issued_by_name: 'Другой' }, { kind: 'replacement' },
      ]) {
        await assertFails(issue('p3_lab', 'p3-a-apprI6', { n, over }));
      }
      const noSnap = issueDoc('p3_lab', n, 'p3-a-apprI6');
      delete noSnap.snapshot;
      await assertFails(batch('p3_lab', [
        ['set', 'counters', CTR, { seq: n }], ['set', 'document_issues', `${CTR}__${n}`, noSnap],
        marker('p3_lab', 'p3-a-apprI6', `${CTR}__${n}`, num(n)),
      ]));
      // Год не текущий — даже со своим счётчиком того года.
      await assertFails(batch('p3_lab', [
        ['set', 'counters', `${LAB}__docs-2020`, { seq: 1 }],
        ['set', 'document_issues', `${LAB}__docs-2020__1`, {
          ...issueDoc('p3_lab', 1, 'p3-a-apprI6'), year: 2020, number: '2020-000001',
        }],
        marker('p3_lab', 'p3-a-apprI6', `${LAB}__docs-2020__1`, '2020-000001'),
      ]));
      await assertSucceeds(issue('p3_lab', 'p3-a-apprI6', { n }));
    });

    it('дубликат: тот же номер, без шага счётчика, по порядку', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p3_lab', 'p3-a-appr-dup', { n }));
      const ref = `${CTR}__${n}`;
      await assertFails(dup('p3_lab', ref, 1, { number: num(n + 1) }));
      await assertFails(dup('p3_lab', ref, 2, { number: num(n) })); // пропуск dup1
      await assertFails(dup('p3_lab', ref, 1, { number: num(n), issued_by: 'p3_doc' }));
      await assertFails(dup('p3_lab', ref, 1, { number: num(n), analysis_id: 'p3-a-appr1' }));
      await assertFails(dup('p3_lab', ref, 1, { number: num(n), snapshot: {} }));
      await assertSucceeds(dup('p3_lab', ref, 1, { number: num(n) }));
      await assertSucceeds(dup('p3_doc', ref, 2, { number: num(n) }));
      // Дубликат со шагом счётчика — отказ: счётчик шагает только с выдачей.
      await assertFails(batch('p3_lab', [
        ['set', 'counters', CTR, { seq: n + 1 }],
        ['set', 'document_issues', `${ref}__dup3`, {
          clinic_id: LAB, number: num(n), kind: 'reprint', ref_issue_id: ref,
          issued_by: 'p3_lab', issued_by_name: NAME.p3_lab, issued_at: sv(),
        }],
      ]));
      // Прежняя запись реестра (не выдача лаборатории) дубликатом не печатается.
      await assertFails(dup('p3_lab', 'p3-di-old', 1, { number: `${Y}-000099`, analysis_id: 'p3-a-appr1' }));
      // …и именно из-за вида записи: запись ФОРМЫ выдачи (id, номер по seq,
      // результат, пациент) отказывает как analysis_result и проходит как issue.
      const k = (n) => `${LAB}__docs-${Y}__${n}`;
      await assertFails(dup('p3_lab', k(90001), 1, { number: num(90001), analysis_id: 'p3-a-appr1' }));
      // Пациент дубликата — пациент выдачи (мутант MX3 выживал).
      await assertFails(dup('p3_lab', k(90002), 1, {
        number: num(90002), analysis_id: 'p3-a-appr1', patient_id: 'p3-pat-x',
      }));
      await assertSucceeds(dup('p3_lab', k(90002), 1, { number: num(90002), analysis_id: 'p3-a-appr1' }));
    });

    // Ревью фазы 3: reprintOf верил одному kind 'issue'. Запись, заведённая
    // прежней веткой реестра (любой id, выдуманный снимок), пока у клиники
    // не было модуля, печаталась «Дубликатом» с номером реестра.
    it('дубликат — только с настоящей выдачи: id и номер по seq, результат утверждён сейчас', async () => {
      const k = (n) => `${LAB}__docs-${Y}__${n}`;
      // kind 'issue', но id не формы выдачи (прежде проходило) — и без seq,
      // и с номером по seq.
      await assertFails(dup('p3_lab', 'p3-di-old2i', 1, { number: `${Y}-000098`, analysis_id: 'p3-a-appr1' }));
      await assertFails(dup('p3_lab', 'p3-di-old3i', 1, { number: num(90006), analysis_id: 'p3-a-appr1' }));
      // Зеркало прежнего вида: тот же документ как analysis_result — тоже нет.
      await assertFails(dup('p3_lab', 'p3-di-old2', 1, { number: `${Y}-000098`, analysis_id: 'p3-a-appr1' }));
      // Номер выдачи не по её seq.
      await assertFails(dup('p3_lab', k(90003), 1, { number: num(90004), analysis_id: 'p3-a-appr1' }));
      // Результат выдачи не утверждён (выдача прошла бы только мимо правил).
      await assertFails(dup('p3_lab', k(90005), 1, { number: num(90005), analysis_id: 'p3-a-done-tpl' }));
      // Зеркало: настоящая выдача (тот же документ формы, утверждённый результат).
      await assertSucceeds(dup('p3_doc', k(90002), 2, { number: num(90002), analysis_id: 'p3-a-appr1' }));
    });

    // Ревью фазы 3: прежняя ветка реестра принимала любой id и любой вид.
    it('прежняя ветка реестра: id и вид выдачи лаборатории закрыты всем, в том числе «Цадмир»', async () => {
      const n = (await seqOf(CTR)) + 1;
      const old = (uid, c, id, over = {}) => setDoc(doc(ctx(uid), 'document_issues', id), {
        clinic_id: c, number: num(n), kind: 'analysis_result', entity: 'analysis',
        entity_id: 'x', issued_by: uid, issued_at: sv(), ...over,
      });
      // Сотрудник «Цадмир» «занимает» id следующей выдачи лаборатории и её дубликата.
      await assertFails(old('p3_labLive', LIVE, `${CTR}__${n}`));
      await assertFails(old('p3_doc', LAB, `${CTR}__${n}`));
      await assertFails(old('p3_labLive', LIVE, `${CTR}__${n - 1}__dup7`));
      // И свой id той же формы — тоже нет.
      await assertFails(old('p3_labLive', LIVE, `${LIVE}__docs-${Y}__1`));
      // Вид выдачи лаборатории прежней веткой — нет (ни issue, ни reprint).
      await assertFails(old('p3_labLive', LIVE, 'p3-di-live-forged', {
        kind: 'issue', analysis_id: 'p3-a-live', patient_id: 'p3-pat', snapshot: {},
      }));
      await assertFails(old('p3_labLive', LIVE, 'p3-di-live-forged', { kind: 'reprint' }));
      // Зеркало: прежний add() «Цадмир» — случайный id и свой вид.
      await assertSucceeds(old('p3_labLive', LIVE, 'p3-di-live-ok'));
      // Выдача лаборатории с этим номером проходит — id никто не занял.
      await assertSucceeds(issue('p3_lab', 'p3-a-apprI7', { n }));
    });

    // Ревью фазы 3: existsAfter принимал запись выдачи, лежавшую ДО пакета
    // (заведённую прежней веткой с любым id) — счётчик шагал без выдачи.
    it('счётчик бланков шагает только с выдачей, созданной этим же пакетом', async () => {
      const ctr4 = `${LAB4}__docs-${Y}`;
      const n = (await seqOf(ctr4)) + 1;
      // Каждой выдаче — свой результат (один номер бланка на результат, Q3).
      const issue4 = (m, an) => batch('p3_head4', [
        ['set', 'counters', ctr4, { seq: m }],
        ['set', 'document_issues', `${ctr4}__${m}`, {
          ...issueDoc('p3_head4', m, an), clinic_id: LAB4,
        }],
        marker('p3_head4', an, `${ctr4}__${m}`, num(m), LAB4),
      ]);
      // Зеркало: выдача тем же пакетом — да.
      await assertSucceeds(issue4(n, 'p3-a-4e-appr'));
      // Запись с id следующей выдачи уже лежит (до выкатки — прежней веткой).
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        await setDoc(doc(cx.firestore(), 'document_issues', `${ctr4}__${n + 1}`), {
          clinic_id: LIVE, number: num(n + 1), kind: 'analysis_result', issued_by: 'x',
        });
      });
      await assertFails(setDoc(doc(ctx('p3_head4'), 'counters', ctr4), { seq: n + 1 }));
      await assertFails(issue4(n + 1, 'p3-a-4e-appr2'));
    });

    // Ревью фазы 3: реестр отдавал снимок (значения, нормы, заключение,
    // дату рождения) и тому, кому сам результат закрыт.
    it('выдачу лаборатории читает только держатель analyses.read; прежние записи — как раньше', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p3_lab', 'p3-a-apprI8', { n }));
      const id = `${CTR}__${n}`;
      const q = (uid) => getDocs(query(collection(ctx(uid), 'document_issues'),
        where('clinic_id', '==', LAB)));
      await assertFails(getDoc(doc(ctx('p3_fib'), 'analyses', 'p3-a-appr1')));
      await assertFails(getDoc(doc(ctx('p3_fib'), 'document_issues', id)));
      await assertFails(getDoc(doc(ctx('p3_fib'), 'document_issues', `${LAB}__docs-${Y}__90002`)));
      // Запрос реестра целиком: на проде он отклоняется (правила не фильтр —
      // вид записи запросом не ограничен); эмулятор бывает мягче. Инвариант
      // для обоих: снимка выдачи лаборатории врач с одним фибросканом не
      // получает никогда.
      let got = [];
      try {
        got = (await q('p3_fib')).docs.map((d) => d.data().kind);
      } catch (_) {
        got = [];
      }
      assert.ok(!got.includes('issue') && !got.includes('reprint')
        && !got.includes('replacement'),
        `запрос реестра отдал снимки выдачи: ${got.join(', ')}`);
      // Запись прежнего вида — по-прежнему.
      await assertSucceeds(getDoc(doc(ctx('p3_fib'), 'document_issues', 'p3-di-old')));
      // Зеркало: лаборант и врач (analyses.read) читают выдачу и реестр.
      await assertSucceeds(getDoc(doc(ctx('p3_lab'), 'document_issues', id)));
      await assertSucceeds(q('p3_doc'));
      await assertSucceeds(q('p3_platform'));
    });

    it('дубликат погашенного результата не печатается', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p3_lab', 'p3-a-appr-void', { n }));
      const ref = `${CTR}__${n}`;
      // Выданный утверждённый правилами больше не гасится (решение
      // владельца 04.12.2026, D1 — блок «Решения владельца после 4а»).
      // Погашенным с выданным бланком бывает только результат, погашенный
      // до этого решения, — так он здесь и засеивается, в обход правил.
      await assertFails(updateDoc(doc(ctx('p3_head'), 'analyses', 'p3-a-appr-void'),
        voidPatch('p3_head')));
      await assertSucceeds(dup('p3_lab', ref, 1, { number: num(n), analysis_id: 'p3-a-appr-void' }));
      await testEnv.withSecurityRulesDisabled(async (cx) => {
        await updateDoc(doc(cx.firestore(), 'analyses', 'p3-a-appr-void'), {
          ...voidPatch('p3_head'), voided_at: Timestamp.now(),
        });
      });
      await assertFails(dup('p3_lab', ref, 2, { number: num(n), analysis_id: 'p3-a-appr-void' }));
    });

    it('чужая клиника не печатает дубликат нашей выдачи', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p3_lab', 'p3-a-appr-dup2', { n }));
      await assertFails(setDoc(doc(ctx('p3_labOther'), 'document_issues', `${CTR}__${n}__dup1`), {
        clinic_id: OTHER, number: num(n), kind: 'reprint', ref_issue_id: `${CTR}__${n}`,
        issued_by: 'p3_labOther', issued_by_name: NAME.p3_labOther, issued_at: sv(),
      }));
    });

    it('реестр не правится и не стирается — никем', async () => {
      const n = await seqOf(CTR);
      for (const uid of ['p3_lab', 'p3_head', 'p3_super', 'p3_platform']) {
        await assertFails(updateDoc(doc(ctx(uid), 'document_issues', `${CTR}__${n}`), { number: 'x' }));
        await assertFails(deleteDoc(doc(ctx(uid), 'document_issues', `${CTR}__${n}`)));
      }
    });

    it('«Цадмир»: прежний путь — транзакция счётчика и add() с любым непустым номером', async () => {
      const ctr = `${LIVE}__docs-${Y}`;
      const n = (await seqOf(ctr)) + 1;
      await assertSucceeds(setDoc(doc(ctx('p3_labLive'), 'counters', ctr), { seq: n }));
      await assertSucceeds(setDoc(doc(ctx('p3_labLive'), 'document_issues', 'p3-di-live'), {
        clinic_id: LIVE, number: `${Y}-${String(n).padStart(6, '0')}`, kind: 'analysis_result',
        entity: 'analysis', entity_id: 'p3-a-live', patient_name: 'Асанова А.',
        issued_by: 'p3_labLive', issued_at: sv(),
      }));
      // Ветки лаборатории у «Цадмир» нет: запись выдачи формы фазы 3 там —
      // это прежняя ветка (любой номер), и счётчик она не требует.
      await assertFails(setDoc(doc(ctx('p3_labLive'), 'document_issues', 'p3-di-live2'), {
        clinic_id: LIVE, number: '', issued_by: 'p3_labLive',
      }));
    });
  });

  // ── Изоляция прежних форм: «Цадмир» ↔ лаборатория ────────────────────────
  // Таблица ISO гоняет обе клиники с модулем; здесь — прежние формы записей
  // между клиникой без модуля и лабораторией, в обе стороны (А→Б и Б→А).
  describe('Изоляция: «Цадмир» и лаборатория не пишут друг другу и прежней формой', () => {
    it('результат прежней формы, назначение и запись выдачи — только в своей клинике', async () => {
      const oldResult = (c, uid) => ({
        clinic_id: c, patient_id: 'p3-pat', analysis_type: 'АЛТ', result: '40', date: T,
        created_by: uid,
      });
      const oldIssue = (c, uid) => ({
        clinic_id: c, number: `${Y}-000777`, kind: 'analysis_result', entity: 'analysis',
        entity_id: 'x', issued_by: uid, issued_at: sv(),
      });
      // «Цадмир» → лаборатория.
      await assertFails(setDoc(doc(ctx('p3_labLive'), 'analyses', 'p3-x-1'), oldResult(LAB, 'p3_labLive')));
      await assertFails(setDoc(doc(ctx('p3_labLive'), 'document_issues', 'p3-x-2'), oldIssue(LAB, 'p3_labLive')));
      await assertFails(setDoc(doc(ctx('p3_regLive'), 'orders', 'p3-x-3'), order(LAB, { visit_id: null })));
      await assertFails(updateDoc(doc(ctx('p3_labLive'), 'analyses', 'p3-a-legacy'), { result: '1' }));
      await assertFails(getDoc(doc(ctx('p3_labLive'), 'analyses', 'p3-a-appr1')));
      // Лаборатория → «Цадмир».
      await assertFails(setDoc(doc(ctx('p3_lab'), 'analyses', 'p3-x-4'), oldResult(LIVE, 'p3_lab')));
      await assertFails(setDoc(doc(ctx('p3_lab'), 'document_issues', 'p3-x-5'), oldIssue(LIVE, 'p3_lab')));
      await assertFails(setDoc(doc(ctx('p3_reg'), 'orders', 'p3-x-6'), order(LIVE, { visit_id: null })));
      await assertFails(updateDoc(doc(ctx('p3_lab'), 'analyses', 'p3-a-live'), { result: '1' }));
      await assertFails(getDoc(doc(ctx('p3_lab'), 'analyses', 'p3-a-live')));
      // Зеркало: каждый у себя — тем же запросом.
      await assertSucceeds(setDoc(doc(ctx('p3_labLive'), 'analyses', 'p3-x-7'), oldResult(LIVE, 'p3_labLive')));
      await assertSucceeds(setDoc(doc(ctx('p3_labLive'), 'document_issues', 'p3-x-8'), oldIssue(LIVE, 'p3_labLive')));
      await assertSucceeds(getDoc(doc(ctx('p3_lab'), 'analyses', 'p3-a-appr1')));
    });
  });

  // ── P5 ───────────────────────────────────────────────────────────────────
  describe('P5: журнал доступа к медданным (access_log)', () => {
    const entry = (uid, over = {}) => ({
      clinic_id: LAB, uid, patient_id: 'p3-pat', action: 'view', at: sv(), ...over,
    });
    const log = (uid, id, data) => setDoc(doc(ctx(uid), 'access_log', id), data);

    it('любой сотрудник пишет свой след: открыл карту, напечатал, выгрузил', async () => {
      await assertSucceeds(log('p3_lab', 'p3-al-1', entry('p3_lab')));
      await assertSucceeds(log('p3_reg', 'p3-al-2', entry('p3_reg', { action: 'print', object_id: `${Y}-000001` })));
      await assertSucceeds(log('p3_cash', 'p3-al-3', entry('p3_cash')));
      await assertSucceeds(log('p3_nurse', 'p3-al-4', entry('p3_nurse', { action: 'export' })));
      // Выгрузка журнала — без одного пациента.
      await assertSucceeds(log('p3_dir', 'p3-al-5', entry('p3_dir', { action: 'export', patient_id: '' })));
    });

    it('чужое имя, время клиента, действие не из списка, лишний ключ, без пациента — отказ', async () => {
      for (const over of [
        { uid: 'p3_reg' }, { at: Timestamp.now() }, { action: 'delete' }, { session_id: 's1' },
        { patient_id: '' }, { patient_id: 5 }, { object_id: 5 }, { object_id: 'x'.repeat(201) },
      ]) {
        await assertFails(log('p3_lab', 'p3-al-bad', entry('p3_lab', over)));
      }
      const noAt = entry('p3_lab');
      delete noAt.at;
      await assertFails(log('p3_lab', 'p3-al-bad', noAt));
      await assertSucceeds(log('p3_lab', 'p3-al-bad', entry('p3_lab')));
    });

    it('выгрузка журнала: 400 записей одним пакетом (по записи на пациента)', async () => {
      // Ровно пакет клиента (AccessLogRepository.logExport): предел пакета
      // 500, клиент режет по 400. Правило читает одни и те же профиль и
      // клинику — предел обращений к документам не перейдён.
      const db = ctx('p3_dir');
      const b = writeBatch(db);
      for (let i = 0; i < 400; i++) {
        b.set(doc(db, 'access_log', `p3-al-exp-${i}`), entry('p3_dir', {
          action: 'export', patient_id: `p3-pat-${i}`, object_id: 'Журнал анализов (PDF)',
        }));
      }
      await assertSucceeds(b.commit());
    });

    it('в чужую клинику — отказ; владелец платформы пишет и в чужую', async () => {
      await assertFails(log('p3_labLive', 'p3-al-x1', entry('p3_labLive')));
      await assertFails(log('p3_labOther', 'p3-al-x2', entry('p3_labOther')));
      await assertSucceeds(log('p3_platformLive', 'p3-al-x3', entry('p3_platformLive')));
      // Отключённый сотрудник не пишет.
      await assertFails(log('p3_labDis', 'p3-al-x4', entry('p3_labDis')));
    });

    it('читают супер-админ, держатель audit.read и владелец платформы; лаборант — нет', async () => {
      const q = (uid) => getDocs(query(collection(ctx(uid), 'access_log'),
        where('clinic_id', '==', LAB)));
      await assertSucceeds(getDoc(doc(ctx('p3_super'), 'access_log', 'p3-al-seed')));
      await assertSucceeds(q('p3_dir'));
      await assertSucceeds(q('p3_rec')); // Ресепшен держит audit.read
      await assertSucceeds(q('p3_platformLive'));
      await assertFails(q('p3_lab'));
      await assertFails(getDoc(doc(ctx('p3_lab'), 'access_log', 'p3-al-seed')));
      await assertFails(getDoc(doc(ctx('p3_labOther'), 'access_log', 'p3-al-seed')));
    });

    it('правки и удаления нет ни у кого', async () => {
      for (const uid of ['p3_lab', 'p3_super', 'p3_platform', 'p3_platformLive']) {
        await assertFails(updateDoc(doc(ctx(uid), 'access_log', 'p3-al-seed'), { action: 'print' }));
        await assertFails(deleteDoc(doc(ctx(uid), 'access_log', 'p3-al-seed')));
      }
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// ФАЗА 4а «ИБН СИНА»: исправление утверждённого результата новой редакцией,
// один действующий результат на назначение, один номер бланка на результат,
// выдача взамен (docs/ibn_sina/PLAN.md: 2.5 «Исправление после утверждения —
// только новой редакцией», 2.6, 3.5 «редакции», «Фаза 4»; контракты Q1–Q4).
//
// Три клиники: лаборатория (всё, включая lab_workflow), вторая лаборатория
// (изоляция А→Б и Б→А) и клиника как «Цадмир (основная)» — без модуля: у неё
// прежние пути не меняются, новых веток нет.
// ─────────────────────────────────────────────────────────────────────────────
describe('Фаза 4а «Ибн Сина»: редакции, замок назначения, один бланк на результат, выдача взамен', () => {
  const LAB = 'p4-lab';
  const LIVE = 'p4-live';
  const OTHER = 'p4-other';
  const T = dayKey();
  const Y = new Date().getUTCFullYear();
  const sv = serverTimestamp;
  const COLLECTED = Timestamp.fromDate(new Date(Date.now() - 2 * 3600e3));
  const CTR = `${LAB}__docs-${Y}`;
  const OCTR = `${OTHER}__docs-${Y}`;
  const num = (n) => `${Y}-${String(n).padStart(6, '0')}`;
  const TYPE = { [LAB]: 'p4-at', [OTHER]: 'p4-at-o' };

  const head = (c, extra = {}) => ({
    clinic_id: c, role: 'Заведующий лабораторией', full_name: `Заведующий ${c}`,
    permissions: ROLE_LAB_HEAD, is_superuser: false, disabled: false, ...extra,
  });
  const P4_STAFF = {
    p4_lab: catalogStaff(LAB, 'Лаборант', { full_name: 'Лаборант Первый' }),
    p4_lab2: catalogStaff(LAB, 'Лаборант', { full_name: 'Лаборант Второй' }),
    p4_head: head(LAB, { full_name: 'Заведующая Ибн Сина', position: 'Заведующая лабораторией' }),
    p4_head2: head(LAB, { full_name: 'Заведующий Второй' }),
    // Ревью фазы 4а: утверждающий, не вносивший значений ни в одну редакцию.
    p4_head3: head(LAB, { full_name: 'Заведующий Третий' }),
    p4_reg: catalogStaff(LAB, 'Регистратор'),
    p4_doc: catalogStaff(LAB, 'Врач'),
    // Врач с одним фибросканом: результат и снимки выдачи ему закрыты.
    p4_fib: catalogStaff(LAB, 'Врач', {
      full_name: 'Врач Фиброскан', permissions: ['fibroscan.read', 'patients.read'],
    }),
    p4_super: catalogStaff(LAB, 'Супер-админ'),
    p4_platform: {
      ...catalogStaff(LAB, 'Супер-админ'), role: 'Владелец платформы',
      is_platform_admin: true, full_name: 'Владелец',
    },
    p4_labLive: catalogStaff(LIVE, 'Лаборант'),
    p4_labOther: catalogStaff(OTHER, 'Лаборант'),
    p4_headOther: head(OTHER, { full_name: 'Заведующий Другой' }),
  };
  const NAME = Object.fromEntries(Object.entries(P4_STAFF).map(([u, s]) => [u, s.full_name]));

  const batch = (uid, writes) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    for (const [op, coll, id, data] of writes) {
      const r = doc(db, coll, id);
      if (op === 'set') b.set(r, data); else b.update(r, data);
    }
    return b.commit();
  };
  const seqOf = async (id) => {
    let s = 0;
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      s = (await getDoc(doc(cx.firestore(), 'counters', id))).data()?.seq ?? 0;
    });
    return s;
  };
  const readDoc = async (coll, id) => {
    let d = null;
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      d = (await getDoc(doc(cx.firestore(), coll, id))).data() ?? null;
    });
    return d;
  };
  const seed = async (coll, id, data) => {
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      await setDoc(doc(cx.firestore(), coll, id), data);
    });
  };

  // ── Фикстуры ────────────────────────────────────────────────────────────
  const signed = (uid, k) => ({
    [`${k}_by`]: uid, [`${k}_by_name`]: NAME[uid], [`${k}_at`]: Timestamp.now(),
  });
  const performed = (uid) => ({
    status: 'done', performed_by: uid, performed_by_name: NAME[uid], performed_at: sv(),
  });
  const verifyPatch = (uid) => ({
    status: 'verified', verified_by: uid, verified_by_name: NAME[uid], verified_at: sv(),
  });
  const approvePatch = (uid) => ({
    status: 'approved', approved_by: uid, approved_by_name: NAME[uid],
    approved_position: P4_STAFF[uid].position ?? null, approved_at: sv(),
  });
  const both = (uid) => ({ ...verifyPatch(uid), ...approvePatch(uid) });
  /** Назначение k: материал взят, номер исследования 500 + k. */
  const orderK = (k, c = LAB, over = {}) => ({
    clinic_id: c, status: 'resulted', patient_id: 'p4-pat', patient_name: 'Асанова А.',
    kind: 'analysis', analysis_type_id: TYPE[c], analysis_type_name: 'Коагулограмма',
    day: T, visit_id: null, study_no: 500 + k, study_year: Y, collected_at: COLLECTED,
    collected_by: 'p4_lab', collected_by_name: NAME.p4_lab, result_id: `p4-a-${k}`, ...over,
  });
  /** Результат k назначения k (засеивается в обход правил). */
  const resultK = (k, status = 'approved', c = LAB, over = {}) => ({
    clinic_id: c, patient_id: 'p4-pat', patient_name: 'Асанова А.',
    analysis_type_name: 'Коагулограмма', analysis_type_id: TYPE[c], template_version: 1,
    date: T, results: [{ code: 'PT', value: 12 }], status, voided: false,
    order_id: `p4-o-${k}`, study_no: 500 + k, study_year: Y, collected_at: COLLECTED,
    created_by: 'p4_lab', created_at: Timestamp.now(), value_editors: ['p4_lab'],
    ...(status !== 'draft' ? signed('p4_lab', 'performed') : {}),
    ...(['verified', 'approved'].includes(status) ? signed('p4_head2', 'verified') : {}),
    ...(status === 'approved' ? {
      ...signed('p4_head', 'approved'), approved_position: P4_STAFF.p4_head.position,
    } : {}),
    ...over,
  });
  /**
   * Новая редакция результата k (то, что пишет клиент: buildRevisionWrites).
   * value_editors — авторы значений заменяемого (у resultK — p4_lab:
   * исполнитель, автор и редактор) плюс начавший (ревью фазы 4а).
   */
  const rev = (uid, k, over = {}, c = LAB) => ({
    clinic_id: c, patient_id: 'p4-pat', patient_name: 'Асанова А.',
    analysis_type_name: 'Коагулограмма', analysis_type_id: TYPE[c], template_version: 1,
    date: T, results: [{ code: 'PT', value: 13 }], status: 'draft', voided: false,
    value_editors: [...new Set(['p4_lab', uid])], order_id: `p4-o-${k}`, study_no: 500 + k, study_year: Y,
    collected_at: COLLECTED, created_by: uid, created_at: sv(),
    supersedes_id: `p4-a-${k}`, revision: 2,
    correction_reason: 'Ошибка ввода: протромбиновое время 13, а не 12', ...over,
  });
  const supersede = (uid, newId) => ({
    superseded_by_id: newId, superseded_at: sv(), superseded_by: uid,
  });
  /**
   * Пакет редакции результата k: новая редакция + пометка старого + замок
   * назначения. skip — какую запись НЕ писать ('new' | 'old' | 'order').
   */
  const revise = (uid, k, {
    newId = `p4-r-${k}`, data, oldId = `p4-a-${k}`, oldPatch, orderId = `p4-o-${k}`,
    orderPatch, skip = [], c = LAB,
  } = {}) => batch(uid, [
    ...(skip.includes('new') ? [] : [['set', 'analyses', newId, data ?? rev(uid, k, {}, c)]]),
    ...(skip.includes('old') ? [] : [['update', 'analyses', oldId, oldPatch ?? supersede(uid, newId)]]),
    ...(skip.includes('order') ? [] : [['update', 'orders', orderId, orderPatch ?? {
      result_id: newId, updated_by: uid, updated_at: sv(),
    }]]),
  ]);
  /** Назначение без результата: материал взят (k — номер исследования 500 + k). */
  const freeOrder = (k, over = {}) => orderK(k, LAB, { status: 'collected', result_id: null, ...over });
  /** Новый (не редакция) результат по назначению oid: тем же пакетом — замок. */
  const fresh = (uid, oid, k, over = {}) => ({
    ...rev(uid, k, { order_id: oid, value_editors: [uid], ...over }),
    supersedes_id: undefined, revision: undefined, correction_reason: undefined,
  });
  const strip = (d) => Object.fromEntries(Object.entries(d).filter(([, v]) => v !== undefined));
  const createOn = (uid, oid, id, data, orderPatch = { result_id: id }) => batch(uid, [
    ['set', 'analyses', id, strip(data)],
    ['update', 'orders', oid, orderPatch],
  ]);
  const issueDoc = (uid, n, anId, over = {}, c = LAB) => ({
    clinic_id: c, number: num(n), seq: n, year: Y, kind: 'issue', analysis_id: anId,
    patient_id: 'p4-pat', revision: 1, format: 'pdf', layout_version: 1,
    snapshot: { patient: { name: 'Асанова А.' }, values: [{ code: 'PT', value: 12 }] },
    issued_by: uid, issued_by_name: NAME[uid], issued_at: sv(), ...over,
  });
  const markerDoc = (uid, anId, iid, number, c = LAB, over = {}) => ({
    clinic_id: c, analysis_id: anId, issue_id: iid, number, created_at: sv(),
    created_by: uid, ...over,
  });
  /** Пакет выдачи: шаг счётчика + запись + маркер (Q3). */
  const issue = (uid, anId, n, { over = {}, marker = {}, noMarker = false, c = LAB } = {}) => {
    const ctr = `${c}__docs-${Y}`;
    const iid = `${ctr}__${n}`;
    return batch(uid, [
      ['set', 'counters', ctr, { seq: n }],
      ['set', 'document_issues', iid, issueDoc(uid, n, anId, over, c)],
      ...(noMarker ? [] : [['set', 'lab_issue_markers', marker.id ?? anId,
        markerDoc(uid, anId, iid, over.number ?? num(n), c, marker.over ?? {})]]),
    ]);
  };
  const dup = (uid, ref, k, number, anId) => setDoc(doc(ctx(uid), 'document_issues', `${ref}__dup${k}`), {
    clinic_id: LAB, number, kind: 'reprint', ref_issue_id: ref, analysis_id: anId,
    patient_id: 'p4-pat', format: 'pdf', layout_version: 1, issued_by: uid,
    issued_by_name: NAME[uid], issued_at: sv(),
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      const db = cx.firestore();
      for (const [uid, data] of Object.entries(P4_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      for (const [c, modules] of Object.entries({
        [LAB]: ALL_MODULE_KEYS, [OTHER]: ALL_MODULE_KEYS,
        [LIVE]: NON_LAB_MODULE_KEYS.filter((m) => m !== 'lab_reception'),
      })) {
        await setDoc(doc(db, 'clinics', c), { name: `Клиника ${c}`, active: true, modules_v: 2, modules });
      }
      // Вид с утверждённой версией норм — у обеих лабораторий; третий вид —
      // для «редакция другого вида».
      for (const [c, t] of [[LAB, 'p4-at'], [OTHER, 'p4-at-o'], [LAB, 'p4-at-x']]) {
        await setDoc(doc(db, 'analysis_types', t), {
          clinic_id: c, name: 'Коагулограмма', result_type: 'panel', active: true,
          code: 'COAG', components: [{ code: 'PT', name: 'Протромбиновое время' }],
          current_version: 1, current_version_id: `${t}__v1`,
        });
        await setDoc(doc(db, 'analysis_type_versions', `${t}__v1`), {
          clinic_id: c, analysis_type_id: t, version: 1,
          snapshot: { name: 'Коагулограмма', result_type: 'panel' },
          ref_source: 'Инструкция к набору реагентов, лот 0001',
          ref_source_kind: 'reagent_insert', change_note: '', approved_by: 'x',
          approved_by_name: 'Заведующий', approved_at: Timestamp.now(),
        });
      }
      // Цепочки «назначение k → утверждённый результат k» (замок на нём).
      const chains = {
        // Q1: редакции.
        1: {}, 2: {}, 3: {}, 4: {}, 10: {}, 15: {}, 17: {}, 18: {}, 19: {}, 20: {},
        22: {}, 23: {}, 24: {}, 25: {}, 26: {}, 27: {},
        5: { status: 'draft' }, 6: { status: 'done' }, 7: { status: 'verified' },
        8: { res: { voided: true, void_reason: 'Ошибка', voided_by: 'p4_head', voided_at: Timestamp.now() } },
        // Пометку ставил другой сотрудник: иначе пометка того же лаборанта
        // не тронула бы superseded_by, и отказ шёл бы по набору ключей, а не
        // по «уже заменён» (мутант I17 проверки интеграции).
        9: { res: { superseded_by_id: 'p4-r-ghost', superseded_at: Timestamp.now(), superseded_by: 'p4_head' } },
        11: {},
        // Результат другого пациента — своего назначения.
        12: { res: { patient_id: 'p4-pat-x' }, ord: { patient_id: 'p4-pat-x' } },
        // Назначение без вида: вид заменяемого сверяется с редакцией прямо.
        13: { res: { analysis_type_id: 'p4-at-x' }, ord: { analysis_type_id: null } },
        // Утверждённая редакция 2 — исправляется редакцией 3.
        16: { res: { revision: 2, supersedes_id: 'p4-a-16-0', correction_reason: 'Первая правка' } },
        // Вторая лаборатория.
        21: { c: OTHER },
        // Q3/Q4.
        30: {}, 31: {}, 32: {}, 33: {}, 34: {}, 35: {}, 50: {}, 36: { c: OTHER },
        // Интеграция фазы 4а.
        70: {}, 71: {}, 72: {}, 73: {}, 74: {}, 75: {}, 77: {}, 78: {}, 79: {},
        // Ревью фазы 4а. 80: завёл p4_lab2, значения вписал p4_head2,
        // «готово» — p4_head (у каждого автора своя роль, чтобы тест видел
        // каждого по отдельности).
        80: { res: { created_by: 'p4_lab2', value_editors: ['p4_head2'], ...signed('p4_head', 'performed') } },
        81: {}, 82: {}, 83: {}, 84: {}, 86: {}, 87: {}, 88: {}, 89: {}, 91: {},
        90: { c: OTHER },
        // Решения владельца после 4а (D1): выданный утверждённый не гасится.
        92: {}, 93: {}, 94: {}, 95: {}, 96: {}, 97: {}, 98: {}, 99: {},
        // D1, ревью: редакции ВЫДАННОГО результата (черновик и утверждённая
        // без бланка) и результат заново после погашенного черновика.
        100: {}, 101: {},
        // D3: результат не этого пациента. 107 — РОЖДЁН с void_kind
        // (засеян в обход правил: до запрета ключа при создании — D3,
        // вопрос 3 — такая запись появлялась прямым запросом, и на проде
        // она могла остаться): категория, которую при гашении никто не
        // выбирал, не должна пропускать выданный мимо маркера. 108 — уже
        // погашен обычным гашением. 114 — другая лаборатория.
        102: {}, 103: {}, 104: {}, 105: {}, 109: {}, 111: {}, 112: {},
        113: {}, 115: {}, 116: {}, 117: {},
        107: { res: { void_kind: 'wrong_patient' } },
        108: { res: { voided: true, void_reason: 'Ошибка', voided_by: 'p4_head', voided_at: Timestamp.now() } },
        114: { c: OTHER },
        // Ревью D3: дубликат бланка ряда, погашенного «не этого пациента»
        // (120–122), состав и подпись гашения (124, 125), результат,
        // рождённый с посторонним ключом void_kind до запрета ключа при
        // создании (126, засеян в обход правил).
        120: {}, 121: {}, 122: {}, 124: {}, 125: {},
        126: { res: { void_kind: 'x' } },
      };
      for (const [k, { status = 'approved', res = {}, ord = {}, c = LAB }] of Object.entries(chains)) {
        await setDoc(doc(db, 'orders', `p4-o-${k}`), orderK(Number(k), c, ord));
        await setDoc(doc(db, 'analyses', `p4-a-${k}`), resultK(Number(k), status, c, res));
      }
      // Назначение без результата (то же для «редакция другого назначения»).
      await setDoc(doc(db, 'orders', 'p4-o-free11'), freeOrder(11));
      // Q2: назначения со взятым материалом, без результата.
      for (const k of [61, 62, 63, 64, 65, 66, 67, 68, 69, 76, 85]) {
        await setDoc(doc(db, 'orders', `p4-o-${k}`), freeOrder(k));
      }
      // Интеграция фазы 4а: второй утверждённый результат того же
      // назначения 79 (данные фазы 3, когда «один действующий» держал
      // клиент) — для «пометить заменённым чужую редакцию нельзя».
      await setDoc(doc(db, 'analyses', 'p4-a-79b'), resultK(79, 'approved'));
      // Q4: прежняя редакция (заменена утверждённой редакцией 2); у одних
      // бланк выдан (маркер и запись реестра), у других — нет.
      const replaced = (k, { marker = true, revStatus = 'approved' } = {}) => [
        ['orders', `p4-o-${k}`, orderK(k, LAB, { result_id: `p4-r-${k}` })],
        ['analyses', `p4-a-${k}`, resultK(k, 'approved', LAB, {
          superseded_by_id: `p4-r-${k}`, superseded_at: Timestamp.now(), superseded_by: 'p4_lab',
        })],
        ['analyses', `p4-r-${k}`, resultK(k, revStatus, LAB, {
          supersedes_id: `p4-a-${k}`, revision: 2, correction_reason: 'Ошибка ввода',
          results: [{ code: 'PT', value: 13 }],
          // Выданный предшественник (ревью фазы 4а): у заменённого бланк
          // выдан — его бланк редакция и заменяет.
          ...(marker ? { issued_ancestor_id: `p4-a-${k}` } : {}),
        })],
        ...(marker ? [
          ['lab_issue_markers', `p4-a-${k}`, {
            clinic_id: LAB, analysis_id: `p4-a-${k}`, issue_id: `${CTR}__${9000 + k}`,
            number: num(9000 + k), created_at: Timestamp.now(), created_by: 'p4_lab',
          }],
          ['document_issues', `${CTR}__${9000 + k}`, {
            clinic_id: LAB, number: num(9000 + k), seq: 9000 + k, year: Y, kind: 'issue',
            analysis_id: `p4-a-${k}`, patient_id: 'p4-pat', revision: 1, format: 'pdf',
            layout_version: 1, snapshot: { values: [{ code: 'PT', value: 12 }] },
            issued_by: 'p4_lab', issued_by_name: NAME.p4_lab, issued_at: Timestamp.now(),
          }],
        ] : []),
      ];
      for (const [coll, id, data] of [
        ...replaced(40), ...replaced(41), ...replaced(44), ...replaced(42, { marker: false }),
        ...replaced(43, { revStatus: 'done' }),
        // D1: утверждённая редакция, выдаваемая взамен бланка заменённого.
        ...replaced(45),
        // D3: заменённый выданный A и его утверждённая, не выданная редакция.
        ...replaced(110),
      ]) {
        await setDoc(doc(db, coll, id), data);
      }
      // «Цадмир»: результат прежней формы и назначение прежнего маршрута.
      await setDoc(doc(db, 'analyses', 'p4-a-live'), {
        clinic_id: LIVE, patient_id: 'p4-pat', full_name: 'Асанова А.', birth_year: 1984,
        analysis_type: 'АЛТ', result: '40', date: T, created_by: 'x',
      });
      // D3: запись «Цадмир» прежней формы — только для блока D3 (гашение).
      await setDoc(doc(db, 'analyses', 'p4-a-live-d3'), {
        clinic_id: LIVE, patient_id: 'p4-pat', full_name: 'Асанова А.', birth_year: 1984,
        analysis_type: 'АЛТ', result: '40', date: T, created_by: 'x',
      });
      await setDoc(doc(db, 'analyses', 'p4-a-live-d3b'), {
        clinic_id: LIVE, patient_id: 'p4-pat', full_name: 'Асанова А.', birth_year: 1984,
        analysis_type: 'АЛТ', result: '41', date: T, created_by: 'x',
      });
      await setDoc(doc(db, 'orders', 'p4-o-live'), {
        clinic_id: LIVE, status: 'in_progress', patient_id: 'p4-pat', patient_name: 'Асанова А.',
        kind: 'analysis', analysis_type_name: 'АЛТ', day: T,
      });
    });
  });

  // ── Q1: редакция утверждённого результата ───────────────────────────────
  describe('Q1: исправление утверждённого — только новой редакцией с причиной', () => {
    it('лаборант исправляет утверждённый результат: редакция, пометка «заменён» и замок — одним пакетом', async () => {
      await assertSucceeds(revise('p4_lab', 1));
      const old = await readDoc('analyses', 'p4-a-1');
      assert.equal(old.superseded_by_id, 'p4-r-1');
      assert.equal(old.superseded_by, 'p4_lab');
      assert.equal(old.status, 'approved'); // заменённый остаётся утверждённым и видимым
      assert.equal((await readDoc('orders', 'p4-o-1')).result_id, 'p4-r-1');
      assert.equal((await readDoc('analyses', 'p4-r-1')).revision, 2);
      // Сразу «готово» (исполнитель — вошедший) и заведующим — тоже.
      await assertSucceeds(revise('p4_lab2', 2, { data: rev('p4_lab2', 2, performed('p4_lab2')) }));
      await assertSucceeds(revise('p4_head', 3, { data: rev('p4_head', 3) }));
    });

    it('причина обязательна: нет, короче 5 знаков без пробелов по краям, длиннее 500, не строкой — отказ', async () => {
      for (const correction_reason of [undefined, null, '', 'abcd', '   abcd   ', 'x'.repeat(501), 12345]) {
        const data = rev('p4_lab', 4, { correction_reason });
        if (correction_reason === undefined) delete data.correction_reason;
        await assertFails(revise('p4_lab', 4, { data }));
      }
      // Зеркало: ровно 5 знаков без краёв и ровно 500 знаков — да; предел
      // — в знаках, а не в байтах (500 кириллических — тоже да).
      await assertSucceeds(revise('p4_lab', 4, { data: rev('p4_lab', 4, { correction_reason: ' Опечт ' }) }));
      await assertSucceeds(revise('p4_lab', 10, { data: rev('p4_lab', 10, { correction_reason: 'я'.repeat(500) }) }));
      await assertSucceeds(revise('p4_lab', 27, {
        data: rev('p4_lab', 27, { correction_reason: 'x'.repeat(500) }),
      }));
    });

    it('редакция — только утверждённого, не погашенного и ещё не заменённого', async () => {
      // Черновик, «готово», «проверено» исправляют правкой, погашенный —
      // уже недействителен, заменённый — исправляют его редакцию.
      for (const k of [5, 6, 7, 8, 9]) {
        await assertFails(revise('p4_lab', k));
      }
      // Зеркало — test «лаборант исправляет…» (тот же пакет по утверждённому).
    });

    it('редакция — того же назначения, пациента, вида и номера исследования', async () => {
      // Другое назначение (свободное, тот же пациент и номер) — нет.
      await assertFails(revise('p4_lab', 11, {
        data: rev('p4_lab', 11, { order_id: 'p4-o-free11' }), orderId: 'p4-o-free11',
        orderPatch: { status: 'in_progress', result_id: 'p4-r-11' },
      }));
      // Результат другого пациента (его назначения) редакцией на нашем
      // назначении не заменить. Пациент, номер исследования и год правила
      // сверяют через назначение: у заменяемого и у редакции они — его
      // (firestore.rules, labRevisionOk), поэтому отказ — по назначению.
      await assertFails(revise('p4_lab', 12, {
        data: rev('p4_lab', 12, { order_id: 'p4-o-free11', study_no: 511 }),
        orderId: 'p4-o-free11', orderPatch: { status: 'in_progress', result_id: 'p4-r-12' },
      }));
      // Заменяемый — другого вида (назначение без вида его не держит).
      await assertFails(revise('p4_lab', 13));
      // Зеркала: своё назначение — да (и у другого пациента — его редакция).
      await assertSucceeds(revise('p4_lab', 11));
      await assertSucceeds(revise('p4_lab', 12, { data: rev('p4_lab', 12, { patient_id: 'p4-pat-x' }) }));
      await assertSucceeds(revise('p4_lab', 13, { data: rev('p4_lab', 13, { analysis_type_id: 'p4-at-x' }) }));
    });

    it('номер редакции — следующий за заменяемым (у первой записи ключа нет — она 1)', async () => {
      for (const revision of [undefined, null, 1, 3, '2', 2.5]) {
        const data = rev('p4_lab', 15, { revision });
        if (revision === undefined) delete data.revision;
        await assertFails(revise('p4_lab', 15, { data }));
      }
      await assertSucceeds(revise('p4_lab', 15));
      // Редакция 2 исправляется редакцией 3.
      await assertFails(revise('p4_lab', 16));
      await assertSucceeds(revise('p4_lab', 16, { data: rev('p4_lab', 16, { revision: 3 }) }));
    });

    it('пометка «заменён»: ровно три ключа, вошедший, время сервера, ссылка на эту редакцию', async () => {
      const ok = supersede('p4_lab', 'p4-r-17');
      const noAt = { ...ok };
      delete noAt.superseded_at;
      for (const oldPatch of [
        { ...ok, results: [{ code: 'PT', value: 99 }] }, { ...ok, status: 'verified' },
        { ...ok, updated_by: 'p4_lab' }, { ...ok, conclusion: 'x' }, noAt,
        { ...ok, superseded_by: 'p4_lab2' }, { ...ok, superseded_at: Timestamp.now() },
        { ...ok, superseded_by_id: 'p4-r-other' },
      ]) {
        await assertFails(revise('p4_lab', 17, { oldPatch }));
      }
      await assertSucceeds(revise('p4_lab', 17, { oldPatch: ok }));
    });

    it('без редакции нет пометки; без пометки или без замка нет редакции', async () => {
      await assertFails(revise('p4_lab', 18, { skip: ['new', 'order'] }));
      await assertFails(revise('p4_lab', 18, { skip: ['new'] }));
      await assertFails(revise('p4_lab', 18, { skip: ['old'] }));
      await assertFails(revise('p4_lab', 18, { skip: ['order'] }));
      // Замок — на другой id.
      await assertFails(revise('p4_lab', 18, { orderPatch: { result_id: 'p4-r-x' } }));
      await assertSucceeds(revise('p4_lab', 18));
    });

    it('редакцию начинает держатель analyses.write; регистратор и врач — нет', async () => {
      await assertFails(revise('p4_reg', 19, { data: rev('p4_reg', 19) }));
      await assertFails(revise('p4_doc', 19, { data: rev('p4_doc', 19) }));
      await assertSucceeds(revise('p4_lab', 19));
    });

    it('чужая клиника не исправляет (А→Б и Б→А); своя — да', async () => {
      // Б → А: лаборант второй лаборатории — результат первой.
      await assertFails(revise('p4_labOther', 20, { data: rev('p4_labOther', 20) }));
      // А → Б.
      await assertFails(revise('p4_lab', 21, { data: rev('p4_lab', 21, {}, OTHER), c: OTHER }));
      // Зеркала.
      await assertSucceeds(revise('p4_labOther', 21, { data: rev('p4_labOther', 21, {}, OTHER) }));
      await assertSucceeds(revise('p4_lab', 20));
    });

    it('«Цадмир»: редакций нет, ключи редакций прежняя форма не пишет; прежняя работа — как раньше', async () => {
      const live = (over = {}) => ({
        clinic_id: LIVE, patient_id: 'p4-pat', full_name: 'Асанова А.', birth_year: 1984,
        analysis_type: 'АЛТ', result: '30', date: T, created_by: 'p4_labLive', ...over,
      });
      const put = (id, data) => setDoc(doc(ctx('p4_labLive'), 'analyses', id), data);
      const up = (patch) => updateDoc(doc(ctx('p4_labLive'), 'analyses', 'p4-a-live'), patch);
      for (const over of [
        { supersedes_id: 'p4-a-live', revision: 2, correction_reason: 'Ошибка ввода' },
        { supersedes_id: 'p4-a-live' }, { revision: 2 }, { correction_reason: 'Ошибка ввода' },
        { superseded_by_id: 'x' },
        // Ревью фазы 4а: выданный предшественник решает «взамен» — тоже.
        { issued_ancestor_id: 'p4-a-1' },
      ]) {
        await assertFails(put('p4-a-live-bad', live(over)));
      }
      // Пометить живой результат «заменённым» правкой (он выпал бы из FIB-4,
      // графиков и печати без причины) — нет.
      await assertFails(up({ superseded_by_id: 'p4-a-live-x', superseded_at: sv(), superseded_by: 'p4_labLive' }));
      await assertFails(up({ superseded_by_id: 'p4-a-live-x' }));
      await assertFails(up({ revision: 2 }));
      await assertFails(up({ issued_ancestor_id: 'p4-a-1' }));
      // Зеркало: прежние создание, правка и гашение «Цадмир».
      await assertSucceeds(put('p4-a-live-ok', live()));
      await assertSucceeds(up({ result: '41', updated_by: 'p4_labLive', updated_at: sv() }));
      await assertSucceeds(updateDoc(doc(ctx('p4_labLive'), 'analyses', 'p4-a-live-ok'), {
        voided: true, void_reason: 'Ошибочная запись', voided_by: 'p4_labLive', voided_at: sv(),
      }));
    });

    it('редакция снова проходит «готово → проверено → утверждено» с «четырьмя глазами»', async () => {
      await assertSucceeds(revise('p4_lab', 22));
      const up = (uid, patch) => updateDoc(doc(ctx(uid), 'analyses', 'p4-r-22'), patch);
      // Заведующий вписывает цифры — вместе с собой в value_editors.
      await assertSucceeds(up('p4_head', {
        results: [{ code: 'PT', value: 14 }], value_editors: arrayUnion('p4_head'),
      }));
      await assertSucceeds(up('p4_lab', performed('p4_lab')));
      // Лаборант не проверяет и не утверждает; вписавший цифры — не утверждает.
      await assertFails(up('p4_lab', verifyPatch('p4_lab')));
      await assertFails(up('p4_head', both('p4_head')));
      // Утверждённое не правится; утверждает тот, кто не вносил.
      await assertSucceeds(up('p4_head2', verifyPatch('p4_head2')));
      await assertFails(up('p4_head', approvePatch('p4_head')));
      await assertSucceeds(up('p4_head2', approvePatch('p4_head2')));
      await assertFails(up('p4_head2', { results: [{ code: 'PT', value: 15 }] }));
      // Заменённый остаётся утверждённым и неизменным.
      await assertFails(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-a-22'), {
        results: [{ code: 'PT', value: 1 }],
      }));
      // Утверждённая редакция 2 исправляется редакцией 3 (замок — на ней).
      // Авторы значений редакции 2 (лаборант и вписавший цифры заведующий)
      // переходят в редакцию 3.
      await assertSucceeds(batch('p4_lab', [
        ['set', 'analyses', 'p4-r-22-3', rev('p4_lab', 22, {
          supersedes_id: 'p4-r-22', revision: 3, correction_reason: 'Вторая правка значения',
          value_editors: ['p4_lab', 'p4_head'],
        })],
        ['update', 'analyses', 'p4-r-22', supersede('p4_lab', 'p4-r-22-3')],
        ['update', 'orders', 'p4-o-22', { result_id: 'p4-r-22-3' }],
      ]));
      // Заведующий, начавший редакцию, — её автор: сам не утверждает.
      await assertSucceeds(revise('p4_head', 26, { data: rev('p4_head', 26, performed('p4_head')) }));
      await assertFails(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-r-26'), both('p4_head')));
      await assertSucceeds(updateDoc(doc(ctx('p4_head2'), 'analyses', 'p4-r-26'), both('p4_head2')));
    });

    it('одна редакция на результат: вторая поверх первой и две одновременные — проходит одна', async () => {
      await assertSucceeds(revise('p4_lab', 23));
      await assertFails(revise('p4_lab2', 23, { newId: 'p4-r-23b', data: rev('p4_lab2', 23) }));
      const results = await Promise.allSettled([
        revise('p4_lab', 24, { newId: 'p4-r-24a' }),
        revise('p4_lab2', 24, { newId: 'p4-r-24b', data: rev('p4_lab2', 24) }),
      ]);
      assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1,
        `одновременные редакции: ${results.map((r) => r.status).join(', ')}`);
      const old = await readDoc('analyses', 'p4-a-24');
      assert.equal((await readDoc('orders', 'p4-o-24')).result_id, old.superseded_by_id);
    });
  });

  // ── Q2: один действующий результат на назначение ────────────────────────
  describe('Q2: замок назначения result_id', () => {
    it('второй действующий результат по назначению — отказ; после гашения первого — можно', async () => {
      const oid = 'p4-o-61';
      await assertSucceeds(createOn('p4_lab', oid, 'p4-q-61a', fresh('p4_lab', oid, 61),
        { status: 'in_progress', result_id: 'p4-q-61a' }));
      // Второй результат при действующем первом — с замком, без замка, со
      // сменой статуса.
      await assertFails(createOn('p4_lab2', oid, 'p4-q-61b', fresh('p4_lab2', oid, 61)));
      await assertFails(setDoc(doc(ctx('p4_lab2'), 'analyses', 'p4-q-61b'), strip(fresh('p4_lab2', oid, 61))));
      await assertFails(createOn('p4_lab2', oid, 'p4-q-61b', fresh('p4_lab2', oid, 61, performed('p4_lab2')),
        { status: 'resulted', result_id: 'p4-q-61b' }));
      // Снять или переставить замок отдельной правкой — нет.
      const ref = doc(ctx('p4_lab'), 'orders', oid);
      await assertFails(updateDoc(ref, { result_id: null }));
      await assertFails(updateDoc(ref, { result_id: deleteField() }));
      await assertFails(updateDoc(ref, { result_id: 'p4-a-1' }));
      await assertFails(updateDoc(ref, { result_id: 'p4-ghost' }));
      // Погасить и создать одним пакетом — нет (гашение — отдельное действие).
      await assertFails(batch('p4_lab', [
        ['update', 'analyses', 'p4-q-61a', {
          voided: true, void_reason: 'Внесено по ошибке', voided_by: 'p4_lab', voided_at: sv(),
        }],
        ['set', 'analyses', 'p4-q-61b', strip(fresh('p4_lab', oid, 61))],
        ['update', 'orders', oid, { result_id: 'p4-q-61b' }],
      ]));
      // Гашение первого замок не снимает (история)…
      await assertSucceeds(updateDoc(doc(ctx('p4_lab'), 'analyses', 'p4-q-61a'), {
        voided: true, void_reason: 'Внесено по ошибке', voided_by: 'p4_lab', voided_at: sv(),
      }));
      assert.equal((await readDoc('orders', oid)).result_id, 'p4-q-61a');
      // …а новый результат его занимает.
      await assertSucceeds(createOn('p4_lab2', oid, 'p4-q-61b', fresh('p4_lab2', oid, 61)));
      assert.equal((await readDoc('orders', oid)).result_id, 'p4-q-61b');
    });

    it('гонка: два результата одного назначения одновременно — проходит ровно один; одним пакетом — ни одного', async () => {
      const oid = 'p4-o-62';
      const results = await Promise.allSettled([
        createOn('p4_lab', oid, 'p4-q-62a', fresh('p4_lab', oid, 62), { status: 'in_progress', result_id: 'p4-q-62a' }),
        createOn('p4_lab2', oid, 'p4-q-62b', fresh('p4_lab2', oid, 62), { status: 'in_progress', result_id: 'p4-q-62b' }),
      ]);
      assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1,
        `одновременные результаты: ${results.map((r) => r.status).join(', ')}`);
      const won = (await readDoc('orders', oid)).result_id;
      const lost = won === 'p4-q-62a' ? 'p4-q-62b' : 'p4-q-62a';
      assert.equal(await readDoc('analyses', lost), null);
      // Опоздавший повторяет — отказ: замок занят.
      await assertFails(createOn('p4_lab2', oid, lost, fresh('p4_lab2', oid, 62)));
      // Два результата одним пакетом.
      await assertFails(batch('p4_lab', [
        ['set', 'analyses', 'p4-q-63a', strip(fresh('p4_lab', 'p4-o-63', 63))],
        ['set', 'analyses', 'p4-q-63b', strip(fresh('p4_lab', 'p4-o-63', 63))],
        ['update', 'orders', 'p4-o-63', { status: 'in_progress', result_id: 'p4-q-63a' }],
      ]));
      // Зеркало: один.
      await assertSucceeds(createOn('p4_lab', 'p4-o-63', 'p4-q-63a', fresh('p4_lab', 'p4-o-63', 63),
        { status: 'in_progress', result_id: 'p4-q-63a' }));
    });

    it('утверждённый исправляют редакцией, а не вторым результатом; погашенный — новым результатом', async () => {
      // Новый (не редакция) результат при утверждённом — отказ.
      await assertFails(createOn('p4_lab', 'p4-o-25', 'p4-q-25', fresh('p4_lab', 'p4-o-25', 25)));
      // Редакция — да (Q1).
      await assertSucceeds(revise('p4_lab', 25));
      // Утверждённый погашен (путь фазы 3) — новый результат занимает замок.
      await assertSucceeds(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-a-30'), {
        voided: true, void_reason: 'Ошибка ввода', voided_by: 'p4_head', voided_at: sv(),
      }));
      await assertSucceeds(createOn('p4_lab', 'p4-o-30', 'p4-q-30', fresh('p4_lab', 'p4-o-30', 30)));
    });

    it('«результат внесён» фазы 3 работает: «готово» тем же пакетом; чужой результат замок не занимает', async () => {
      const oid = 'p4-o-64';
      // Уже существующий результат (другого назначения) — не замок.
      await assertFails(updateDoc(doc(ctx('p4_lab'), 'orders', oid), {
        status: 'resulted', result_id: 'p4-a-2',
      }));
      await assertSucceeds(createOn('p4_lab', oid, 'p4-q-64', fresh('p4_lab', oid, 64, performed('p4_lab')),
        { status: 'resulted', result_id: 'p4-q-64' }));
    });

    it('правка назначения без смены статуса — только замок с новым результатом', async () => {
      const oid = 'p4-o-65';
      const ref = doc(ctx('p4_lab'), 'orders', oid);
      // Без нового результата — ничего.
      await assertFails(updateDoc(ref, { updated_by: 'p4_lab', updated_at: sv() }));
      await assertFails(updateDoc(ref, { day: T, note: 'x' }));
      // С новым результатом — только замок и подпись правки.
      await assertFails(createOn('p4_lab', oid, 'p4-q-65', fresh('p4_lab', oid, 65),
        { result_id: 'p4-q-65', note: 'x' }));
      await assertSucceeds(createOn('p4_lab', oid, 'p4-q-65', fresh('p4_lab', oid, 65),
        { result_id: 'p4-q-65', updated_by: 'p4_lab', updated_at: sv() }));
    });

    it('«Цадмир»: замка нет — прежний клиент пишет результаты и закрывает назначение как раньше', async () => {
      const live = (id) => setDoc(doc(ctx('p4_labLive'), 'analyses', id), {
        clinic_id: LIVE, patient_id: 'p4-pat', full_name: 'Асанова А.', birth_year: 1984,
        analysis_type: 'АЛТ', result: '40', order_id: 'p4-o-live', date: T,
        created_by: 'p4_labLive', created_at: sv(),
      });
      // Два результата прежней формы по одному назначению — как до фазы 4.
      await assertSucceeds(live('p4-a-live-1'));
      await assertSucceeds(live('p4-a-live-2'));
      await assertSucceeds(updateDoc(doc(ctx('p4_labLive'), 'orders', 'p4-o-live'), {
        status: 'resulted', result_id: 'p4-a-live-2',
      }));
    });
  });

  // ── Q3: один номер бланка на результат ──────────────────────────────────
  describe('Q3: маркер lab_issue_markers', () => {
    it('выдача с маркером — один раз; второй номер тому же результату — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-31', n));
      const m = await readDoc('lab_issue_markers', 'p4-a-31');
      assert.equal(m.issue_id, `${CTR}__${n}`);
      assert.equal(m.number, num(n));
      // Второй номер — и с маркером (он уже есть), и без него.
      await assertFails(issue('p4_head', 'p4-a-31', n + 1));
      await assertFails(issue('p4_head', 'p4-a-31', n + 1, { noMarker: true }));
      // Зеркало: другой результат следующим номером — да.
      await assertSucceeds(issue('p4_head', 'p4-a-32', n + 1));
    });

    it('выдача без маркера, с чужим маркером или с заранее заведённым — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertFails(issue('p4_lab', 'p4-a-33', n, { noMarker: true }));
      // Маркер называет другую выдачу или другой номер.
      await assertFails(issue('p4_lab', 'p4-a-33', n, { marker: { over: { issue_id: `${CTR}__${n + 7}` } } }));
      await assertFails(issue('p4_lab', 'p4-a-33', n, { marker: { over: { number: num(n + 7) } } }));
      // Маркер другого результата.
      await assertFails(issue('p4_lab', 'p4-a-33', n, { marker: { id: 'p4-a-34', over: { analysis_id: 'p4-a-34' } } }));
      // Подпись маркера: вошедший, время сервера; лишний ключ.
      await assertFails(issue('p4_lab', 'p4-a-33', n, { marker: { over: { created_by: 'p4_lab2' } } }));
      await assertFails(issue('p4_lab', 'p4-a-33', n, { marker: { over: { created_at: Timestamp.now() } } }));
      await assertFails(issue('p4_lab', 'p4-a-33', n, { marker: { over: { extra: 1 } } }));
      await assertSucceeds(issue('p4_lab', 'p4-a-33', n));
      // Маркер, заведённый заранее (в обход правил) и называющий ровно эту
      // выдачу, — выдача отказывает: маркер обязан родиться её пакетом.
      await seed('lab_issue_markers', 'p4-a-34', {
        clinic_id: LAB, analysis_id: 'p4-a-34', issue_id: `${CTR}__${n + 1}`, number: num(n + 1),
        created_by: 'x', created_at: Timestamp.now(),
      });
      await assertFails(issue('p4_lab', 'p4-a-34', n + 1, { noMarker: true }));
    });

    it('маркер без выдачи или к выдаче, лежащей до пакета, — отказ', async () => {
      const n = await seqOf(CTR);
      const put = (id, data) => setDoc(doc(ctx('p4_lab'), 'lab_issue_markers', id), data);
      // Без выдачи вовсе.
      await assertFails(put('p4-a-35', markerDoc('p4_lab', 'p4-a-35', `${CTR}__${n + 50}`, num(n + 50))));
      // К выдаче, записанной ДО пакета (последняя выдача счётчика —
      // p4-a-33 из теста выше): отказ по «выдача создана этим пакетом»
      // (!exists выдачи), а НЕ по результату выдачи — прежний комментарий
      // здесь обещал «по результату», и сверку analysis_id выдачи с id
      // маркера не держал ни один тест (ревью фазы 4а; мутант Y02 выживал).
      // Маркер чужого результата в пакете СВОЕЙ выдачи — тест «маркер
      // чужого результата…» блока «Ревью фазы 4а».
      await assertFails(put('p4-a-35', markerDoc('p4_lab', 'p4-a-35', `${CTR}__${n}`, num(n))));
    });

    it('маркер не правится и не стирается — никем', async () => {
      for (const uid of ['p4_lab', 'p4_head', 'p4_super', 'p4_platform']) {
        await assertFails(updateDoc(doc(ctx(uid), 'lab_issue_markers', 'p4-a-31'), { number: 'x' }));
        await assertFails(updateDoc(doc(ctx(uid), 'lab_issue_markers', 'p4-a-31'), { issue_id: 'x' }));
        await assertFails(deleteDoc(doc(ctx(uid), 'lab_issue_markers', 'p4-a-31')));
      }
    });

    it('маркер чужой клиники — отказ (А→Б и Б→А); каждая выдаёт своё', async () => {
      const on = (await seqOf(OCTR)) + 1;
      // Б → А: вторая лаборатория выдаёт наш результат своим счётчиком.
      await assertFails(issue('p4_labOther', 'p4-a-35', on, { c: OTHER }));
      // А → Б: наш лаборант пишет маркер с клиникой второй.
      const n = (await seqOf(CTR)) + 1;
      await assertFails(issue('p4_lab', 'p4-a-35', n, { marker: { over: { clinic_id: OTHER } } }));
      // Зеркала.
      await assertSucceeds(issue('p4_labOther', 'p4-a-36', on, { c: OTHER }));
      await assertSucceeds(issue('p4_lab', 'p4-a-35', n));
    });

    it('маркер читают держатели analyses.read своей клиники; отсутствующий — «бланка нет», не отказ', async () => {
      const get = (uid, id) => getDoc(doc(ctx(uid), 'lab_issue_markers', id));
      const list = (uid, c) => getDocs(query(collection(ctx(uid), 'lab_issue_markers'),
        where('clinic_id', '==', c)));
      await assertSucceeds(get('p4_lab', 'p4-a-31'));
      await assertSucceeds(get('p4_doc', 'p4-a-31'));
      await assertSucceeds(list('p4_head', LAB));
      await assertSucceeds(get('p4_platform', 'p4-a-31'));
      // Отсутствующий — и в транзакции, как читает клиент перед выдачей
      // (результат своей клиники, бланка по нему нет).
      const s = await get('p4_lab', 'p4-a-78');
      assert.equal(s.exists(), false);
      const db = ctx('p4_lab');
      await assertSucceeds(runTransaction(db, async (tx) => {
        assert.equal((await tx.get(doc(db, 'lab_issue_markers', 'p4-a-78'))).exists(), false);
      }));
      // Без analyses.read, чужая клиника, кассир — нет.
      await assertFails(get('p4_fib', 'p4-a-31'));
      await assertFails(get('p4_labOther', 'p4-a-31'));
      await assertFails(list('p4_labOther', LAB));
      await assertFails(get('p4_reg', 'p4-a-31'));
    });

    it('дубликат — как в фазе 3: без маркера и без шага счётчика', async () => {
      const m = await readDoc('lab_issue_markers', 'p4-a-31');
      await assertSucceeds(dup('p4_lab', m.issue_id, 1, m.number, 'p4-a-31'));
      await assertSucceeds(dup('p4_doc', m.issue_id, 2, m.number, 'p4-a-31'));
      // Маркер дубликатом не переписать.
      await assertFails(batch('p4_lab', [
        ['set', 'document_issues', `${m.issue_id}__dup3`, {
          clinic_id: LAB, number: m.number, kind: 'reprint', ref_issue_id: m.issue_id,
          analysis_id: 'p4-a-31', patient_id: 'p4-pat', issued_by: 'p4_lab',
          issued_by_name: NAME.p4_lab, issued_at: sv(),
        }],
        ['set', 'lab_issue_markers', 'p4-a-31', markerDoc('p4_lab', 'p4-a-31', `${m.issue_id}__dup3`, m.number)],
      ]));
    });
  });

  // ── Q4: выдача взамен ───────────────────────────────────────────────────
  describe('Q4: выдача взамен — новый номер утверждённой редакции «взамен № …»', () => {
    const replacement = (uid, k, n, over = {}, opts = {}) => issue(uid, `p4-r-${k}`, n, {
      over: {
        kind: 'replacement', revision: 2, replaces_issue_id: `${CTR}__${9000 + k}`,
        replaces_number: num(9000 + k), ...over,
      },
      ...opts,
    });

    it('утверждённая редакция выдаётся взамен бланка заменённого: номер и выдача — из его маркера', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(replacement('p4_lab', 40, n));
      const d = await readDoc('document_issues', `${CTR}__${n}`);
      assert.equal(d.kind, 'replacement');
      assert.equal(d.replaces_number, num(9040));
      assert.equal((await readDoc('lab_issue_markers', 'p4-r-40')).issue_id, `${CTR}__${n}`);
      // Второй номер той же редакции — отказ (маркер).
      await assertFails(replacement('p4_lab', 40, n + 1));
    });

    it('ссылка на заменённый бланк — ровно его маркер; ключи, редакция, вид — отказ при расхождении', async () => {
      const n = (await seqOf(CTR)) + 1;
      const base = {
        kind: 'replacement', revision: 2, replaces_issue_id: `${CTR}__9041`,
        replaces_number: num(9041),
      };
      for (const over of [
        // Выдача и номер ДРУГОГО заменённого бланка (настоящие, из реестра).
        { replaces_issue_id: `${CTR}__9044` }, { replaces_number: num(9044) },
        { replaces_issue_id: undefined }, { replaces_number: undefined },
        { revision: 1 }, { revision: 3 }, { extra: 1 },
      ]) {
        await assertFails(issue('p4_lab', 'p4-r-41', n, { over: strip({ ...base, ...over }) }));
      }
      // Обычная выдача редакции, у заменённого которой бланк выдан, — нет:
      // у пациента было бы два бланка, и ни один не сказал бы, что другой
      // недействителен.
      await assertFails(issue('p4_lab', 'p4-r-41', n, { over: { revision: 2 } }));
      // Без маркера редакции — нет.
      await assertFails(replacement('p4_lab', 41, n, {}, { noMarker: true }));
      await assertSucceeds(replacement('p4_lab', 41, n));
    });

    it('взамен — только утверждённой редакции, чей заменённый получил бланк; иначе обычная выдача', async () => {
      const n = (await seqOf(CTR)) + 1;
      // Заменённый бланка не получал — «взамен» не на что; обычная выдача — да.
      await assertFails(replacement('p4_lab', 42, n));
      // Редакция не утверждена.
      await assertFails(replacement('p4_lab', 43, n));
      // Не редакция вовсе.
      await assertFails(issue('p4_lab', 'p4-a-50', n, {
        over: { kind: 'replacement', replaces_issue_id: `${CTR}__9040`, replaces_number: num(9040) },
      }));
      // Заменённый результат новым номером не выдаётся.
      await assertFails(issue('p4_lab', 'p4-a-42', n));
      await assertSucceeds(issue('p4_lab', 'p4-r-42', n, { over: { revision: 2 } }));
    });

    it('дубликат прежнего (заменённого) бланка и бланка взамен — печатаются', async () => {
      await assertSucceeds(dup('p4_lab', `${CTR}__9040`, 1, num(9040), 'p4-a-40'));
      const m = await readDoc('lab_issue_markers', 'p4-r-40');
      await assertSucceeds(dup('p4_doc', m.issue_id, 1, m.number, 'p4-r-40'));
    });

    it('выдачу взамен читает только держатель analyses.read; прежняя ветка вид replacement не пишет', async () => {
      const m = await readDoc('lab_issue_markers', 'p4-r-40');
      await assertFails(getDoc(doc(ctx('p4_fib'), 'document_issues', m.issue_id)));
      await assertSucceeds(getDoc(doc(ctx('p4_lab'), 'document_issues', m.issue_id)));
      const old = (kind) => setDoc(doc(ctx('p4_labLive'), 'document_issues', `p4-di-live-${kind}`), {
        clinic_id: LIVE, number: num(1), kind, entity: 'analysis', entity_id: 'p4-a-live',
        issued_by: 'p4_labLive', issued_at: sv(),
      });
      await assertFails(old('replacement'));
      await assertSucceeds(old('analysis_result'));
    });

    it('чужая клиника не выдаёт взамен', async () => {
      const on = (await seqOf(OCTR)) + 1;
      await assertFails(issue('p4_labOther', 'p4-r-44', on, {
        c: OTHER,
        over: {
          kind: 'replacement', revision: 2, replaces_issue_id: `${CTR}__9044`, replaces_number: num(9044),
        },
      }));
    });

    // Весь путь: бланк выдан → ошибка → редакция → снова «готово →
    // проверено → утверждено» → новый номер «взамен № …»; старый бланк
    // воспроизводится дубликатом, новым номером не выходит.
    it('весь путь: выдан → редакция → утверждена → выдана взамен; старый — дубликатом', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-50', n));
      // Бланк заменяемого выдан — редакция несёт его как предшественника.
      await assertSucceeds(revise('p4_lab', 50, {
        data: rev('p4_lab', 50, { issued_ancestor_id: 'p4-a-50' }),
      }));
      await assertSucceeds(updateDoc(doc(ctx('p4_lab'), 'analyses', 'p4-r-50'), performed('p4_lab')));
      // Не утверждена — взамен не выдаётся.
      const over = {
        kind: 'replacement', revision: 2, replaces_issue_id: `${CTR}__${n}`, replaces_number: num(n),
      };
      await assertFails(issue('p4_lab', 'p4-r-50', n + 1, { over }));
      await assertSucceeds(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-r-50'), both('p4_head')));
      await assertSucceeds(issue('p4_lab', 'p4-r-50', n + 1, { over }));
      // Старый бланк — дубликатом с его снимка; новым номером — нет.
      await assertSucceeds(dup('p4_lab', `${CTR}__${n}`, 1, num(n), 'p4-a-50'));
      await assertFails(issue('p4_lab', 'p4-a-50', n + 2, { noMarker: true }));
    });
  });

  // ── Интеграция фазы 4а: что нашли проверяющие ───────────────────────────
  // Каждый тест — дефект или непроверенное условие, найденное проверкой
  // правил и клиентских пакетов после сборки фазы; каждый проверен
  // поломкой (мутант на копии правил краснит именно его).
  describe('Интеграция фазы 4а: найденное проверкой', () => {
    it('редакция «Готово» с комментарием лаборатории проходит (лаборант и заведующий); чужая подпись комментария — нет', async () => {
      // Клиент переносит в редакцию комментарий исправляемого («гемолиз»).
      // Первая версия правил отказывала такому пакету по пределу 1000
      // выражений: проверки пары «заменяемый — редакция» стояли на
      // документе редакции.
      const note = (uid, over = {}) => ({
        lab_comment: 'Гемолиз, повторный забор не нужен', lab_comment_by: uid,
        lab_comment_at: sv(), ...over,
      });
      await assertSucceeds(revise('p4_lab', 70, {
        data: rev('p4_lab', 70, { ...performed('p4_lab'), ...note('p4_lab') }),
      }));
      await assertSucceeds(revise('p4_head', 71, {
        data: rev('p4_head', 71, { ...performed('p4_head'), ...note('p4_head') }),
      }));
      // Комментарий, подписанный другим, и без времени сервера — отказ.
      await assertFails(revise('p4_lab', 72, {
        data: rev('p4_lab', 72, { ...performed('p4_lab'), ...note('p4_lab', { lab_comment_by: 'p4_lab2' }) }),
      }));
      await assertFails(revise('p4_lab', 72, {
        data: rev('p4_lab', 72, { ...performed('p4_lab'), ...note('p4_lab', { lab_comment_at: Timestamp.now() }) }),
      }));
      await assertSucceeds(revise('p4_lab', 72, {
        data: rev('p4_lab', 72, { ...performed('p4_lab'), ...note('p4_lab') }),
      }));
    });

    it('редакцию гасит только держатель analyses.approve; обычный черновик лаборант гасит, как в фазе 3', async () => {
      const voidOf = (uid, id) => updateDoc(doc(ctx(uid), 'analyses', id), {
        voided: true, void_reason: 'Редакция начата по ошибке', voided_by: uid, voided_at: sv(),
      });
      // Черновик редакции утверждённого результата (бланк по нему здесь НЕ
      // выдавался; редакции ВЫДАННОГО — блок «Решения владельца после 4а:
      // D1»): лаборант погасить не может — иначе утверждённый результат,
      // который ему гасить нельзя, ушёл бы из учёта навсегда (заменённый
      // второй раз не исправить).
      await assertSucceeds(revise('p4_lab', 73));
      await assertFails(voidOf('p4_lab', 'p4-r-73'));
      // «Готово» редакции — тоже.
      await assertSucceeds(revise('p4_lab', 74, { data: rev('p4_lab', 74, performed('p4_lab')) }));
      await assertFails(voidOf('p4_lab', 'p4-r-74'));
      // Заведующий (analyses.approve) — гасит; заменённый остаётся
      // заменённым и не погашенным.
      await assertSucceeds(voidOf('p4_head', 'p4-r-73'));
      const a = await readDoc('analyses', 'p4-a-73');
      assert.equal(a.superseded_by_id, 'p4-r-73');
      assert.equal(a.voided, false);
      // Заменённый второй редакцией не исправить и после гашения первой
      // (замок на погашенной уже не держит — держит пометка «заменён»):
      // история «кем заменён» не переписывается.
      await assertFails(revise('p4_lab2', 73, { newId: 'p4-r-73b', data: rev('p4_lab2', 73) }));
      // По назначению вносится новый результат (замок на погашенной).
      await assertSucceeds(createOn('p4_lab', 'p4-o-73', 'p4-q-73', fresh('p4_lab', 'p4-o-73', 73),
        { result_id: 'p4-q-73', updated_by: 'p4_lab', updated_at: sv() }));
      // Зеркало: обычный черновик (не редакция) лаборант гасит.
      await assertSucceeds(createOn('p4_lab', 'p4-o-66', 'p4-q-66', fresh('p4_lab', 'p4-o-66', 66),
        { status: 'in_progress', result_id: 'p4-q-66' }));
      await assertSucceeds(voidOf('p4_lab', 'p4-q-66'));
    });

    it('замок нельзя вернуть на прежний погашенный результат того же назначения', async () => {
      const oid = 'p4-o-67';
      await assertSucceeds(createOn('p4_lab', oid, 'p4-q-67a', fresh('p4_lab', oid, 67),
        { status: 'in_progress', result_id: 'p4-q-67a' }));
      await assertSucceeds(updateDoc(doc(ctx('p4_lab'), 'analyses', 'p4-q-67a'), {
        voided: true, void_reason: 'Внесено по ошибке', voided_by: 'p4_lab', voided_at: sv(),
      }));
      await assertSucceeds(createOn('p4_lab', oid, 'p4-q-67b', fresh('p4_lab', oid, 67)));
      // Вернуть замок на погашенный A без нового результата — отказ: иначе
      // следом проходил бы третий результат при действующем B.
      await assertFails(updateDoc(doc(ctx('p4_lab'), 'orders', oid), { result_id: 'p4-q-67a' }));
      await assertFails(createOn('p4_lab', oid, 'p4-q-67c', fresh('p4_lab', oid, 67)));
      assert.equal((await readDoc('orders', oid)).result_id, 'p4-q-67b');
    });

    it('результат не рождается «заменённым», с номером редакции или причиной без supersedes_id', async () => {
      for (const [k, over] of [
        [68, { superseded_by_id: 'p4-x', superseded_at: sv(), superseded_by: 'p4_lab' }],
        [69, { revision: 5 }],
        [76, { correction_reason: 'Ошибка ввода значения' }],
      ]) {
        const oid = `p4-o-${k}`;
        await assertFails(createOn('p4_lab', oid, `p4-born-${k}`, { ...strip(fresh('p4_lab', oid, k)), ...over },
          { status: 'in_progress', result_id: `p4-born-${k}` }));
        await assertSucceeds(createOn('p4_lab', oid, `p4-born-${k}`, strip(fresh('p4_lab', oid, k)),
          { status: 'in_progress', result_id: `p4-born-${k}` }));
      }
      // На этом держится и редакция: «заменяемый», рождённый тем же пакетом
      // уже помеченным, не подменяет настоящий (у документа редакции
      // правила проверяют только пометку заменяемого после пакета).
      await assertFails(batch('p4_lab', [
        ['set', 'analyses', 'p4-fake-77', {
          ...strip(fresh('p4_lab', 'p4-o-77', 77)),
          superseded_by_id: 'p4-r-77', superseded_at: sv(), superseded_by: 'p4_lab',
        }],
        ['set', 'analyses', 'p4-r-77', rev('p4_lab', 77, { supersedes_id: 'p4-fake-77' })],
        ['update', 'orders', 'p4-o-77', { result_id: 'p4-r-77' }],
      ]));
    });

    it('пометить заменённым можно только тот результат, который редакция заменяет', async () => {
      // У назначения 79 два утверждённых результата (данные фазы 3).
      // Редакция заменяет p4-a-79; пометить ею и p4-a-79b — отказ: второй
      // ушёл бы из учёта без своей редакции и причины.
      await assertFails(batch('p4_lab', [
        ['set', 'analyses', 'p4-r-79', rev('p4_lab', 79)],
        ['update', 'analyses', 'p4-a-79', supersede('p4_lab', 'p4-r-79')],
        ['update', 'analyses', 'p4-a-79b', supersede('p4_lab', 'p4-r-79')],
        ['update', 'orders', 'p4-o-79', { result_id: 'p4-r-79' }],
      ]));
      await assertSucceeds(revise('p4_lab', 79));
    });

    it('маркер к выдаче, лежащей до пакета (выдача фазы 3 без маркера), и к дубликату — отказ', async () => {
      // Выдача фазы 3 по p4-a-75 — без маркера (правила фазы 3 его не
      // требовали). Завести маркер «задним числом» на неё — нет: маркер
      // рождается только пакетом своей выдачи.
      const legacy = `${CTR}__${8075}`;
      await seed('document_issues', legacy, {
        clinic_id: LAB, number: num(8075), seq: 8075, year: Y, kind: 'issue',
        analysis_id: 'p4-a-75', patient_id: 'p4-pat', revision: 1, format: 'pdf',
        layout_version: 1, snapshot: { values: [{ code: 'PT', value: 12 }] },
        issued_by: 'p4_lab', issued_by_name: NAME.p4_lab, issued_at: Timestamp.now(),
      });
      const put = (data) => setDoc(doc(ctx('p4_lab'), 'lab_issue_markers', 'p4-a-75'), data);
      await assertFails(put(markerDoc('p4_lab', 'p4-a-75', legacy, num(8075))));
      // Дубликат той выдачи и маркер на него одним пакетом — отказ (маркер
      // называет только выдачу или выдачу взамен); сам дубликат — да.
      const dupDoc = {
        clinic_id: LAB, number: num(8075), kind: 'reprint', ref_issue_id: legacy,
        analysis_id: 'p4-a-75', patient_id: 'p4-pat', format: 'pdf', layout_version: 1,
        issued_by: 'p4_lab', issued_by_name: NAME.p4_lab, issued_at: sv(),
      };
      await assertFails(batch('p4_lab', [
        ['set', 'document_issues', `${legacy}__dup1`, dupDoc],
        ['set', 'lab_issue_markers', 'p4-a-75', markerDoc('p4_lab', 'p4-a-75', `${legacy}__dup1`, num(8075))],
      ]));
      await assertSucceeds(batch('p4_lab', [['set', 'document_issues', `${legacy}__dup1`, dupDoc]]));
      // Зеркало: маркер, рождённый пакетом своей выдачи, — да.
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-77', n));
    });

    it('чтение отсутствующего маркера — только по результату своей клиники', async () => {
      const get = (uid, id) => getDoc(doc(ctx(uid), 'lab_issue_markers', id));
      // Чужая клиника: ответ один — отказ, есть маркер или нет (раньше
      // «нет» отдавалось, а «есть» отклонялось, и по разнице узнавали,
      // выдан ли бланк по чужому результату).
      await assertFails(get('p4_labOther', 'p4-a-78'));
      await assertFails(get('p4_labOther', 'p4-a-31'));
      // Результата с таким id нет вовсе — тоже отказ.
      await assertFails(get('p4_lab', 'p4-none-xyz'));
      // Зеркала: своя клиника — «маркера нет», у второй лаборатории — своё.
      assert.equal((await assertSucceeds(get('p4_lab', 'p4-a-78'))).exists(), false);
      assert.equal((await assertSucceeds(get('p4_labOther', 'p4-a-21'))).exists(), false);
      // Владелец платформы — как раньше: существующий маркер любой клиники.
      await assertSucceeds(get('p4_platform', 'p4-a-31'));
    });
  });

  // ── Ревью фазы 4а: что нашли проверяющие после интеграции ───────────────
  // Каждый тест — дефект или непроверенное условие ревью; каждый проверен
  // поломкой (мутант на копии правил краснит именно его).
  describe('Ревью фазы 4а: найденное проверкой', () => {
    const voidPatch = (uid) => ({
      voided: true, void_reason: 'Чужая пробирка', voided_by: uid, voided_at: sv(),
    });
    const keepLock = (id) => ({ result_id: id, updated_by: 'p4_lab', updated_at: sv() });
    const replacementOver = (issueN, revision) => ({
      kind: 'replacement', revision, replaces_issue_id: `${CTR}__${issueN}`,
      replaces_number: num(issueN),
    });

    it('редакция несёт всех, кто вносил значения заменяемого: «четыре глаза» правкой комментария не обходятся', async () => {
      // Заменяемый 80: завёл p4_lab2, значения вписал p4_head2 (value_editors),
      // «готово» — p4_head (исполнитель). Лаборант исправляет один комментарий.
      const data = (value_editors) => rev('p4_lab', 80, {
        ...performed('p4_lab'), value_editors,
        lab_comment: 'Гемолиз, повторный забор не нужен', lab_comment_by: 'p4_lab',
        lab_comment_at: sv(),
      });
      const all = ['p4_head2', 'p4_head', 'p4_lab2', 'p4_lab'];
      for (const editors of [
        ['p4_lab'], // только начавший — как было до ревью
        all.filter((u) => u !== 'p4_head2'), // без редактора значений
        all.filter((u) => u !== 'p4_head'), // без исполнителя
        all.filter((u) => u !== 'p4_lab2'), // без автора записи
        all.filter((u) => u !== 'p4_lab'), // без начавшего
        [...all, 'p4_head3'], // лишний
      ]) {
        await assertFails(revise('p4_lab', 80, { data: data(editors) }));
      }
      await assertSucceeds(revise('p4_lab', 80, { data: data(all) }));
      const up = (uid, patch) => updateDoc(doc(ctx(uid), 'analyses', 'p4-r-80'), patch);
      // Вносившие значения заменяемого свою копию не утверждают.
      await assertFails(up('p4_head', both('p4_head')));
      await assertFails(up('p4_head2', both('p4_head2')));
      // Зеркало: не вносивший — утверждает.
      await assertSucceeds(up('p4_head3', both('p4_head3')));
    });

    it('заменённый редакцией не гасится (бланк «Заменён» не становится «Недействителен»); незаменённый утверждённый — гасится', async () => {
      await assertSucceeds(revise('p4_lab', 81));
      await assertFails(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-a-81'), voidPatch('p4_head')));
      // Заменённая редакция (редакция 2 → 3) — тоже.
      await assertFails(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-a-40'), voidPatch('p4_head')));
      // Зеркало: тот же пакет на утверждённом без пометки «заменён».
      await assertSucceeds(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-a-82'), voidPatch('p4_head')));
    });

    it('погашенный выданный и результат заново: новый бланк выходит только «взамен» погашенного', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-83', n));
      // С решения владельца 04.12.2026 (D1) выданный утверждённый правилами
      // не гасится — блок «Решения владельца после 4а». Погашенный выданный
      // остаётся у данных, погашенных до решения: замок и указатель
      // предшественника (orderLockOk) для них действуют по-прежнему, поэтому
      // такое состояние засеивается в обход правил.
      await assertFails(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-a-83'), voidPatch('p4_head')));
      await seed('analyses', 'p4-a-83', {
        ...(await readDoc('analyses', 'p4-a-83')), ...voidPatch('p4_head'), voided_at: Timestamp.now(),
      });
      const oid = 'p4-o-83';
      const q = (over) => ({ ...strip(fresh('p4_lab', oid, 83)), ...over });
      // Без предшественника, null и чужой выданный — отказ.
      for (const over of [{}, { issued_ancestor_id: null }, { issued_ancestor_id: 'p4-a-31' }]) {
        await assertFails(createOn('p4_lab', oid, 'p4-q-83', q(over), keepLock('p4-q-83')));
      }
      await assertSucceeds(createOn('p4_lab', oid, 'p4-q-83', q({ issued_ancestor_id: 'p4-a-83' }),
        keepLock('p4-q-83')));
      await assertSucceeds(updateDoc(doc(ctx('p4_lab'), 'analyses', 'p4-q-83'), performed('p4_lab')));
      await assertSucceeds(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-q-83'), both('p4_head')));
      // Обычный второй номер того же исследования — отказ; взамен — только
      // бланка погашенного (номер и выдача из его маркера).
      await assertFails(issue('p4_lab', 'p4-q-83', n + 1));
      await assertFails(issue('p4_lab', 'p4-q-83', n + 1, { over: replacementOver(n + 50, 1) }));
      await assertSucceeds(issue('p4_lab', 'p4-q-83', n + 1, { over: replacementOver(n, 1) }));
    });

    it('погашенный НЕ выданный и результат заново — обычная выдача; «взамен» не выданного не бывает', async () => {
      await assertSucceeds(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-a-84'), voidPatch('p4_head')));
      const oid = 'p4-o-84';
      const q = (over) => ({ ...strip(fresh('p4_lab', oid, 84)), ...over });
      // Объявить предшественником результат без бланка — отказ (подложный
      // «Выдан взамен № …»).
      await assertFails(createOn('p4_lab', oid, 'p4-q-84', q({ issued_ancestor_id: 'p4-a-84' }),
        keepLock('p4-q-84')));
      await assertSucceeds(createOn('p4_lab', oid, 'p4-q-84', q({}), keepLock('p4-q-84')));
      await assertSucceeds(updateDoc(doc(ctx('p4_lab'), 'analyses', 'p4-q-84'), performed('p4_lab')));
      await assertSucceeds(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-q-84'), both('p4_head')));
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-q-84', n));
      // Первый результат назначения — без предшественника.
      const free = 'p4-o-85';
      await assertFails(createOn('p4_lab', free, 'p4-q-85',
        { ...strip(fresh('p4_lab', free, 85)), issued_ancestor_id: 'p4-a-31' },
        { status: 'in_progress', result_id: 'p4-q-85' }));
      await assertSucceeds(createOn('p4_lab', free, 'p4-q-85', strip(fresh('p4_lab', free, 85)),
        { status: 'in_progress', result_id: 'p4-q-85' }));
    });

    it('цепочка редакций: бланк редакции 3 поверх невыданной 2 — только «взамен» бланка редакции 1', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-86', n));
      // Редакция выданного — с ним как предшественником.
      await assertFails(revise('p4_lab', 86));
      await assertSucceeds(revise('p4_lab', 86, {
        data: rev('p4_lab', 86, { issued_ancestor_id: 'p4-a-86' }),
      }));
      const up = (uid, id, patch) => updateDoc(doc(ctx(uid), 'analyses', id), patch);
      await assertSucceeds(up('p4_lab', 'p4-r-86', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-86', both('p4_head')));
      // Редакция 3 поверх невыданной 2: предшественник переходит от 2.
      const rev3 = (over) => batch('p4_lab', [
        ['set', 'analyses', 'p4-r-86-3', strip(rev('p4_lab', 86, {
          supersedes_id: 'p4-r-86', revision: 3, correction_reason: 'Вторая правка значения',
          ...over,
        }))],
        ['update', 'analyses', 'p4-r-86', supersede('p4_lab', 'p4-r-86-3')],
        ['update', 'orders', 'p4-o-86', { result_id: 'p4-r-86-3' }],
      ]);
      for (const issued_ancestor_id of [undefined, null, 'p4-r-86']) {
        await assertFails(rev3({ issued_ancestor_id }));
      }
      await assertSucceeds(rev3({ issued_ancestor_id: 'p4-a-86' }));
      await assertSucceeds(up('p4_lab', 'p4-r-86-3', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-86-3', both('p4_head')));
      const m = (await seqOf(CTR)) + 1;
      await assertFails(issue('p4_lab', 'p4-r-86-3', m, { over: { revision: 3 } }));
      await assertSucceeds(issue('p4_lab', 'p4-r-86-3', m, { over: replacementOver(n, 3) }));
    });

    it('выдача заменяемого и его редакция одним пакетом — редакция всё равно несёт его как предшественника', async () => {
      const n = (await seqOf(CTR)) + 1;
      const iid = `${CTR}__${n}`;
      const both87 = (over) => batch('p4_lab', [
        ['set', 'counters', CTR, { seq: n }],
        ['set', 'document_issues', iid, issueDoc('p4_lab', n, 'p4-a-87')],
        ['set', 'lab_issue_markers', 'p4-a-87', markerDoc('p4_lab', 'p4-a-87', iid, num(n))],
        ['set', 'analyses', 'p4-r-87', strip(rev('p4_lab', 87, over))],
        ['update', 'analyses', 'p4-a-87', supersede('p4_lab', 'p4-r-87')],
        ['update', 'orders', 'p4-o-87', { result_id: 'p4-r-87' }],
      ]);
      await assertFails(both87({}));
      await assertSucceeds(both87({ issued_ancestor_id: 'p4-a-87' }));
    });

    it('маркер чужого результата (своей клиники и другой) в пакете своей выдачи — отказ; тот результат выдаётся потом', async () => {
      const n = (await seqOf(CTR)) + 1;
      const iid = `${CTR}__${n}`;
      const squat = (victim) => batch('p4_lab', [
        ['set', 'counters', CTR, { seq: n }],
        ['set', 'document_issues', iid, issueDoc('p4_lab', n, 'p4-a-89')],
        ['set', 'lab_issue_markers', 'p4-a-89', markerDoc('p4_lab', 'p4-a-89', iid, num(n))],
        ['set', 'lab_issue_markers', victim, markerDoc('p4_lab', victim, iid, num(n))],
      ]);
      await assertFails(squat('p4-a-88'));
      await assertFails(squat('p4-a-90'));
      // Зеркало: тот же пакет без чужого маркера; оба «занимаемых» результата
      // потом выдаются своими клиниками.
      await assertSucceeds(issue('p4_lab', 'p4-a-89', n));
      await assertSucceeds(issue('p4_lab', 'p4-a-88', n + 1));
      await assertSucceeds(issue('p4_labOther', 'p4-a-90', (await seqOf(OCTR)) + 1, { c: OTHER }));
    });

    it('поле analysis_id маркера — его id: маркер своей выдачи с чужим analysis_id — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertFails(issue('p4_lab', 'p4-a-91', n, { marker: { over: { analysis_id: 'p4-a-82' } } }));
      await assertSucceeds(issue('p4_lab', 'p4-a-91', n));
    });
  });

  // ── Решения владельца после фазы 4а (04.12.2026) ─────────────────────────
  // D1: утверждённый результат, по которому бланк ВЫДАН пациенту (есть
  // маркер lab_issue_markers/<id>), не гасится — ни клиентом, ни прямым
  // запросом; исправляют его только новой редакцией (бланк «взамен №»).
  // Раньше заведующий гасил его с причиной: у пациента оставался номерной
  // бланк, который реестр называл «Недействителен», а результат, внесённый
  // заново, выходил вторым бланком. Не выданный утверждённый — гасится
  // держателем analyses.approve, как раньше; черновик редакции — тоже.
  // Каждый «запрещено» — с зеркальным «разрешено» на фикстуре, отличающейся
  // только маркером. docs/ibn_sina/PHASE4A.md §11.
  describe('Решения владельца после 4а: D1 — выданный утверждённый не гасится', () => {
    const voidPatch = (uid) => ({
      voided: true, void_reason: 'Ошибка ввода значения', voided_by: uid, voided_at: sv(),
    });
    const voidOf = (uid, id) => updateDoc(doc(ctx(uid), 'analyses', id), voidPatch(uid));
    const up = (uid, id, patch) => updateDoc(doc(ctx(uid), 'analyses', id), patch);

    it('выданный утверждённый не гасит никто; такой же, но не выданный, заведующий гасит', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-92', n));
      // Держатели analyses.approve — единственные, кто гасил утверждённый.
      await assertFails(voidOf('p4_head', 'p4-a-92'));
      await assertFails(voidOf('p4_head2', 'p4-a-92'));
      // Остальные не гасили и раньше (права) — не гасят и теперь.
      for (const uid of ['p4_lab', 'p4_super', 'p4_platform']) {
        await assertFails(voidOf(uid, 'p4-a-92'));
      }
      assert.equal((await readDoc('analyses', 'p4-a-92')).voided, false);
      // Зеркало: результат того же вида и статуса, бланк не выдан.
      await assertSucceeds(voidOf('p4_head', 'p4-a-93'));
      // Исправление выданного — редакцией, с ним как выданным предшественником.
      await assertSucceeds(revise('p4_lab', 92, {
        data: rev('p4_lab', 92, { issued_ancestor_id: 'p4-a-92' }),
      }));
    });

    it('редакция: выданная (обычной выдачей и взамен) не гасится; утверждённая без бланка и черновик — гасятся', async () => {
      // Редакция 2 результата 94 (его бланк не выдавали) → утверждена →
      // выдана обычной выдачей.
      await assertSucceeds(revise('p4_lab', 94));
      await assertSucceeds(up('p4_lab', 'p4-r-94', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-94', both('p4_head')));
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-r-94', n, { over: { revision: 2 } }));
      await assertFails(voidOf('p4_head', 'p4-r-94'));
      // Утверждённая редакция 2 результата 45, выданная ВЗАМЕН его бланка.
      const m = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-r-45', m, {
        over: {
          kind: 'replacement', revision: 2, replaces_issue_id: `${CTR}__9045`,
          replaces_number: num(9045),
        },
      }));
      await assertFails(voidOf('p4_head', 'p4-r-45'));
      // Зеркало: утверждённая редакция без бланка — заведующий гасит.
      await assertSucceeds(revise('p4_lab', 95));
      await assertSucceeds(up('p4_lab', 'p4-r-95', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-95', both('p4_head')));
      await assertSucceeds(voidOf('p4_head', 'p4-r-95'));
      // Черновик редакции — как в интеграции фазы 4а: лаборант не гасит,
      // заведующий гасит.
      await assertSucceeds(revise('p4_lab', 96));
      await assertFails(voidOf('p4_lab', 'p4-r-96'));
      await assertSucceeds(voidOf('p4_head', 'p4-r-96'));
    });

    it('выдача и гашение ОДНИМ пакетом — отказ (маркер после пакета); по отдельности каждое проходит', async () => {
      const n = (await seqOf(CTR)) + 1;
      const iid = `${CTR}__${n}`;
      // С exists() вместо existsAfter() такой пакет проходил бы: выдача
      // видит результат до пакета не погашенным, гашение — маркер до
      // пакета отсутствующим. У пациента — номерной бланк погашенного.
      await assertFails(batch('p4_head', [
        ['set', 'counters', CTR, { seq: n }],
        ['set', 'document_issues', iid, issueDoc('p4_head', n, 'p4-a-97')],
        ['set', 'lab_issue_markers', 'p4-a-97', markerDoc('p4_head', 'p4-a-97', iid, num(n))],
        ['update', 'analyses', 'p4-a-97', voidPatch('p4_head')],
      ]));
      // Зеркало: тот же сотрудник гасит другой невыданный; выдаёт этот без
      // гашения — и после выдачи погасить его уже нельзя.
      await assertSucceeds(voidOf('p4_head', 'p4-a-98'));
      await assertSucceeds(issue('p4_head', 'p4-a-97', n));
      await assertFails(voidOf('p4_head', 'p4-a-97'));
    });

    // Два теста ниже — из ревью D1 (проверка поломкой на копиях правил).
    // Выданный не гасится, но из учёта он выходит другим путём, который
    // владелец оставил: редакция → её черновик погашен заведующим. Тогда
    // по назначению вносят результат заново, и его бланк обязан выйти
    // «взамен» бланка выданного — предшественник переходит от погашенного
    // черновика (reenteredAfter: у черновика маркера нет — берётся ЕГО
    // issued_ancestor_id). Мутант `? prev : null` (предшественник
    // погашенного теряется) проходил все 908 тестов: результат заново
    // рождался без предшественника и выходил ОБЫЧНЫМ вторым номером того
    // же исследования — ровно путь (б) ревью 4а, который D1 закрывает.
    // А мутанты «строже» — гашение запрещено и тогда, когда выдан
    // ПРЕДШЕСТВЕННИК редакции, — тоже проходили: разрешённую сторону D1 у
    // редакций выданного не держал ни один тест (у цепочки 73 маркера нет),
    // и заведующий не смог бы отбросить ошибочную редакцию выданного.
    const replacementOver = (issueN, revision) => ({
      kind: 'replacement', revision, replaces_issue_id: `${CTR}__${issueN}`,
      replaces_number: num(issueN),
    });
    const keepLock = (id) => ({ result_id: id, updated_by: 'p4_lab', updated_at: sv() });

    it('черновик редакции ВЫДАННОГО заведующий гасит (лаборант — нет); результат заново — только «взамен» выданного и после выдачи не гасится', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-100', n));
      await assertFails(voidOf('p4_head', 'p4-a-100'));
      await assertSucceeds(revise('p4_lab', 100, {
        data: rev('p4_lab', 100, { issued_ancestor_id: 'p4-a-100' }),
      }));
      // Разрешённая сторона D1: черновик редакции выданного — не выдан
      // (выдаётся только утверждённый), его гасит держатель analyses.approve.
      await assertFails(voidOf('p4_lab', 'p4-r-100'));
      await assertSucceeds(voidOf('p4_head', 'p4-r-100'));
      const a = await readDoc('analyses', 'p4-a-100');
      assert.equal(a.superseded_by_id, 'p4-r-100');
      assert.equal(a.voided, false);
      // Результат заново: предшественник — выданный A, а не «нет» и не
      // погашенный черновик (бланка по нему нет).
      const oid = 'p4-o-100';
      const q = (over) => ({ ...strip(fresh('p4_lab', oid, 100)), ...over });
      for (const over of [{}, { issued_ancestor_id: null }, { issued_ancestor_id: 'p4-r-100' }]) {
        await assertFails(createOn('p4_lab', oid, 'p4-q-100', q(over), keepLock('p4-q-100')));
      }
      await assertSucceeds(createOn('p4_lab', oid, 'p4-q-100', q({ issued_ancestor_id: 'p4-a-100' }),
        keepLock('p4-q-100')));
      await assertSucceeds(up('p4_lab', 'p4-q-100', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-q-100', both('p4_head')));
      // Обычный второй номер того же исследования — отказ; взамен — только
      // бланка выданного A.
      const m = (await seqOf(CTR)) + 1;
      await assertFails(issue('p4_lab', 'p4-q-100', m));
      await assertSucceeds(issue('p4_lab', 'p4-q-100', m, { over: replacementOver(n, 1) }));
      // Выданный взамен — тоже выданный: не гасится.
      await assertFails(voidOf('p4_head', 'p4-q-100'));
    });

    it('утверждённую, но НЕ выданную редакцию выданного заведующий гасит (лаборант — нет); выданный остаётся «заменён», не погашен', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-101', n));
      await assertSucceeds(revise('p4_lab', 101, {
        data: rev('p4_lab', 101, { issued_ancestor_id: 'p4-a-101' }),
      }));
      await assertSucceeds(up('p4_lab', 'p4-r-101', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-101', both('p4_head')));
      // Маркер — у A, не у редакции: гашение решает ЕЁ маркер.
      await assertFails(voidOf('p4_lab', 'p4-r-101'));
      await assertSucceeds(voidOf('p4_head', 'p4-r-101'));
      const a = await readDoc('analyses', 'p4-a-101');
      assert.equal(a.superseded_by_id, 'p4-r-101');
      assert.equal(a.voided, false);
      assert.equal((await readDoc('analyses', 'p4-r-101')).voided, true);
    });

    it('ограничение: выдача фазы 3 без маркера гашение правилами не останавливает (клиент её находит и гашение не предлагает)', async () => {
      // Выдача до маркеров (фаза 3): запись реестра есть, маркера нет и
      // не будет — маркер рождается только пакетом выдачи. На проде таких
      // выдач нет (проверено владельцем 04.12.2026); тест закрепляет, как
      // такая запись ведёт себя, а не желаемое.
      await seed('document_issues', `${CTR}__8099`, {
        clinic_id: LAB, number: num(8099), seq: 8099, year: Y, kind: 'issue',
        analysis_id: 'p4-a-99', patient_id: 'p4-pat', revision: 1, format: 'pdf',
        layout_version: 1, snapshot: { values: [{ code: 'PT', value: 12 }] },
        issued_by: 'p4_lab', issued_by_name: NAME.p4_lab, issued_at: Timestamp.now(),
      });
      await assertSucceeds(voidOf('p4_head', 'p4-a-99'));
    });
  });

  // D3 (решение владельца 04.12.2026): выданный утверждённый результат
  // ЧУЖОГО пациента (перепутаны пробирки, не то назначение, не то
  // исследование). Редакция пациента, назначения и вида не меняет, поэтому
  // выданный такой результат гасится — но ТОЛЬКО с категорией
  // void_kind == 'wrong_patient', записанной тем же переходом, и только
  // держателем analyses.approve своей клиники с «Лабораторным процессом».
  // Обычное гашение выданного — по-прежнему отказ (D1): прочие ошибки
  // исправляют редакцией. Без бланка допустимы оба гашения. «Цадмир» —
  // без категории. Каждое «запрещено» — рядом с зеркальным «разрешено»,
  // отличающимся ровно проверяемым. docs/ibn_sina/PHASE4A.md §11, D3.
  describe('Решения владельца после 4а: D3 — результат не этого пациента', () => {
    const WP = 'wrong_patient';
    const voidPatch = (uid, over = {}) => ({
      voided: true, void_reason: 'Пробирка другого пациента', voided_by: uid,
      voided_at: sv(), ...over,
    });
    const voidAs = (uid, id, over = {}) => updateDoc(doc(ctx(uid), 'analyses', id),
      voidPatch(uid, over));
    const voidWp = (uid, id, over = {}) => voidAs(uid, id, { void_kind: WP, ...over });
    const up = (uid, id, patch) => updateDoc(doc(ctx(uid), 'analyses', id), patch);
    const replacementOver = (issueN, revision) => ({
      kind: 'replacement', revision, replaces_issue_id: `${CTR}__${issueN}`,
      replaces_number: num(issueN),
    });
    const keepLock = (id) => ({ result_id: id, updated_by: 'p4_lab', updated_at: sv() });
    // Категории, которых нет: иное слово, пусто, другой регистр, не строка, null.
    const BAD_KINDS = ['other', '', 'WRONG_PATIENT', true, null];

    it('выданный утверждённый: заведующий гасит как «не этого пациента»; обычное гашение и иная категория — отказ', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-102', n));
      // Обычное гашение выданного — отказ (D1 не ослаблен).
      await assertFails(voidAs('p4_head', 'p4-a-102'));
      for (const k of BAD_KINDS) {
        await assertFails(voidAs('p4_head', 'p4-a-102', { void_kind: k }));
      }
      // Категория без причины и «половина гашения» — отказ.
      await assertFails(voidWp('p4_head', 'p4-a-102', { void_reason: '' }));
      await assertFails(updateDoc(doc(ctx('p4_head'), 'analyses', 'p4-a-102'), {
        voided: true, void_reason: 'Пробирка другого пациента', void_kind: WP,
      }));
      // Категорию ставит только держатель ЯВНОГО analyses.approve:
      // лаборант, супер-админ клиники, владелец платформы — нет.
      for (const uid of ['p4_lab', 'p4_super', 'p4_platform', 'p4_reg', 'p4_doc']) {
        await assertFails(voidWp(uid, 'p4-a-102'));
      }
      // Заведующий другой лаборатории — нет (Б→А).
      await assertFails(voidWp('p4_headOther', 'p4-a-102'));
      assert.equal((await readDoc('analyses', 'p4-a-102')).voided, false);
      // Зеркало: тот же переход с категорией — проходит.
      await assertSucceeds(voidWp('p4_head', 'p4-a-102'));
      const a = await readDoc('analyses', 'p4-a-102');
      assert.equal(a.voided, true);
      assert.equal(a.void_kind, WP);
      // Второй держатель analyses.approve — тоже (на другом выданном).
      const m = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-109', m));
      await assertSucceeds(voidWp('p4_head2', 'p4-a-109'));
    });

    it('без бланка — и обычное гашение, и «не этого пациента»; иной категории нет', async () => {
      for (const k of BAD_KINDS) {
        await assertFails(voidAs('p4_head', 'p4-a-103', { void_kind: k }));
      }
      await assertFails(voidWp('p4_lab', 'p4-a-103'));
      await assertSucceeds(voidWp('p4_head', 'p4-a-103'));
      assert.equal((await readDoc('analyses', 'p4-a-103')).void_kind, WP);
      // Обычное гашение невыданного — как раньше.
      await assertSucceeds(voidAs('p4_head', 'p4-a-104'));
      assert.equal('void_kind' in (await readDoc('analyses', 'p4-a-104')), false);
    });

    it('категория — только переходом гашения: без гашения, у погашенного, у заменённого — отказ', async () => {
      // Без гашения: одна категория (и с подписью правки) — отказ.
      await assertFails(up('p4_head', 'p4-a-105', { void_kind: WP }));
      await assertFails(up('p4_head', 'p4-a-105', {
        void_kind: WP, updated_by: 'p4_head', updated_at: sv(),
      }));
      // Погашенный обычным гашением — категорию не дописать, гашение не
      // повторить с категорией.
      await assertFails(up('p4_head', 'p4-a-108', { void_kind: WP }));
      await assertFails(voidWp('p4_head', 'p4-a-108'));
      // Погашенный как «не этого пациента» (тест выше) — категорию не
      // сменить и не снять, причину не переписать.
      await assertFails(up('p4_head', 'p4-a-102', { void_kind: 'other' }));
      await assertFails(up('p4_head', 'p4-a-102', { void_kind: deleteField() }));
      await assertFails(up('p4_head', 'p4-a-102', { void_reason: 'Другая причина' }));
      // Заменённый редакцией (его бланк выдан) — категория не открывает
      // гашение заменённого: его бланк — «Заменён», историю исправления не
      // переписать. Зеркало — его действующая редакция (без бланка).
      await assertFails(voidWp('p4_head', 'p4-a-110'));
      assert.equal((await readDoc('analyses', 'p4-a-110')).voided, false);
      await assertSucceeds(voidWp('p4_head', 'p4-r-110'));
    });

    it('категория, с которой результат РОДИЛСЯ, выданный мимо маркера не гасит', async () => {
      // p4-a-107 рождён с void_kind: 'wrong_patient' (прямым запросом до
      // запрета ключа при создании — его держит блок «D3, вопрос 3» ниже;
      // такие записи остаются) и выдан. Гашение «как обычно»
      // правило видело бы с категорией после записи и пропускало мимо
      // маркера — выданный уходил бы без выбора категории.
      await seed('lab_issue_markers', 'p4-a-107', {
        clinic_id: LAB, analysis_id: 'p4-a-107', issue_id: `${CTR}__8107`,
        number: num(8107), created_at: Timestamp.now(), created_by: 'p4_lab',
      });
      await assertFails(voidAs('p4_head', 'p4-a-107'));
      await assertFails(voidWp('p4_head', 'p4-a-107'));
      // Снять ключ тем же переходом можно — это обычное гашение, и маркер
      // его останавливает.
      await assertFails(voidAs('p4_head', 'p4-a-107', { void_kind: deleteField() }));
      assert.equal((await readDoc('analyses', 'p4-a-107')).voided, false);
      // Зеркало — выданный без ключа до гашения (p4-a-102 выше) гасится.
    });

    it('редакция выданного — черновик, утверждённая без бланка, выданная взамен — «не этого пациента» гасит заведующий, лаборант — нет', async () => {
      // Черновик редакции выданного A.
      const n1 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-111', n1));
      await assertSucceeds(revise('p4_lab', 111, {
        data: rev('p4_lab', 111, { issued_ancestor_id: 'p4-a-111' }),
      }));
      await assertFails(voidWp('p4_lab', 'p4-r-111'));
      await assertSucceeds(voidWp('p4_head', 'p4-r-111'));
      assert.equal((await readDoc('analyses', 'p4-r-111')).void_kind, WP);
      // Утверждённая, не выданная редакция выданного A.
      const n2 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-112', n2));
      await assertSucceeds(revise('p4_lab', 112, {
        data: rev('p4_lab', 112, { issued_ancestor_id: 'p4-a-112' }),
      }));
      await assertSucceeds(up('p4_lab', 'p4-r-112', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-112', both('p4_head')));
      await assertFails(voidWp('p4_lab', 'p4-r-112'));
      await assertSucceeds(voidWp('p4_head', 'p4-r-112'));
      // Редакция, выданная взамен бланка A: обычное гашение — отказ (у неё
      // свой маркер), «не этого пациента» — проходит.
      const n3 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-113', n3));
      await assertSucceeds(revise('p4_lab', 113, {
        data: rev('p4_lab', 113, { issued_ancestor_id: 'p4-a-113' }),
      }));
      await assertSucceeds(up('p4_lab', 'p4-r-113', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-113', both('p4_head')));
      const m3 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-r-113', m3, { over: replacementOver(n3, 2) }));
      await assertFails(voidAs('p4_head', 'p4-r-113'));
      await assertFails(voidAs('p4_head', 'p4-r-113', { void_kind: 'other' }));
      await assertFails(voidWp('p4_lab', 'p4-r-113'));
      await assertSucceeds(voidWp('p4_head', 'p4-r-113'));
      // Заменённый A при этом не гасится и остаётся «заменён».
      const a = await readDoc('analyses', 'p4-a-113');
      assert.equal(a.superseded_by_id, 'p4-r-113');
      assert.equal(a.voided, false);
    });

    it('после «не этого пациента» результат заново — только «взамен» недействительного бланка (и у цепочки — взамен бланка редакции)', async () => {
      const oid = (k) => `p4-o-${k}`;
      const q = (k, over) => ({ ...strip(fresh('p4_lab', oid(k), k)), ...over });
      // Выданный A погашен как «не этого пациента».
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-116', n));
      await assertSucceeds(voidWp('p4_head', 'p4-a-116'));
      // Предшественник нового — погашенный A (его бланк выдан): без него
      // или с другим — отказ.
      for (const over of [{}, { issued_ancestor_id: null }, { issued_ancestor_id: 'p4-a-115' }]) {
        await assertFails(createOn('p4_lab', oid(116), 'p4-q-116', q(116, over), keepLock('p4-q-116')));
      }
      await assertSucceeds(createOn('p4_lab', oid(116), 'p4-q-116',
        q(116, { issued_ancestor_id: 'p4-a-116' }), keepLock('p4-q-116')));
      await assertSucceeds(up('p4_lab', 'p4-q-116', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-q-116', both('p4_head')));
      const m = (await seqOf(CTR)) + 1;
      await assertFails(issue('p4_lab', 'p4-q-116', m));
      await assertSucceeds(issue('p4_lab', 'p4-q-116', m, { over: replacementOver(n, 1) }));
      // Цепочка: выданный A → редакция R выдана взамен → R погашена как «не
      // этого пациента» → результат заново выходит взамен бланка R.
      const n2 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-117', n2));
      await assertSucceeds(revise('p4_lab', 117, {
        data: rev('p4_lab', 117, { issued_ancestor_id: 'p4-a-117' }),
      }));
      await assertSucceeds(up('p4_lab', 'p4-r-117', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-117', both('p4_head')));
      const m2 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-r-117', m2, { over: replacementOver(n2, 2) }));
      await assertSucceeds(voidWp('p4_head', 'p4-r-117'));
      await assertFails(createOn('p4_lab', oid(117), 'p4-q-117',
        q(117, { issued_ancestor_id: 'p4-a-117' }), keepLock('p4-q-117')));
      await assertSucceeds(createOn('p4_lab', oid(117), 'p4-q-117',
        q(117, { issued_ancestor_id: 'p4-r-117' }), keepLock('p4-q-117')));
      await assertSucceeds(up('p4_lab', 'p4-q-117', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-q-117', both('p4_head')));
      const k2 = (await seqOf(CTR)) + 1;
      await assertFails(issue('p4_lab', 'p4-q-117', k2, { over: replacementOver(n2, 1) }));
      await assertSucceeds(issue('p4_lab', 'p4-q-117', k2, { over: replacementOver(m2, 1) }));
    });

    it('чужая клиника: заведующий не гасит выданный другой лаборатории с категорией (А→Б и Б→А)', async () => {
      // Выданный другой лаборатории (её счётчик, её маркер).
      const on = (await seqOf(OCTR)) + 1;
      await assertSucceeds(issue('p4_labOther', 'p4-a-114', on, { c: OTHER }));
      await assertFails(voidWp('p4_head', 'p4-a-114'));
      assert.equal((await readDoc('analyses', 'p4-a-114')).voided, false);
      await assertSucceeds(voidWp('p4_headOther', 'p4-a-114'));
      // Наш выданный — заведующий другой лаборатории не гасит, наш гасит.
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-115', n));
      await assertFails(voidWp('p4_headOther', 'p4-a-115'));
      await assertSucceeds(voidWp('p4_head', 'p4-a-115'));
    });

    it('«Цадмир»: гашение прежней формы с категорией — отказ, без неё — как раньше', async () => {
      await assertFails(voidWp('p4_labLive', 'p4-a-live-d3'));
      await assertFails(voidAs('p4_labLive', 'p4-a-live-d3', { void_kind: 'other' }));
      // Заведующий лаборатории — не своя клиника, лаборант «Цадмир» без
      // analyses.approve: последняя ветка «Цадмир» не касается вовсе.
      await assertFails(voidWp('p4_head', 'p4-a-live-d3'));
      assert.equal((await readDoc('analyses', 'p4-a-live-d3')).voided ?? false, false);
      await assertSucceeds(voidAs('p4_labLive', 'p4-a-live-d3'));
    });

    it('ограничение: обычная правка «Цадмир» ключ void_kind не запрещает (ветка прежней формы — байт в байт); клиент категорию у записи без статуса не читает', async () => {
      // Закрепляет НАСТОЯЩЕЕ поведение правил, а не желаемое: прежняя ветка
      // правки «Цадмир» оставлена без изменений (решение D3 — не трогать
      // живую клинику), и ключ, который у неё ничего не решает, она
      // пропускает. Последствий нет: гашение «Цадмир» идёт прежней веткой
      // (категорию не пишет), выданного по нему лабораторного бланка не
      // бывает, а клиент (AnalysisRecord.wrongPatientVoid) читает
      // категорию только у утверждённого результата и редакции лаборатории
      // — test/lab4_wrong_patient_test.dart.
      await assertSucceeds(up('p4_labLive', 'p4-a-live-d3b', {
        void_kind: WP, updated_by: 'p4_labLive', updated_at: sv(),
      }));
      await assertSucceeds(voidAs('p4_labLive', 'p4-a-live-d3b'));
    });
  });

  // ── Ревью D3: что нашли проверка и ревью после интеграции ─────────────
  // Каждый тест — находка проверки или ревью D3 (PHASE4A.md §11, «Ревью
  // D3»), у каждого «запрещено» рядом зеркальное «разрешено», отличающееся
  // ровно проверяемым; каждый проверен поломкой (мутант на копии правил
  // краснит именно его).
  describe('Ревью D3: дубликат ряда «не этого пациента», состав и подпись гашения, модуль', () => {
    const WP = 'wrong_patient';
    const voidPatch = (uid, over = {}) => ({
      voided: true, void_reason: 'Пробирка другого пациента', voided_by: uid,
      voided_at: sv(), ...over,
    });
    const voidAs = (uid, id, over = {}) => updateDoc(doc(ctx(uid), 'analyses', id),
      voidPatch(uid, over));
    const voidWp = (uid, id, over = {}) => voidAs(uid, id, { void_kind: WP, ...over });
    const up = (uid, id, patch) => updateDoc(doc(ctx(uid), 'analyses', id), patch);
    const replacementOver = (issueN, revision) => ({
      kind: 'replacement', revision, replaces_issue_id: `${CTR}__${issueN}`,
      replaces_number: num(issueN),
    });
    const PAST = () => Timestamp.fromMillis(Date.now() - 3600e3);

    it('ряд редакций погашен как «не этого пациента» — дубликат бланка прежней редакции не записывается; после обычного гашения — записывается', async () => {
      // Выданный A → черновик редакции R. До гашения бланк A «Заменён», его
      // дубликат законен.
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-120', n));
      await assertSucceeds(revise('p4_lab', 120, {
        data: rev('p4_lab', 120, { issued_ancestor_id: 'p4-a-120' }),
      }));
      await assertSucceeds(dup('p4_lab', `${CTR}__${n}`, 1, num(n), 'p4-a-120'));
      // R погашена как «не этого пациента»: весь ряд чужой — дубликата
      // бланка A нет ни у лаборанта, ни у заведующего (раньше правило
      // смотрело только на A: утверждён, не погашен — и пропускало).
      await assertSucceeds(voidWp('p4_head', 'p4-r-120'));
      await assertFails(dup('p4_lab', `${CTR}__${n}`, 2, num(n), 'p4-a-120'));
      await assertFails(dup('p4_head', `${CTR}__${n}`, 2, num(n), 'p4-a-120'));
      // Зеркало: тот же ряд, R погашена ОБЫЧНЫМ гашением (редакция
      // заведена по ошибке) — бланк A «Заменён», дубликат записывается.
      const n1 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-121', n1));
      await assertSucceeds(revise('p4_lab', 121, {
        data: rev('p4_lab', 121, { issued_ancestor_id: 'p4-a-121' }),
      }));
      await assertSucceeds(voidAs('p4_head', 'p4-r-121'));
      await assertSucceeds(dup('p4_lab', `${CTR}__${n1}`, 1, num(n1), 'p4-a-121'));
      // Редакция выдана взамен бланка A и погашена «не этого пациента»:
      // ни дубликата бланка R, ни дубликата бланка A (до гашения — были).
      const n2 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-122', n2));
      await assertSucceeds(revise('p4_lab', 122, {
        data: rev('p4_lab', 122, { issued_ancestor_id: 'p4-a-122' }),
      }));
      await assertSucceeds(up('p4_lab', 'p4-r-122', performed('p4_lab')));
      await assertSucceeds(up('p4_head', 'p4-r-122', both('p4_head')));
      const m2 = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-r-122', m2, { over: replacementOver(n2, 2) }));
      await assertSucceeds(dup('p4_lab', `${CTR}__${n2}`, 1, num(n2), 'p4-a-122'));
      await assertSucceeds(dup('p4_lab', `${CTR}__${m2}`, 1, num(m2), 'p4-r-122'));
      await assertSucceeds(voidWp('p4_head', 'p4-r-122'));
      await assertFails(dup('p4_lab', `${CTR}__${m2}`, 2, num(m2), 'p4-r-122'));
      await assertFails(dup('p4_lab', `${CTR}__${n2}`, 2, num(n2), 'p4-a-122'));
    });

    it('ряд редакций проверяется на три редакции после бланка; длиннее — дубликата нет (правило не подтвердило ряд)', async () => {
      // Ряд засевается в обход правил: каждый шаг правилами уже проверен
      // (редакция, утверждение), здесь важна только его длина и конец.
      // tag — свой ряд; len — сколько редакций после результата бланка.
      const seedChain = async (tag, len, headOver = {}) => {
        const id = (i) => `p4-ch-${tag}-${i}`;
        for (let i = 0; i <= len; i += 1) {
          await seed('analyses', id(i), resultK(130, 'approved', LAB, {
            ...(i > 0 ? {
              supersedes_id: id(i - 1), revision: i + 1, correction_reason: 'Правка значения',
              issued_ancestor_id: id(0),
            } : {}),
            ...(i < len ? {
              superseded_by_id: id(i + 1), superseded_at: Timestamp.now(), superseded_by: 'p4_lab',
            } : headOver),
          }));
        }
        const n = 9300 + tag;
        const ref = `${CTR}__${n}`;
        await seed('document_issues', ref, { ...issueDoc('p4_lab', n, id(0)), issued_at: Timestamp.now() });
        return () => dup('p4_lab', ref, 1, num(n), id(0));
      };
      const gone = { voided: true, void_reason: 'Пробирка другого пациента', voided_by: 'p4_head',
        voided_at: Timestamp.now() };
      // Три редакции после бланка, конец действует — дубликат «Заменён».
      await assertSucceeds((await seedChain(1, 3))());
      // Четыре — правило ряд до конца не прошло: дубликата нет.
      await assertFails((await seedChain(2, 4))());
      // Конец ряда погашен «не этого пациента» на третьем, втором, первом
      // шаге — отказ; на третьем же шаге ОБЫЧНОЕ гашение — дубликат есть.
      await assertFails((await seedChain(3, 3, { ...gone, void_kind: WP }))());
      await assertFails((await seedChain(4, 2, { ...gone, void_kind: WP }))());
      await assertFails((await seedChain(5, 1, { ...gone, void_kind: WP }))());
      await assertSucceeds((await seedChain(6, 3, gone))());
      // Конец ряда действует, но РОДИЛСЯ с ключом void_kind (прямым
      // запросом до запрета ключа при создании): категория без гашения —
      // не гашение, дубликат есть.
      await assertSucceeds((await seedChain(7, 1, { void_kind: WP }))());
    });

    it('ряд из одной, двух и трёх редакций с действующим или обычно погашенным концом: дубликаты №1, №2 и №3 записываются (и транзакцией, как клиент) — №2 и дальше у ряда из трёх делает ровно предел 10 обращений к документам', async () => {
      // Окончательная интеграция D3 (ревью правил). Два пробела, которые
      // прежние тесты не держали:
      // (1) Дубликат №2 и дальше бланка, за которым ТРИ редакции, делает
      //     ровно 10 обращений к документам — предел на одну запись; он
      //     действует и внутри транзакции клиента
      //     (LabDocumentsRepository.reprint): профиль (exists и get),
      //     клиника (exists и get), прежний дубликат (dupInOrder), выдача,
      //     результат бланка и три редакции ряда. Ещё одно чтение на этом
      //     пути (в проверке прав, в issuable, в ряду — например,
      //     reprintChain4) — и №2 получает отказ с сообщением о «1000
      //     выражений», а №1 по-прежнему проходит. Замер набивкой
      //     (measure_budget.mjs) обращений не считает и мерил только №1;
      //     весь набор писал только №1 — мутант «одно лишнее чтение»
      //     проходил все 927 тестов.
      // (2) Положительного случая ряда из ДВУХ редакций не было: мутант
      //     «второй шаг читает дальше всегда» отказывал каждому дубликату
      //     такого ряда и тоже проходил весь набор, а клиент (hops ≤ 3)
      //     обещал бы дубликат, который правила не пишут.
      // Ряд засевается в обход правил, как в тесте выше; свои id и номера.
      const seedRun = async (tag, len, headOver = {}) => {
        const id = (i) => `p4-chd-${tag}-${i}`;
        for (let i = 0; i <= len; i += 1) {
          await seed('analyses', id(i), resultK(130, 'approved', LAB, {
            ...(i > 0 ? {
              supersedes_id: id(i - 1), revision: i + 1, correction_reason: 'Правка значения',
              issued_ancestor_id: id(0),
            } : {}),
            ...(i < len ? {
              superseded_by_id: id(i + 1), superseded_at: Timestamp.now(), superseded_by: 'p4_lab',
            } : headOver),
          }));
        }
        const n = 9400 + tag;
        const ref = `${CTR}__${n}`;
        await seed('document_issues', ref, { ...issueDoc('p4_lab', n, id(0)), issued_at: Timestamp.now() });
        return { ref, n, a0: id(0) };
      };
      const gone = { voided: true, void_reason: 'Редакция заведена по ошибке', voided_by: 'p4_head',
        voided_at: Timestamp.now() };
      for (const [tag, len, headOver] of [
        [1, 1, {}], [2, 2, {}], [3, 3, {}], [4, 2, gone], [5, 3, gone],
      ]) {
        const { ref, n, a0 } = await seedRun(tag, len, headOver);
        for (const k of [1, 2, 3]) {
          await assertSucceeds(dup('p4_lab', ref, k, num(n), a0));
        }
      }
      // Как пишет клиент: транзакция читает выдачу и профиль и записывает
      // дубликат. Чтения транзакции в предел правил не входят, предел
      // записи — тот же: №2 ряда из трёх проходит.
      const { ref, n, a0 } = await seedRun(6, 3);
      await assertSucceeds(dup('p4_lab', ref, 1, num(n), a0));
      const db = ctx('p4_lab');
      await assertSucceeds(runTransaction(db, async (tx) => {
        await tx.get(doc(db, 'document_issues', ref));
        await tx.get(doc(db, 'staff', 'p4_lab'));
        tx.set(doc(db, 'document_issues', `${ref}__dup2`), {
          clinic_id: LAB, number: num(n), kind: 'reprint', ref_issue_id: ref, analysis_id: a0,
          patient_id: 'p4-pat', format: 'pdf', layout_version: 1, issued_by: 'p4_lab',
          issued_by_name: NAME.p4_lab, issued_at: sv(),
        });
      }));
    });

    it('гашение «не этого пациента» не несёт ничего, кроме пяти ключей; погасил — вошедший, когда — сервер', async () => {
      const n = (await seqOf(CTR)) + 1;
      await assertSucceeds(issue('p4_lab', 'p4-a-124', n));
      // Под видом гашения выданного — сменить пациента, значения, статус,
      // назначение или дописать подпись правки — отказ.
      for (const over of [
        { patient_id: 'p4-pat-x' }, { results: [{ code: 'PT', value: 99 }] },
        { updated_by: 'p4_head', updated_at: sv() }, { status: 'verified' },
        { order_id: 'p4-o-125' }, { issued_ancestor_id: 'p4-a-125' },
      ]) {
        await assertFails(voidWp('p4_head', 'p4-a-124', over));
      }
      // Половина гашения: без времени, без автора — отказ.
      await assertFails(up('p4_head', 'p4-a-124', {
        voided: true, void_reason: 'Пробирка другого пациента', voided_by: 'p4_head', void_kind: WP,
      }));
      await assertFails(up('p4_head', 'p4-a-124', {
        voided: true, void_reason: 'Пробирка другого пациента', voided_at: sv(), void_kind: WP,
      }));
      // Чужим именем и задним числом — отказ (раньше проходило: voided_by и
      // voided_at писались любыми).
      await assertFails(voidWp('p4_head', 'p4-a-124', { voided_by: 'p4_lab' }));
      await assertFails(voidWp('p4_head', 'p4-a-124', { voided_at: PAST() }));
      assert.equal((await readDoc('analyses', 'p4-a-124')).voided, false);
      // То же у обычного гашения не выданного утверждённого (та же ветка).
      await assertFails(voidAs('p4_head', 'p4-a-125', { voided_by: 'p4_head2' }));
      await assertFails(voidAs('p4_head', 'p4-a-125', { voided_at: PAST() }));
      await assertFails(voidAs('p4_head', 'p4-a-125', { patient_id: 'p4-pat-x' }));
      // Зеркала: ровно пять ключей, подпись вошедшего, время сервера.
      await assertSucceeds(voidAs('p4_head', 'p4-a-125'));
      await assertSucceeds(voidWp('p4_head', 'p4-a-124'));
      const a = await readDoc('analyses', 'p4-a-124');
      assert.equal(a.patient_id, 'p4-pat');
      assert.equal(a.voided_by, 'p4_head');
      assert.equal(a.void_kind, WP);
    });

    it('клиника, у которой «Лабораторный процесс» снят: выданный не гасится и как «не этого пациента»; модуль вернули — гасится', async () => {
      const NL = 'p4-nolab';
      const clinic = (modules) => ({ name: 'Клиника без процесса', active: true, modules_v: 2, modules });
      await seed('clinics', NL, clinic(NON_LAB_MODULE_KEYS));
      await seed('staff', 'p4_headNolab', head(NL, { full_name: 'Заведующий НЛ' }));
      await seed('orders', 'p4-o-127', orderK(127, NL, { analysis_type_id: 'p4-at' }));
      await seed('analyses', 'p4-a-127', resultK(127, 'approved', NL, { analysis_type_id: 'p4-at' }));
      await seed('lab_issue_markers', 'p4-a-127', {
        clinic_id: NL, analysis_id: 'p4-a-127', issue_id: `${NL}__docs-${Y}__1`,
        number: num(1), created_at: Timestamp.now(), created_by: 'p4_lab',
      });
      await assertFails(voidWp('p4_headNolab', 'p4-a-127'));
      assert.equal((await readDoc('analyses', 'p4-a-127')).voided, false);
      // Зеркало — тот же документ клиники с модулем.
      await seed('clinics', NL, clinic(ALL_MODULE_KEYS));
      await assertSucceeds(voidWp('p4_headNolab', 'p4-a-127'));
    });

    it('результат, рождённый с посторонним ключом void_kind: обычное гашение — только со снятием ключа тем же переходом (так гасит клиент); с категорией — нет', async () => {
      // p4-a-126 рождён с void_kind: 'x' (прямым запросом до запрета ключа
      // при создании — блок «D3, вопрос 3» ниже; такие записи остаются, и
      // клиент гасит их так же, strayVoidKind). Гашение четырьмя ключами
      // (сборка до ревью D3) — отказ: категория в итоговом документе не
      // 'wrong_patient'. С категорией — отказ: ключ был до гашения.
      await assertFails(voidAs('p4_head', 'p4-a-126'));
      await assertFails(voidWp('p4_head', 'p4-a-126'));
      // Снять ключ — тем же переходом, держателем analyses.approve.
      await assertFails(voidAs('p4_lab', 'p4-a-126', { void_kind: deleteField() }));
      await assertSucceeds(voidAs('p4_head', 'p4-a-126', { void_kind: deleteField() }));
      const a = await readDoc('analyses', 'p4-a-126');
      assert.equal(a.voided, true);
      assert.equal('void_kind' in a, false);
    });
  });

  // D3, вопрос 3 (решено 05.12.2026, PHASE4A.md §11): результат лаборатории
  // не РОЖДАЕТСЯ с ключом void_kind. Раньше ветка создания (labResultBornOk)
  // его не запрещала: ключ, записанный прямым запросом держателя
  // analyses.write, сам ничего не открывал (категорию правила принимают
  // только от гашения, labVoidingOk), но запись с ним нельзя было погасить
  // как «не этого пациента», а обычное гашение проходило только со снятием
  // ключа тем же переходом (strayVoidKind на клиенте). Теперь ключ стоит в
  // списке запрещённых при создании рядом с ключами гашения. Записи,
  // рождённые с ключом ДО запрета (p4-a-107, p4-a-126 — засеяны в обход
  // правил), гасятся как прежде — тесты выше. Каждый отказ — рядом с тем же
  // документом без ключа, который проходит. Назначения 140–147 — только
  // этого блока.
  describe('D3, вопрос 3: результат лаборатории не рождается с void_kind', () => {
    // Любое значение ключа: категория, посторонняя строка, null — ключ
    // запрещён сам по себе, а не значение.
    const KINDS = ['wrong_patient', 'x', null];

    it('новый результат — черновиком и «готово», лаборант и заведующий: с void_kind — отказ; тот же документ без ключа — проходит', async () => {
      for (const [k, uid, done] of [
        [140, 'p4_lab', false], [141, 'p4_lab', true],
        [142, 'p4_head', false], [143, 'p4_head', true],
      ]) {
        const oid = `p4-o-${k}`;
        await seed('orders', oid, freeOrder(k));
        const id = `p4-vk-${k}`;
        const data = strip(fresh(uid, oid, k, done ? performed(uid) : {}));
        const lock = { status: done ? 'resulted' : 'in_progress', result_id: id };
        for (const v of KINDS) {
          await assertFails(createOn(uid, oid, id, { ...data, void_kind: v }, lock));
        }
        assert.equal(await readDoc('analyses', id), null);
        assert.equal((await readDoc('orders', oid)).result_id, null);
        // Зеркало: тот же пакет без ключа.
        await assertSucceeds(createOn(uid, oid, id, data, lock));
        assert.equal((await readDoc('analyses', id)).status, done ? 'done' : 'draft');
      }
    });

    it('редакция утверждённого — черновиком и «готово», лаборант и заведующий: с void_kind — отказ; та же редакция без ключа — проходит', async () => {
      for (const [k, uid, done] of [
        [144, 'p4_lab', false], [145, 'p4_lab', true],
        [146, 'p4_head', false], [147, 'p4_head', true],
      ]) {
        await seed('orders', `p4-o-${k}`, orderK(k));
        await seed('analyses', `p4-a-${k}`, resultK(k));
        const data = rev(uid, k, done ? performed(uid) : {});
        for (const v of KINDS) {
          await assertFails(revise(uid, k, { data: { ...data, void_kind: v } }));
        }
        assert.equal(await readDoc('analyses', `p4-r-${k}`), null);
        assert.equal((await readDoc('analyses', `p4-a-${k}`)).superseded_by_id, undefined);
        // Зеркало: тот же пакет редакции без ключа.
        await assertSucceeds(revise(uid, k, { data }));
        assert.equal((await readDoc('analyses', `p4-a-${k}`)).superseded_by_id, `p4-r-${k}`);
      }
    });

    it('ограничение: прежняя ветка создания «Цадмир» не тронута — запись прежней формы с ключом создаётся, как раньше', async () => {
      // Закрепляет НАСТОЯЩЕЕ поведение, а не желаемое: ветка создания
      // прежней формы («Цадмир (основная)», без «Лабораторного процесса»)
      // оставлена байт в байт — живую клинику не трогаем. Ключ у записи без
      // статуса ничего не решает: гашение «Цадмир» идёт прежней веткой без
      // категории (тест «Цадмир» блока D3), а клиент категорию у такой
      // записи не читает (AnalysisRecord.wrongPatientVoid). То же —
      // «ограничение» прежней правки в блоке D3.
      const live = (id, over = {}) => setDoc(doc(ctx('p4_labLive'), 'analyses', id), {
        clinic_id: LIVE, patient_id: 'p4-pat', full_name: 'Асанова А.', birth_year: 1984,
        analysis_type: 'АЛТ', result: '40', date: T, created_by: 'p4_labLive',
        created_at: sv(), ...over,
      });
      await assertSucceeds(live('p4-vk-live-1', { void_kind: 'wrong_patient' }));
      await assertSucceeds(live('p4-vk-live-2'));
    });
  });
});

// ── Фаза 4б «Ибн Сина»: кассовая половина «Второго круга» ─────────────────
//
// Контракты K1 (возврат строк посещения и отмена их назначений), K2
// (частичная оплата посещения: платёж + счёт на остаток одним пакетом), K5
// (скидка и смешанная оплата в окне Регистратуры — правила их уже
// принимают). Каждая проверка — с обеих сторон: «запрещено» отличается от
// разрешённого ровно проверяемым условием, и зеркальный assertSucceeds стоит
// рядом. Замеры запаса — docs/ibn_sina/budget.md, «Фаза 4б».
describe('Фаза 4б «Ибн Сина»: возврат строк, частичная оплата, смешанная оплата', () => {
  const LAB = 'p4b-lab'; // строки, «Лабораторный процесс», «Долги»; касса открыта
  const LIVE = 'p4b-live'; // как «Цадмир»: без строк, без лаборатории, без «Долгов»
  const LIVED = 'p4b-live-debts'; // без строк, но с «Долгами»
  const LABND = 'p4b-lab-nodebts'; // строки и лаборатория без «Долгов»
  const OTHER = 'p4b-other'; // другая клиника со строками и «Долгами»
  const sv = serverTimestamp;
  const regOf = (c) => `${c}__main`;
  const shiftOf = (c) => `${c}-sh`;
  const inShiftOf = (c) => ({ register_id: regOf(c), shift_id: shiftOf(c) });
  const LIVE_MODS = ALL_MODULE_KEYS.filter(
    (m) => !['lab_reception', 'lab_workflow', 'debts'].includes(m),
  );
  const P4B_STAFF = {
    p4b_cashL: catalogStaff(LAB, 'Кассир'),
    p4b_recL: catalogStaff(LAB, 'Ресепшен'),
    p4b_dirL: catalogStaff(LAB, 'Директор'),
    p4b_labL: catalogStaff(LAB, 'Лаборант'),
    p4b_nurseL: catalogStaff(LAB, 'Медсестра'),
    p4b_cashZ: catalogStaff(LIVE, 'Кассир'),
    p4b_recZ: catalogStaff(LIVE, 'Ресепшен'),
    p4b_cashD: catalogStaff(LIVED, 'Кассир'),
    p4b_cashO: catalogStaff(OTHER, 'Кассир'),
    p4b_platND: {
      ...catalogStaff(LABND, 'Супер-админ'), role: 'Владелец платформы',
      is_platform_admin: true,
    },
  };

  // Посещение из трёх строк (у «Ревмотестов» количество 2): 350 + 200 + 1800.
  const LINES = [
    { service_id: 'svc-oak', name: 'ОАК', price: 350, qty: 1, analysis_type_ids: ['at-oak'] },
    { service_id: 'svc-glu', name: 'Глюкоза крови', price: 200, qty: 1, analysis_type_ids: ['at-glu'] },
    {
      service_id: 'svc-rheu', name: 'Ревмотесты', price: 900, qty: 2,
      analysis_type_ids: ['at-crp', 'at-rf'],
    },
  ];
  const TOTAL = 2350;
  const PAY_LINES = LINES.map((it) => ({
    service: it.name, price: it.price, qty: it.qty, service_id: it.service_id,
  }));
  const lineItem = (i) => ({
    line_index: i, service_id: LINES[i].service_id, name: LINES[i].name,
    qty: LINES[i].qty, amount: LINES[i].price * LINES[i].qty,
  });
  const REASON = 'Анализ не нужен';
  const CANCEL = `Возврат оплаты: ${REASON}`;

  const batch = (uid, writes) => {
    const db = ctx(uid);
    const b = writeBatch(db);
    for (const [op, coll, id, data] of writes) {
      const r = doc(db, coll, id);
      if (op === 'set') b.set(r, data); else b.update(r, data);
    }
    return b.commit();
  };
  const seedDocs = async (docs) => {
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      for (const [path, data] of Object.entries(docs)) {
        const [coll, id] = path.split('/');
        await setDoc(doc(cx.firestore(), coll, id), data);
      }
    });
  };
  const readDoc = async (coll, id) => {
    let d = null;
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      d = (await getDoc(doc(cx.firestore(), coll, id))).data() ?? null;
    });
    return d;
  };

  // ── Фикстуры ────────────────────────────────────────────────────────────
  const patientOf = (k) => `p4b-pat-${k}`;
  const linesVisit = (c, k, over = {}) => ({
    clinic_id: c, mrn: 'P4B', patient_id: patientOf(k), patient_name: 'Асанова А.',
    items: LINES, service_name: 'ОАК, Глюкоза крови +1', service_price: TOTAL,
    status: 'awaiting_payment', queue_number: 1, day: dayKey(), created_by: 'x',
    created_at: Timestamp.now(), ...over,
  });
  // Прежний приём с одной услугой («Цадмир»).
  const oldVisit = (c, k, over = {}) => ({
    clinic_id: c, mrn: 'P4B', patient_id: patientOf(k), patient_name: 'Бакиров Б.',
    service_id: 'svc-fib', service_name: 'Фиброскан', service_price: 2500,
    status: 'awaiting_payment', queue_number: 2, day: dayKey(), created_by: 'x',
    created_at: Timestamp.now(), ...over,
  });
  const order = (c, k, vid, line, status = 'ordered', over = {}) => ({
    clinic_id: c, status, patient_id: patientOf(k), patient_name: 'Асанова А.',
    visit_id: vid, analysis_type_id: LINES[line].analysis_type_ids[0],
    analysis_type_name: LINES[line].name, service_id: LINES[line].service_id,
    kind: 'analysis', day: dayKey(), created_by: 'x', created_at: Timestamp.now(),
    ...(status === 'ordered' ? {} : {
      study_no: 5, study_year: new Date().getUTCFullYear(),
      collected_at: Timestamp.now(), collected_by: 'x', collected_by_name: 'Лаборант',
    }),
    ...over,
  });
  // Оплаченное посещение из трёх строк (смешанный чек: 1350 наличными, 1000
  // картой) и назначения: ОАК и Глюкоза «назначено», вторая Глюкоза —
  // материал уже взят, два вида «Ревмотестов» — «назначено».
  const seedPaidLines = async (c, k) => {
    const vid = `p4b-v-${k}`;
    const pid = `p4b-pay-${k}`;
    const o = (s) => `p4b-o-${k}-${s}`;
    await seedDocs({
      [`visits/${vid}`]: linesVisit(c, k, { status: 'paid', payment_id: pid }),
      [`payments/${pid}`]: {
        clinic_id: c, patient_id: patientOf(k), patient_name: 'Асанова А.', mrn: 'P4B',
        visit_id: vid, items: PAY_LINES, total: TOTAL, method: 'mixed',
        splits: { cash: 1350, card: 1000 }, cash_amount: 1350, card_amount: 1000,
        transfer_amount: 0, status: 'paid', day: dayKey(), created_by: 'x',
        created_at: Timestamp.now(), ...inShiftOf(c),
      },
      [`orders/${o('oak')}`]: order(c, k, vid, 0),
      [`orders/${o('glu')}`]: order(c, k, vid, 1),
      [`orders/${o('glu-col')}`]: order(c, k, vid, 1, 'collected'),
      [`orders/${o('crp')}`]: order(c, k, vid, 2),
      [`orders/${o('rf')}`]: order(c, k, vid, 2, 'ordered', {
        analysis_type_id: 'at-rf',
      }),
    });
    return { vid, pid, o };
  };
  // Оплаченный прежний приём «Цадмир» (платёж наличными).
  const seedPaidOld = async (c, k) => {
    const vid = `p4b-v-${k}`;
    const pid = `p4b-pay-${k}`;
    await seedDocs({
      [`visits/${vid}`]: oldVisit(c, k, { status: 'paid', payment_id: pid }),
      [`payments/${pid}`]: {
        clinic_id: c, patient_id: patientOf(k), patient_name: 'Бакиров Б.', mrn: 'P4B',
        visit_id: vid, items: [{ service: 'Фиброскан', price: 2500, qty: 1 }],
        total: 2500, method: 'cash', cash_amount: 2500, card_amount: 0,
        transfer_amount: 0, status: 'paid', day: dayKey(), created_by: 'x',
        created_at: Timestamp.now(), ...inShiftOf(c),
      },
    });
    return { vid, pid };
  };
  // Пакет возврата: документ (со строками или без), правка платежа и отмены
  // назначений [id назначения, номер строки в items возврата].
  const refundWrites = (uid, c, pid, rid, {
    amount, parts, items, full = false, cancels = [], over = {},
    cancelOver = {}, paymentBefore = { cash: 0, card: 0, transfer: 0, amount: 0 },
  }) => {
    const p = { cash: 0, card: 0, transfer: 0, ...parts };
    return [
      ['set', 'payment_refunds', rid, {
        clinic_id: c, payment_id: pid, amount, cash_amount: p.cash,
        card_amount: p.card, transfer_amount: p.transfer,
        ...(items === undefined ? {} : { items }),
        reason: REASON, refund_day: dayKey(), created_by: uid, created_at: sv(),
        ...inShiftOf(c), ...over,
      }],
      ['update', 'payments', pid, {
        refunded_amount: paymentBefore.amount + amount, last_refund_id: rid,
        refunded_cash: paymentBefore.cash + p.cash,
        refunded_card: paymentBefore.card + p.card,
        refunded_transfer: paymentBefore.transfer + p.transfer,
        refunded_by: uid, refunded_at: sv(), updated_by: uid, updated_at: sv(),
        ...(full ? { status: 'refunded', refund_day: dayKey() } : {}),
      }],
      ...cancels.map(([oid, line]) => ['update', 'orders', oid, {
        status: 'cancelled', cancel_reason: CANCEL, cancel_refund_id: rid,
        cancel_refund_line: line, updated_by: uid, updated_at: sv(), ...cancelOver,
      }]),
    ];
  };
  const cancelPatch = (uid, rid, line, over = {}) => ({
    status: 'cancelled', cancel_reason: CANCEL, cancel_refund_id: rid,
    cancel_refund_line: line, updated_by: uid, updated_at: sv(), ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (cx) => {
      const db = cx.firestore();
      for (const [uid, data] of Object.entries(P4B_STAFF)) {
        await setDoc(doc(db, 'staff', uid), data);
      }
      const clinics = {
        [LAB]: ALL_MODULE_KEYS,
        [LIVE]: LIVE_MODS,
        [LIVED]: [...LIVE_MODS, 'debts'],
        [LABND]: ALL_MODULE_KEYS.filter((m) => m !== 'debts'),
        [OTHER]: ALL_MODULE_KEYS,
      };
      for (const [c, modules] of Object.entries(clinics)) {
        await setDoc(doc(db, 'clinics', c), {
          name: `Клиника ${c}`, active: true, modules_v: 2, modules,
        });
        await setDoc(doc(db, 'cash_shifts', shiftOf(c)), {
          clinic_id: c, register_id: regOf(c), day: dayKey(), opening_amount: 0,
          status: 'open', opened_by: 'x',
        });
        await setDoc(doc(db, 'cash_registers', regOf(c)), {
          clinic_id: c, name: 'Основная касса', open_shift_id: shiftOf(c),
          last_counted: null, last_closed_shift_id: null,
        });
      }
    });
  });

  describe('K1: возврат строк посещения и отмена их назначений', () => {
    it('кассир (без orders.write) возвращает «Глюкозу» и тем же пакетом отменяет её назначение «назначено»', async () => {
      const f = await seedPaidLines(LAB, 'k1a');
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1a', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
        cancels: [[f.o('glu'), 0]],
      })));
      const o = await readDoc('orders', f.o('glu'));
      assert.equal(o.status, 'cancelled');
      assert.equal(o.cancel_reason, CANCEL);
      const r = await readDoc('payment_refunds', 'p4b-rf-k1a');
      assert.deepEqual(r.items, [lineItem(1)]);
    });

    it('директор (payments.refund без orders.write) возвращает «Ревмотесты» и отменяет оба их назначения', async () => {
      const f = await seedPaidLines(LAB, 'k1b');
      await assertSucceeds(batch('p4b_dirL', refundWrites('p4b_dirL', LAB, f.pid, 'p4b-rf-k1b', {
        amount: 1800, parts: { cash: 800, card: 1000 }, items: [lineItem(2)],
        cancels: [[f.o('crp'), 0], [f.o('rf'), 0]],
      })));
    });

    it('«Цадмир»: возврат платежа целиком без строк — как раньше; со строками в клинике без модуля строк — отказ', async () => {
      const z = await seedPaidOld(LIVE, 'k1z');
      await assertFails(batch('p4b_cashZ', refundWrites('p4b_cashZ', LIVE, z.pid, 'p4b-rf-k1z1', {
        amount: 2500, parts: { cash: 2500 }, full: true,
        items: [{ line_index: 0, service_id: 'svc-fib', name: 'Фиброскан', qty: 1, amount: 2500 }],
      })));
      await assertSucceeds(batch('p4b_cashZ', refundWrites('p4b_cashZ', LIVE, z.pid, 'p4b-rf-k1z2', {
        amount: 2500, parts: { cash: 2500 }, full: true,
      })));
      const p = await readDoc('payments', z.pid);
      assert.equal(p.status, 'refunded');
      // Частичный возврат без строк — тоже как раньше, и в «Ибн Сина».
      const f = await seedPaidLines(LAB, 'k1z3');
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1z3', {
        amount: 500, parts: { card: 500 },
      })));
    });

    it('строки возврата: не список, пустой список, 41 строка — отказ; 40 — проходит', async () => {
      const f = await seedPaidLines(LAB, 'k1c');
      const tryItems = (rid, items) => batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, rid, {
        amount: 100, parts: { cash: 100 }, items,
      }));
      await assertFails(tryItems('p4b-rf-k1c1', 'Глюкоза'));
      await assertFails(tryItems('p4b-rf-k1c2', { 0: lineItem(1) }));
      await assertFails(tryItems('p4b-rf-k1c3', []));
      await assertFails(tryItems('p4b-rf-k1c4', Array(41).fill(lineItem(1))));
      await assertSucceeds(tryItems('p4b-rf-k1c5', Array(40).fill(lineItem(1))));
    });

    it('строки не обходят прежнюю границу: возврат больше оплаченного способом — отказ и со строками', async () => {
      const f = await seedPaidLines(LAB, 'k1d');
      // Карта принесла 1000 — вернуть картой 1350 нельзя.
      await assertFails(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1d1', {
        amount: 1350, parts: { card: 1350 }, items: [lineItem(0), lineItem(2)],
      })));
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1d2', {
        amount: 1350, parts: { cash: 350, card: 1000 }, items: [lineItem(0), lineItem(2)],
      })));
    });

    it('назначение ДРУГОЙ строки возвратом «Глюкозы» не отменить; номер строки вне списка — отказ', async () => {
      const f = await seedPaidLines(LAB, 'k1e');
      const withCancel = (rid, cancels) => batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, rid, {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)], cancels,
      }));
      await assertFails(withCancel('p4b-rf-k1e1', [[f.o('oak'), 0]]));
      await assertFails(withCancel('p4b-rf-k1e2', [[f.o('glu'), 1]]));
      await assertFails(withCancel('p4b-rf-k1e3', [[f.o('glu'), -1]]));
      await assertSucceeds(withCancel('p4b-rf-k1e4', [[f.o('glu'), 0]]));
    });

    it('материал уже взят — назначение возвратом не отменяется (говорится лаборатории словами); «назначено» — отменяется', async () => {
      const f = await seedPaidLines(LAB, 'k1f');
      await assertFails(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1f1', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
        cancels: [[f.o('glu-col'), 0]],
      })));
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1f2', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
        cancels: [[f.o('glu'), 0]],
      })));
    });

    it('причина отмены — «Возврат оплаты: <причина возврата>»: другая — отказ', async () => {
      const f = await seedPaidLines(LAB, 'k1g');
      const withReason = (rid, reason) => batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, rid, {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
        cancels: [[f.o('glu'), 0]], cancelOver: { cancel_reason: reason },
      }));
      await assertFails(withReason('p4b-rf-k1g1', 'Возврат оплаты: передумал'));
      await assertFails(withReason('p4b-rf-k1g2', REASON));
      await assertSucceeds(withReason('p4b-rf-k1g3', CANCEL));
    });

    it('возврат по ЧУЖОМУ приёму не отменяет назначения этого приёма; возврат без строк — тоже', async () => {
      const f = await seedPaidLines(LAB, 'k1h');
      const g = await seedPaidLines(LAB, 'k1h2');
      // Строка той же услуги, но возврат — по платежу другого посещения.
      await assertFails(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, g.pid, 'p4b-rf-k1h1', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
        cancels: [[f.o('glu'), 0]],
      })));
      // Возврат без строк назначений не отменяет.
      await assertFails(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1h2', {
        amount: 200, parts: { cash: 200 }, cancels: [[f.o('glu'), 0]],
      })));
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1h3', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
        cancels: [[f.o('glu'), 0]],
      })));
    });

    it('отмена следующей записью после возврата: кассир — да; без payments.refund (медсестра) — отказ; правка сверх отмены — отказ', async () => {
      const f = await seedPaidLines(LAB, 'k1i');
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1i', {
        amount: 1800, parts: { cash: 1350, card: 450 }, items: [lineItem(2)],
      })));
      await assertFails(updateDoc(doc(ctx('p4b_nurseL'), 'orders', f.o('crp')),
        cancelPatch('p4b_nurseL', 'p4b-rf-k1i', 0)));
      // Сверх отмены — другой пациент в том же пакете правки.
      await assertFails(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('crp')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1i', 0, { patient_name: 'Другой' })));
      // Подпись — вошедший.
      await assertFails(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('crp')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1i', 0, { updated_by: 'p4b_dirL' })));
      await assertSucceeds(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('crp')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1i', 0)));
      // Лаборант отменяет своей веткой (orders.write), как раньше.
      await assertSucceeds(updateDoc(doc(ctx('p4b_labL'), 'orders', f.o('rf')), {
        status: 'cancelled', cancel_reason: 'Пациент ушёл', clinic_id: LAB,
        updated_by: 'p4b_labL', updated_at: sv(),
      }));
    });

    it('кассир другой клиники не отменяет назначение этой клиники и её возвратом', async () => {
      const f = await seedPaidLines(LAB, 'k1j');
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1j', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
      })));
      await assertFails(updateDoc(doc(ctx('p4b_cashO'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashO', 'p4b-rf-k1j', 0)));
      await assertSucceeds(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1j', 0)));
    });

    // Интеграция фазы 4б: условие «возврат — этой клиники» в
    // refundCancelsLine. Проверка поломкой (без этого условия) показала, что
    // ни один тест его не держал: возврат ЧУЖОЙ клиники, указывающий на
    // платёж этого посещения (документ возврата другой клиники с чужими
    // строками), отменял назначение этой клиники.
    it('возврат ДРУГОЙ клиники (даже по платежу этого посещения) назначение не отменяет; свой — отменяет', async () => {
      const f = await seedPaidLines(LAB, 'k1x');
      const refundDoc = (c) => ({
        clinic_id: c, payment_id: f.pid, amount: 200, cash_amount: 200,
        card_amount: 0, transfer_amount: 0, items: [lineItem(1)], reason: REASON,
        refund_day: dayKey(), created_by: 'x', created_at: Timestamp.now(),
        ...inShiftOf(c),
      });
      await seedDocs({
        'payment_refunds/p4b-rf-k1x-other': refundDoc(OTHER),
        'payment_refunds/p4b-rf-k1x-own': refundDoc(LAB),
      });
      await assertFails(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1x-other', 0)));
      await assertSucceeds(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1x-own', 0)));
    });

    // Интеграция фазы 4б: момент отмены — серверное время. Без проверки
    // (проверка поломкой: все тесты блока оставались зелёными) отмену
    // назначения датировали бы задним числом — по ней судят, когда
    // лаборатория узнала, что анализ не нужен.
    it('время отмены возвратом — только серверное: своё время — отказ', async () => {
      const f = await seedPaidLines(LAB, 'k1t');
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1t', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
      })));
      await assertFails(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1t', 0, {
          updated_at: Timestamp.fromDate(new Date(Date.now() - 864e5)),
        })));
      await assertSucceeds(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1t', 0)));
    });

    // Ревью фазы 4б: «новый статус — cancelled» на ветке отмены возвратом
    // не держал ни один тест — без этого условия все 891 тест правил
    // оставались зелёными (мутант S01). А без него кассир без orders.write
    // ключами отмены переводил назначение «назначено» сразу в «взято» или
    // «готово» — мимо номера исследования, проверки оплаты и результата.
    // Прежний отказ X07 («материал уже взят») держит СТАРЫЙ статус, не новый.
    it('ветка отмены возвратом ставит только «отменено»: «взято», «в работе», «готово» ключами отмены — отказ', async () => {
      const f = await seedPaidLines(LAB, 'k1s');
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1s', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
      })));
      for (const status of ['collected', 'in_progress', 'resulted']) {
        await assertFails(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
          cancelPatch('p4b_cashL', 'p4b-rf-k1s', 0, { status })));
      }
      await assertSucceeds(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1s', 0)));
    });

    // Ревью фазы 4б: «у назначения есть приём» (vid != '') не держал ни один
    // тест (мутант S03 выживал всем набором). Назначение без приёма законно
    // (labOrderBornOk пускает visit_id == null), возврат со строками — тоже
    // на любой платёж, в том числе продажу «Кассы» без приёма. Без условия
    // сверка «платёж возврата — платёж этого приёма» становилась '' == '', и
    // возвратом 1 сома любой продажи с услугой S отменялись ВСЕ назначения
    // S без приёма в клинике — в том числе чужих пациентов.
    it('назначение БЕЗ приёма возвратом платежа без приёма не отменить; назначение возвращённого посещения — отменяется', async () => {
      const f = await seedPaidLines(LAB, 'k1n');
      const loose = order(LAB, 'k1n-free', 'x', 1);
      delete loose.visit_id;
      const refundDoc = (pid) => ({
        clinic_id: LAB, payment_id: pid, amount: 200, cash_amount: 200,
        card_amount: 0, transfer_amount: 0, items: [lineItem(1)], reason: REASON,
        refund_day: dayKey(), created_by: 'x', created_at: Timestamp.now(),
        ...inShiftOf(LAB),
      });
      await seedDocs({
        'orders/p4b-o-k1n-free': loose,
        'payments/p4b-pay-k1n-free': {
          clinic_id: LAB, patient_name: 'Продажа без приёма', mrn: '',
          items: [{ service: 'Глюкоза крови', price: 200, qty: 1, service_id: 'svc-glu' }],
          total: 200, method: 'cash', cash_amount: 200, card_amount: 0,
          transfer_amount: 0, status: 'paid', refunded_amount: 200,
          day: dayKey(), created_by: 'x', created_at: Timestamp.now(), ...inShiftOf(LAB),
        },
        'payment_refunds/p4b-rf-k1n-free': refundDoc('p4b-pay-k1n-free'),
        'payment_refunds/p4b-rf-k1n-own': refundDoc(f.pid),
      });
      await assertFails(updateDoc(doc(ctx('p4b_cashL'), 'orders', 'p4b-o-k1n-free'),
        cancelPatch('p4b_cashL', 'p4b-rf-k1n-free', 0)));
      await assertSucceeds(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1n-own', 0)));
    });

    // Ревью фазы 4б: модуль «Лабораторный процесс» на ветке отмены
    // возвратом держала только временная проба проверяющего («vRprobe D»),
    // в набор она не попала (мутант S02 выживал всем набором). Владелец
    // включает lab_reception и lab_workflow по отдельности: со строками, но
    // без «Лабораторного процесса» назначения рождаются прежней веткой, и
    // кассир без orders.write отменять их не должен.
    it('клиника со строками, но без «Лабораторного процесса»: отмена назначения возвратом — отказ; в «Ибн Сина» — проходит', async () => {
      const NW = 'p4b-lab-noworkflow';
      await seedDocs({
        [`clinics/${NW}`]: {
          name: `Клиника ${NW}`, active: true, modules_v: 2,
          modules: ALL_MODULE_KEYS.filter((m) => m !== 'lab_workflow'),
        },
        [`cash_shifts/${shiftOf(NW)}`]: {
          clinic_id: NW, register_id: regOf(NW), day: dayKey(), opening_amount: 0,
          status: 'open', opened_by: 'x',
        },
        [`cash_registers/${regOf(NW)}`]: {
          clinic_id: NW, name: 'Основная касса', open_shift_id: shiftOf(NW),
          last_counted: null, last_closed_shift_id: null,
        },
        'staff/p4b_cashNW': catalogStaff(NW, 'Кассир'),
      });
      const n = await seedPaidLines(NW, 'k1w');
      await assertSucceeds(batch('p4b_cashNW', refundWrites('p4b_cashNW', NW, n.pid, 'p4b-rf-k1w', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
      })));
      await assertFails(updateDoc(doc(ctx('p4b_cashNW'), 'orders', n.o('glu')),
        cancelPatch('p4b_cashNW', 'p4b-rf-k1w', 0)));
      // Зеркало: то же в клинике с «Лабораторным процессом».
      const f = await seedPaidLines(LAB, 'k1w2');
      await assertSucceeds(batch('p4b_cashL', refundWrites('p4b_cashL', LAB, f.pid, 'p4b-rf-k1w2', {
        amount: 200, parts: { cash: 200 }, items: [lineItem(1)],
      })));
      await assertSucceeds(updateDoc(doc(ctx('p4b_cashL'), 'orders', f.o('glu')),
        cancelPatch('p4b_cashL', 'p4b-rf-k1w2', 0)));
    });
  });

  describe('K2: частичная оплата посещения — платёж + счёт на остаток одним пакетом', () => {
    // Карта пациента клиники c — документ patients, как его пишет
    // PatientsRepository (clinic_id сессии).
    const card = (c) => ({
      clinic_id: c, full_name: 'Асанова А.', mrn: 'P4B', created_by: 'x',
      created_at: Timestamp.now(),
    });
    // Посещение «ждёт оплаты» и пакет: платёж pay + счёт inv на остаток +
    // приём → paid с payment_id и invoice_id. Карта пациента посещения —
    // настоящий документ ЭТОЙ клиники: остаток правила записывают только на
    // неё (partialCovers, перепроверка фазы 4б).
    const seedAwaiting = async (c, k, old = false) => {
      const vid = `p4b-v-${k}`;
      await seedDocs({
        [`visits/${vid}`]: old ? oldVisit(c, k) : linesVisit(c, k),
        [`patients/${patientOf(k)}`]: card(c),
      });
      return vid;
    };
    // invOmit — ключи, которых у счёта нет вовсе (не null, а нет ключа).
    const partial = (uid, c, k, vid, {
      pay = 1000, inv = 1350, invoice = true, invId = `p4b-inv-${k}`, invOver = {},
      invOmit = [], payOver = {}, visitPatch = {},
    } = {}) => {
      const pid = `p4b-pay-${k}`;
      const writes = [
        ['set', 'payments', pid, {
          clinic_id: c, patient_id: patientOf(k), patient_name: 'Асанова А.', mrn: 'P4B',
          visit_id: vid, items: PAY_LINES, total: pay, method: 'cash', cash_amount: pay,
          card_amount: 0, transfer_amount: 0, status: 'paid', day: dayKey(),
          created_by: uid, created_at: sv(), ...inShiftOf(c), ...payOver,
        }],
      ];
      if (invoice) {
        const invDoc = {
          clinic_id: c, patient_id: patientOf(k), patient_name: 'Асанова А.', mrn: 'P4B',
          visit_id: vid, items: [{ service: 'Остаток за посещение', price: inv, qty: 1 }],
          total: inv, gross_total: inv, status: 'open', day: dayKey(), paid_amount: 0,
          created_by: uid, created_at: sv(), ...inShiftOf(c), ...invOver,
        };
        for (const key of invOmit) delete invDoc[key];
        writes.push(['set', 'invoices', invId, invDoc]);
      }
      writes.push(['update', 'visits', vid, {
        status: 'paid', payment_id: pid, invoice_id: invId, ...visitPatch,
      }]);
      return batch(uid, writes);
    };

    it('«Ибн Сина»: кассир берёт 1000 из 2350, остаток 1350 — счёт тем же пакетом; потом счёт гасится обычным путём', async () => {
      const vid = await seedAwaiting(LAB, 'k2a');
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2a', vid));
      const v = await readDoc('visits', vid);
      assert.equal(v.status, 'paid');
      assert.equal(v.invoice_id, 'p4b-inv-k2a');
      const inv = await readDoc('invoices', 'p4b-inv-k2a');
      assert.equal(inv.status, 'open');
      assert.equal(inv.visit_id, vid);
      // Долг гасится прежним путём «Долгов»: платёж по счёту без приёма.
      await assertSucceeds(batch('p4b_cashL', [
        ['set', 'payments', 'p4b-pay-k2a-debt', {
          clinic_id: LAB, patient_id: patientOf('k2a'), patient_name: 'Асанова А.',
          invoice_id: 'p4b-inv-k2a', items: [{ service: 'Оплата долга', price: 1350, qty: 1 }],
          total: 1350, method: 'card', card_amount: 1350, cash_amount: 0,
          transfer_amount: 0, status: 'paid', day: dayKey(), created_by: 'p4b_cashL',
          created_at: sv(), ...inShiftOf(LAB),
        }],
        ['update', 'invoices', 'p4b-inv-k2a', {
          paid_amount: 1350, last_payment_id: 'p4b-pay-k2a-debt', status: 'paid',
          settle_payment_id: 'p4b-pay-k2a-debt', settled_by: 'p4b_cashL', settled_at: sv(),
        }],
      ]));
    });

    it('недоплата без счёта — отказ (paysBack); полная оплата без счёта — как раньше', async () => {
      const vid = await seedAwaiting(LAB, 'k2b');
      await assertFails(partial('p4b_cashL', LAB, 'k2b', vid, {
        invoice: false, visitPatch: { invoice_id: null },
      }));
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2b', vid, {
        pay: TOTAL, invoice: false, visitPatch: { invoice_id: null },
      }));
    });

    it('приём ссылается на счёт, которого пакет не создаёт, — отказ', async () => {
      const vid = await seedAwaiting(LAB, 'k2c');
      await assertFails(partial('p4b_cashL', LAB, 'k2c', vid, { invoice: false }));
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2c', vid));
    });

    it('счёт, выставленный РАНЬШЕ (не этим пакетом), остатком не считается — отказ', async () => {
      const vid = await seedAwaiting(LAB, 'k2d');
      await seedDocs({
        'invoices/p4b-inv-k2d-old': {
          clinic_id: LAB, patient_id: patientOf('k2d'), patient_name: 'Асанова А.',
          visit_id: vid, items: [], total: 1350, status: 'open', day: dayKey(),
          paid_amount: 0, created_by: 'x',
        },
      });
      await assertFails(partial('p4b_cashL', LAB, 'k2d', vid, {
        invoice: false, invId: 'p4b-inv-k2d-old',
      }));
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2d', vid));
    });

    // Ревью фазы 4б: у приёма без карты (посещение «с улицы» — запись без
    // карты законна) прежняя сверка пациента сравнивала null с null, и
    // кассир без права скидки одним пакетом брал 100 из 2350, а остаток
    // уходил счётом с patient_id: null — долгом «на никого», которого поиск
    // по карте не находит. Отдельный тест на каждый вид «карты нет»: без
    // ключа (так пишет клиент), null и '' (прямая запись).
    for (const [k, label, over, invPatient] of [
      ['k2np1', 'без ключа patient_id', null, null],
      ['k2np2', 'patient_id: null', { patient_id: null }, null],
      ['k2np3', "patient_id: ''", { patient_id: '' }, ''],
    ]) {
      it(`приём без карты (${label}): часть + счёт без пациента — отказ; приём с картой — проходит`, async () => {
        const vid = `p4b-v-${k}`;
        const v = linesVisit(LAB, k, over ?? {});
        if (over === null) delete v.patient_id;
        await seedDocs({ [`visits/${vid}`]: v });
        await assertFails(partial('p4b_cashL', LAB, k, vid, {
          pay: 100, inv: TOTAL - 100, invOver: { patient_id: invPatient },
        }));
        const withCard = await seedAwaiting(LAB, `${k}c`);
        await assertSucceeds(partial('p4b_cashL', LAB, `${k}c`, withCard, {
          pay: 100, inv: TOTAL - 100,
        }));
      });
    }

    // Перепроверка фазы 4б: `v.patient_id.matches('.+')` проверял, что у
    // приёма есть НЕПУСТАЯ СТРОКА, а не что это карта. visitCreateOk карту не
    // смотрит, и регистратор прямым запросом записывал приём с patient_id
    // 'nobody-card' или ' '; кассир без права скидки брал 100 из 2350, а
    // 2250 уходили счётом на эту «карту» — долг ничей (воспроизведено на
    // эмуляторе). Теперь карта приёма — документ patients ЭТОЙ клиники.
    // Счёт в каждом случае — на ту же «карту», что у приёма: сверка «счёт —
    // на карту приёма» проходит, и отказ идёт только от проверки карты.
    // Зеркало «нет карты» и «карта чужой клиники» — ТОТ ЖЕ пакет после
    // того, как карта с тем же id стала картой этой клиники.
    it("приём с выдуманной картой 'nobody-card': часть + счёт на неё — отказ; та же карта, заведённая в клинике, — проходит", async () => {
      const k = 'k2fc1';
      const vid = `p4b-v-${k}`;
      await seedDocs({ [`visits/${vid}`]: linesVisit(LAB, k, { patient_id: 'nobody-card' }) });
      const pack = () => partial('p4b_cashL', LAB, k, vid, {
        pay: 100, inv: TOTAL - 100,
        invOver: { patient_id: 'nobody-card' }, payOver: { patient_id: 'nobody-card' },
      });
      await assertFails(pack());
      await seedDocs({ 'patients/nobody-card': card(LAB) });
      await assertSucceeds(pack());
    });

    it("приём с картой ' ' (пробел): часть + счёт на неё — отказ; приём с картой клиники — проходит", async () => {
      const k = 'k2fc2';
      const vid = `p4b-v-${k}`;
      await seedDocs({ [`visits/${vid}`]: linesVisit(LAB, k, { patient_id: ' ' }) });
      await assertFails(partial('p4b_cashL', LAB, k, vid, {
        pay: 100, inv: TOTAL - 100, invOver: { patient_id: ' ' }, payOver: { patient_id: ' ' },
      }));
      const withCard = await seedAwaiting(LAB, `${k}c`);
      await assertSucceeds(partial('p4b_cashL', LAB, `${k}c`, withCard, {
        pay: 100, inv: TOTAL - 100,
      }));
    });

    it('приём с картой ДРУГОЙ клиники: часть + счёт на неё — отказ; та же карта в этой клинике — проходит', async () => {
      const k = 'k2fc3';
      const vid = `p4b-v-${k}`;
      await seedDocs({
        [`visits/${vid}`]: linesVisit(LAB, k),
        [`patients/${patientOf(k)}`]: card(OTHER),
      });
      const pack = () => partial('p4b_cashL', LAB, k, vid, { pay: 100, inv: TOTAL - 100 });
      await assertFails(pack());
      await seedDocs({ [`patients/${patientOf(k)}`]: card(LAB) });
      await assertSucceeds(pack());
    });

    // Перепроверка фазы 4б: «счёт — на карту приёма» (`inv.get('patient_id',
    // '') == v.patient_id`) при приёме С картой не держал ни один тест —
    // только конструкция условия; мутант без сверки выживал. «Другая карта»
    // — настоящая карта ЭТОЙ клиники: отказ обязан идти от сверки, а не от
    // проверки карты. Зеркало — тот же приём, счёт на его карту.
    for (const [k, label, invOpts] of [
      ['k2ip1', 'без ключа patient_id', { invOmit: ['patient_id'] }],
      ['k2ip2', 'patient_id: null', { invOver: { patient_id: null } }],
      ['k2ip3', "patient_id: ''", { invOver: { patient_id: '' } }],
      ['k2ip4', 'на другую карту клиники', { invOver: { patient_id: 'p4b-pat-k2ip-other' } }],
    ]) {
      it(`приём с картой, счёт ${label} — отказ; счёт на карту приёма — проходит`, async () => {
        const vid = await seedAwaiting(LAB, k);
        await seedDocs({ 'patients/p4b-pat-k2ip-other': card(LAB) });
        await assertFails(partial('p4b_cashL', LAB, k, vid, {
          pay: 100, inv: TOTAL - 100, ...invOpts,
        }));
        await assertSucceeds(partial('p4b_cashL', LAB, k, vid, { pay: 100, inv: TOTAL - 100 }));
      });
    }

    it('счёт на другого пациента или на другое посещение — отказ', async () => {
      const vid = await seedAwaiting(LAB, 'k2e');
      await assertFails(partial('p4b_cashL', LAB, 'k2e', vid, {
        invOver: { patient_id: 'p4b-pat-chuzhoy' },
      }));
      await assertFails(partial('p4b_cashL', LAB, 'k2e', vid, {
        invOver: { visit_id: 'p4b-v-drugoe' },
      }));
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2e', vid));
    });

    it('платёж + счёт меньше цены посещения — отказ; ровно цена — проходит', async () => {
      const vid = await seedAwaiting(LAB, 'k2f');
      await assertFails(partial('p4b_cashL', LAB, 'k2f', vid, { pay: 1000, inv: 1349 }));
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2f', vid, { pay: 1000, inv: 1350 }));
    });

    it('«Цадмир» (без «Долгов») и клиника с «Долгами», но без строк, — отказ; «Ибн Сина» — проходит', async () => {
      const z = await seedAwaiting(LIVE, 'k2z', true);
      await assertFails(partial('p4b_cashZ', LIVE, 'k2z', z, { pay: 1000, inv: 1500 }));
      const d = await seedAwaiting(LIVED, 'k2zd', true);
      await assertFails(partial('p4b_cashD', LIVED, 'k2zd', d, { pay: 1000, inv: 1500 }));
      // Зеркало: прежний приём той же цены в «Ибн Сина» оплачивается частями.
      const l = await seedAwaiting(LAB, 'k2zl', true);
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2zl', l, { pay: 1000, inv: 1500 }));
      // «Цадмир»: полная оплата прежнего приёма — как раньше.
      await assertSucceeds(partial('p4b_cashZ', LIVE, 'k2z', z, {
        pay: 2500, invoice: false, visitPatch: { invoice_id: null },
      }));
    });

    it('владелец платформы в клинике без «Долгов»: счёт он создать может, но частичной оплаты нет (модуль — у самой клиники)', async () => {
      const vid = await seedAwaiting(LABND, 'k2g');
      await assertFails(partial('p4b_platND', LABND, 'k2g', vid));
      await assertSucceeds(partial('p4b_platND', LABND, 'k2g', vid, {
        pay: TOTAL, invoice: false, visitPatch: { invoice_id: null },
      }));
    });

    it('двойная оплата: оплаченное посещение второй частичной оплатой не оплачивается', async () => {
      const vid = await seedAwaiting(LAB, 'k2h');
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2h', vid));
      await assertFails(partial('p4b_cashL', LAB, 'k2h2', vid, {
        invOver: { patient_id: patientOf('k2h') },
        payOver: { patient_id: patientOf('k2h') },
      }));
    });

    it('ссылка на счёт закреплена: отмена и «завершён» с правкой invoice_id — отказ, без неё — проходят', async () => {
      const a = await seedAwaiting(LAB, 'k2i');
      await assertFails(updateDoc(doc(ctx('p4b_recL'), 'visits', a), {
        status: 'cancelled', cancel_reason: 'Ушёл', invoice_id: 'p4b-inv-x',
      }));
      await assertSucceeds(updateDoc(doc(ctx('p4b_recL'), 'visits', a), {
        status: 'cancelled', cancel_reason: 'Ушёл',
      }));
      const p = await seedAwaiting(LAB, 'k2j');
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2j', p));
      await assertFails(updateDoc(doc(ctx('p4b_recL'), 'visits', p), {
        status: 'done', invoice_id: null,
      }));
      await assertSucceeds(updateDoc(doc(ctx('p4b_recL'), 'visits', p), { status: 'done' }));
    });

    // Интеграция фазы 4б: пакет РОВНО в той форме, что пишет клиент
    // (PaymentsRepository.create с visitDebt: buildPaymentDoc со строками
    // «(часть)» и скидкой по строкам, пометкой note; buildInvoiceDoc с id
    // «<платёж>__debt»; buildVisitPaidUpdate с paid_at/updated_*). Фикстуры
    // выше упрощены — этот тест держит совпадение формы клиента с правилами.
    it('клиентская форма пакета частичной оплаты (скидка Ресепшена, строка «(часть)») — проходит; кассиру без права скидки — отказ', async () => {
      const k = 'k2client';
      const vid = await seedAwaiting(LAB, k);
      const pid = `p4b-pay-${k}`;
      const iid = `${pid}__debt`;
      const pack = (uid) => batch(uid, [
        ['set', 'payments', pid, {
          clinic_id: LAB, patient_id: patientOf(k), patient_name: 'Асанова А.', mrn: 'P4B',
          visit_id: vid,
          items: [
            { service: 'ОАК', price: 350, qty: 1, discount: 32, service_id: 'svc-oak' },
            { service: 'Глюкоза крови', price: 200, qty: 1, discount: 18, service_id: 'svc-glu' },
            // part_units — пометка части разделённой строки (ревью фазы 4б):
            // в платеже — количество строки посещения, в счёте — 0.
            {
              service: 'Ревмотесты (часть)', price: 550, qty: 1, discount: 50,
              service_id: 'svc-rheu', part_units: 2,
            },
          ],
          total: 1000, gross_total: 1100, discount_reason: 'Пенсионер',
          method: 'mixed', splits: { cash: 600, card: 400 }, cash_amount: 600,
          card_amount: 400, transfer_amount: 0, status: 'paid',
          note: 'Остаток в долг: 1 250 сом — счёт на пациента, оплата в «Долгах»',
          day: dayKey(), created_by: uid, created_at: sv(), ...inShiftOf(LAB),
        }],
        ['set', 'invoices', iid, {
          clinic_id: LAB, patient_id: patientOf(k), patient_name: 'Асанова А.', mrn: 'P4B',
          visit_id: vid,
          items: [{
            service: 'Ревмотесты (часть)', price: 1250, qty: 1, service_id: 'svc-rheu',
            part_units: 0,
          }],
          total: 1250, gross_total: 1250, status: 'open', day: dayKey(),
          ...inShiftOf(LAB), paid_amount: 0, created_by: uid, created_at: sv(),
        }],
        ['update', 'visits', vid, {
          status: 'paid', payment_id: pid, invoice_id: iid, paid_at: sv(),
          updated_by: uid, updated_at: sv(),
        }],
      ]);
      await assertFails(pack('p4b_cashL'));
      await assertSucceeds(pack('p4b_recL'));
      const v = await readDoc('visits', vid);
      assert.equal(v.invoice_id, iid);
    });

    // Интеграция фазы 4б: ссылка на счёт остатка — след оплаты, и при
    // записи приёма она запрещена, как payment_id. Раньше приём рождался с
    // invoice_id на несуществующий счёт, и полную оплату такого приёма
    // правила не принимали уже никогда.
    it('приём не рождается со ссылкой на счёт («Цадмир»): с invoice_id — отказ, без — записывается и оплачивается', async () => {
      const vid = 'p4b-v-k2create';
      const born = (over = {}) => setDoc(doc(ctx('p4b_recZ'), 'visits', vid), {
        ...oldVisit(LIVE, 'k2create'), created_by: 'p4b_recZ', created_at: sv(),
        register_id: regOf(LIVE), ...over,
      });
      await assertFails(born({ invoice_id: 'junk' }));
      await assertSucceeds(born());
      await assertSucceeds(partial('p4b_cashZ', LIVE, 'k2create', vid, {
        pay: 2500, invoice: false, visitPatch: { invoice_id: null },
      }));
    });

    // visitPaymentOk больше не сравнивает payment_id с '' и не проверяет
    // тип (фаза 4б, ради запаса): отказ держит само чтение платежа. Тест —
    // что так и есть: пустой, числом, несуществующий и платёж другого
    // приёма не делают приём «оплаченным».
    it('приём «оплачен» со ссылкой на платёж пустой, числом, несуществующий или чужой — отказ', async () => {
      const vid = await seedAwaiting(LAB, 'k2k');
      const other = await seedPaidLines(LAB, 'k2k-other');
      for (const pid of ['', 5, 'p4b-pay-nope', other.pid]) {
        await assertFails(updateDoc(doc(ctx('p4b_cashL'), 'visits', vid), {
          status: 'paid', payment_id: pid,
        }));
      }
      await assertSucceeds(partial('p4b_cashL', LAB, 'k2k', vid, {
        pay: TOTAL, invoice: false, visitPatch: { invoice_id: null },
      }));
    });
  });

  describe('K5: скидка и смешанная оплата посещения — правила уже принимают', () => {
    const seedAwaitingLines = async (k) => {
      const vid = `p4b-v-${k}`;
      await seedDocs({ [`visits/${vid}`]: linesVisit(LAB, k) });
      return vid;
    };
    const payMixed = (uid, k, vid, over = {}) => payVisitBatch(uid, vid, `p4b-pay-${k}-${uid}`, {
      clinic_id: LAB, patient_id: patientOf(k), patient_name: 'Асанова А.', mrn: 'P4B',
      visit_id: vid, items: PAY_LINES, total: TOTAL, method: 'mixed',
      splits: { cash: 1000, card: 1000, transfer: 350 }, cash_amount: 1000,
      card_amount: 1000, transfer_amount: 350, status: 'paid', day: dayKey(),
      created_by: uid, created_at: sv(), ...inShiftOf(LAB), ...over,
    });
    const DISCOUNTED = {
      total: 2115, gross_total: TOTAL, discount_reason: 'Пенсионер, 10 %',
      splits: { cash: 1000, card: 1000, transfer: 115 }, transfer_amount: 115,
    };

    it('смешанная оплата на три способа: кассир — да; разбивка не равна итогу — отказ', async () => {
      const vid = await seedAwaitingLines('k5a');
      await assertFails(payMixed('p4b_cashL', 'k5a', vid, {
        splits: { cash: 1000, card: 1000, transfer: 300 }, transfer_amount: 300,
      }));
      await assertSucceeds(payMixed('p4b_cashL', 'k5a', vid));
    });

    it('скидка с основанием: Ресепшен (payments.discount) — да; кассир без права — отказ', async () => {
      const vid = await seedAwaitingLines('k5b');
      await assertFails(payMixed('p4b_cashL', 'k5b', vid, DISCOUNTED));
      await assertFails(payMixed('p4b_recL', 'k5b', vid, { ...DISCOUNTED, discount_reason: '' }));
      await assertSucceeds(payMixed('p4b_recL', 'k5b', vid, DISCOUNTED));
    });
  });
});

// ---------------------------------------------------------------------------
// Фаза 5а «Ибн Сина»: никто не меняет себе права; чужой профиль — без
// служебных ключей (docs/ibn_sina/PHASE5_TZ.md, 4.0 п. 8, 4.1, 4.9 «5а»).
//
// Что было до 5а. Ветка «владелец или супер» правки staff не спрашивала, ЧЕЙ
// это профиль: супер-админ клиники писал себе permissions (в том числе явные
// коды утверждения analyses.approve / lab.refs.approve, которые через
// hasPerm ему не положены), снимал с себя супер-флаг (у «Ибн Сина» супер
// один) и отключал себя; владелец платформы переводил СЕБЯ в чужую клинику,
// чтобы читать её как «свою». Ветка «только просмотр» отключала самого
// автора даже у оплаченной клиники. Факсимиле чужого врача писали супер и
// владелец, хотя подпись на бланке — только его. Создание профиля принимало
// любые ключи: профиль, рождённый с sessions_valid_after: null, после 5г
// запирал бы сотрудника навсегда (int > null — ошибка вычисления).
//
// Каждый «запрещено» — с зеркалом, отличающимся ровно проверяемым: тот же
// ключ ДРУГОМУ сотруднику, тот же пакет без служебного ключа. Что отказ идёт
// от условия, а не от предела выражений, доказывают мутанты (budget.md,
// «Фаза 5а: перемер»).
describe('Фаза 5а «Ибн Сина»: никто не меняет себе права, чужому — без служебных ключей', () => {
  const PAID = 'p5a-paid';
  const LATE = 'p5a-late';
  const OTHER = 'p5a-other';
  const sv = serverTimestamp;
  const PNG = 'iVBORw0KGgo=';
  const PNG2 = 'iVBORw0KGgoAAAANSUhEUg==';

  // Профили — формы живых сотрудников прода (снимок 05.12.2026, 1.6 ТЗ):
  // супер клиники без прав в списке (ofT5Vf), владелец платформы с
  // ['clinics.manage'] (4EjN6S, SQOkmA), Ресепшен ровно по каталогу (Rr71jv).
  const PROFILES = {
    p5a_super: catalogStaff(PAID, 'Супер-админ', {
      is_platform_admin: false, full_name: 'Супер-админ 5а',
    }),
    // Второй супер той же клиники — с явным кодом утверждения, выданным
    // владельцем: его «перезапишет ролью» старый клиент (_ensureStaffFields).
    p5a_super2: catalogStaff(PAID, 'Супер-админ', {
      is_platform_admin: false, permissions: ['analyses.approve'],
      full_name: 'Супер-админ 5а №2',
    }),
    p5a_owner: catalogStaff(PAID, 'Супер-админ', {
      is_platform_admin: true, permissions: ['clinics.manage'],
      full_name: 'Владелец платформы 5а',
    }),
    p5a_rec: catalogStaff(PAID, 'Ресепшен'),
    // Врач с факсимиле — цель записей «чужой подписи».
    p5a_doc: catalogStaff(PAID, 'Врач', { position: 'врач-гепатолог', signature_png: PNG }),
    p5a_lateSuper: catalogStaff(LATE, 'Супер-админ', { is_platform_admin: false }),
    p5a_lateRec: catalogStaff(LATE, 'Ресепшен'),
    p5a_otherRec: catalogStaff(OTHER, 'Ресепшен'),
    // Своя подпись — только у работающего (isActive() своей ветки):
    // отключённый врач и врач клиники в режиме «только просмотр».
    p5a_docOff: catalogStaff(PAID, 'Врач', {
      disabled: true, position: 'врач-гепатолог', signature_png: PNG,
    }),
    p5a_lateDoc: catalogStaff(LATE, 'Врач', { position: 'врач-гепатолог', signature_png: PNG }),
  };

  const reset = (...uids) => testEnv.withSecurityRulesDisabled(async (c) => {
    for (const u of uids) await setDoc(doc(c.firestore(), 'staff', u), PROFILES[u]);
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'clinics', PAID), {
        name: 'Оплачена (5а)', active: true, paid_until: tsIn(30),
      });
      // Просрочена дальше льготного окна: запись закрыта, кроме узких
      // исключений режима «только просмотр» (отключить сотрудника).
      await setDoc(doc(db, 'clinics', LATE), { name: 'Просрочена (5а)', paid_until: tsIn(-10) });
      await setDoc(doc(db, 'clinics', OTHER), {
        name: 'Другая клиника (5а)', active: true, paid_until: tsIn(30),
      });
    });
    await reset(...Object.keys(PROFILES));
  });

  // С фазы 5б запись чужого профиля (и своего — главной веткой) идёт
  // пакетом с записью журнала, а отключение — с видом и причиной (helpers
  // staffWrite, blockFields вверху файла). Тесты 5а пишут именно так: их
  // «запрещено» обязано отказывать по своей причине 5а, а не из-за
  // отсутствия журнала или причины, а «разрешено» — проходить. Свои подпись
  // и должность — своей веткой без журнала (updRaw).
  const upd = (who, target, data) => {
    const d = { ...data };
    if (d.disabled === true && !('disabled_kind' in d)) {
      Object.assign(d, blockFields(who, (PROFILES[who]?.full_name ?? '').trim(),
        PROFILES[who]?.is_superuser === true), { ...data });
    }
    return staffWrite(who, target, d);
  };
  const updRaw = (who, target, data) => updateDoc(doc(ctx(who), 'staff', target), data);
  const stamp = (who) => ({ updated_by: who, updated_at: sv() });

  // Ключи прав — ровно staffRightsKeys() из firestore.rules (4.1 ТЗ).
  // Сверку списка с правилами держит отдельный тест ниже.
  const RIGHTS_KEYS = [
    'permissions', 'is_superuser', 'is_platform_admin', 'role', 'role_ids',
    'temp_until', 'disabled', 'disabled_kind', 'blocked_reason', 'blocked_at',
    'blocked_by', 'blocked_by_name', 'blocked_by_super', 'clinic_id', 'salary_percent',
  ];
  // Значение, ОТЛИЧНОЕ от того, что в профиле: значение, совпавшее с
  // прежним, выпадает из affectedKeys(), и тест проверял бы не ключ, а
  // ничего (references/firestore-rules.md, фаза 4а).
  const changeOf = (key, profile, who) => {
    switch (key) {
      // Самоэскалация до явного кода утверждения — ради неё запрет и нужен.
      case 'permissions': return [...(profile.permissions ?? []), 'lab.refs.approve'];
      case 'is_superuser': return profile.is_superuser !== true;
      case 'is_platform_admin': return profile.is_platform_admin !== true;
      case 'role': return profile.role === 'Кассир' ? 'Врач' : 'Кассир';
      case 'role_ids': return ['catalog:Кассир'];
      case 'temp_until': return { 'payments.refund': tsIn(1) };
      case 'disabled': return profile.disabled !== true;
      case 'disabled_kind': return 'blocked';
      case 'blocked_reason': return 'проверка фазы 5а';
      case 'blocked_at': return sv();
      case 'blocked_by': return who;
      case 'blocked_by_name': return 'Кто-то';
      case 'blocked_by_super': return true;
      case 'clinic_id': return profile.clinic_id === OTHER ? PAID : OTHER;
      case 'salary_percent': return 15;
      default: throw new Error(`нет значения для ключа ${key}`);
    }
  };
  // Ключи, которые пишутся только на переходе в отключённое состояние
  // (blockOk(o, d, t), ревью 5б): «меняет чужому» проверяется ключом
  // 'disabled', который несёт их все; по одному — отказ (блок 5б
  // «blocked_* — только на переходе в отключённое состояние»).
  const BLOCK_ONLY_KEYS = ['disabled_kind', 'blocked_reason', 'blocked_at', 'blocked_by',
    'blocked_by_name', 'blocked_by_super'];
  it('фикстура: каждое значение отличается от прежнего (иначе ключ выпал бы из affectedKeys)', () => {
    for (const uid of ['p5a_super', 'p5a_owner', 'p5a_rec', 'p5a_otherRec']) {
      for (const k of RIGHTS_KEYS) {
        const v = changeOf(k, PROFILES[uid], uid);
        if (k === 'blocked_at') continue; // serverTimestamp — нового ключа и так нет
        assert.notDeepEqual(PROFILES[uid][k], v, `${uid}.${k}`);
      }
    }
  });

  it('список ключей прав в тесте — ровно staffRightsKeys() правил', () => {
    const t = RULES_SRC.replace(/\r\n/g, '\n');
    const m = t.match(/function staffRightsKeys\(\)\s*\{\s*return\s*\[([\s\S]*?)\];/);
    assert.ok(m, 'в firestore.rules нет function staffRightsKeys()');
    const inRules = [...m[1].matchAll(/'([^']+)'/g)].map((x) => x[1]);
    assert.deepEqual([...inRules].sort(), [...RIGHTS_KEYS].sort());
  });

  describe('себе — ни одного ключа прав', () => {
    // Каждый тест заводит своих участников заново и В НАЧАЛЕ: на правилах
    // до 5а «запрещено» проходит, и тест, упавший посередине, оставлял бы
    // автора отключённым или без супер-флага — следующий тест падал бы уже
    // по чужой причине.
    it('супер-админ клиники не меняет себе ни один ключ прав (каждый — отдельно)', async () => {
      for (const k of RIGHTS_KEYS) {
        await reset('p5a_super');
        await assertFails(upd('p5a_super', 'p5a_super', {
          [k]: changeOf(k, PROFILES.p5a_super, 'p5a_super'), ...stamp('p5a_super'),
        }));
      }
    });

    it('…а ДРУГОМУ сотруднику своей клиники — меняет (каждый ключ, кроме закрытых чужому)', async () => {
      // temp_until чужому закрыт (тест ниже); is_platform_admin и clinic_id
      // супер не меняет никому — это ветка супера, не фаза 5а. is_superuser
      // false → true — повышение до супера: с решения владельца 07.12.2026
      // его делает только владелец платформы (блок «Решение владельца
      // 07.12.2026» ниже); снять флаг с другого супера — по-прежнему да
      // (тест «снять супер-флаг с ДРУГОГО супера»).
      // Вид и blocked_* по одному не пишутся никому (ревью 5б, blockOk):
      // только вместе с блокировкой — их пишет ключ 'disabled' (upd).
      for (const k of RIGHTS_KEYS.filter(
        (x) => !['temp_until', 'is_platform_admin', 'clinic_id', 'is_superuser',
          ...BLOCK_ONLY_KEYS].includes(x))) {
        await reset('p5a_super', 'p5a_rec');
        await assertSucceeds(upd('p5a_super', 'p5a_rec', {
          [k]: changeOf(k, PROFILES.p5a_rec, 'p5a_super'), ...stamp('p5a_super'),
        }));
      }
      await reset('p5a_rec');
    });

    it('себе — не ключи прав: ФИО главной веткой супер меняет', async () => {
      await reset('p5a_super');
      await assertSucceeds(upd('p5a_super', 'p5a_super', {
        full_name: 'Супер-админ 5а (переименован)', ...stamp('p5a_super'),
      }));
      await reset('p5a_super');
    });

    it('снять супер-флаг с ДРУГОГО супера может только другой супер — да; с себя — нет', async () => {
      await reset('p5a_super', 'p5a_super2');
      await assertFails(upd('p5a_super2', 'p5a_super2', {
        is_superuser: false, ...stamp('p5a_super2'),
      }));
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super', 'p5a_super2', {
        is_superuser: false, ...stamp('p5a_super'),
      }));
      await reset('p5a_super2');
    });

    it('владелец платформы не меняет себе ни один ключ прав (каждый — отдельно)', async () => {
      // permissions — эскалация до явного кода, is_platform_admin — снять с
      // себя флаг, clinic_id — «переехать» в чужую клинику (PLAN §1 п. 7).
      for (const k of RIGHTS_KEYS) {
        await reset('p5a_owner');
        await assertFails(upd('p5a_owner', 'p5a_owner', {
          [k]: changeOf(k, PROFILES.p5a_owner, 'p5a_owner'), ...stamp('p5a_owner'),
        }));
      }
    });

    it('…а сотруднику чужой клиники — меняет (каждый ключ, кроме temp_until)', async () => {
      for (const k of RIGHTS_KEYS.filter((x) => x !== 'temp_until' && !BLOCK_ONLY_KEYS.includes(x))) {
        await reset('p5a_owner', 'p5a_otherRec');
        await assertSucceeds(upd('p5a_owner', 'p5a_otherRec', {
          [k]: changeOf(k, PROFILES.p5a_otherRec, 'p5a_owner'), ...stamp('p5a_owner'),
        }));
      }
      await reset('p5a_otherRec');
    });

    it('владелец себе — не ключи прав: ФИО и должность — да', async () => {
      await reset('p5a_owner');
      await assertSucceeds(upd('p5a_owner', 'p5a_owner', {
        full_name: 'Владелец (переименован)', position: 'Владелец платформы',
        ...stamp('p5a_owner'),
      }));
      await reset('p5a_owner');
    });

    it('старый клиент: _ensureStaffFields в СВОЙ профиль супера — отказ; тот же пакет другому — да', async () => {
      // Ровно запись auth_repository.dart до 5а: при входе права «по роли»
      // («Супер-админ» — пустой список) поверх явного кода, выданного
      // владельцем. Откат клиента 5а назад без этого запрета стирал бы коды.
      const ensure = (who) => ({
        role: 'Супер-админ', permissions: [], is_superuser: true, ...stamp(who),
      });
      await reset('p5a_super', 'p5a_super2');
      await assertFails(upd('p5a_super2', 'p5a_super2', ensure('p5a_super2')));
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super', 'p5a_super2', ensure('p5a_super')));
      await reset('p5a_super2');
    });
  });

  describe('«только просмотр»: отключить можно другого, себя — нет', () => {
    it('супер просроченной клиники не отключает СЕБЯ; другого — отключает', async () => {
      await reset('p5a_lateSuper', 'p5a_lateRec');
      await assertFails(upd('p5a_lateSuper', 'p5a_lateSuper', {
        disabled: true, ...stamp('p5a_lateSuper'),
      }));
      await reset('p5a_lateSuper', 'p5a_lateRec');
      await assertSucceeds(upd('p5a_lateSuper', 'p5a_lateRec', {
        disabled: true, ...stamp('p5a_lateSuper'),
      }));
      await reset('p5a_lateSuper', 'p5a_lateRec');
    });

    it('и у оплаченной клиники себя не отключить ни одной веткой; другого — да', async () => {
      // Этот пакет проходит по форме И главную ветку, И «только просмотр»
      // (clinicEnabled() не требует оплаты): отказ держат оба запрета.
      await reset('p5a_super', 'p5a_rec');
      await assertFails(upd('p5a_super', 'p5a_super', {
        disabled: true, ...stamp('p5a_super'),
      }));
      await reset('p5a_super', 'p5a_rec');
      await assertSucceeds(upd('p5a_super', 'p5a_rec', {
        disabled: true, ...stamp('p5a_super'),
      }));
      await reset('p5a_super', 'p5a_rec');
    });
  });

  describe('чужой профиль: temp_until, signature_png, last_login_at — никому', () => {
    const FOREIGN_ONLY = {
      // Временные права приходят своей веткой в 5е; до неё карта, заложенная
      // главной веткой (код любой, срок 2100), начала бы действовать в день
      // выкатки 5е.
      temp_until: () => ({ 'payments.refund': tsIn(1) }),
      // Факсимиле — подпись врача на бланке; подменить её может только он.
      signature_png: () => PNG2,
      // Последний вход пишет сам сотрудник своей веткой (5в).
      last_login_at: () => sv(),
    };
    for (const who of ['p5a_super', 'p5a_owner']) {
      it(`${who}: чужому врачу ни один из трёх ключей; должность — да`, async () => {
        for (const [k, v] of Object.entries(FOREIGN_ONLY)) {
          await reset(who, 'p5a_doc');
          await assertFails(upd(who, 'p5a_doc', { [k]: v(), ...stamp(who) }));
        }
        // Стереть чужую подпись — та же правка ключа.
        await reset(who, 'p5a_doc');
        await assertFails(upd(who, 'p5a_doc', { signature_png: null, ...stamp(who) }));
        await reset(who, 'p5a_doc');
        await assertFails(upd(who, 'p5a_doc', { signature_png: deleteField(), ...stamp(who) }));
        // Зеркало: тот же автор, тот же профиль, ключ — не служебный.
        await reset(who, 'p5a_doc');
        await assertSucceeds(upd(who, 'p5a_doc', {
          position: 'заведующий отделением', ...stamp(who),
        }));
        await reset('p5a_doc');
      });
    }
  });

  // Метка сеансов. До 5г её не писала НИ ОДНА ветка — ни чужому, ни себе
  // (ревью безопасности 5а, 07.12.2026): главная ветка закрывала её только
  // при создании, и супер или владелец ставили ДРУГОМУ sessions_valid_after
  // = 2100 правкой. С 5г метка «только растёт» и удалить её нельзя, так что
  // заложенная 2100 запирала бы сотрудника навсегда. Фаза 5г сняла оба ключа
  // с первого конъюнкта staffUpdCommon и пускает метку ТОЛЬКО через
  // sessMarkOk (целое, не позже «сейчас», не раньше чем за 300 с, не меньше
  // прежней, автор — вошедший). Полная проверка sessMarkOk — блок «Фаза 5г»;
  // здесь — что запреты 5а (2100, null, строка, автор без метки) остались.
  describe('метка сеансов: 2100, null, строка, автор без метки — никому; с 5г верная — да', () => {
    const FAR = 4102444800; // 01.01.2100 00:00 UTC, целые секунды
    const MARKS = [
      ['sessions_valid_after', () => FAR],
      ['sessions_valid_after', () => null],
      ['sessions_valid_after', () => '2100-01-01'],
      ['sessions_valid_after_by', (who) => who],
    ];
    const fresh = (who) => ({
      sessions_valid_after: Math.floor(Date.now() / 1000) - 5, sessions_valid_after_by: who,
    });
    for (const who of ['p5a_super', 'p5a_owner']) {
      it(`${who}: чужому врачу метку 2100, null, строкой, автора без метки — нет; верную — да`, async () => {
        for (const [k, v] of MARKS) {
          await reset(who, 'p5a_doc');
          await assertFails(upd(who, 'p5a_doc', { [k]: v(who), ...stamp(who) }));
        }
        // Зеркало (5г): тот же автор, тот же профиль, верная метка.
        await reset(who, 'p5a_doc');
        await assertSucceeds(upd(who, 'p5a_doc', { ...fresh(who), ...stamp(who) }));
        await reset('p5a_doc');
      });

      it(`${who}: себе метку 2100, null, строкой — нет; себе ФИО — да`, async () => {
        for (const [k, v] of MARKS) {
          await reset(who);
          await assertFails(upd(who, who, { [k]: v(who), ...stamp(who) }));
        }
        await reset(who);
        await assertSucceeds(upd(who, who, { full_name: `${who} (переименован)`, ...stamp(who) }));
        await reset(who);
      });
    }

    it('список «чужому — никогда» в тесте — ровно первый конъюнкт staffUpdCommon', () => {
      const t = RULES_SRC.replace(/\r\n/g, '\n');
      const m = t.match(/function staffUpdCommon\(uid\)\s*\{[\s\S]*?return\s*!t\.hasAny\(\[([\s\S]*?)\]\)/);
      assert.ok(m, 'в firestore.rules нет function staffUpdCommon(uid) с первым конъюнктом');
      const inRules = [...m[1].matchAll(/'([^']+)'/g)].map((x) => x[1]);
      // invited_at — с фазы 5в: «заведён приглашением» пишется только при
      // создании (блок «Фаза 5в»). Метка сеансов — с 5г не здесь, а в
      // sessMarkOk (блок «Фаза 5г»).
      assert.deepEqual([...new Set(inRules)].sort(), [
        'invited_at', 'last_login_at', 'signature_png', 'temp_until',
      ]);
    });
  });

  describe('свои подпись и должность — как раньше', () => {
    for (const who of ['p5a_super', 'p5a_owner', 'p5a_rec', 'p5a_doc']) {
      it(`${who}: своё факсимиле и должность ставит и стирает`, async () => {
        await reset(who);
        await assertSucceeds(updRaw(who, who, {
          signature_png: PNG2, position: 'должность для бланка', ...stamp(who),
        }));
        await assertSucceeds(updRaw(who, who, { signature_png: null, ...stamp(who) }));
        await reset(who);
      });
    }

    // isActive() своей ветки (ревью безопасности 5а): мутант «без
    // isActive()» проходил весь набор (949 из 949) — уволенный (disabled) и
    // врач клиники в «только просмотр» меняли факсимиле, которое печатается
    // на бланке. Зеркало — работающий врач оплаченной клиники тем же пакетом.
    it('отключённый врач своё факсимиле и должность не меняет; работающий — меняет', async () => {
      await reset('p5a_docOff', 'p5a_doc');
      await assertFails(updRaw('p5a_docOff', 'p5a_docOff', {
        signature_png: PNG2, ...stamp('p5a_docOff'),
      }));
      await assertFails(updRaw('p5a_docOff', 'p5a_docOff', {
        position: 'другая должность', ...stamp('p5a_docOff'),
      }));
      await assertSucceeds(updRaw('p5a_doc', 'p5a_doc', {
        signature_png: PNG2, ...stamp('p5a_doc'),
      }));
      await reset('p5a_docOff', 'p5a_doc');
    });

    it('врач клиники с истёкшей оплатой («только просмотр») своё факсимиле не меняет; врач оплаченной — меняет', async () => {
      await reset('p5a_lateDoc', 'p5a_doc');
      await assertFails(updRaw('p5a_lateDoc', 'p5a_lateDoc', {
        signature_png: PNG2, ...stamp('p5a_lateDoc'),
      }));
      await assertFails(updRaw('p5a_lateDoc', 'p5a_lateDoc', {
        position: 'другая должность', ...stamp('p5a_lateDoc'),
      }));
      await assertSucceeds(updRaw('p5a_doc', 'p5a_doc', {
        position: 'другая должность', ...stamp('p5a_doc'),
      }));
      await reset('p5a_lateDoc', 'p5a_doc');
    });
  });

  describe('создание профиля — без служебных ключей', () => {
    // Ровно пакеты клиента: StaffRepository.createStaff (супер, своя
    // клиника) и ClinicsRepository.createClinicAdmin (владелец, чужая).
    const byStaffScreen = (who) => ({
      full_name: 'Новый кассир', email: 'new@clinic.kg', role: 'Кассир',
      permissions: CATALOG_ROLES['Кассир'], is_superuser: false, disabled: false,
      clinic_id: PAID, created_at: sv(), created_by: who,
    });
    const byClinicsScreen = (who) => ({
      full_name: 'Новый администратор', email: 'admin@other.kg', role: 'Супер-админ',
      is_superuser: true, disabled: false, clinic_id: OTHER, is_platform_admin: false,
      permissions: [], created_at: sv(), created_by: who,
    });
    // Ключи createServiceKeysFree(); у метки сеансов — и null: профиль,
    // рождённый с ней, после 5г не пускал бы сотрудника никогда, а починить
    // метку из приложения было бы нельзя (ревью ТЗ, проверено на копии).
    const SERVICE = [
      ['sessions_valid_after', () => Math.floor(Date.now() / 1000)],
      ['sessions_valid_after', () => null],
      ['sessions_valid_after_by', (who) => who],
      ['temp_until', () => ({ 'payments.refund': tsIn(1) })],
      ['last_login_at', () => sv()],
      ['blocked_at', () => sv()],
      ['blocked_by', (who) => who],
      ['blocked_by_name', () => 'Кто-то'],
      ['blocked_by_super', () => true],
      ['disabled_kind', () => 'blocked'],
      ['blocked_reason', () => 'проверка'],
      ['signature_png', () => PNG],
      // Фаза 5в: отметка «письмо-приглашение ушло» — только правкой ПОСЛЕ
      // письма (PHASE5_TZ 5.5), при создании её нет.
      ['invite_sent_at', () => sv()],
    ];
    for (const [who, payload] of [['p5a_super', byStaffScreen], ['p5a_owner', byClinicsScreen]]) {
      it(`${who}: создание с любым служебным ключом — отказ (каждый отдельно); без них — да`, async () => {
        await reset(who);
        let i = 0;
        for (const [k, v] of SERVICE) {
          i += 1;
          await assertFails(staffWrite(who, `p5a_new_${who}_${i}`, {
            ...payload(who), [k]: v(who),
          }, { create: true }));
        }
        await assertSucceeds(staffWrite(who, `p5a_new_${who}_ok`, payload(who), { create: true }));
      });
    }

    it('список служебных ключей в тесте — ровно createServiceKeysFree() правил', () => {
      const t = RULES_SRC.replace(/\r\n/g, '\n');
      const m = t.match(/function createServiceKeysFree\(d\)\s*\{\s*return\s*!d\.keys\(\)\.hasAny\(\[([\s\S]*?)\]\);/);
      assert.ok(m, 'в firestore.rules нет function createServiceKeysFree(d)');
      const inRules = [...m[1].matchAll(/'([^']+)'/g)].map((x) => x[1]);
      assert.deepEqual([...new Set(inRules)].sort(),
        [...new Set(SERVICE.map(([k]) => k))].sort());
    });
  });

  // -------------------------------------------------------------------------
  // Решение владельца 07.12.2026: супер-админа заводит и повышает ТОЛЬКО
  // владелец платформы (PHASE5_TZ, раздел 0 и 4.0 п. 8; PHASE5A.md).
  //
  // Что было. Запрет 5а «себе» закрывал запись в СВОЙ профиль, а не
  // получение прав: супер клиники обычным «Добавить сотрудника» заводил
  // супер-админа на второй адрес, которым владеет сам, входил им и писал
  // первому analyses.approve / lab.refs.approve — запись проходила (ревью
  // безопасности 5а, воспроизведено на эмуляторе). Теперь ветки супера в
  // allow create и allow update не ставят никому ни флаг is_superuser, ни
  // роль «Супер-админ» — по отдельности и вместе; владелец платформы ставит
  // как раньше. Понизить и отключить ДРУГОГО супера, править его ФИО и
  // права супер клиники может, как и до решения.
  //
  // Каждый «запрещено» — с зеркалом, отличающимся ровно проверяемым: та же
  // запись с обычной ролью или тот же пакет от владельца платформы.
  // Участники заводятся заново В НАЧАЛЕ каждого шага: на правилах до
  // решения повышение ПРОХОДИТ и меняет профиль (красная фаза).
  describe('Решение владельца 07.12.2026: супер-админа заводит и повышает только владелец платформы', () => {
    // Ровно StaffRepository.createStaff: роль → права шаблона, флаг —
    // isSuperRole(role).
    const created = (who, clinic, role, over = {}) => ({
      full_name: `Новый (${role})`, email: 'new@clinic.kg', role,
      permissions: CATALOG_ROLES[role], is_superuser: role === 'Супер-админ',
      disabled: false, clinic_id: clinic, created_at: sv(), created_by: who, ...over,
    });
    // Ровно StaffRepository.updateRole.
    const roleWrite = (who, role) => ({
      role, permissions: CATALOG_ROLES[role], is_superuser: role === 'Супер-админ',
      ...stamp(who),
    });
    let n = 0;
    const newId = (tag) => { n += 1; return `p5a_sup_${tag}_${n}`; };
    const create = (who, data, tag) => staffWrite(who, newId(tag), data, { create: true });

    it('фикстура: роль «Супер-админ» в каталоге есть, права её — пустой список; у заведующего — явные коды', () => {
      assert.deepEqual(CATALOG_ROLES['Супер-админ'], []);
      for (const c of ['analyses.approve', 'lab.refs.approve']) {
        assert.ok(CATALOG_ROLES['Заведующий лабораторией'].includes(c), c);
      }
    });

    it('супер клиники НЕ заводит супер-админа: флагом, ролью и тем и другим; обычного — заводит', async () => {
      await reset('p5a_super');
      // Флаг без роли, роль без флага, оба (ровно «Добавить сотрудника» с
      // ролью «Супер-админ»).
      await assertFails(create('p5a_super',
        created('p5a_super', PAID, 'Кассир', { is_superuser: true }), 'flag'));
      await assertFails(create('p5a_super',
        created('p5a_super', PAID, 'Кассир', { role: 'Супер-админ' }), 'role'));
      await assertFails(create('p5a_super', created('p5a_super', PAID, 'Супер-админ'), 'both'));
      // Зеркало: тот же пакет с обычной ролью — проходит.
      await assertSucceeds(create('p5a_super', created('p5a_super', PAID, 'Кассир'), 'ok'));
    });

    it('супер клиники заводит заведующего лабораторией с явными кодами утверждения — как раньше', async () => {
      await reset('p5a_super');
      await assertSucceeds(create('p5a_super',
        created('p5a_super', PAID, 'Заведующий лабораторией'), 'head'));
      // И обычную роль с явным кодом галочкой сверх шаблона.
      await assertSucceeds(create('p5a_super', created('p5a_super', PAID, 'Врач', {
        permissions: [...CATALOG_ROLES['Врач'], 'analyses.approve'],
      }), 'docx'));
    });

    it('владелец платформы заводит супер-админа в любой клинике (флагом, ролью, обоими)', async () => {
      await reset('p5a_owner');
      for (const clinic of [PAID, OTHER]) {
        await assertSucceeds(create('p5a_owner', created('p5a_owner', clinic, 'Супер-админ'), 'own'));
        await assertSucceeds(create('p5a_owner',
          created('p5a_owner', clinic, 'Кассир', { is_superuser: true }), 'ownflag'));
        await assertSucceeds(create('p5a_owner',
          created('p5a_owner', clinic, 'Кассир', { role: 'Супер-админ' }), 'ownrole'));
      }
    });

    it('супер клиники НЕ повышает сотрудника: флаг false → true, роль → «Супер-админ», оба; другую роль — меняет', async () => {
      await reset('p5a_super', 'p5a_rec');
      await assertFails(upd('p5a_super', 'p5a_rec', { is_superuser: true, ...stamp('p5a_super') }));
      await reset('p5a_super', 'p5a_rec');
      await assertFails(upd('p5a_super', 'p5a_rec', { role: 'Супер-админ', ...stamp('p5a_super') }));
      await reset('p5a_super', 'p5a_rec');
      await assertFails(upd('p5a_super', 'p5a_rec', roleWrite('p5a_super', 'Супер-админ')));
      // Зеркало: тот же пакет «Сменить роль» с обычной ролью — проходит.
      await reset('p5a_super', 'p5a_rec');
      await assertSucceeds(upd('p5a_super', 'p5a_rec', roleWrite('p5a_super', 'Кассир')));
      await reset('p5a_rec');
    });

    it('владелец платформы повышает сотрудника своей и чужой клиники (флагом, ролью, обоими)', async () => {
      for (const target of ['p5a_rec', 'p5a_otherRec']) {
        await reset('p5a_owner', target);
        await assertSucceeds(upd('p5a_owner', target, { is_superuser: true, ...stamp('p5a_owner') }));
        await reset('p5a_owner', target);
        await assertSucceeds(upd('p5a_owner', target, { role: 'Супер-админ', ...stamp('p5a_owner') }));
        await reset('p5a_owner', target);
        await assertSucceeds(upd('p5a_owner', target, roleWrite('p5a_owner', 'Супер-админ')));
        await reset(target);
      }
    });

    it('супер клиники правит ДРУГОГО супера как раньше: ФИО и должность, права, пересохранение роли', async () => {
      // Флаг и роль после записи прежние — вторая половина каждого «или»
      // (было до записи). Без неё супер не мог бы тронуть другого супера
      // вовсе: у того флаг и роль «Супер-админ» и после правки ФИО.
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super', 'p5a_super2', {
        full_name: 'Супер-админ 5а №2 (переименован)', position: 'директор', ...stamp('p5a_super'),
      }));
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super', 'p5a_super2', {
        permissions: ['analyses.approve', 'lab.refs.approve'], ...stamp('p5a_super'),
      }));
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super', 'p5a_super2', roleWrite('p5a_super', 'Супер-админ')));
      await reset('p5a_super2');
    });

    it('супер клиники понижает и отключает ДРУГОГО супера — как раньше', async () => {
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super', 'p5a_super2', roleWrite('p5a_super', 'Кассир')));
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super', 'p5a_super2', { is_superuser: false, ...stamp('p5a_super') }));
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super', 'p5a_super2', { disabled: true, ...stamp('p5a_super') }));
      await reset('p5a_super2');
    });

    it('обход закрыт: супер не заводит второго супера, и обычный сотрудник второй учётной записи не пишет первому явный код', async () => {
      // Ровно сценарий ревью безопасности 5а, но на правилах решения: шаг 1
      // (второй супер) отказывает; на чём-то ещё вторая учётная запись
      // супера не держится — обычный сотрудник staff не правит никому.
      await reset('p5a_super', 'p5a_rec');
      await assertFails(create('p5a_super', created('p5a_super', PAID, 'Супер-админ'), 'alt'));
      await assertFails(upd('p5a_rec', 'p5a_super', {
        permissions: ['analyses.approve'], ...stamp('p5a_rec'),
      }));
      // Зеркало: тот же код первому пишет ДРУГОЙ супер — да (так коды и
      // выдаются; заводит этого другого супера владелец платформы).
      await reset('p5a_super', 'p5a_super2');
      await assertSucceeds(upd('p5a_super2', 'p5a_super', {
        permissions: ['analyses.approve'], ...stamp('p5a_super2'),
      }));
      await reset('p5a_super');
    });
  });
});

// ---------------------------------------------------------------------------
// Фаза 5б «Ибн Сина» (PHASE5_TZ 4.2, 4.9 «5б»): обязательный журнал для
// профиля и ключей работы клиники, блокировка с видом и причиной в каждой
// ветке, разблокировка с причиной в журнале, закрытый набор ключей журнала и
// сверка session_id с токеном.
//
// Каждый «запрещено» — с зеркалом «разрешено», отличающимся ровно
// проверяемым. Отказ записи staff эмулятор нередко объясняет пределом 1000
// выражений (вычисляются все ветки), поэтому причину каждого «запрещено»
// доказывает мутант правил (docs/ibn_sina/budget.md, «Фаза 5б»).
// ---------------------------------------------------------------------------
describe('Фаза 5б «Ибн Сина»: журнал прав, блокировка с причиной, ключи журнала', () => {
  const PAID = 'p5b-paid';
  const LATE = 'p5b-late';
  const OTHER = 'p5b-other';
  const sv = serverTimestamp;
  const PNG = 'iVBORw0KGgo=';

  const BLOCKED = (by, name, isSuper) => ({
    disabled: true, disabled_kind: 'blocked', blocked_reason: 'прежняя блокировка',
    blocked_at: Timestamp.now(), blocked_by: by, blocked_by_name: name, blocked_by_super: isSuper,
  });
  const PROFILES = {
    p5b_super: catalogStaff(PAID, 'Супер-админ', { is_platform_admin: false, full_name: 'Супер 5б' }),
    p5b_super2: catalogStaff(PAID, 'Супер-админ', { is_platform_admin: false, full_name: 'Супер 5б №2' }),
    // Владелец платформы — как в проде: оба флага.
    p5b_owner: catalogStaff(PAID, 'Супер-админ', {
      is_platform_admin: true, permissions: ['clinics.manage'], full_name: '  Владелец 5б  ',
    }),
    p5b_rec: catalogStaff(PAID, 'Ресепшен', { salary_percent: 10 }),
    p5b_rec2: catalogStaff(PAID, 'Ресепшен'),
    p5b_blocked: catalogStaff(PAID, 'Ресепшен', BLOCKED('p5b_super', 'Супер 5б', true)),
    p5b_lateSuper: catalogStaff(LATE, 'Супер-админ', { is_platform_admin: false, full_name: 'Супер просрочки' }),
    p5b_lateRec: catalogStaff(LATE, 'Ресепшен'),
    p5b_lateBlocked: catalogStaff(LATE, 'Ресепшен', BLOCKED('p5b_lateSuper', 'Супер просрочки', true)),
    p5b_otherRec: catalogStaff(OTHER, 'Ресепшен'),
  };
  const reset = (...uids) => testEnv.withSecurityRulesDisabled(async (c) => {
    for (const u of uids) await setDoc(doc(c.firestore(), 'staff', u), PROFILES[u]);
  });
  const CLINICS = {
    [PAID]: { name: 'Оплачена (5б)', active: true, paid_until: tsIn(30) },
    [LATE]: { name: 'Просрочена (5б)', active: true, paid_until: tsIn(-10) },
    [OTHER]: { name: 'Другая (5б)', active: true, paid_until: tsIn(30) },
  };
  const resetClinic = (c) => testEnv.withSecurityRulesDisabled(async (x) => {
    await setDoc(doc(x.firestore(), 'clinics', c), CLINICS[c]);
  });

  before(async () => {
    for (const c of Object.keys(CLINICS)) await resetClinic(c);
    await reset(...Object.keys(PROFILES));
  });

  const stamp = (who) => ({ updated_by: who, updated_at: sv() });
  const nameOf = (who) => (PROFILES[who].full_name ?? '').trim();
  const blk = (who, over = {}) => ({
    ...blockFields(who, nameOf(who), PROFILES[who].is_superuser === true), ...over,
  });
  const pair = (from, to) => ({ from, to });
  // С 5г разблокировка — только со свежей меткой сеансов (unblockMarkOk,
  // sessMarkOk): «сейчас» в целых секундах и автор метки.
  const sessMark = (who) => ({
    sessions_valid_after: Math.floor(Date.now() / 1000) - 2, sessions_valid_after_by: who,
  });

  it('список ключей пар в тесте — ровно rightsPairsOk() правил', () => {
    const t = RULES_SRC.replace(/\r\n/g, '\n');
    const m = t.match(/function rightsPairsOk\(ch, t, o, d\)\s*\{([\s\S]*?)\n    \}/);
    assert.ok(m, 'в firestore.rules нет function rightsPairsOk(ch, t, o, d)');
    const inRules = [...m[1].matchAll(/pairOk\(ch, t, o, d, '([^']+)'\)/g)].map((x) => x[1]);
    assert.deepEqual([...inRules].sort(), [...PAIR_KEYS_5B].sort());
  });

  describe('профиль пишется только с записью журнала того же пакета', () => {
    it('супер: правка без записи журнала — отказ (без change_id и с change_id без записи); с журналом — да', async () => {
      await reset('p5b_super', 'p5b_rec');
      const data = { role: 'Кассир', permissions: CATALOG_ROLES['Кассир'], ...stamp('p5b_super') };
      await assertFails(updateDoc(doc(ctx('p5b_super'), 'staff', 'p5b_rec'), data));
      await assertFails(staffWrite('p5b_super', 'p5b_rec', data, { noAudit: true }));
      await assertSucceeds(staffWrite('p5b_super', 'p5b_rec', data));
      await reset('p5b_rec');
    });

    it('журнал про ДРУГОГО сотрудника, не модуля staff — отказ; про этого — да', async () => {
      await reset('p5b_super', 'p5b_rec');
      const data = { full_name: 'Ресепшен (переименован)', ...stamp('p5b_super') };
      await assertFails(staffWrite('p5b_super', 'p5b_rec', data, { audit: { entity_id: 'p5b_rec2' } }));
      await assertFails(staffWrite('p5b_super', 'p5b_rec', data, { audit: { module: 'clinics' } }));
      await assertFails(staffWrite('p5b_super', 'p5b_rec', data, { audit: { module: undefined } }));
      await assertSucceeds(staffWrite('p5b_super', 'p5b_rec', data));
      await reset('p5b_rec');
    });

    it('СТАРЫЙ change_id с верными парами — отказ (держит !exists); новый — да', async () => {
      await reset('p5b_super', 'p5b_rec');
      const data = { salary_percent: 20, ...stamp('p5b_super') };
      // Запись журнала, которая уже лежит в базе и совпадает с правкой во
      // всём: модуль, сотрудник, клиника, пара «было/стало». Отказать может
      // только !exists — сверка пар её пропустила бы.
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await setDoc(doc(c.firestore(), 'audit', 'p5b-old-entry'), {
          clinic_id: PAID, module: 'staff', entity: 'staff', entity_id: 'p5b_rec',
          action: 'update', changes: { salary_percent: pair(10, 20) },
          created_by: 'p5b_super', created_at: Timestamp.now(),
        });
      });
      await assertFails(staffWrite('p5b_super', 'p5b_rec', data,
        { auditId: 'p5b-old-entry', noAudit: true }));
      await assertSucceeds(staffWrite('p5b_super', 'p5b_rec', data));
      await reset('p5b_rec');
    });

    it('владелец: журнал своей клиники про сотрудника чужой — отказ; журнал клиники сотрудника — да', async () => {
      await reset('p5b_owner', 'p5b_otherRec');
      const data = { role: 'Кассир', permissions: CATALOG_ROLES['Кассир'], ...stamp('p5b_owner') };
      await assertFails(staffWrite('p5b_owner', 'p5b_otherRec', data, { audit: { clinic_id: PAID } }));
      await assertSucceeds(staffWrite('p5b_owner', 'p5b_otherRec', data));
      await reset('p5b_otherRec');
    });

    it('владелец переводит в другую клинику: журнал клиники, КУДА переводит, — да; откуда — отказ', async () => {
      await reset('p5b_owner', 'p5b_otherRec');
      const data = { clinic_id: PAID, ...stamp('p5b_owner') };
      await assertFails(staffWrite('p5b_owner', 'p5b_otherRec', data, { audit: { clinic_id: OTHER } }));
      await assertSucceeds(staffWrite('p5b_owner', 'p5b_otherRec', data));
      await reset('p5b_otherRec');
    });

    it('супер: журнал другой клиники — отказ (и записи журнала, и профиля)', async () => {
      await reset('p5b_super', 'p5b_rec');
      const data = { full_name: 'Ресепшен (5б)', ...stamp('p5b_super') };
      await assertFails(staffWrite('p5b_super', 'p5b_rec', data, { audit: { clinic_id: OTHER } }));
      await assertSucceeds(staffWrite('p5b_super', 'p5b_rec', data));
      await reset('p5b_rec');
    });

    it('правка СВОЕГО ФИО главной веткой — тоже с журналом; своя подпись и должность — без журнала', async () => {
      await reset('p5b_super');
      await assertFails(updateDoc(doc(ctx('p5b_super'), 'staff', 'p5b_super'), {
        full_name: 'Супер 5б (новое)', ...stamp('p5b_super'),
      }));
      await assertSucceeds(staffWrite('p5b_super', 'p5b_super', {
        full_name: 'Супер 5б (новое)', ...stamp('p5b_super'),
      }));
      await reset('p5b_super');
      for (const who of ['p5b_super', 'p5b_rec', 'p5b_owner']) {
        await reset(who);
        await assertSucceeds(updateDoc(doc(ctx(who), 'staff', who), {
          signature_png: PNG, position: 'для бланка', ...stamp(who),
        }));
        await reset(who);
      }
    });
  });

  describe('«было/стало» ключей прав — из профиля, а не со слов клиента', () => {
    // [ключ, автор, цель, новое значение]. sessions_valid_after с 5г пишется
    // (sessMarkOk) — его пара проверяется, как остальные; значение — «сейчас»
    // в целых секундах, с автором метки (sessions_valid_after_by).
    const CASES = [
      ['sessions_valid_after', 'p5b_super', 'p5b_rec', () => Math.floor(Date.now() / 1000) - 5],
      ['permissions', 'p5b_super', 'p5b_rec', () => [...CATALOG_ROLES['Ресепшен'], 'lab.refs.approve']],
      ['is_superuser', 'p5b_owner', 'p5b_otherRec', () => true],
      ['is_platform_admin', 'p5b_owner', 'p5b_otherRec', () => true],
      ['disabled', 'p5b_super', 'p5b_rec', () => true],
      ['role_ids', 'p5b_super', 'p5b_rec', () => ['catalog:Кассир']],
      ['clinic_id', 'p5b_owner', 'p5b_otherRec', () => PAID],
      ['salary_percent', 'p5b_super', 'p5b_rec', () => 25],
      ['disabled_kind', 'p5b_super', 'p5b_rec', () => 'deactivated'],
    ];
    it('ключи случаев — все ключи пар (с 5г — и sessions_valid_after)', () => {
      assert.deepEqual(CASES.map(([k]) => k).sort(), [...PAIR_KEYS_5B].sort());
    });
    for (const [k, who, target, val] of CASES) {
      it(`${k}: без пары, с подложным «было», с подложным «стало» — отказ; верная пара — да`, async () => {
        const prev = PROFILES[target][k] ?? null;
        // disabled_kind пишется только вместе с блокировкой (blockOk, ревью 5б);
        // метка сеансов — только с автором (sessMarkOk, 5г).
        const data = {
          ...(k === 'disabled' || k === 'disabled_kind' ? blk(who) : {}),
          ...(k === 'sessions_valid_after' ? { sessions_valid_after_by: who } : {}),
          [k]: val(), ...stamp(who),
        };
        const right = pairsOf(PROFILES[target], data);
        const fakeFrom = prev === true || prev === false ? !prev : 'подлог';
        const variants = [
          { ...right, [k]: undefined },
          { ...right, [k]: pair(fakeFrom, data[k]) },
          { ...right, [k]: pair(prev, 'подлог') },
          { ...right, [k]: { ...right[k], extra: 1 } },
        ];
        for (const changes of variants) {
          for (const x of Object.keys(changes)) if (changes[x] === undefined) delete changes[x];
          await reset(who, target);
          await assertFails(staffWrite(who, target, data, { audit: { changes } }));
        }
        await reset(who, target);
        await assertSucceeds(staffWrite(who, target, data));
        await reset(target);
      });
    }

    it('ключ удаляют — «стало» null; ключа не было — «было» null', async () => {
      await reset('p5b_super', 'p5b_rec');
      await assertFails(staffWrite('p5b_super', 'p5b_rec', { salary_percent: deleteField() },
        { audit: { changes: { salary_percent: pair(10, 0) } } }));
      await assertSucceeds(staffWrite('p5b_super', 'p5b_rec', { salary_percent: deleteField() }));
      await reset('p5b_rec2');
      await assertFails(staffWrite('p5b_super', 'p5b_rec2', { salary_percent: 5 },
        { audit: { changes: { salary_percent: pair(0, 5) } } }));
      await assertSucceeds(staffWrite('p5b_super', 'p5b_rec2', { salary_percent: 5 }));
      await reset('p5b_rec', 'p5b_rec2');
    });
  });

  describe('блокировка — с видом и причиной в каждой ветке', () => {
    // [ветка, автор, цель]: владелец, супер (клиника оплачена), «только
    // просмотр» (супер просроченной клиники).
    const BRANCHES = [
      ['владелец', 'p5b_owner', 'p5b_otherRec'],
      ['супер', 'p5b_super', 'p5b_rec'],
      ['«только просмотр»', 'p5b_lateSuper', 'p5b_lateRec'],
    ];
    const BAD = (who) => [
      ['без вида', { disabled_kind: deleteField() }],
      ['вид не из списка', { disabled_kind: 'fired' }],
      ['без причины', { blocked_reason: deleteField() }],
      ['причина из 2 знаков', { blocked_reason: 'аб' }],
      ['причина длиннее 500', { blocked_reason: 'я'.repeat(501) }],
      // Список из трёх элементов: size() тоже 3 — держит только «is string».
      ['причина не строка', { blocked_reason: ['н', 'а', 'р'] }],
      ['чужой blocked_by', { blocked_by: 'p5b_super2' }],
      ['blocked_at не время сервера', { blocked_at: Timestamp.fromDate(new Date(Date.now() - 60e3)) }],
      ['подложное blocked_by_name', { blocked_by_name: 'Кто-то другой' }],
      ['подложное blocked_by_super', { blocked_by_super: PROFILES[who].is_superuser !== true }],
    ];
    for (const [branch, who, target] of BRANCHES) {
      it(`${branch}: блокировка без вида/причины или с подложными полями — отказ (каждое); верная — да`, async () => {
        for (const [, over] of BAD(who)) {
          await reset(who, target);
          await assertFails(staffWrite(who, target, { ...blk(who, over), ...stamp(who) }));
        }
        await reset(who, target);
        await assertSucceeds(staffWrite(who, target, { ...blk(who), ...stamp(who) }));
        await reset(target);
        // Вид «деактивирован» (увольнение) — тоже.
        await assertSucceeds(staffWrite(who, target, { ...blk(who, { disabled_kind: 'deactivated' }), ...stamp(who) }));
        await reset(target);
      });
    }

    it('«только просмотр»: без записи журнала — отказ; уже отключённого «переотключить» — отказ', async () => {
      await reset('p5b_lateSuper', 'p5b_lateRec', 'p5b_lateBlocked');
      const data = { ...blk('p5b_lateSuper'), ...stamp('p5b_lateSuper') };
      await assertFails(staffWrite('p5b_lateSuper', 'p5b_lateRec', data, { noAudit: true }));
      await assertFails(staffWrite('p5b_lateSuper', 'p5b_lateBlocked', data));
      await assertSucceeds(staffWrite('p5b_lateSuper', 'p5b_lateRec', data));
      await reset('p5b_lateRec', 'p5b_lateBlocked');
    });

    it('«только просмотр»: лишний ключ вместе с блокировкой — отказ', async () => {
      await reset('p5b_lateSuper', 'p5b_lateRec');
      await assertFails(staffWrite('p5b_lateSuper', 'p5b_lateRec', {
        ...blk('p5b_lateSuper'), role: 'Кассир', ...stamp('p5b_lateSuper'),
      }));
      await reset('p5b_lateRec');
    });
  });

  describe('разблокировка — с причиной в записи журнала', () => {
    for (const who of ['p5b_owner', 'p5b_super']) {
      it(`${who}: без причины, с причиной из 2 знаков или не строкой — отказ; с причиной — да`, async () => {
        const data = { disabled: false, ...sessMark(who), ...stamp(who) };
        // Список из трёх элементов: size() у него тоже 3 — держит только «is string».
        for (const audit of [{}, { reason: 'аб' }, { reason: '' }, { reason: ['о', 'ш', 'и'] }]) {
          await reset(who, 'p5b_blocked');
          await assertFails(staffWrite(who, 'p5b_blocked', data, { audit }));
        }
        await reset(who, 'p5b_blocked');
        await assertSucceeds(staffWrite(who, 'p5b_blocked', data, { audit: { reason: 'ошибочная блокировка' } }));
        // Поля блокировки остаются «последней блокировкой».
        const after = await storedDoc('staff', 'p5b_blocked');
        assert.equal(after.disabled, false);
        assert.equal(after.blocked_reason, 'прежняя блокировка');
        await reset('p5b_blocked');
      });
    }

    it('веткой «только просмотр» разблокировать нельзя — и с причиной', async () => {
      await reset('p5b_lateSuper', 'p5b_lateBlocked');
      await assertFails(staffWrite('p5b_lateSuper', 'p5b_lateBlocked', {
        disabled: false, ...sessMark('p5b_lateSuper'), ...stamp('p5b_lateSuper'),
      }, { audit: { reason: 'ошибочная блокировка' } }));
      // Зеркало: тот же супер у оплаченной клиники — главной веткой.
      await reset('p5b_super', 'p5b_blocked');
      await assertSucceeds(staffWrite('p5b_super', 'p5b_blocked', {
        disabled: false, ...sessMark('p5b_super'), ...stamp('p5b_super'),
      }, { audit: { reason: 'ошибочная блокировка' } }));
      await reset('p5b_lateBlocked', 'p5b_blocked');
    });
  });

  // Ревью 5б, находка 1: вид и blocked_* пишутся только на переходе в
  // отключённое состояние (blockOk(o, d, t)). Иначе владелец или супер с
  // любой записью журнала переписывал «кто и когда заблокировал» у уже
  // отключённого, писал их активному и подменял при разблокировке.
  describe('blocked_* — только на переходе в отключённое состояние', () => {
    const FORGE = [
      ['disabled_kind', { disabled_kind: 'deactivated' }],
      ['blocked_reason', { blocked_reason: '' }],
      ['blocked_reason (длинная, «честная»)', { blocked_reason: 'другая причина блокировки' }],
      ['blocked_at', { blocked_at: Timestamp.fromDate(new Date('2020-01-01T00:00:00Z')) }],
      ['blocked_at (время сервера)', { blocked_at: sv() }],
      ['blocked_by', { blocked_by: 'p5b_owner' }],
      ['blocked_by_name', { blocked_by_name: 'Владелец' }],
      ['blocked_by_super', { blocked_by_super: false }],
      ['blocked_by — удалить', { blocked_by: deleteField() }],
    ];
    for (const who of ['p5b_owner', 'p5b_super']) {
      it(`${who}: у уже отключённого blocked_* не переписать (каждый ключ); прочая правка — да`, async () => {
        for (const [, over] of FORGE) {
          await reset(who, 'p5b_blocked');
          await assertFails(staffWrite(who, 'p5b_blocked', { ...over, ...stamp(who) }));
        }
        // «Переблокировать» своими данными — тоже отказ: блокировка уже стоит.
        await reset(who, 'p5b_blocked');
        await assertFails(staffWrite(who, 'p5b_blocked', { ...blk(who), ...stamp(who) }));
        // Зеркало: ФИО отключённого правится.
        await reset(who, 'p5b_blocked');
        await assertSucceeds(staffWrite(who, 'p5b_blocked', { full_name: 'Новое ФИО', ...stamp(who) }));
        const after = await storedDoc('staff', 'p5b_blocked');
        assert.equal(after.blocked_by, 'p5b_super');
        assert.equal(after.blocked_by_super, true);
        await reset('p5b_blocked');
      });

      it(`${who}: активному blocked_* без отключения — отказ (каждый ключ); правка ФИО — да`, async () => {
        // Удалить отсутствующий ключ — не правка (diff пуст), его не берём.
        const onActive = FORGE.filter(([k]) => !k.includes('удалить'));
        for (const [, over] of [...onActive, ['всё сразу, кроме disabled', (() => {
          const { disabled, ...rest } = blk(who); return rest;
        })()]]) {
          await reset(who, 'p5b_rec');
          await assertFails(staffWrite(who, 'p5b_rec', { ...over, ...stamp(who) }));
        }
        await reset(who, 'p5b_rec');
        await assertSucceeds(staffWrite(who, 'p5b_rec', { full_name: 'Новое ФИО', ...stamp(who) }));
        await reset('p5b_rec');
      });

      it(`${who}: разблокировка с подменой blocked_* — отказ (каждый ключ); без подмены — да`, async () => {
        const audit = { reason: 'ошибочная блокировка' };
        for (const [, over] of FORGE) {
          await reset(who, 'p5b_blocked');
          await assertFails(staffWrite(who, 'p5b_blocked', {
            disabled: false, ...sessMark(who), ...over, ...stamp(who),
          }, { audit }));
        }
        await reset(who, 'p5b_blocked');
        await assertSucceeds(staffWrite(who, 'p5b_blocked', {
          disabled: false, ...sessMark(who), ...stamp(who),
        }, { audit }));
        await reset('p5b_blocked');
      });
    }
  });

  describe('создание профиля — с записью журнала', () => {
    const fresh = (who, clinic, role) => ({
      full_name: `Новый (${role})`, email: 'new@clinic.kg', role,
      permissions: CATALOG_ROLES[role], is_superuser: role === 'Супер-админ', disabled: false,
      clinic_id: clinic, created_at: sv(), created_by: who,
      ...(who === 'p5b_owner' ? { is_platform_admin: false } : {}),
    });
    let n = 0;
    const id = (tag) => { n += 1; return `p5b_new_${RUN_5B}_${tag}_${n}`; };
    for (const [who, clinic, role] of [['p5b_super', PAID, 'Кассир'], ['p5b_owner', OTHER, 'Супер-админ']]) {
      it(`${who}: без журнала, с журналом другого сотрудника, клиники или модуля — отказ; с журналом — да`, async () => {
        await reset(who);
        const data = fresh(who, clinic, role);
        await assertFails(setDoc(doc(ctx(who), 'staff', id('raw')), data));
        await assertFails(staffWrite(who, id('noau'), data, { create: true, noAudit: true }));
        await assertFails(staffWrite(who, id('ent'), data, { create: true, audit: { entity_id: 'p5b_rec' } }));
        await assertFails(staffWrite(who, id('mod'), data, { create: true, audit: { module: 'clinics' } }));
        // Журнал не той клиники: владелец пишет в журнал любой клиники, так
        // что отказ — у профиля, а не у записи журнала.
        if (who === 'p5b_owner') {
          await assertFails(staffWrite(who, id('cl'), data, { create: true, audit: { clinic_id: PAID } }));
        }
        await assertSucceeds(staffWrite(who, id('ok'), data, { create: true }));
      });
    }

    it('создание со СТАРОЙ записью журнала про этого сотрудника — отказ (держит !exists)', async () => {
      await reset('p5b_owner');
      const uid = id('old');
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await setDoc(doc(c.firestore(), 'audit', 'p5b-old-create'), {
          clinic_id: OTHER, module: 'staff', entity: 'staff', entity_id: uid, action: 'create',
          created_by: 'p5b_owner', created_at: Timestamp.now(),
        });
      });
      const data = fresh('p5b_owner', OTHER, 'Кассир');
      await assertFails(staffWrite('p5b_owner', uid, data,
        { create: true, auditId: 'p5b-old-create', noAudit: true }));
      await assertSucceeds(staffWrite('p5b_owner', uid, data, { create: true }));
    });
  });

  describe('запись журнала: закрытый набор ключей, session_id — по токену', () => {
    const NOW = Math.floor(Date.now() / 1000) - 60;
    const entry = (uid, over = {}) => ({
      clinic_id: PAID, module: 'patients', entity: 'patient', entity_id: 'pat-1',
      action: 'update', summary: 'Правка карты', changes: { phone: pair('1', '2') },
      created_by: uid, created_by_name: nameOf(uid), created_at: sv(), ...over,
    });
    let n = 0;
    const put = (db, data) => { n += 1; return setDoc(doc(db, 'audit', `p5b-au-${RUN_5B}-${n}`), data); };

    it('все ключи писателей — да; лишний ключ — отказ', async () => {
      await reset('p5b_rec');
      await assertSucceeds(put(ctxAt('p5b_rec', NOW), entry('p5b_rec', {
        reason: 'уточнение', session_id: `p5b_rec__${NOW}`, section: '/patients',
        user_agent: 'Mozilla/5.0', build_id: '2026-12-08-abc', role_change_id: 'r-1',
      })));
      await assertFails(put(ctxAt('p5b_rec', NOW), entry('p5b_rec', { extra: 1 })));
      await assertFails(put(ctxAt('p5b_rec', NOW), entry('p5b_rec', { было: 1 })));
    });

    it('без session_id (старая вкладка, повтор после отказа) — да', async () => {
      await assertSucceeds(put(ctx('p5b_rec'), entry('p5b_rec')));
      await assertSucceeds(put(ctxAt('p5b_rec', NOW), entry('p5b_rec')));
    });

    it('session_id чужого входа или другого сотрудника — отказ; своего — да', async () => {
      await assertFails(put(ctxAt('p5b_rec', NOW), entry('p5b_rec', { session_id: `p5b_rec__${NOW - 3600}` })));
      await assertFails(put(ctxAt('p5b_rec', NOW), entry('p5b_rec', { session_id: `p5b_super__${NOW}` })));
      await assertFails(put(ctxAt('p5b_rec', NOW), entry('p5b_rec', { session_id: `p5b_rec__${NOW}.0` })));
      await assertFails(put(ctxAt('p5b_rec', NOW), entry('p5b_rec', { session_id: NOW })));
      await assertSucceeds(put(ctxAt('p5b_rec', NOW), entry('p5b_rec', { session_id: `p5b_rec__${NOW}` })));
    });

    it('после продления сеанса паролем (новый auth_time) — новый session_id да, прежний — отказ', async () => {
      const LATER = NOW + 30;
      await assertFails(put(ctxAt('p5b_rec', LATER), entry('p5b_rec', { session_id: `p5b_rec__${NOW}` })));
      await assertSucceeds(put(ctxAt('p5b_rec', LATER), entry('p5b_rec', { session_id: `p5b_rec__${LATER}` })));
    });

    it('журнал доступа: session_id своего входа — да, чужого — отказ; без него — да', async () => {
      const al = (uid, over = {}) => ({
        clinic_id: PAID, uid, patient_id: 'pat-1', action: 'view', at: sv(), ...over,
      });
      await assertSucceeds(setDoc(doc(ctxAt('p5b_rec', NOW), 'access_log', `p5b-al-${RUN_5B}-1`),
        al('p5b_rec', { session_id: `p5b_rec__${NOW}` })));
      await assertFails(setDoc(doc(ctxAt('p5b_rec', NOW), 'access_log', `p5b-al-${RUN_5B}-2`),
        al('p5b_rec', { session_id: `p5b_rec__${NOW - 1}` })));
      await assertFails(setDoc(doc(ctxAt('p5b_rec', NOW), 'access_log', `p5b-al-${RUN_5B}-3`),
        al('p5b_rec', { session_id: `p5b_super__${NOW}` })));
      await assertSucceeds(setDoc(doc(ctx('p5b_rec'), 'access_log', `p5b-al-${RUN_5B}-4`), al('p5b_rec')));
      await assertFails(setDoc(doc(ctxAt('p5b_rec', NOW), 'access_log', `p5b-al-${RUN_5B}-5`),
        al('p5b_rec', { section: '/patients' })));
    });
  });

  describe('документ клиники: ключи работы — только с записью журнала этой клиники', () => {
    // Ключи 3.4 ТЗ (session_max_hours — 5г: до него clinicFieldsOk ключ не
    // проверяет, но журнал он требует уже сейчас) и modules_v — вместе с
    // modules (смена версии списка меняет его прочтение).
    const KEYS = [
      // Один состав, без modules_v: его держит именно ключ modules списка.
      ['modules', () => ({ modules: ['dashboard', 'patients'], modules_at: sv() })],
      ['modules_v', () => ({ modules_v: 2, modules_at: sv() })],
      ['active', () => ({ active: false })],
      ['paid_until', () => ({ paid_until: tsIn(90) })],
      ['cash_override_allowed', () => ({ cash_override_allowed: false })],
      ['register_priced_when_cash_closed', () => ({ register_priced_when_cash_closed: true })],
      ['session_max_hours', () => ({ session_max_hours: 14 })],
    ];
    it('ключи случаев — ровно список правил clinicUpdOk()', () => {
      const t = RULES_SRC.replace(/\r\n/g, '\n');
      const m = t.match(/function clinicUpdOk\(id\)\s*\{[\s\S]*?!t\.hasAny\(\[([^\]]*session_max_hours[^\]]*)\]\)/);
      assert.ok(m, 'в firestore.rules нет списка ключей clinicUpdOk(id)');
      const inRules = [...m[1].matchAll(/'([^']+)'/g)].map((x) => x[1]);
      assert.deepEqual(inRules.sort(), KEYS.map(([k]) => k).sort());
    });
    for (const [k, data] of KEYS) {
      it(`${k}: без журнала — отказ; с журналом этой клиники — да`, async () => {
        await resetClinic(OTHER);
        await assertFails(updateDoc(doc(ctx('p5b_owner'), 'clinics', OTHER), data()));
        await assertFails(clinicWrite('p5b_owner', OTHER, data(), { noAudit: true }));
        await assertSucceeds(clinicWrite('p5b_owner', OTHER, data()));
        await resetClinic(OTHER);
      });
    }
    it('журнал другой клиники, про другую клинику, не модуля clinics, СТАРЫЙ — отказ', async () => {
      await resetClinic(OTHER);
      const data = { paid_until: tsIn(120) };
      await assertFails(clinicWrite('p5b_owner', OTHER, data, { audit: { clinic_id: PAID } }));
      await assertFails(clinicWrite('p5b_owner', OTHER, data, { audit: { entity_id: PAID } }));
      await assertFails(clinicWrite('p5b_owner', OTHER, data, { audit: { module: 'staff' } }));
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await setDoc(doc(c.firestore(), 'audit', 'p5b-old-clinic'), {
          clinic_id: OTHER, module: 'clinics', entity: 'clinic', entity_id: OTHER,
          action: 'update', created_by: 'p5b_owner', created_at: Timestamp.now(),
        });
      });
      await assertFails(clinicWrite('p5b_owner', OTHER, data,
        { auditId: 'p5b-old-clinic', noAudit: true }));
      await assertSucceeds(clinicWrite('p5b_owner', OTHER, data));
      await resetClinic(OTHER);
    });
    it('прочие ключи (название, режим оплаты) — без журнала, как раньше', async () => {
      await resetClinic(OTHER);
      await assertSucceeds(updateDoc(doc(ctx('p5b_owner'), 'clinics', OTHER), {
        name: 'Другая (переименована)', reception_payment: 'cashier', ...stamp('p5b_owner'),
      }));
      await resetClinic(OTHER);
    });
    it('супер клиники ключи работы не пишет и с журналом', async () => {
      await resetClinic(PAID);
      await assertFails(clinicWrite('p5b_super', PAID, { paid_until: tsIn(365) }));
      await assertSucceeds(clinicWrite('p5b_owner', PAID, { paid_until: tsIn(365) }));
      await resetClinic(PAID);
    });
  });

  // Точная форма пакетов клиента — сведение правил и клиента 5б. Тесты выше
  // пишут пакет помощником staffWrite (пары на каждый названный ключ, запись
  // журнала без служебных полей). Здесь — ровно то, что кладут
  // staffChange + stageAuditedChange (staff_change.dart, audit_writer.dart)
  // и _writeClinicAudited (clinics_repository.dart): пары только для
  // изменённых ключей, в том числе не ключей прав (role, blocked_*), время
  // сервера в пары не идёт, в записи журнала — summary, created_by_name
  // (full_name.trim() автора), session_id текущего входа, section,
  // user_agent, build_id. Расхождение формы клиента с правилами покажет
  // отказ здесь, а не на проде.
  describe('точная форма пакетов клиента — разрешено', () => {
    const AT = Math.floor(Date.now() / 1000) - 120;
    const meta = (uid, section) => ({
      created_by: uid, created_by_name: nameOf(uid) || uid, created_at: sv(),
      session_id: `${uid}__${AT}`, section,
      user_agent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)', build_id: '2026-12-08-p5b',
    });
    let n = 0;
    const aid = () => { n += 1; return `p5b-cl-${RUN_5B}-${n}`; };
    // stageAuditedChange: документ с change_id и запись журнала с тем же id.
    const pack = (uid, coll, id, data, entry, create = false) => {
      const d = ctxAt(uid, AT);
      const a = aid();
      const b = writeBatch(d);
      if (create) b.set(doc(d, coll, id), { ...data, change_id: a });
      else b.update(doc(d, coll, id), { ...data, change_id: a });
      b.set(doc(d, 'audit', a), entry);
      return b.commit();
    };
    const staffEntry = (who, uid, clinic, action, summary, changes, extra = {}) => ({
      clinic_id: clinic, module: 'staff', entity: 'staff', entity_id: uid, action, summary,
      ...(Object.keys(changes).length ? { changes } : {}), ...extra, ...meta(who, '/staff'),
    });
    // staffBlockFields: время сервера — только в профиле, в парах его нет.
    const clientBlock = (who, kind, reason) => ({
      disabled: true, disabled_kind: kind, blocked_reason: reason, blocked_at: sv(),
      blocked_by: who, blocked_by_name: nameOf(who),
      blocked_by_super: PROFILES[who].is_superuser === true,
    });
    const blockPairs = (who, kind, reason, prev) => ({
      disabled: pair(prev.disabled ?? null, true),
      disabled_kind: pair(prev.disabled_kind ?? null, kind),
      blocked_reason: pair(prev.blocked_reason ?? null, reason),
      blocked_by: pair(prev.blocked_by ?? null, who),
      blocked_by_name: pair(prev.blocked_by_name ?? null, nameOf(who)),
      blocked_by_super: pair(prev.blocked_by_super ?? null, PROFILES[who].is_superuser === true),
    });

    it('создание сотрудника супером (StaffRepository.createStaff)', async () => {
      await reset('p5b_super');
      const uid = `p5b_cl_${RUN_5B}_staff`;
      const profile = {
        full_name: 'Новый Кассир', email: 'kassir@clinic.kg', role: 'Кассир',
        permissions: CATALOG_ROLES['Кассир'], is_superuser: false, disabled: false, clinic_id: PAID,
      };
      await assertSucceeds(pack('p5b_super', 'staff', uid,
        { ...profile, created_at: sv(), created_by: 'p5b_super' },
        staffEntry('p5b_super', uid, PAID, 'create',
          'Заведён сотрудник «Новый Кассир» (kassir@clinic.kg), роль: Кассир',
          Object.fromEntries(Object.entries(profile).map(([k, v]) => [k, pair(null, v)]))),
        true));
    });

    it('владелец заводит администратора клиники (ClinicsRepository.createClinicAdmin)', async () => {
      await reset('p5b_owner');
      const uid = `p5b_cl_${RUN_5B}_admin`;
      const profile = {
        full_name: 'Админ Другой', email: 'admin@other.kg', role: 'Супер-админ',
        is_superuser: true, disabled: false, clinic_id: OTHER, is_platform_admin: false,
        permissions: CATALOG_ROLES['Супер-админ'],
      };
      await assertSucceeds(pack('p5b_owner', 'staff', uid,
        { ...profile, created_at: sv(), created_by: 'p5b_owner' },
        staffEntry('p5b_owner', uid, OTHER, 'create',
          'Заведён администратор клиники «Админ Другой» (admin@other.kg)',
          Object.fromEntries(Object.entries(profile).map(([k, v]) => [k, pair(null, v)]))),
        true));
    });

    it('смена роли супером (updateRole): все три поля в профиле, пары — только изменённых', async () => {
      await reset('p5b_super', 'p5b_rec');
      const prev = await storedDoc('staff', 'p5b_rec');
      await assertSucceeds(pack('p5b_super', 'staff', 'p5b_rec', {
        role: 'Кассир', permissions: CATALOG_ROLES['Кассир'], is_superuser: false,
        ...stamp('p5b_super'),
      }, staffEntry('p5b_super', 'p5b_rec', PAID, 'role_change',
        'Роль сотрудника «…»: «Ресепшен» → «Кассир»', {
          role: pair(prev.role, 'Кассир'),
          permissions: pair(prev.permissions, CATALOG_ROLES['Кассир']),
        })));
      await reset('p5b_rec');
    });

    it('права (updatePermissions) и ставка (setSalaryPercent: задать и снять)', async () => {
      await reset('p5b_super', 'p5b_rec');
      const prev = await storedDoc('staff', 'p5b_rec');
      const perms = [...prev.permissions, 'reports.view'];
      await assertSucceeds(pack('p5b_super', 'staff', 'p5b_rec',
        { permissions: perms, ...stamp('p5b_super') },
        staffEntry('p5b_super', 'p5b_rec', PAID, 'update',
          'Права сотрудника «…»: добавлено 1, снято 0',
          { permissions: pair(prev.permissions, perms) })));
      await assertSucceeds(pack('p5b_super', 'staff', 'p5b_rec',
        { salary_percent: 25, ...stamp('p5b_super') },
        staffEntry('p5b_super', 'p5b_rec', PAID, 'update', 'Ставка процента «…»: 25%',
          { salary_percent: pair(10, 25) })));
      await assertSucceeds(pack('p5b_super', 'staff', 'p5b_rec',
        { salary_percent: deleteField(), ...stamp('p5b_super') },
        staffEntry('p5b_super', 'p5b_rec', PAID, 'update', 'Снята ставка процента — «…»',
          { salary_percent: pair(25, null) })));
      assert.equal((await storedDoc('staff', 'p5b_rec')).salary_percent, undefined);
      await reset('p5b_rec');
    });

    for (const [branch, who, target, clinic, kind] of [
      ['супер (главная ветка)', 'p5b_super', 'p5b_rec', PAID, 'blocked'],
      ['владелец, чужая клиника', 'p5b_owner', 'p5b_otherRec', OTHER, 'deactivated'],
      ['«только просмотр»', 'p5b_lateSuper', 'p5b_lateRec', LATE, 'deactivated'],
    ]) {
      it(`блокировка (StaffRepository.block) — ${branch}`, async () => {
        await reset(who, target);
        const prev = await storedDoc('staff', target);
        const reason = '  уволен по собственному желанию  '.trim();
        await assertSucceeds(pack(who, 'staff', target,
          { ...clientBlock(who, kind, reason), ...stamp(who) },
          staffEntry(who, target, clinic, kind === 'blocked' ? 'block' : 'deactivate',
            `${kind === 'blocked' ? 'Блокировка' : 'Деактивация'}: «…»`,
            blockPairs(who, kind, reason, prev), { reason })));
        await reset(target);
      });
    }

    it('повторная блокировка после разблокировки — пары от прежней блокировки', async () => {
      await reset('p5b_super', 'p5b_blocked');
      const prev = await storedDoc('staff', 'p5b_blocked');
      // С 5г разблокировка — со свежей меткой и её парой (форма клиента 5г).
      const m1 = sessMark('p5b_super');
      await assertSucceeds(pack('p5b_super', 'staff', 'p5b_blocked',
        { disabled: false, ...m1, ...stamp('p5b_super') },
        staffEntry('p5b_super', 'p5b_blocked', PAID, 'unblock', 'Доступ восстановлен: «…»',
          {
            disabled: pair(true, false),
            sessions_valid_after: pair(prev.sessions_valid_after ?? null, m1.sessions_valid_after),
          }, { reason: 'ошибочная блокировка' })));
      const mid = await storedDoc('staff', 'p5b_blocked');
      const reason = 'повторное нарушение';
      await assertSucceeds(pack('p5b_super', 'staff', 'p5b_blocked',
        { ...clientBlock('p5b_super', 'deactivated', reason), ...stamp('p5b_super') },
        staffEntry('p5b_super', 'p5b_blocked', PAID, 'deactivate', 'Деактивация: «…»', {
          disabled: pair(false, true),
          disabled_kind: pair(mid.disabled_kind, 'deactivated'),
          blocked_reason: pair(prev.blocked_reason, reason),
        }, { reason })));
      await reset('p5b_blocked');
    });

    it('разблокировка (StaffRepository.unblock) — владелец и супер', async () => {
      for (const who of ['p5b_owner', 'p5b_super']) {
        await reset(who, 'p5b_blocked');
        // С 5г — со свежей меткой и её парой (форма клиента 5г).
        const m = sessMark(who);
        await assertSucceeds(pack(who, 'staff', 'p5b_blocked',
          { disabled: false, ...m, ...stamp(who) },
          staffEntry(who, 'p5b_blocked', PAID, 'unblock', 'Доступ восстановлен: «…»', {
            disabled: pair(true, false),
            sessions_valid_after: pair(null, m.sessions_valid_after),
          }, { reason: 'ошибочная блокировка' })));
      }
      await reset('p5b_blocked');
    });

    it('«Моя подпись»: своя ветка без журнала, следом logAudit в журнал своей клиники', async () => {
      await reset('p5b_rec');
      const d = ctxAt('p5b_rec', AT);
      await assertSucceeds(updateDoc(doc(d, 'staff', 'p5b_rec'), {
        signature_png: PNG, position: 'Администратор', ...stamp('p5b_rec'),
      }));
      await assertSucceeds(setDoc(doc(d, 'audit', aid()), {
        clinic_id: PAID, module: 'staff', entity: 'staff', entity_id: 'p5b_rec', action: 'update',
        summary: 'Обновлены реквизиты для бланков (подпись/должность)', ...meta('p5b_rec', '/signature'),
      }));
      await reset('p5b_rec');
    });

    it('logAudit любого модуля — с причиной, парой from/to и полями сеанса', async () => {
      await reset('p5b_rec');
      await assertSucceeds(setDoc(doc(ctxAt('p5b_rec', AT), 'audit', aid()), {
        clinic_id: PAID, module: 'analyses', entity: 'analysis', entity_id: 'an-1',
        action: 'update', summary: 'Правка результата',
        changes: { result: pair('5.1', '5.3') }, reason: 'опечатка',
        ...meta('p5b_rec', '/analyses'),
      }));
    });

    describe('документ клиники (ClinicsRepository._writeClinicAudited)', () => {
      const clinicEntry = (cid, action, summary, changes) => ({
        clinic_id: cid, module: 'clinics', entity: 'clinic', entity_id: cid, action, summary,
        ...(changes ? { changes } : {}), ...meta('p5b_owner', '/clinics'),
      });
      it('создание клиники пакетом с журналом', async () => {
        await reset('p5b_owner');
        const cid = `p5b-cl-${RUN_5B}-new`;
        await assertSucceeds(pack('p5b_owner', 'clinics', cid, {
          name: 'Новая', type: 'general', subtitle: 'Многопрофильная', modules: ['dashboard', 'patients'],
          modules_v: 2, modules_at: sv(), active: true, created_at: sv(), created_by: 'p5b_owner',
        }, clinicEntry(cid, 'create', 'Создана клиника «Новая»', {
          name: pair(null, 'Новая'), type: pair(null, 'general'),
          modules: pair(null, ['dashboard', 'patients']), active: pair(null, true),
        }), true));
      });
      it('модули, оплата, приостановка, касса, реквизиты — каждое пакетом', async () => {
        await reset('p5b_owner');
        await resetClinic(OTHER);
        const up = { updated_by: 'p5b_owner', updated_at: sv() };
        await assertSucceeds(pack('p5b_owner', 'clinics', OTHER,
          { modules: ['dashboard', 'patients'], modules_v: 2, modules_at: sv(), ...up },
          clinicEntry(OTHER, 'update', 'Модули клиники: …',
            { modules: pair(null, ['dashboard', 'patients']) })));
        await assertSucceeds(pack('p5b_owner', 'clinics', OTHER, { paid_until: tsIn(60), ...up },
          clinicEntry(OTHER, 'update', 'Оплата клиники: …', { paid_until: pair('2026-12-01', '2027-02-06') })));
        await assertSucceeds(pack('p5b_owner', 'clinics', OTHER, { paid_until: deleteField(), ...up },
          clinicEntry(OTHER, 'update', 'Оплата клиники: …', { paid_until: pair('2027-02-06', null) })));
        await assertSucceeds(pack('p5b_owner', 'clinics', OTHER, { active: false, ...up },
          clinicEntry(OTHER, 'status_change', 'Клиника приостановлена', { active: pair(true, false) })));
        await assertSucceeds(pack('p5b_owner', 'clinics', OTHER,
          { cash_override_allowed: false, register_priced_when_cash_closed: true, ...up },
          clinicEntry(OTHER, 'update', 'Касса клиники: …', {
            cash_override_allowed: pair(true, false), register_priced_when_cash_closed: pair(false, true),
          })));
        await assertSucceeds(pack('p5b_owner', 'clinics', OTHER,
          { name: 'Другая (5б, переим.)', address: 'Бишкек', ...up },
          clinicEntry(OTHER, 'update', 'Изменена клиника — …', {
            name: pair('Другая (5б)', 'Другая (5б, переим.)'), address: pair(null, 'Бишкек'),
          })));
        await resetClinic(OTHER);
      });
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// ФАЗА 5в «Ибн Сина»: история входов, последний вход, приглашение, телефон,
// фото и факсимиле (docs/ibn_sina/PHASE5_TZ.md 3.1, 3.2, 4.3, 4.9 «5в»).
//
// Каждый «запрещено» — с зеркальным «разрешено» в том же тесте: тот же автор,
// тот же документ, одно отличие. Отказы записи staff на эмуляторе часто
// приходят пределом 1000 выражений (вычисляются все ветки), поэтому ключевые
// условия доказаны ещё и мутантами (budget.md, «Фаза 5в»).
// ─────────────────────────────────────────────────────────────────────────────
describe('Фаза 5в «Ибн Сина»: входы, последний вход, приглашение, фото и факсимиле', () => {
  const A = 'p5v-a';
  const B = 'p5v-b';
  const LATE = 'p5v-late';
  const SUSP = 'p5v-susp';
  const sv = serverTimestamp;
  const PNG = 'iVBORw0KGgo=';
  const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0 Safari/537.36';
  const BUILD = '2026-12-08T10:00:00Z-abc1234';

  const PROFILES = {
    p5v_super: catalogStaff(A, 'Супер-админ', { is_platform_admin: false, full_name: 'Супер 5в' }),
    p5v_owner: catalogStaff(A, 'Супер-админ', {
      is_platform_admin: true, permissions: ['clinics.manage'], full_name: 'Владелец 5в',
    }),
    p5v_rec: catalogStaff(A, 'Ресепшен'),
    p5v_lab: catalogStaff(A, 'Лаборант'),
    p5v_doc: catalogStaff(A, 'Врач'),
    p5v_doc2: catalogStaff(A, 'Врач'),
    // Держатель staff.manage постоянным кодом (роль «Управляющий клиникой» —
    // 5д; правила 5в уже пускают его к входам и фото своей клиники).
    p5v_mgr: catalogStaff(A, 'Ресепшен', {
      permissions: [...CATALOG_ROLES['Ресепшен'], 'staff.manage'],
    }),
    p5v_invited: catalogStaff(A, 'Кассир', { invited_at: Timestamp.now() }),
    p5v_blocked: catalogStaff(A, 'Ресепшен', {
      disabled: true, disabled_kind: 'blocked', blocked_reason: 'прежняя блокировка',
      blocked_at: Timestamp.now(), blocked_by: 'p5v_super', blocked_by_name: 'Супер 5в',
      blocked_by_super: true,
    }),
    p5v_otherSuper: catalogStaff(B, 'Супер-админ', { is_platform_admin: false }),
    p5v_otherLab: catalogStaff(B, 'Лаборант'),
    p5v_otherRec: catalogStaff(B, 'Ресепшен'),
    p5v_lateRec: catalogStaff(LATE, 'Ресепшен'),
    p5v_suspRec: catalogStaff(SUSP, 'Ресепшен'),
  };
  const CLINICS = {
    [A]: { name: 'Клиника 5в', active: true, paid_until: tsIn(30) },
    [B]: { name: 'Другая 5в', active: true, paid_until: tsIn(30) },
    [LATE]: { name: 'Просрочена 5в', active: true, paid_until: tsIn(-10) },
    [SUSP]: { name: 'Приостановлена 5в', active: false, paid_until: tsIn(30) },
  };
  const reset = (...uids) => testEnv.withSecurityRulesDisabled(async (c) => {
    for (const u of uids) await setDoc(doc(c.firestore(), 'staff', u), PROFILES[u]);
  });
  /** staff_media/<uid>: данные — положить, null — убрать документ. */
  const media = (uid, data) => testEnv.withSecurityRulesDisabled(async (c) => {
    const ref = doc(c.firestore(), 'staff_media', uid);
    if (data == null) await deleteDoc(ref); else await setDoc(ref, data);
  });
  const stamp = (who) => ({ updated_by: who, updated_at: sv() });
  const mediaDoc = (who, uid, over = {}) => {
    const d = { clinic_id: PROFILES[uid].clinic_id, ...stamp(who), ...over };
    for (const k of Object.keys(d)) if (d[k] === undefined) delete d[k];
    return d;
  };
  const setMedia = (who, uid, data) => setDoc(doc(ctx(who), 'staff_media', uid), data);
  const updMedia = (who, uid, data) => updateDoc(doc(ctx(who), 'staff_media', uid), data);

  // Время входа: своё на каждый вызов. id записи — uid__auth_time, а запись
  // входа неизменна: before() убирает записи прежнего прогона в том же
  // эмуляторе (прогон мутантов), иначе «свой вход — да» наткнулся бы на них.
  let authSeq = 0;
  const AUTH_BASE = Math.floor(Date.now() / 1000) - 3600;
  const nextAuth = () => AUTH_BASE + (++authSeq);
  const ev = (uid, authTime, over = {}) => {
    const d = {
      uid, clinic_id: PROFILES[uid].clinic_id, auth_time: authTime, at: sv(), outcome: 'ok',
      user_agent: UA, build_id: BUILD, platform: 'web', ...over,
    };
    for (const k of Object.keys(d)) if (d[k] === undefined) delete d[k];
    return d;
  };
  /** Запись входа от имени who с токеном auth_time = authTime. */
  const logIn = (who, authTime, data, id = `${who}__${authTime}`) =>
    setDoc(doc(ctxAt(who, authTime), 'login_events', id), data);

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      for (const [id, d] of Object.entries(CLINICS)) await setDoc(doc(c.firestore(), 'clinics', id), d);
    });
    await reset(...Object.keys(PROFILES));
    for (const u of Object.keys(PROFILES)) await media(u, null);
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const all = await getDocs(collection(c.firestore(), 'login_events'));
      for (const d of all.docs) if (d.id.startsWith('p5v_')) await deleteDoc(d.ref);
    });
  });

  // ── фото и факсимиле: staff_media ──────────────────────────────────────────

  // ПЕРВЫЙ тест 5в (ТЗ 4.3, Р17): срабатывает ли `resource == null` на get
  // отсутствующего документа. Своя клиника — «нет» (запрос проходит,
  // документа нет), а не отказ; чужая — отказ.
  it('лаборант читает ОТСУТСТВУЮЩИЙ staff_media своей клиники — «нет»; чужой клиники — отказ', async () => {
    await media('p5v_doc', null);
    const snap = await assertSucceeds(getDoc(doc(ctx('p5v_lab'), 'staff_media', 'p5v_doc')));
    assert.equal(snap.exists(), false);
    await assertFails(getDoc(doc(ctx('p5v_otherLab'), 'staff_media', 'p5v_doc')));
    await assertFails(getDoc(doc(ctx('p5v_otherSuper'), 'staff_media', 'p5v_doc')));
    // Отключённый своей клиники — тоже отказ (isActive).
    await assertFails(getDoc(doc(ctx('p5v_blocked'), 'staff_media', 'p5v_doc')));
  });

  it('лаборант читает факсимиле подписанта своей клиники; чужая клиника — отказ; владелец платформы — да', async () => {
    await media('p5v_doc', { clinic_id: A, signature_png: PNG, updated_by: 'p5v_doc', updated_at: Timestamp.now() });
    const snap = await assertSucceeds(getDoc(doc(ctx('p5v_lab'), 'staff_media', 'p5v_doc')));
    assert.equal(snap.data().signature_png, PNG);
    await assertFails(getDoc(doc(ctx('p5v_otherLab'), 'staff_media', 'p5v_doc')));
    await assertFails(getDoc(doc(ctx('p5v_otherSuper'), 'staff_media', 'p5v_doc')));
    await assertFails(getDoc(doc(ctx('p5v_blocked'), 'staff_media', 'p5v_doc')));
    await assertSucceeds(getDoc(doc(ctx('p5v_owner'), 'staff_media', 'p5v_doc')));
    // Владелец платформы — и документ ЧУЖОЙ ему клиники (isPlatform).
    await media('p5v_otherLab', { clinic_id: B, photo_png: PNG, updated_by: 'p5v_otherLab', updated_at: Timestamp.now() });
    await assertSucceeds(getDoc(doc(ctx('p5v_owner'), 'staff_media', 'p5v_otherLab')));
    await assertFails(getDoc(doc(ctx('p5v_lab'), 'staff_media', 'p5v_otherLab')));
    await media('p5v_otherLab', null);
    // Список своей клиники — да; чужой — отказ.
    await assertSucceeds(getDocs(query(collection(ctx('p5v_lab'), 'staff_media'),
      where('clinic_id', '==', A))));
    await assertFails(getDocs(query(collection(ctx('p5v_otherLab'), 'staff_media'),
      where('clinic_id', '==', A))));
    await media('p5v_doc', null);
  });

  it('сам: фото и подпись — создание и правка; подлог автора, времени, клиники, лишний ключ — отказ', async () => {
    await media('p5v_doc', null);
    const full = (over = {}) => mediaDoc('p5v_doc', 'p5v_doc', { photo_png: PNG, signature_png: PNG, ...over });
    await assertFails(setMedia('p5v_doc', 'p5v_doc', full({ updated_by: 'p5v_lab' })));
    await assertFails(setMedia('p5v_doc', 'p5v_doc', full({ updated_at: Timestamp.now() })));
    await assertFails(setMedia('p5v_doc', 'p5v_doc', full({ updated_at: undefined })));
    await assertFails(setMedia('p5v_doc', 'p5v_doc', full({ clinic_id: B })));
    await assertFails(setMedia('p5v_doc', 'p5v_doc', full({ note: 'лишний' })));
    await assertSucceeds(setMedia('p5v_doc', 'p5v_doc', full()));
    // Правка: новая подпись — да; подлог автора — отказ.
    await assertFails(updMedia('p5v_doc', 'p5v_doc', {
      signature_png: 'iVBORw0KGgoBBBB=', updated_by: 'p5v_lab', updated_at: sv(),
    }));
    await assertSucceeds(updMedia('p5v_doc', 'p5v_doc', { signature_png: 'iVBORw0KGgoBBBB=', ...stamp('p5v_doc') }));
    // Стереть — записать null (удаления нет).
    await assertSucceeds(updMedia('p5v_doc', 'p5v_doc', {
      signature_png: null, photo_png: null, ...stamp('p5v_doc'),
    }));
    await media('p5v_doc', null);
  });

  it('фото больше 150 000 знаков, подпись от 262 144 — отказ; ровно на пределе — да', async () => {
    await media('p5v_doc', null);
    await assertFails(setMedia('p5v_doc', 'p5v_doc',
      mediaDoc('p5v_doc', 'p5v_doc', { photo_png: 'A'.repeat(150001) })));
    await assertSucceeds(setMedia('p5v_doc', 'p5v_doc',
      mediaDoc('p5v_doc', 'p5v_doc', { photo_png: 'A'.repeat(150000) })));
    await assertFails(updMedia('p5v_doc', 'p5v_doc', { signature_png: 'A'.repeat(262144), ...stamp('p5v_doc') }));
    await assertSucceeds(updMedia('p5v_doc', 'p5v_doc', { signature_png: 'A'.repeat(262143), ...stamp('p5v_doc') }));
    // Не строка — отказ (список: у него тоже есть size()); администратору —
    // тот же предел фото.
    await assertFails(updMedia('p5v_doc', 'p5v_doc', { photo_png: ['a', 'b'], ...stamp('p5v_doc') }));
    await assertFails(updMedia('p5v_doc', 'p5v_doc', { signature_png: ['a', 'b'], ...stamp('p5v_doc') }));
    await assertFails(updMedia('p5v_super', 'p5v_doc', { photo_png: 'A'.repeat(150001), ...stamp('p5v_super') }));
    await assertSucceeds(updMedia('p5v_super', 'p5v_doc', { photo_png: PNG, ...stamp('p5v_super') }));
    await media('p5v_doc', null);
  });

  for (const who of ['p5v_super', 'p5v_mgr', 'p5v_owner']) {
    it(`${who}: фото сотрудника — создание и правка; ЧУЖОЕ факсимиле — нет (создание, правка, стереть)`, async () => {
      await media('p5v_doc', null);
      await assertFails(setMedia(who, 'p5v_doc', mediaDoc(who, 'p5v_doc', { photo_png: PNG, signature_png: PNG })));
      await assertFails(setMedia(who, 'p5v_doc', mediaDoc(who, 'p5v_doc', { photo_png: PNG, signature_png: null })));
      await assertSucceeds(setMedia(who, 'p5v_doc', mediaDoc(who, 'p5v_doc', { photo_png: PNG })));
      await assertFails(updMedia(who, 'p5v_doc', { signature_png: PNG, ...stamp(who) }));
      await assertSucceeds(updMedia(who, 'p5v_doc', { photo_png: 'iVBORw0KGgoCCCC=', ...stamp(who) }));
      // Документ с подписью самого врача: фото поверх — да; подмена и
      // стирание подписи, «перезапись целиком» без подписи — нет.
      await media('p5v_doc', {
        clinic_id: A, signature_png: PNG, updated_by: 'p5v_doc', updated_at: Timestamp.now(),
      });
      await assertFails(updMedia(who, 'p5v_doc', { signature_png: 'iVBORw0KGgoDDDD=', ...stamp(who) }));
      await assertFails(updMedia(who, 'p5v_doc', { signature_png: null, ...stamp(who) }));
      await assertFails(setMedia(who, 'p5v_doc', mediaDoc(who, 'p5v_doc', { photo_png: PNG })));
      await assertSucceeds(updMedia(who, 'p5v_doc', { photo_png: PNG, ...stamp(who) }));
      await media('p5v_doc', null);
    });
  }

  // Владелец платформы — и в ЧУЖОЙ ему клинике (isPlatform в mediaAdmin):
  // фото — да, факсимиле — нет. В своей домашней его пускает и isSuper().
  it('владелец платформы: фото сотрудника чужой клиники — да; его факсимиле — нет', async () => {
    await media('p5v_otherLab', null);
    const mk = (over) => mediaDoc('p5v_owner', 'p5v_otherLab', over);
    await assertFails(setMedia('p5v_owner', 'p5v_otherLab', mk({ photo_png: PNG, signature_png: PNG })));
    await assertSucceeds(setMedia('p5v_owner', 'p5v_otherLab', mk({ photo_png: PNG })));
    await assertFails(updMedia('p5v_owner', 'p5v_otherLab', { signature_png: PNG, ...stamp('p5v_owner') }));
    await assertSucceeds(updMedia('p5v_owner', 'p5v_otherLab', { photo_png: 'iVBORw0KGgoEEEE=', ...stamp('p5v_owner') }));
    await media('p5v_otherLab', null);
  });

  // Ревью 5в: администратор клиники трогает фото только тех, чей профиль он
  // вправе править. Профиль владельца платформы супер клиники не трогает ни
  // одной веткой staff — и его фото тоже; держатель staff.manage (5д) не
  // трогает супера — и фото супера тоже.
  it('фото владельца платформы: супер его клиники — нет (создать, правка, стереть); сам владелец — да', async () => {
    await media('p5v_owner', null);
    await assertFails(setMedia('p5v_super', 'p5v_owner', mediaDoc('p5v_super', 'p5v_owner', { photo_png: PNG })));
    await assertFails(setDoc(doc(ctx('p5v_super'), 'staff_media', 'p5v_owner'),
      mediaDoc('p5v_super', 'p5v_owner', { photo_png: 'HIJACK' }), { merge: true }));
    await assertFails(setMedia('p5v_mgr', 'p5v_owner', mediaDoc('p5v_mgr', 'p5v_owner', { photo_png: PNG })));
    await assertSucceeds(setMedia('p5v_owner', 'p5v_owner', mediaDoc('p5v_owner', 'p5v_owner', { photo_png: PNG })));
    await assertFails(updMedia('p5v_super', 'p5v_owner', { photo_png: 'iVBORw0KGgoHHHH=', ...stamp('p5v_super') }));
    await assertFails(updMedia('p5v_super', 'p5v_owner', { photo_png: null, ...stamp('p5v_super') }));
    await assertFails(updMedia('p5v_mgr', 'p5v_owner', { photo_png: null, ...stamp('p5v_mgr') }));
    await assertSucceeds(updMedia('p5v_owner', 'p5v_owner', { photo_png: null, ...stamp('p5v_owner') }));
    // Тот же супер — фото рядового сотрудника той же клиники: да (зеркало).
    await media('p5v_doc', null);
    await assertSucceeds(setMedia('p5v_super', 'p5v_doc', mediaDoc('p5v_super', 'p5v_doc', { photo_png: PNG })));
    await assertSucceeds(setDoc(doc(ctx('p5v_super'), 'staff_media', 'p5v_doc'),
      mediaDoc('p5v_super', 'p5v_doc', { photo_png: 'iVBORw0KGgoHHHH=' }), { merge: true }));
    await media('p5v_doc', null);
    await media('p5v_owner', null);
  });

  it('фото супера: держатель staff.manage — нет (создать, правка); супер — фото держателя staff.manage — да', async () => {
    await media('p5v_super', null);
    await media('p5v_mgr', null);
    await assertFails(setMedia('p5v_mgr', 'p5v_super', mediaDoc('p5v_mgr', 'p5v_super', { photo_png: PNG })));
    await assertSucceeds(setMedia('p5v_super', 'p5v_mgr', mediaDoc('p5v_super', 'p5v_mgr', { photo_png: PNG })));
    await media('p5v_super', { clinic_id: A, photo_png: PNG, updated_by: 'p5v_super', updated_at: Timestamp.now() });
    await assertFails(updMedia('p5v_mgr', 'p5v_super', { photo_png: null, ...stamp('p5v_mgr') }));
    await assertSucceeds(updMedia('p5v_super', 'p5v_mgr', { photo_png: null, ...stamp('p5v_super') }));
    // Держатель staff.manage — фото рядового сотрудника: да (тот же автор).
    await media('p5v_doc', null);
    await assertSucceeds(setMedia('p5v_mgr', 'p5v_doc', mediaDoc('p5v_mgr', 'p5v_doc', { photo_png: PNG })));
    await media('p5v_super', null);
    await media('p5v_mgr', null);
    await media('p5v_doc', null);
  });

  it('фото: рядовой сотрудник чужое — нет, своё — да; супер ЧУЖОЙ клиники — нет, своей — да', async () => {
    await media('p5v_doc', null);
    await media('p5v_rec', null);
    await assertFails(setMedia('p5v_rec', 'p5v_doc', mediaDoc('p5v_rec', 'p5v_doc', { photo_png: PNG })));
    await assertSucceeds(setMedia('p5v_rec', 'p5v_rec', mediaDoc('p5v_rec', 'p5v_rec', { photo_png: PNG })));
    await assertFails(setMedia('p5v_otherSuper', 'p5v_doc',
      mediaDoc('p5v_otherSuper', 'p5v_doc', { photo_png: PNG })));
    await assertFails(setMedia('p5v_otherSuper', 'p5v_doc',
      mediaDoc('p5v_otherSuper', 'p5v_doc', { photo_png: PNG, clinic_id: B })));
    await assertSucceeds(setMedia('p5v_super', 'p5v_doc', mediaDoc('p5v_super', 'p5v_doc', { photo_png: PNG })));
    await media('p5v_doc', null);
    await media('p5v_rec', null);
  });

  it('отключённый не пишет себе фото; включённый — да', async () => {
    await media('p5v_blocked', null);
    await media('p5v_rec', null);
    await assertFails(setMedia('p5v_blocked', 'p5v_blocked',
      mediaDoc('p5v_blocked', 'p5v_blocked', { photo_png: PNG })));
    await assertSucceeds(setMedia('p5v_rec', 'p5v_rec', mediaDoc('p5v_rec', 'p5v_rec', { photo_png: PNG })));
    await media('p5v_rec', null);
  });

  it('удаление staff_media — отказ всем (сам, супер, владелец); стереть полем null — да', async () => {
    await media('p5v_doc', { clinic_id: A, photo_png: PNG, updated_by: 'p5v_doc', updated_at: Timestamp.now() });
    for (const who of ['p5v_doc', 'p5v_super', 'p5v_owner']) {
      await assertFails(deleteDoc(doc(ctx(who), 'staff_media', 'p5v_doc')));
    }
    await assertSucceeds(updMedia('p5v_doc', 'p5v_doc', { photo_png: null, ...stamp('p5v_doc') }));
    await media('p5v_doc', null);
  });

  // ── история входов: login_events ───────────────────────────────────────────

  it('свой вход — да; чужой uid, чужой auth_time, чужой id, время не сервера, лишний ключ — отказ', async () => {
    let t = nextAuth();
    await assertFails(logIn('p5v_rec', t, ev('p5v_lab', t), `p5v_lab__${t}`));
    await assertFails(logIn('p5v_rec', t, ev('p5v_lab', t)));
    t = nextAuth();
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t - 1)));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t - 1), `p5v_rec__${t - 1}`));
    t = nextAuth();
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t), `p5v_rec__${t + 1}`));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t), `p5v_lab__${t}`));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t), `p5v_rec_${t}`));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { at: Timestamp.now() })));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { ip: '10.0.0.1' })));
    await assertSucceeds(logIn('p5v_rec', t, ev('p5v_rec', t)));
  });

  it('ключи записи входа: каждый обязателен; user_agent ≤ 300, build_id ≤ 80, platform из списка, клиника своя', async () => {
    const t = nextAuth();
    for (const k of ['uid', 'clinic_id', 'auth_time', 'at', 'outcome', 'user_agent', 'build_id', 'platform']) {
      await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { [k]: undefined })));
    }
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { user_agent: 'x'.repeat(301) })));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { user_agent: ['x', 'y', 'z'] })));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { build_id: 'x'.repeat(81) })));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { build_id: ['x', 'y', 'z'] })));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { platform: 'android' })));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { clinic_id: B })));
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { outcome: 'failed' })));
    await assertSucceeds(logIn('p5v_rec', t, ev('p5v_rec', t, {
      user_agent: 'x'.repeat(300), build_id: 'x'.repeat(80), platform: 'windows',
    })));
  });

  it('токен без auth_time — отказ; с ним — да', async () => {
    const noClaim = testEnv.authenticatedContext('p5v_lab', { auth_time: undefined }).firestore();
    await assertFails(setDoc(doc(noClaim, 'login_events', 'p5v_lab__0'), ev('p5v_lab', 0)));
    await assertFails(setDoc(doc(noClaim, 'login_events', 'p5v_lab__undefined'), ev('p5v_lab', 0)));
    const t = nextAuth();
    await assertSucceeds(logIn('p5v_lab', t, ev('p5v_lab', t)));
  });

  it('исход: «ok» у отключённого и «blocked» у включённого — отказ; наоборот — да', async () => {
    let t = nextAuth();
    await assertFails(logIn('p5v_blocked', t, ev('p5v_blocked', t)));
    await assertFails(logIn('p5v_blocked', t, ev('p5v_blocked', t, { outcome: 'blocked', clinic_id: B })));
    await assertSucceeds(logIn('p5v_blocked', t, ev('p5v_blocked', t, { outcome: 'blocked' })));
    t = nextAuth();
    await assertFails(logIn('p5v_rec', t, ev('p5v_rec', t, { outcome: 'blocked' })));
    await assertSucceeds(logIn('p5v_rec', t, ev('p5v_rec', t)));
    // Без профиля — ни то, ни другое.
    t = nextAuth();
    for (const outcome of ['ok', 'blocked']) {
      await assertFails(setDoc(doc(ctxAt('p5v_ghost', t), 'login_events', `p5v_ghost__${t}`), {
        ...ev('p5v_rec', t), uid: 'p5v_ghost', outcome,
      }));
    }
  });

  it('вход в клинике «только просмотр» — да; в приостановленной — отказ (clinicOpen)', async () => {
    let t = nextAuth();
    await assertSucceeds(logIn('p5v_lateRec', t, ev('p5v_lateRec', t)));
    t = nextAuth();
    await assertFails(logIn('p5v_suspRec', t, ev('p5v_suspRec', t)));
  });

  it('правка, повтор и удаление записи входа — отказ (сам, супер, владелец); чтение своей — да', async () => {
    const t = nextAuth();
    const id = `p5v_doc__${t}`;
    await assertSucceeds(logIn('p5v_doc', t, ev('p5v_doc', t)));
    await assertFails(logIn('p5v_doc', t, ev('p5v_doc', t)));
    for (const who of ['p5v_doc', 'p5v_super', 'p5v_owner']) {
      await assertFails(updateDoc(doc(ctxAt(who, t), 'login_events', id), { platform: 'other' }));
      await assertFails(deleteDoc(doc(ctxAt(who, t), 'login_events', id)));
    }
    await assertSucceeds(getDoc(doc(ctx('p5v_doc'), 'login_events', id)));
  });

  it('чтение: сам — свои; супер и staff.manage — своей клиники только с clinic_id; чужая клиника, рядовой — отказ; владелец — да', async () => {
    const t = nextAuth();
    await assertSucceeds(logIn('p5v_doc2', t, ev('p5v_doc2', t)));
    const id = `p5v_doc2__${t}`;
    const hist = (who, clinic) => {
      const parts = [];
      if (clinic) parts.push(where('clinic_id', '==', clinic));
      parts.push(where('uid', '==', 'p5v_doc2'), orderBy('at', 'desc'), limit(30));
      return getDocs(query(collection(ctx(who), 'login_events'), ...parts));
    };
    // Администратор: без фильтра клиники — отказ, с ним — да.
    for (const who of ['p5v_super', 'p5v_mgr']) {
      await assertFails(hist(who, null));
      const snap = await assertSucceeds(hist(who, A));
      assert.equal(snap.size, 1);
      await assertSucceeds(getDoc(doc(ctx(who), 'login_events', id)));
    }
    // Входы клиники (clinic_id, at ↓): с клиникой — да, без — отказ.
    await assertSucceeds(getDocs(query(collection(ctx('p5v_super'), 'login_events'),
      where('clinic_id', '==', A), orderBy('at', 'desc'), limit(50))));
    await assertFails(getDocs(query(collection(ctx('p5v_super'), 'login_events'),
      orderBy('at', 'desc'), limit(50))));
    // Сам — свои, без клиники (uid, at ↓); рядовой — чужие — отказ.
    await assertSucceeds(hist('p5v_doc2', null));
    await assertFails(hist('p5v_rec', A));
    await assertFails(getDoc(doc(ctx('p5v_rec'), 'login_events', id)));
    // Чужая клиника — ни запросом, ни по id; своей — да.
    await assertFails(hist('p5v_otherSuper', A));
    await assertFails(getDoc(doc(ctx('p5v_otherSuper'), 'login_events', id)));
    await assertSucceeds(hist('p5v_otherSuper', B));
    // Владелец платформы — да.
    await assertSucceeds(hist('p5v_owner', null));
  });

  // ── staff: последний вход, приглашение, телефон ─────────────────────────────

  it('свой last_login_at временем сервера — да; не временем сервера, с другим ключом, в чужом профиле — отказ', async () => {
    await reset('p5v_rec', 'p5v_lab', 'p5v_super');
    const raw = (who, uid, data) => updateDoc(doc(ctx(who), 'staff', uid), data);
    await assertFails(raw('p5v_rec', 'p5v_rec', { last_login_at: Timestamp.now() }));
    await assertFails(raw('p5v_rec', 'p5v_rec', { last_login_at: sv(), updated_at: sv() }));
    await assertFails(raw('p5v_rec', 'p5v_rec', { last_login_at: sv(), full_name: 'Другое имя' }));
    await assertFails(raw('p5v_rec', 'p5v_lab', { last_login_at: sv() }));
    await assertFails(raw('p5v_super', 'p5v_lab', { last_login_at: sv() }));
    // Чужой — и супером, и владельцем, главной веткой с журналом.
    await assertFails(staffWrite('p5v_super', 'p5v_lab', { last_login_at: sv(), ...stamp('p5v_super') }));
    await assertFails(staffWrite('p5v_owner', 'p5v_lab', { last_login_at: sv(), ...stamp('p5v_owner') }));
    // Себе главной веткой (с журналом) — тоже нет: только своей узкой.
    await assertFails(staffWrite('p5v_super', 'p5v_super', { last_login_at: sv(), ...stamp('p5v_super') }));
    await assertSucceeds(raw('p5v_rec', 'p5v_rec', { last_login_at: sv() }));
    await assertSucceeds(raw('p5v_super', 'p5v_super', { last_login_at: sv() }));
    await assertSucceeds(staffWrite('p5v_super', 'p5v_lab', { full_name: 'Лаборант (5в)', ...stamp('p5v_super') }));
    await reset('p5v_rec', 'p5v_lab', 'p5v_super');
  });

  it('last_login_at: отключённый и приостановленная клиника — отказ; «только просмотр» — да', async () => {
    await reset('p5v_blocked', 'p5v_lateRec', 'p5v_suspRec');
    await assertFails(updateDoc(doc(ctx('p5v_blocked'), 'staff', 'p5v_blocked'), { last_login_at: sv() }));
    await assertFails(updateDoc(doc(ctx('p5v_suspRec'), 'staff', 'p5v_suspRec'), { last_login_at: sv() }));
    await assertSucceeds(updateDoc(doc(ctx('p5v_lateRec'), 'staff', 'p5v_lateRec'), { last_login_at: sv() }));
    await reset('p5v_lateRec');
  });

  const newStaff = (who, clinic, over = {}) => {
    const d = {
      full_name: 'Приглашённый', email: 'inv@clinic.kg', role: 'Кассир',
      permissions: CATALOG_ROLES['Кассир'], is_superuser: false, disabled: false,
      clinic_id: clinic, created_at: sv(), created_by: who, ...over,
    };
    for (const k of Object.keys(d)) if (d[k] === undefined) delete d[k];
    return d;
  };
  let newSeq = 0;
  const newUid = () => `p5v_new_${RUN_5B}_${++newSeq}`;

  for (const [who, clinic] of [['p5v_super', A], ['p5v_owner', B]]) {
    it(`${who}: создание с invited_at временем сервера — да; иным временем, строкой, null — отказ`, async () => {
      const mk = (over) => staffWrite(who, newUid(), newStaff(who, clinic, over), { create: true });
      await assertFails(mk({ invited_at: Timestamp.now() }));
      await assertFails(mk({ invited_at: '2026-12-08' }));
      await assertFails(mk({ invited_at: null }));
      // Отметки «письмо ушло» при создании нет (createServiceKeysFree).
      await assertFails(mk({ invited_at: sv(), invite_sent_at: sv() }));
      await assertSucceeds(mk({ invited_at: sv() }));
      await assertSucceeds(mk({}));
    });
  }

  for (const who of ['p5v_super', 'p5v_owner']) {
    it(`${who}: invited_at правкой — отказ (поставить, сменить, стереть); прочее с журналом — да`, async () => {
      await reset('p5v_rec', 'p5v_invited');
      await assertFails(staffWrite(who, 'p5v_rec', { invited_at: sv(), ...stamp(who) }));
      await assertFails(staffWrite(who, 'p5v_invited', { invited_at: sv(), ...stamp(who) }));
      await assertFails(staffWrite(who, 'p5v_invited', { invited_at: deleteField(), ...stamp(who) }));
      await assertSucceeds(staffWrite(who, 'p5v_invited', { full_name: 'Кассир (5в)', ...stamp(who) }));
      await reset('p5v_rec', 'p5v_invited');
    });

    it(`${who}: invite_sent_at — с журналом временем сервера — да; иным временем, null, без журнала — отказ`, async () => {
      await reset('p5v_invited');
      await assertFails(staffWrite(who, 'p5v_invited', { invite_sent_at: Timestamp.now(), ...stamp(who) }));
      await assertFails(staffWrite(who, 'p5v_invited', { invite_sent_at: null, ...stamp(who) }));
      await assertFails(updateDoc(doc(ctx(who), 'staff', 'p5v_invited'), { invite_sent_at: sv(), ...stamp(who) }));
      await assertSucceeds(staffWrite(who, 'p5v_invited', { invite_sent_at: sv(), ...stamp(who) }));
      // Повторная отправка — снова временем сервера.
      await assertSucceeds(staffWrite(who, 'p5v_invited', { invite_sent_at: sv(), ...stamp(who) }));
      await reset('p5v_invited');
    });
  }

  it('invite_sent_at и invited_at себе своей веткой — отказ; должность своей веткой — да', async () => {
    await reset('p5v_invited');
    const raw = (data) => updateDoc(doc(ctx('p5v_invited'), 'staff', 'p5v_invited'), data);
    await assertFails(raw({ invite_sent_at: sv() }));
    await assertFails(raw({ invited_at: sv() }));
    await assertFails(raw({ invite_sent_at: sv(), ...stamp('p5v_invited') }));
    await assertSucceeds(raw({ position: 'кассир', ...stamp('p5v_invited') }));
    await reset('p5v_invited');
  });

  it('телефон: строка до 40 знаков или null — да; длиннее, число — отказ (создание и правка)', async () => {
    await reset('p5v_rec');
    await assertFails(staffWrite('p5v_super', 'p5v_rec', { phone: '9'.repeat(41), ...stamp('p5v_super') }));
    // Не строка: список (у него тоже есть size() — без «is string» прошёл бы).
    await assertFails(staffWrite('p5v_super', 'p5v_rec', { phone: ['+996', '555'], ...stamp('p5v_super') }));
    await assertSucceeds(staffWrite('p5v_super', 'p5v_rec', { phone: '+996 555 000 000', ...stamp('p5v_super') }));
    await assertSucceeds(staffWrite('p5v_super', 'p5v_rec', { phone: '9'.repeat(40), ...stamp('p5v_super') }));
    await assertSucceeds(staffWrite('p5v_super', 'p5v_rec', { phone: null, ...stamp('p5v_super') }));
    await assertFails(staffWrite('p5v_owner', 'p5v_rec', { phone: '9'.repeat(41), ...stamp('p5v_owner') }));
    await assertSucceeds(staffWrite('p5v_owner', 'p5v_rec', { phone: '+996 555 000 001', ...stamp('p5v_owner') }));
    const mk = (who, clinic, phone) => staffWrite(who, newUid(), newStaff(who, clinic, { phone }), { create: true });
    await assertFails(mk('p5v_super', A, '9'.repeat(41)));
    await assertFails(mk('p5v_owner', B, ['+996', '555']));
    await assertSucceeds(mk('p5v_super', A, '+996 555 111 222'));
    await assertSucceeds(mk('p5v_owner', B, '+996 555 111 223'));
    await reset('p5v_rec');
  });
  // ── точная форма записей клиента 5в — разрешено ────────────────────────────
  // Каждая новая запись клиента ровно в той форме, в какой её строит код
  // (сведение 5в): login_events.dart (buildLoginEvent, writeOwnLastLogin),
  // staff_media_repository.dart (staffMediaData, set с merge),
  // staff_change.dart (createStaffProfile, writeStaffChange — транзакция с
  // журналом и его мета-ключами), access_log_repository.dart (session_id),
  // запросы карточки (loginHistory, lastByAuthor). Если клиент и правила
  // разойдутся, краснеет этот блок, а не прод.
  describe('точная форма записей клиента 5в — разрешено', () => {
    const AT = Math.floor(Date.now() / 1000) - 90;
    const nameOf = (who) => (PROFILES[who].full_name ?? '').trim();
    const pair = (from, to) => ({ from, to });
    // writeAuditedEntry: мета-ключи журнала, которые кладёт клиент.
    const meta = (who) => ({
      created_by: who, created_by_name: nameOf(who) || who, created_at: sv(),
      session_id: `${who}__${AT}`, section: '/staff',
      user_agent: UA, build_id: BUILD,
    });
    let n = 0;
    const aid = () => { n += 1; return `p5v-cl-${RUN_5B}-${n}`; };
    // commitAuditedTransaction / commitAuditedChange: профиль с change_id и
    // запись журнала с тем же id одним пакетом.
    const pack = (who, uid, data, entry, create = false) => {
      const d = ctxAt(who, AT);
      const a = aid();
      const b = writeBatch(d);
      if (create) b.set(doc(d, 'staff', uid), { ...data, change_id: a });
      else b.update(doc(d, 'staff', uid), { ...data, change_id: a });
      b.set(doc(d, 'audit', a), entry);
      return b.commit();
    };
    const staffEntry = (who, uid, clinic, action, summary, changes) => ({
      clinic_id: clinic, module: 'staff', entity: 'staff', entity_id: uid, action, summary,
      ...(Object.keys(changes).length ? { changes } : {}), ...meta(who),
    });
    // build_id клиента (kEmbeddedBuildId) и user_agent, обрезанные до пределов.
    const clientEvent = (uid, t, outcome) => ({
      uid, clinic_id: PROFILES[uid].clinic_id, auth_time: t, at: sv(), outcome,
      user_agent: (UA + ' '.repeat(400)).slice(0, 300), build_id: BUILD, platform: 'web',
    });

    it('настоящий вход: login_events «ok» (set), свой last_login_at (update), история в карточке', async () => {
      await reset('p5v_doc', 'p5v_super');
      const t = nextAuth();
      await assertSucceeds(setDoc(doc(ctxAt('p5v_doc', t), 'login_events', `p5v_doc__${t}`),
        clientEvent('p5v_doc', t, 'ok')));
      await assertSucceeds(updateDoc(doc(ctxAt('p5v_doc', t), 'staff', 'p5v_doc'),
        { last_login_at: sv() }));
      // StaffRepository.loginHistory: clinic_id + uid, at ↓, 30 — супер, сам.
      for (const who of ['p5v_super', 'p5v_doc']) {
        const snap = await assertSucceeds(getDocs(query(collection(ctx(who), 'login_events'),
          where('clinic_id', '==', A), where('uid', '==', 'p5v_doc'),
          orderBy('at', 'desc'), limit(30))));
        assert.ok(snap.size >= 1);
      }
      await reset('p5v_doc');
    });

    it('попытка отключённого: login_events «blocked» до выхода', async () => {
      await reset('p5v_blocked');
      const t = nextAuth();
      await assertSucceeds(setDoc(doc(ctxAt('p5v_blocked', t), 'login_events', `p5v_blocked__${t}`),
        clientEvent('p5v_blocked', t, 'blocked')));
    });

    it('staff_media: своё факсимиле, фото администратора поверх, своё фото, стереть подпись (set merge)', async () => {
      await reset('p5v_doc', 'p5v_super');
      await media('p5v_doc', null);
      const merge = (who, uid, data) =>
        setDoc(doc(ctxAt(who, AT), 'staff_media', uid), data, { merge: true });
      const mediaData = (who, uid, over) => ({
        clinic_id: PROFILES[uid].clinic_id, ...over, updated_by: who, updated_at: sv(),
      });
      // setOwnSignature — документа ещё нет (создание).
      await assertSucceeds(merge('p5v_doc', 'p5v_doc', mediaData('p5v_doc', 'p5v_doc', { signature_png: PNG })));
      // setPhoto супером — поверх документа с подписью (правка).
      await assertSucceeds(merge('p5v_super', 'p5v_doc', mediaData('p5v_super', 'p5v_doc', { photo_png: PNG })));
      // setPhoto самим; стереть фото и подпись — null.
      await assertSucceeds(merge('p5v_doc', 'p5v_doc', mediaData('p5v_doc', 'p5v_doc', { photo_png: PNG })));
      await assertSucceeds(merge('p5v_super', 'p5v_doc', mediaData('p5v_super', 'p5v_doc', { photo_png: null })));
      await assertSucceeds(merge('p5v_doc', 'p5v_doc', mediaData('p5v_doc', 'p5v_doc', { signature_png: null })));
      // setPhoto супером и владельцем — документа ещё нет (создание без подписи).
      await media('p5v_doc2', null);
      await assertSucceeds(merge('p5v_super', 'p5v_doc2', mediaData('p5v_super', 'p5v_doc2', { photo_png: PNG })));
      await media('p5v_otherLab', null);
      await assertSucceeds(merge('p5v_owner', 'p5v_otherLab',
        mediaData('p5v_owner', 'p5v_otherLab', { photo_png: PNG })));
      // Печать: лаборант читает факсимиле подписанта своей клиники.
      await assertSucceeds(getDoc(doc(ctx('p5v_lab'), 'staff_media', 'p5v_doc')));
      await media('p5v_doc', null);
      await media('p5v_doc2', null);
      await media('p5v_otherLab', null);
    });

    for (const [who, clinic] of [['p5v_super', A], ['p5v_owner', B]]) {
      it(`${who}: приглашение — создание профиля с invited_at и телефоном, отметка «письмо ушло», телефон`, async () => {
        for (const phone of [null, '+996 555 123 456']) {
          const uid = `p5v_cl_${RUN_5B}_${aid()}`.replace(/-/g, '_');
          const fields = {
            full_name: 'Приглашённый Кассир', email: 'inv5v@clinic.kg', role: 'Кассир',
            permissions: CATALOG_ROLES['Кассир'], is_superuser: false, disabled: false,
            clinic_id: clinic, phone,
          };
          // staffChange(create): ключи со значением null не пишутся; заглушки
          // сервера в «было/стало» не идут.
          const written = Object.fromEntries(Object.entries(fields).filter(([, v]) => v != null));
          await assertSucceeds(pack(who, uid,
            { ...written, invited_at: sv(), created_at: sv(), created_by: who },
            staffEntry(who, uid, clinic, 'create',
              'Приглашён сотрудник «Приглашённый Кассир» (inv5v@clinic.kg), роль: Кассир',
              Object.fromEntries(Object.entries(written).map(([k, v]) => [k, pair(null, v)]))),
            true));
          // markInviteSent: invite_sent_at временем сервера, «было/стало» пусто.
          await assertSucceeds(pack(who, uid,
            { invite_sent_at: sv(), updated_by: who, updated_at: sv() },
            staffEntry(who, uid, clinic, 'invite_sent',
              'Отправлено письмо-приглашение: «Приглашённый Кассир»', {})));
          // updatePhone: поставить, сменить, стереть (FieldValue.delete).
          await assertSucceeds(pack(who, uid,
            { phone: '+996 700 000 001', updated_by: who, updated_at: sv() },
            staffEntry(who, uid, clinic, 'update', 'Телефон сотрудника «…»: +996 700 000 001',
              { phone: pair(phone, '+996 700 000 001') })));
          await assertSucceeds(pack(who, uid,
            { phone: deleteField(), updated_by: who, updated_at: sv() },
            staffEntry(who, uid, clinic, 'update', 'Стёрт телефон сотрудника «…»',
              { phone: pair('+996 700 000 001', null) })));
        }
      });
    }

    it('журнал доступа с session_id в новых точках (одиночная запись и пакет) — в любой клинике', async () => {
      const al = (who, patient, action, objectId) => ({
        clinic_id: PROFILES[who].clinic_id, uid: who, patient_id: patient, action,
        object_id: objectId, at: sv(), session_id: `${who}__${AT}`,
      });
      const d = ctxAt('p5v_doc', AT);
      let i = 0;
      const id = () => `p5v-al-${RUN_5B}-${++i}`;
      for (const [action, obj] of [
        ['view', 'attachment:att-1'], ['print', 'analysis:an-1'], ['print', 'analysis_draft:an-2'],
        ['print', 'fibroscan:fs-1'], ['print', 'notice:nt-1'],
      ]) {
        await assertSucceeds(setDoc(doc(d, 'access_log', id()), al('p5v_doc', 'pat-1', action, obj)));
      }
      // Журнал анализов / фиброскана: по записи на пациента, одним пакетом.
      const b = writeBatch(d);
      for (const p of ['pat-1', 'pat-2', 'pat-3']) {
        b.set(doc(d, 'access_log', id()), al('p5v_doc', p, 'print', `fibroscan_journal:2026-12-08`));
      }
      await assertSucceeds(b.commit());
      // Клиника без лабораторного модуля — то же самое (журнал — в обеих).
      await assertSucceeds(setDoc(doc(ctxAt('p5v_otherRec', AT), 'access_log', id()),
        al('p5v_otherRec', 'pat-9', 'view', 'attachment:att-9')));
    });

    it('карточка: последнее действие (lastByAuthor) и история изменений (historyOf) — супер и владелец', async () => {
      for (const who of ['p5v_super', 'p5v_owner']) {
        await assertSucceeds(getDocs(query(collection(ctx(who), 'audit'),
          where('clinic_id', '==', A), where('created_by', '==', 'p5v_doc'),
          orderBy('created_at', 'desc'), limit(1))));
        await assertSucceeds(getDocs(query(collection(ctx(who), 'audit'),
          where('clinic_id', '==', A), where('entity_id', '==', 'p5v_doc'),
          orderBy('created_at', 'desc'), limit(20))));
      }
    });

    it('«Моя подпись»: свои входы (myLoginHistory) — любой сотрудник и владелец', async () => {
      for (const who of ['p5v_rec', 'p5v_owner', 'p5v_lateRec']) {
        await assertSucceeds(getDocs(query(collection(ctx(who), 'login_events'),
          where('uid', '==', who), orderBy('at', 'desc'), limit(30))));
      }
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// Фаза 5г «Ибн Сина» (docs/ibn_sina/PHASE5_TZ.md, 3.1, 3.4, 4.0 п. 2–4 и 6,
// 4.4, 4.9 «5г»): метка сеансов sessions_valid_after (целые секунды Unix) и
// проверка sessOk на КАЖДОМ обращении — в workingAs (права) и в staffOk
// (клиника, журнал, журнал доступа, номер бланка, владелец платформы);
// запись метки (sessMarkOk) — администратором главной веткой и самим
// сотрудником своей узкой веткой; разблокировка только со свежей меткой;
// срок сеанса клиники session_max_hours (8–72 ч) по auth_time; различитель
// cancel_refund_id в ветке лаборатории orders и запрет ключей отмены
// возвратом при рождении назначения.
//
// Каждое «запрещено» — с зеркальным «разрешено» в том же тесте. Отказ записи
// staff на эмуляторе часто приходит пределом 1000 выражений (вычисляются все
// ветки), поэтому ключевые условия доказаны мутантами (budget.md, «Фаза 5г»).
// ─────────────────────────────────────────────────────────────────────────────
describe('Фаза 5г «Ибн Сина»: сеансы, метка, срок сеанса, различитель', () => {
  const G = 'p5g-a'; // клиника без срока сеанса (как «Цадмир»)
  const H = 'p5g-h'; // клиника со сроком сеанса 14 ч (как «Ибн Сина» по ответу на вопрос 1)
  const LATE = 'p5g-late'; // оплата истекла — режим «только просмотр»
  const B = 'p5g-b'; // другая клиника — действия владельца платформы
  const LW = 'p5g-lw'; // лаборатория (lab_workflow) — различитель назначений
  const CW = 'p5g-cw'; // клиника, документ которой правит владелец (срок сеанса)
  const sv = serverTimestamp;
  const Y = new Date().getUTCFullYear();
  const nowSec = () => Math.floor(Date.now() / 1000);
  // Метка в профилях «с меткой» и входы относительно неё.
  const MARK = nowSec() - 1000;
  const BEFORE = MARK - 60;
  const AFTER = MARK + 60;
  const HOUR = 3600;
  const WITH_LW = [...new Set([...ALL_MODULE_KEYS, 'lab_workflow'])];

  const PROFILES = {
    p5g_rec: catalogStaff(G, 'Ресепшен', { sessions_valid_after: MARK }),
    p5g_recFree: catalogStaff(G, 'Ресепшен'),
    p5g_lab: catalogStaff(G, 'Лаборант', { sessions_valid_after: MARK }),
    // Касса — в clinic-a: там общая открытая смена файла (moneyPay).
    p5g_cash: catalogStaff(CLINIC_A, 'Кассир', { sessions_valid_after: MARK }),
    p5g_owner: catalogStaff(G, 'Супер-админ', {
      is_platform_admin: true, permissions: ['clinics.manage'], full_name: 'Владелец 5г',
      sessions_valid_after: MARK,
    }),
    p5g_owner2: catalogStaff(G, 'Супер-админ', {
      is_platform_admin: true, permissions: ['clinics.manage'], full_name: 'Владелец 5г №2',
    }),
    p5g_super: catalogStaff(G, 'Супер-админ', { is_platform_admin: false, full_name: 'Супер 5г' }),
    p5g_doc: catalogStaff(G, 'Врач', { full_name: 'Врач 5г' }),
    p5g_doc2: catalogStaff(G, 'Врач', { full_name: 'Врач 5г №2' }),
    // Метка неверного типа, заложенная в обход приложения (консоль): такой
    // сотрудник заперт — сравнение int с Timestamp/строкой — ошибка.
    p5g_docTs: catalogStaff(G, 'Врач', { sessions_valid_after: Timestamp.fromMillis(MARK * 1000) }),
    p5g_docStr: catalogStaff(G, 'Врач', { sessions_valid_after: String(MARK) }),
    p5g_blocked: catalogStaff(G, 'Ресепшен', {
      disabled: true, disabled_kind: 'blocked', blocked_reason: 'прежняя блокировка',
      blocked_at: Timestamp.now(), blocked_by: 'p5g_super', blocked_by_name: 'Супер 5г',
      blocked_by_super: true,
    }),
    p5g_victim: catalogStaff(G, 'Ресепшен', { full_name: 'Ресепшен под блокировкой' }),
    p5g_lateRec: catalogStaff(LATE, 'Ресепшен'),
    p5g_hrec: catalogStaff(H, 'Ресепшен'),
    p5g_hown: catalogStaff(H, 'Супер-админ', {
      is_platform_admin: true, permissions: ['clinics.manage'], full_name: 'Владелец дома в H',
    }),
    p5g_bRec: catalogStaff(B, 'Ресепшен'),
    p5g_lwlab: catalogStaff(LW, 'Лаборант'),
  };
  const CLINICS = {
    [G]: { name: 'Клиника 5г', active: true, paid_until: tsIn(30) },
    [H]: { name: 'Клиника 5г со сроком', active: true, paid_until: tsIn(30), session_max_hours: 14 },
    [LATE]: { name: 'Просрочена 5г', active: true, paid_until: tsIn(-10) },
    [B]: { name: 'Другая 5г', active: true, paid_until: tsIn(30) },
    [LW]: { name: 'Лаборатория 5г', active: true, paid_until: tsIn(30), modules_v: 2, modules: WITH_LW },
    [CW]: { name: 'Клиника 5г (правка)', active: true, paid_until: tsIn(30) },
  };
  const reset = (...uids) => testEnv.withSecurityRulesDisabled(async (c) => {
    for (const u of uids) await setDoc(doc(c.firestore(), 'staff', u), PROFILES[u]);
  });
  const resetClinic = (c) => testEnv.withSecurityRulesDisabled(async (x) => {
    await setDoc(doc(x.firestore(), 'clinics', c), CLINICS[c]);
  });
  /** Профиль в обход правил с поправкой (метка «только что» и т.п.). */
  const put = (uid, over) => testEnv.withSecurityRulesDisabled(async (c) => {
    await setDoc(doc(c.firestore(), 'staff', uid), { ...PROFILES[uid], ...over });
  });
  const stamp = (who) => ({ updated_by: who, updated_at: sv() });
  const nameOf = (who) => (PROFILES[who].full_name ?? '').trim();
  const blk = (who) => blockFields(who, nameOf(who), PROFILES[who].is_superuser === true);
  /** Верная метка: «сейчас» в целых секундах (чуть раньше — запас) и автор. */
  const mark = (who, over = {}) => ({
    sessions_valid_after: nowSec() - 2, sessions_valid_after_by: who, ...over,
  });
  let seq = 0;
  const uniq = (tag) => { seq += 1; return `p5g-${tag}-${RUN_5B}-${seq}`; };
  const readChart = (uid, t, pat = 'p5g-pat') => getDoc(doc(ctxAt(uid, t), 'patients', pat));

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const [id, d] of Object.entries(CLINICS)) await setDoc(doc(db, 'clinics', id), d);
      for (const [id, cl] of [['p5g-pat', G], ['p5g-hpat', H], ['p5g-bpat', B], ['p5g-latepat', LATE]]) {
        await setDoc(doc(db, 'patients', id), { clinic_id: cl, mrn: '5', last_name: 'Петров' });
      }
      // Счётчик бланков клиники G — заново: шаг «номер 1» в тесте ниже.
      await deleteDoc(doc(db, 'counters', `${G}__docs-${Y}`));
      // Назначения лаборатории: обычное и «подложное» — с ключом отмены
      // возвратом, но всё ещё «назначено» (заложено в обход приложения).
      const order = (over) => ({
        clinic_id: LW, status: 'ordered', patient_id: 'p5g-lwpat', patient_name: 'Петров',
        analysis_type_name: 'Глюкоза', kind: 'analysis', day: dayKey(),
        created_by: 'p5g_lwlab', created_at: Timestamp.now(), ...over,
      });
      await setDoc(doc(db, 'orders', 'p5g-o-plain'), order({}));
      await setDoc(doc(db, 'orders', 'p5g-o-forged'), order({ cancel_refund_id: 'p5g-r-x', cancel_refund_line: 0 }));
    });
    await reset(...Object.keys(PROFILES));
  });

  // ── проверка sessOk: вход не позже метки — отказ на КАЖДОМ типе пути ───────

  describe('вход раньше метки и в ту же секунду — отказ на каждом типе пути; после метки — да', () => {
    it('чтение карты (hasPerm → workingAs): раньше и в ту же секунду — отказ; после — да', async () => {
      await assertFails(readChart('p5g_rec', BEFORE));
      // Строгое `>`: вход в ту же секунду, что метка, тоже завершён.
      await assertFails(readChart('p5g_rec', MARK));
      await assertSucceeds(readChart('p5g_rec', MARK + 1));
      await assertSucceeds(readChart('p5g_rec', AFTER));
    });

    it('создание платежа (workingAs): раньше метки — отказ; после — да', async () => {
      const pay = () => moneyPay({ created_by: 'p5g_cash' });
      await assertFails(setDoc(doc(ctxAt('p5g_cash', BEFORE), 'payments', uniq('pay')), pay()));
      await assertSucceeds(setDoc(doc(ctxAt('p5g_cash', AFTER), 'payments', uniq('pay')), pay()));
    });

    it('чтение документа своей клиники (staffOk): раньше метки — отказ; после — да', async () => {
      await assertFails(getDoc(doc(ctxAt('p5g_rec', BEFORE), 'clinics', G)));
      await assertSucceeds(getDoc(doc(ctxAt('p5g_rec', AFTER), 'clinics', G)));
    });

    it('журнал доступа и журнал (clinicOpen): раньше метки — отказ; после — да', async () => {
      const al = () => ({ clinic_id: G, uid: 'p5g_rec', patient_id: 'p5g-pat', action: 'view', at: sv() });
      await assertFails(setDoc(doc(ctxAt('p5g_rec', BEFORE), 'access_log', uniq('al')), al()));
      await assertSucceeds(setDoc(doc(ctxAt('p5g_rec', AFTER), 'access_log', uniq('al')), al()));
      const au = () => ({
        clinic_id: G, module: 'patients', entity: 'patient', entity_id: 'p5g-pat', action: 'update',
        summary: 'Правка карты', created_by: 'p5g_rec', created_at: sv(),
      });
      await assertFails(setDoc(doc(ctxAt('p5g_rec', BEFORE), 'audit', uniq('au')), au()));
      await assertSucceeds(setDoc(doc(ctxAt('p5g_rec', AFTER), 'audit', uniq('au')), au()));
    });

    it('номер бланка (hasPermOpen): раньше метки — отказ; после — да', async () => {
      const ref = (t) => doc(ctxAt('p5g_lab', t), 'counters', `${G}__docs-${Y}`);
      await assertFails(setDoc(ref(BEFORE), { seq: 1 }));
      await assertSucceeds(setDoc(ref(AFTER), { seq: 1 }));
    });

    it('владелец платформы (isPlatform): раньше метки — отказ (чужая клиника, её сотрудник, правка клиники); после — да', async () => {
      for (const [t, check] of [[BEFORE, assertFails], [AFTER, assertSucceeds]]) {
        const db = ctxAt('p5g_owner', t);
        await check(getDoc(doc(db, 'clinics', B)));
        await check(getDoc(doc(db, 'staff', 'p5g_bRec')));
        await check(getDoc(doc(db, 'patients', 'p5g-bpat')));
        await check(updateDoc(doc(db, 'clinics', B), { name: `Другая 5г (${t})` }));
      }
      await resetClinic(B);
    });

    it('свой профиль при метке читается (оттуда приложение узнаёт причину и выходит); чужой — нет', async () => {
      await assertSucceeds(getDoc(doc(ctxAt('p5g_rec', BEFORE), 'staff', 'p5g_rec')));
      await assertSucceeds(getDoc(doc(ctxAt('p5g_owner', BEFORE), 'staff', 'p5g_owner')));
      // Зеркало: тот же вход, профиль другого сотрудника (владелец — isPlatform).
      await assertFails(getDoc(doc(ctxAt('p5g_owner', BEFORE), 'staff', 'p5g_doc')));
      await assertSucceeds(getDoc(doc(ctxAt('p5g_owner', AFTER), 'staff', 'p5g_doc')));
    });

    it('метки нет: проходит тестовый токен без auth_time и с auth_time = 0; с меткой такой токен — отказ', async () => {
      await assertSucceeds(getDoc(doc(ctx('p5g_recFree'), 'patients', 'p5g-pat')));
      await assertSucceeds(readChart('p5g_recFree', 0));
      await assertFails(getDoc(doc(ctx('p5g_rec'), 'patients', 'p5g-pat')));
      await assertFails(readChart('p5g_rec', 0));
    });

    it('метка неверного типа (Timestamp, строка, в обход приложения) запирает; починка целым — снова работает', async () => {
      for (const target of ['p5g_docTs', 'p5g_docStr']) {
        await reset(target, 'p5g_super');
        await assertFails(readChart(target, nowSec() - 5));
        await assertSucceeds(staffWrite('p5g_super', target, { ...mark('p5g_super'), ...stamp('p5g_super') }));
        // Вход после новой метки — работает; вход до неё — нет.
        await assertSucceeds(readChart(target, nowSec() + 1));
        await assertFails(readChart(target, nowSec() - 30));
        await reset(target);
      }
    });
  });

  // ── запись метки администратором (главная ветка) ─────────────────────────

  describe('запись метки администратором — только sessMarkOk', () => {
    const BAD = (who) => [
      ['Timestamp', { sessions_valid_after: Timestamp.now(), sessions_valid_after_by: who }],
      ['строка', { sessions_valid_after: String(nowSec()), sessions_valid_after_by: who }],
      ['null', { sessions_valid_after: null, sessions_valid_after_by: who }],
      ['дробное', { sessions_valid_after: nowSec() - 2.5, sessions_valid_after_by: who }],
      ['будущее (+120 с)', { sessions_valid_after: nowSec() + 120, sessions_valid_after_by: who }],
      ['старше 300 с', { sessions_valid_after: nowSec() - 400, sessions_valid_after_by: who }],
      ['чужой автор', { sessions_valid_after: nowSec() - 2, sessions_valid_after_by: 'p5g_doc2' }],
      ['без автора', { sessions_valid_after: nowSec() - 2 }],
      ['автор без метки', { sessions_valid_after_by: who }],
    ];
    for (const who of ['p5g_super', 'p5g_owner2']) {
      it(`${who}: метка чужому Timestamp, строкой, null, дробная, будущая, старая, с чужим автором, автор без метки — отказ (каждое); верная — да`, async () => {
        for (const [, over] of BAD(who)) {
          await reset(who, 'p5g_doc');
          await assertFails(staffWrite(who, 'p5g_doc', { ...over, ...stamp(who) }));
        }
        await reset(who, 'p5g_doc');
        await assertSucceeds(staffWrite(who, 'p5g_doc', { ...mark(who), ...stamp(who) }));
        const after = await storedDoc('staff', 'p5g_doc');
        assert.equal(Number.isInteger(after.sessions_valid_after), true);
        assert.equal(after.sessions_valid_after_by, who);
        await reset('p5g_doc');
      });

      it(`${who}: метку меньше прежней и удаление метки — отказ; новая не меньше прежней — да`, async () => {
        const prev = nowSec() - 10;
        await reset(who);
        await put('p5g_doc', { sessions_valid_after: prev, sessions_valid_after_by: 'p5g_super' });
        await assertFails(staffWrite(who, 'p5g_doc', {
          sessions_valid_after: prev - 60, sessions_valid_after_by: who, ...stamp(who),
        }));
        await assertFails(staffWrite(who, 'p5g_doc', {
          sessions_valid_after: deleteField(), sessions_valid_after_by: who, ...stamp(who),
        }));
        await assertFails(staffWrite(who, 'p5g_doc', {
          sessions_valid_after: deleteField(), sessions_valid_after_by: deleteField(), ...stamp(who),
        }));
        // Зеркало: та же цель, метка больше прежней на секунду (ровно
        // прежняя выпала бы из affectedKeys и не проверяла бы ничего).
        await assertSucceeds(staffWrite(who, 'p5g_doc', {
          sessions_valid_after: prev + 1, sessions_valid_after_by: who, ...stamp(who),
        }));
        await put('p5g_doc', { sessions_valid_after: prev, sessions_valid_after_by: 'p5g_super' });
        await assertSucceeds(staffWrite(who, 'p5g_doc', { ...mark(who), ...stamp(who) }));
        await reset('p5g_doc');
      });

      it(`${who}: метка без пары в журнале или с подложной парой — отказ; с верной — да`, async () => {
        await reset(who, 'p5g_doc');
        const data = { ...mark(who), ...stamp(who) };
        await assertFails(staffWrite(who, 'p5g_doc', data, { audit: { changes: {} } }));
        await assertFails(staffWrite(who, 'p5g_doc', data, {
          audit: { changes: { sessions_valid_after: { from: null, to: data.sessions_valid_after - 1 } } },
        }));
        await assertFails(staffWrite(who, 'p5g_doc', data, { noAudit: true }));
        await assertSucceeds(staffWrite(who, 'p5g_doc', data));
        await reset('p5g_doc');
      });
    }

    it('завершённый админом вход: прежний токен — отказ; новый вход после метки — да', async () => {
      await reset('p5g_super', 'p5g_doc');
      const old = nowSec() - 120;
      await assertSucceeds(readChart('p5g_doc', old));
      const m = mark('p5g_super');
      await assertSucceeds(staffWrite('p5g_super', 'p5g_doc', { ...m, ...stamp('p5g_super') }));
      await assertFails(readChart('p5g_doc', old));
      await assertFails(readChart('p5g_doc', m.sessions_valid_after));
      await assertSucceeds(readChart('p5g_doc', m.sessions_valid_after + 1));
      await reset('p5g_doc');
    });

    it('«только просмотр» метку не пишет: блокировка с меткой — отказ; без неё — да', async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await setDoc(doc(c.firestore(), 'staff', 'p5g_lateSuper'), catalogStaff(LATE, 'Супер-админ', {
          is_platform_admin: false, full_name: 'Супер просрочки 5г',
        }));
      });
      const lb = blockFields('p5g_lateSuper', 'Супер просрочки 5г', true);
      await reset('p5g_lateRec');
      await assertFails(staffWrite('p5g_lateSuper', 'p5g_lateRec', {
        ...lb, ...mark('p5g_lateSuper'), ...stamp('p5g_lateSuper'),
      }));
      await reset('p5g_lateRec');
      await assertSucceeds(staffWrite('p5g_lateSuper', 'p5g_lateRec', { ...lb, ...stamp('p5g_lateSuper') }));
      await reset('p5g_lateRec');
    });

    it('создание профиля с меткой — отказ (как с 5а); без неё — да', async () => {
      await reset('p5g_super');
      const fresh = {
        full_name: 'Новый 5г', email: 'n5g@clinic.kg', role: 'Кассир',
        permissions: CATALOG_ROLES['Кассир'], is_superuser: false, disabled: false, clinic_id: G,
        created_at: sv(), created_by: 'p5g_super',
      };
      await assertFails(staffWrite('p5g_super', uniq('new'), { ...fresh, ...mark('p5g_super') }, { create: true }));
      await assertSucceeds(staffWrite('p5g_super', uniq('new'), fresh, { create: true }));
    });
  });

  // ── своя ветка: «Выйти на всех устройствах, включая это» ──────────────────

  describe('своя метка — «выйти на всех устройствах»', () => {
    /** Своя запись метки: пакет с журналом, токен входа t. */
    const own = (who, data, t = nowSec() - 60, opts = {}) =>
      staffWrite(who, who, { ...data, ...stamp(who) }, { db: ctxAt(who, t), ...opts });

    it('своя верная метка — да; этот же вход после неё — отказ; новый вход — да', async () => {
      await reset('p5g_doc');
      const t = nowSec() - 60;
      const m = mark('p5g_doc');
      await assertSucceeds(own('p5g_doc', m, t));
      const after = await storedDoc('staff', 'p5g_doc');
      assert.equal(after.sessions_valid_after, m.sessions_valid_after);
      assert.equal(after.sessions_valid_after_by, 'p5g_doc');
      // «Включая это»: вход, с которого писали, тоже завершён.
      await assertFails(readChart('p5g_doc', t));
      await assertSucceeds(readChart('p5g_doc', m.sessions_valid_after + 1));
      await reset('p5g_doc');
    });

    it('своя метка Timestamp, строкой, null, дробная, будущая, старая, меньше прежней, удаление, чужой автор — отказ (каждое); верная — да', async () => {
      const me = 'p5g_doc';
      const prev = nowSec() - 20;
      const BAD = [
        { sessions_valid_after: Timestamp.now(), sessions_valid_after_by: me },
        { sessions_valid_after: String(nowSec()), sessions_valid_after_by: me },
        { sessions_valid_after: null, sessions_valid_after_by: me },
        { sessions_valid_after: nowSec() - 2.5, sessions_valid_after_by: me },
        { sessions_valid_after: nowSec() + 120, sessions_valid_after_by: me },
        { sessions_valid_after: nowSec() - 400, sessions_valid_after_by: me },
        { sessions_valid_after: prev - 30, sessions_valid_after_by: me },
        { sessions_valid_after: deleteField(), sessions_valid_after_by: me },
        { sessions_valid_after: nowSec() - 2, sessions_valid_after_by: 'p5g_super' },
      ];
      for (const data of BAD) {
        await put(me, { sessions_valid_after: prev, sessions_valid_after_by: 'p5g_super' });
        await assertFails(own(me, data, prev + 5));
      }
      await put(me, { sessions_valid_after: prev, sessions_valid_after_by: 'p5g_super' });
      await assertSucceeds(own(me, mark(me), prev + 5));
      // Автор без метки у профиля без метки — отказ (метку читает sessMarkOk
      // без умолчания); с меткой — да.
      await reset(me);
      await assertFails(own(me, { sessions_valid_after_by: me }));
      await assertSucceeds(own(me, mark(me)));
      await reset(me);
    });

    // Принятый остаток (форма ТЗ 4.4: «не меньше прежней», равная — можно):
    // ровно ту же метку, что уже стоит, в пределах 300 с от неё можно
    // переподписать СОБОЙ — значение метки не меняется, сеансы те же; автор
    // записи остаётся в журнале (created_by). Тест фиксирует это поведение,
    // чтобы его смена была осознанной.
    it('та же метка в пределах 300 с — переподписать собой можно (значение не меняется); старше 300 с — нет', async () => {
      const me = 'p5g_doc';
      const prev = nowSec() - 20;
      await put(me, { sessions_valid_after: prev, sessions_valid_after_by: 'p5g_super' });
      await assertSucceeds(own(me, { sessions_valid_after_by: me }, prev + 5));
      const after = await storedDoc('staff', me);
      assert.equal(after.sessions_valid_after, prev);
      await put(me, { sessions_valid_after: nowSec() - 400, sessions_valid_after_by: 'p5g_super' });
      await assertFails(own(me, { sessions_valid_after_by: me }));
      await reset(me);
    });

    it('своя метка с другим ключом (ФИО, должность, права), без журнала, без пары — отказ; ровно метка с журналом — да', async () => {
      const me = 'p5g_doc';
      for (const [extra, opts] of [
        [{ full_name: 'Врач 5г (новое)' }, {}],
        [{ position: 'заведующий' }, {}],
        [{ permissions: [...CATALOG_ROLES['Врач'], 'lab.refs.approve'] }, {}],
        [{ last_login_at: sv() }, {}],
        [{}, { noAudit: true }],
        [{}, { audit: { changes: {} } }],
        [{}, { audit: { clinic_id: B } }],
      ]) {
        await reset(me);
        await assertFails(own(me, { ...mark(me), ...extra }, nowSec() - 60, opts));
      }
      await reset(me);
      await assertSucceeds(own(me, mark(me)));
      await reset(me);
    });

    it('чужую метку своей веткой (не администратор) — отказ; свою — да', async () => {
      await reset('p5g_doc', 'p5g_doc2');
      await assertFails(staffWrite('p5g_doc', 'p5g_doc2', { ...mark('p5g_doc'), ...stamp('p5g_doc') }));
      await assertFails(staffWrite('p5g_doc', 'p5g_doc2', { ...mark('p5g_doc2'), ...stamp('p5g_doc') }));
      await assertSucceeds(staffWrite('p5g_doc2', 'p5g_doc2', { ...mark('p5g_doc2'), ...stamp('p5g_doc2') }));
      await reset('p5g_doc', 'p5g_doc2');
    });

    it('отключённый — своей метки не пишет; «только просмотр» (оплата истекла) — пишет', async () => {
      await reset('p5g_blocked', 'p5g_lateRec');
      await assertFails(own('p5g_blocked', mark('p5g_blocked')));
      await assertSucceeds(own('p5g_lateRec', mark('p5g_lateRec')));
      await reset('p5g_blocked', 'p5g_lateRec');
    });
  });

  // ── разблокировка — только со свежей меткой ──────────────────────────────

  describe('разблокировка — только со свежей меткой', () => {
    const REASON = { reason: 'ошибочная блокировка' };
    for (const who of ['p5g_super', 'p5g_owner2']) {
      it(`${who}: без метки, со старой или чужой меткой, без причины — отказ; с меткой и причиной — да`, async () => {
        const bad = [
          [{ disabled: false }, REASON],
          [{ disabled: false, ...mark(who, { sessions_valid_after: nowSec() - 400 }) }, REASON],
          [{ disabled: false, ...mark(who, { sessions_valid_after_by: 'p5g_doc' }) }, REASON],
          [{ disabled: false, sessions_valid_after_by: who }, REASON],
          [{ disabled: false, ...mark(who) }, {}],
        ];
        for (const [data, audit] of bad) {
          await reset(who, 'p5g_blocked');
          await assertFails(staffWrite(who, 'p5g_blocked', { ...data, ...stamp(who) }, { audit }));
        }
        await reset(who, 'p5g_blocked');
        await assertSucceeds(staffWrite(who, 'p5g_blocked', {
          disabled: false, ...mark(who), ...stamp(who),
        }, { audit: REASON }));
        await reset('p5g_blocked');
      });
    }

    it('сценарий: блокировка → вход во время блокировки → разблокировка с меткой → этот вход — отказ; новый вход — да', async () => {
      await reset('p5g_super', 'p5g_victim');
      const before = nowSec() - 300;
      await assertSucceeds(readChart('p5g_victim', before));
      await assertSucceeds(staffWrite('p5g_super', 'p5g_victim', { ...blk('p5g_super'), ...stamp('p5g_super') }));
      // Учётная запись Firebase Auth при блокировке жива: вход во время
      // блокировки даёт токен, но правила его не пускают (disabled).
      const during = nowSec() - 20;
      await assertFails(readChart('p5g_victim', during));
      await assertFails(readChart('p5g_victim', before));
      // Разблокировка без метки — отказ: иначе оба входа ожили бы.
      await assertFails(staffWrite('p5g_super', 'p5g_victim', {
        disabled: false, ...stamp('p5g_super'),
      }, { audit: REASON }));
      const m = mark('p5g_super');
      await assertSucceeds(staffWrite('p5g_super', 'p5g_victim', {
        disabled: false, ...m, ...stamp('p5g_super'),
      }, { audit: REASON }));
      await assertFails(readChart('p5g_victim', during));
      await assertFails(readChart('p5g_victim', before));
      await assertSucceeds(readChart('p5g_victim', m.sessions_valid_after + 1));
      await reset('p5g_victim');
    });

    it('блокировка метку не требует (её ставит разблокировка): блокировка без метки — да', async () => {
      await reset('p5g_super', 'p5g_victim');
      await assertSucceeds(staffWrite('p5g_super', 'p5g_victim', { ...blk('p5g_super'), ...stamp('p5g_super') }));
      await reset('p5g_victim');
    });
  });

  // ── срок сеанса клиники (session_max_hours) ──────────────────────────────

  describe('срок сеанса клиники', () => {
    it('вход старше срока — отказ (чтение, запись, журнал доступа); в пределах срока — да', async () => {
      const old = nowSec() - 15 * HOUR;
      const ok = nowSec() - 13 * HOUR;
      await assertFails(readChart('p5g_hrec', old, 'p5g-hpat'));
      await assertFails(setDoc(doc(ctxAt('p5g_hrec', old), 'patients', uniq('hp')), {
        clinic_id: H, last_name: 'Новый',
      }));
      const al = () => ({ clinic_id: H, uid: 'p5g_hrec', patient_id: 'p5g-hpat', action: 'view', at: sv() });
      await assertFails(setDoc(doc(ctxAt('p5g_hrec', old), 'access_log', uniq('al')), al()));
      await assertSucceeds(readChart('p5g_hrec', ok, 'p5g-hpat'));
      await assertSucceeds(setDoc(doc(ctxAt('p5g_hrec', ok), 'patients', uniq('hp')), {
        clinic_id: H, last_name: 'Новый',
      }));
      await assertSucceeds(setDoc(doc(ctxAt('p5g_hrec', ok), 'access_log', uniq('al')), al()));
      // Токен без auth_time — вход «в 1970-м»: у клиники со сроком — отказ.
      await assertFails(getDoc(doc(ctx('p5g_hrec'), 'patients', 'p5g-hpat')));
    });

    it('документ своей клиники истёкший вход читает (экран говорит причину); свой профиль — тоже', async () => {
      const old = nowSec() - 15 * HOUR;
      await assertSucceeds(getDoc(doc(ctxAt('p5g_hrec', old), 'clinics', H)));
      await assertSucceeds(getDoc(doc(ctxAt('p5g_hrec', old), 'staff', 'p5g_hrec')));
      await assertFails(readChart('p5g_hrec', old, 'p5g-hpat'));
    });

    it('срока нет — вход любой давности работает', async () => {
      await assertSucceeds(readChart('p5g_recFree', nowSec() - 100 * HOUR));
      await assertFails(readChart('p5g_hrec', nowSec() - 100 * HOUR, 'p5g-hpat'));
    });

    it('владелец платформы срок не ограничивает — даже в своей домашней клинике со сроком', async () => {
      const old = nowSec() - 30 * HOUR;
      await assertSucceeds(readChart('p5g_hown', old, 'p5g-hpat'));
      await assertSucceeds(setDoc(doc(ctxAt('p5g_hown', old), 'patients', uniq('hp')), {
        clinic_id: H, last_name: 'Владелец',
      }));
      // Зеркало: тот же вход у сотрудника этой клиники — отказ.
      await assertFails(readChart('p5g_hrec', old, 'p5g-hpat'));
    });

    it('запись session_max_hours: не целое, вне 8–72, строка, bool — отказ; 8, 14, 72, null и удаление — да', async () => {
      for (const bad of [7, 73, 0, 14.5, '14', true, -1]) {
        await resetClinic(CW);
        await assertFails(clinicWrite('p5g_owner2', CW, { session_max_hours: bad }));
      }
      for (const good of [8, 14, 72, null]) {
        await resetClinic(CW);
        await assertSucceeds(clinicWrite('p5g_owner2', CW, { session_max_hours: good }));
      }
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await setDoc(doc(c.firestore(), 'clinics', CW), { ...CLINICS[CW], session_max_hours: 14 });
      });
      await assertSucceeds(clinicWrite('p5g_owner2', CW, { session_max_hours: deleteField() }));
      // Супер клиники срок не пишет и с журналом (ключ работы клиники, 5б).
      await resetClinic(G);
      await assertFails(clinicWrite('p5g_super', G, { session_max_hours: 14 }));
      await resetClinic(G);
      await resetClinic(CW);
    });

    it('создание клиники: session_max_hours вне 8–72 — отказ; 14 — да', async () => {
      const mk = (v) => ({ name: 'Новая 5г', active: true, session_max_hours: v });
      await assertFails(setDoc(doc(ctx('p5g_owner2'), 'clinics', uniq('cl')), mk(100)));
      await assertFails(setDoc(doc(ctx('p5g_owner2'), 'clinics', uniq('cl')), mk(12.5)));
      await assertSucceeds(setDoc(doc(ctx('p5g_owner2'), 'clinics', uniq('cl')), mk(14)));
    });
  });

  // ── различитель назначений (шаг 1) ───────────────────────────────────────

  describe('различитель cancel_refund_id и ключи отмены при рождении назначения', () => {
    const born = (clinic, uid, over = {}) => ({
      clinic_id: clinic, status: 'ordered', patient_id: clinic === LW ? 'p5g-lwpat' : 'p5g-pat',
      patient_name: 'Петров', analysis_type_name: 'Глюкоза', kind: 'analysis', day: dayKey(),
      created_by: uid, created_at: sv(), ...over,
    });

    it('лаборатория: рождение с cancel_refund_id или cancel_refund_line — отказ; без них — да', async () => {
      await assertFails(setDoc(doc(ctx('p5g_lwlab'), 'orders', uniq('o')),
        born(LW, 'p5g_lwlab', { cancel_refund_id: 'p5g-r-1' })));
      await assertFails(setDoc(doc(ctx('p5g_lwlab'), 'orders', uniq('o')),
        born(LW, 'p5g_lwlab', { cancel_refund_line: 0 })));
      await assertSucceeds(setDoc(doc(ctx('p5g_lwlab'), 'orders', uniq('o')), born(LW, 'p5g_lwlab')));
    });

    it('клиника без лабораторного процесса (прежняя ветка): то же', async () => {
      await assertFails(setDoc(doc(ctx('p5g_recFree'), 'orders', uniq('o')),
        born(G, 'p5g_recFree', { cancel_refund_id: 'p5g-r-1' })));
      await assertFails(setDoc(doc(ctx('p5g_recFree'), 'orders', uniq('o')),
        born(G, 'p5g_recFree', { cancel_refund_line: 0 })));
      await assertSucceeds(setDoc(doc(ctx('p5g_recFree'), 'orders', uniq('o')), born(G, 'p5g_recFree')));
    });

    it('ветка лаборатории не правит назначение с cancel_refund_id; то же без ключа — да', async () => {
      const cancel = { status: 'cancelled', cancel_reason: 'ошибка', ...stamp('p5g_lwlab') };
      await assertFails(updateDoc(doc(ctx('p5g_lwlab'), 'orders', 'p5g-o-forged'), cancel));
      await assertSucceeds(updateDoc(doc(ctx('p5g_lwlab'), 'orders', 'p5g-o-plain'), cancel));
    });
  });

  // ── точная форма записей клиента 5г — разрешено ──────────────────────────

  describe('точная форма записей клиента 5г — разрешено', () => {
    const AT = nowSec() - 90;
    const meta = (uid) => ({
      created_by: uid, created_by_name: nameOf(uid) || uid, created_at: sv(),
      session_id: `${uid}__${AT}`, section: '/staff',
      user_agent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)', build_id: '2026-12-08-p5g',
    });
    const pack = (who, uid, data, entry) => {
      const d = ctxAt(who, AT);
      const a = uniq('au');
      const b = writeBatch(d);
      b.update(doc(d, 'staff', uid), { ...data, change_id: a });
      b.set(doc(d, 'audit', a), entry);
      return b.commit();
    };
    const entry = (who, uid, action, summary, changes, extra = {}) => ({
      clinic_id: PROFILES[uid].clinic_id, module: 'staff', entity: 'staff', entity_id: uid,
      action, summary, changes, ...extra, ...meta(who),
    });

    it('«Завершить все сеансы» администратором: метка, автор, пара метки (и автора) в журнале', async () => {
      for (const who of ['p5g_super', 'p5g_owner2']) {
        await reset(who, 'p5g_doc');
        const v = nowSec() - 1;
        await assertSucceeds(pack(who, 'p5g_doc',
          { sessions_valid_after: v, sessions_valid_after_by: who, ...stamp(who) },
          entry(who, 'p5g_doc', 'sessions_end', 'Завершены все сеансы', {
            sessions_valid_after: { from: null, to: v },
            sessions_valid_after_by: { from: null, to: who },
          })));
      }
      // Повторное «завершить» поверх прежней метки — пара «было» = прежняя.
      const prev = (await storedDoc('staff', 'p5g_doc')).sessions_valid_after;
      const v2 = Math.max(prev, nowSec() - 1);
      await assertSucceeds(pack('p5g_super', 'p5g_doc',
        { sessions_valid_after: v2, sessions_valid_after_by: 'p5g_super', ...stamp('p5g_super') },
        entry('p5g_super', 'p5g_doc', 'sessions_end', 'Завершены все сеансы', {
          sessions_valid_after: { from: prev, to: v2 },
          sessions_valid_after_by: { from: 'p5g_owner2', to: 'p5g_super' },
        })));
      // Лежащая метка не меньше iat писателя (sessionMarkFields): пишется
      // ТА ЖЕ метка, меняется только автор — в журнале одна пара автора.
      await assertSucceeds(pack('p5g_owner2', 'p5g_doc',
        { sessions_valid_after: v2, sessions_valid_after_by: 'p5g_owner2', ...stamp('p5g_owner2') },
        entry('p5g_owner2', 'p5g_doc', 'sessions_end', 'Завершены все сеансы', {
          sessions_valid_after_by: { from: 'p5g_super', to: 'p5g_owner2' },
        })));
      await reset('p5g_doc');
    });

    it('«Выйти на всех устройствах» самим сотрудником: та же форма, своей веткой', async () => {
      await reset('p5g_doc');
      const v = nowSec() - 1;
      await assertSucceeds(pack('p5g_doc', 'p5g_doc',
        { sessions_valid_after: v, sessions_valid_after_by: 'p5g_doc', ...stamp('p5g_doc') },
        entry('p5g_doc', 'p5g_doc', 'sessions_end', 'Выход на всех устройствах', {
          sessions_valid_after: { from: null, to: v },
          sessions_valid_after_by: { from: null, to: 'p5g_doc' },
        })));
      await reset('p5g_doc');
    });

    it('разблокировка (5г): disabled, метка и автор; пары disabled и метки; причина', async () => {
      for (const who of ['p5g_super', 'p5g_owner2']) {
        await reset(who, 'p5g_blocked');
        const v = nowSec() - 1;
        await assertSucceeds(pack(who, 'p5g_blocked',
          { disabled: false, sessions_valid_after: v, sessions_valid_after_by: who, ...stamp(who) },
          entry(who, 'p5g_blocked', 'unblock', 'Доступ восстановлен: «…»', {
            disabled: { from: true, to: false },
            sessions_valid_after: { from: null, to: v },
            sessions_valid_after_by: { from: null, to: who },
          }, { reason: 'ошибочная блокировка' })));
      }
      await reset('p5g_blocked');
    });

    it('срок сеанса клиники владельцем: ключ и журнал клиники; входы клиники для окна «Клиники»', async () => {
      await resetClinic(CW);
      await assertSucceeds(clinicWrite('p5g_owner2', CW, { session_max_hours: 14, ...stamp('p5g_owner2') }, {
        db: ctxAt('p5g_owner2', AT),
        audit: {
          action: 'update', summary: 'Срок сеанса: 14 ч',
          changes: { session_max_hours: { from: null, to: 14 } }, ...meta('p5g_owner2'), section: '/clinics',
        },
      }));
      // Снять срок — поле удаляется (FieldValue.delete), пара «14 → null».
      await assertSucceeds(clinicWrite('p5g_owner2', CW, { session_max_hours: deleteField(), ...stamp('p5g_owner2') }, {
        db: ctxAt('p5g_owner2', AT),
        audit: {
          action: 'update', summary: 'Срок сеанса: без срока',
          changes: { session_max_hours: { from: 14, to: null } }, ...meta('p5g_owner2'), section: '/clinics',
        },
      }));
      await resetClinic(CW);
      // «По истории входов: K» — входы клиники (индекс login_events
      // (clinic_id ↑, at ↓)): владелец — да; запрос без клиники — только
      // владельцу; рядовой сотрудник — отказ.
      const q = (who, ...parts) => getDocs(query(collection(ctx(who), 'login_events'), ...parts));
      await assertSucceeds(q('p5g_owner2', where('clinic_id', '==', H), orderBy('at', 'desc'), limit(500)));
      await assertSucceeds(q('p5g_owner2', where('clinic_id', '==', H),
        where('at', '>=', Timestamp.fromMillis(Date.now() - 72 * HOUR * 1000)), orderBy('at', 'desc')));
      await assertFails(q('p5g_hrec', where('clinic_id', '==', H), orderBy('at', 'desc'), limit(500)));
    });
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// ФАЗА 5д «ИБН СИНА»: управляющий клиникой (staff.manage), роли клиники,
// настройки клиники с журналом (docs/ibn_sina/PHASE5_TZ.md: 3.1, 3.2, 3.4,
// 3.5, 4.5, 4.9 «5д»).
//
// Каждый «запрещено» стоит рядом с зеркальным «разрешено» (та же запись без
// проверяемого нарушения). Отказ записи staff почти всегда приходит по
// пределу 1000 выражений (вычисляются все ветки, ТЗ 4.9), поэтому ключевые
// условия доказаны мутантами (docs/ibn_sina/budget.md, «Фаза 5д»).
// Клиники и сотрудники — свои (префикс p5d).
// ─────────────────────────────────────────────────────────────────────────────
describe('Фаза 5д «Ибн Сина»: управляющий клиникой, роли клиники, настройки с журналом', () => {
  const M = 'p5d-a'; // клиника управляющего
  const O = 'p5d-b'; // другая клиника
  const LATE = 'p5d-late'; // оплата истекла — «только просмотр»
  const S1 = 'p5d-s1'; // клиника без настроек — их заводит держатель settings.manage
  const S2 = 'p5d-s2'; // клиника без настроек — их заводят супер и владелец
  const sv = serverTimestamp;
  const nowSec = () => Math.floor(Date.now() / 1000);
  const MGR_CODES = CATALOG_ROLES['Управляющий клиникой'] ?? [];
  const CASHIER = CATALOG_ROLES['Кассир'];
  const RECEPTION = CATALOG_ROLES['Ресепшен'];
  const HEAD = CATALOG_ROLES['Заведующий лабораторией'];
  const DIRECTOR = CATALOG_ROLES['Директор'];
  // Профиль «с явными кодами и cash.*»: заведующий + директор.
  const HEAVY = [...new Set([...HEAD, ...DIRECTOR])];
  const blkOld = (by, isSuper, kind = 'blocked') => ({
    disabled: true, disabled_kind: kind, blocked_reason: 'прежняя блокировка',
    blocked_at: Timestamp.now(), blocked_by: by, blocked_by_name: 'кто-то',
    blocked_by_super: isSuper,
  });

  const PROFILES = {
    p5d_super: catalogStaff(M, 'Супер-админ', { is_platform_admin: false, full_name: 'Супер 5д' }),
    p5d_super2: catalogStaff(M, 'Супер-админ', { is_platform_admin: false, full_name: 'Супер 5д №2' }),
    p5d_owner: catalogStaff(O, 'Супер-админ', {
      is_platform_admin: true, permissions: ['clinics.manage'], full_name: 'Владелец 5д',
    }),
    // Владелец платформы, числящийся в клинике управляющего.
    p5d_ownerHome: catalogStaff(M, 'Супер-админ', {
      is_platform_admin: true, permissions: ['clinics.manage'], full_name: 'Владелец дома 5д',
    }),
    p5d_mgr: catalogStaff(M, 'Управляющий клиникой', { full_name: 'Управляющий 5д' }),
    // Узкий держатель staff.manage: коды Ресепшена + staff.manage.
    p5d_mgrN: catalogStaff(M, 'Ресепшен', {
      permissions: [...RECEPTION, 'staff.manage'], full_name: 'Управляющий узкий 5д',
    }),
    p5d_mgrLate: catalogStaff(LATE, 'Управляющий клиникой', { full_name: 'Управляющий просрочка' }),
    p5d_mgrO: catalogStaff(O, 'Управляющий клиникой', { full_name: 'Управляющий другой' }),
    // Держатель только settings.manage (без staff.manage).
    p5d_setmgr: catalogStaff(M, 'Ресепшен', { permissions: [...RECEPTION, 'settings.manage'] }),
    p5d_setmgrS1: catalogStaff(S1, 'Ресепшен', { permissions: [...RECEPTION, 'settings.manage'] }),
    p5d_superS2: catalogStaff(S2, 'Супер-админ', { is_platform_admin: false }),
    p5d_rec: catalogStaff(M, 'Ресепшен', { full_name: 'Ресепшен 5д' }),
    p5d_cash: catalogStaff(M, 'Кассир', { full_name: 'Кассир 5д' }),
    p5d_head: catalogStaff(M, 'Заведующий лабораторией', { full_name: 'Заведующий 5д' }),
    p5d_dir: catalogStaff(M, 'Директор', { full_name: 'Директор 5д' }),
    p5d_heavy: catalogStaff(M, 'Директор', { permissions: HEAVY }),
    p5d_otherRec: catalogStaff(O, 'Ресепшен'),
    // Супер и владелец платформы с ролью-подписью не «Супер-админ»: отсечка
    // цели обязана идти по флагам, а не только по подписи.
    p5d_superLbl: catalogStaff(M, 'Директор', { is_superuser: true, full_name: 'Супер-директор 5д' }),
    p5d_ownerLbl: catalogStaff(M, 'Директор', { is_platform_admin: true, full_name: 'Владелец-директор 5д' }),
    p5d_blkMgr: catalogStaff(M, 'Кассир', blkOld('p5d_mgr', false)),
    p5d_blkSuper: catalogStaff(M, 'Кассир', blkOld('p5d_super', true)),
    p5d_deact: catalogStaff(M, 'Кассир', blkOld('p5d_mgr', false, 'deactivated')),
    // Отключён до 5б: ни вида, ни blocked_by_super.
    p5d_old: catalogStaff(M, 'Кассир', { disabled: true }),
    // Вид «заблокирован» без blocked_by_super (флаг потерян): кто блокировал —
    // неизвестно, значит, включает только супер (умолчание флага — true).
    p5d_oldBlk: catalogStaff(M, 'Кассир', {
      disabled: true, disabled_kind: 'blocked', blocked_reason: 'прежняя блокировка',
    }),
    p5d_lateSuper: catalogStaff(LATE, 'Супер-админ', { is_platform_admin: false }),
    p5d_lateRec: catalogStaff(LATE, 'Ресепшен'),
    // Сведение 5д — цели записей «точной формы клиента».
    p5d_xRole: catalogStaff(M, 'Кассир', { full_name: 'Кассир сведение 5д' }),
    p5d_xHolder: catalogStaff(M, 'Кассир', {
      full_name: 'Носитель роли 5д',
      permissions: ['payments.read', 'patients.read', 'visits.read'],
      role: 'Роль 5д', role_ids: [`${M}__seed_role`, 'catalog:Кассир'],
    }),
    p5d_xBlock: catalogStaff(M, 'Кассир', { full_name: 'Блокируемый 5д' }),
  };
  // Профиль без ключа is_superuser (заведён до того, как клиент стал его
  // писать): смена роли управляющим не должна его добавлять (сведение 5д).
  PROFILES.p5d_xNoFlag = (({ is_superuser: _x, ...rest }) => rest)(
    catalogStaff(M, 'Кассир', { full_name: 'Без флага 5д' }));
  const CLINICS = {
    [M]: { name: 'Клиника 5д', active: true, paid_until: tsIn(30) },
    [O]: { name: 'Другая 5д', active: true, paid_until: tsIn(30) },
    [LATE]: { name: 'Просрочена 5д', active: true, paid_until: tsIn(-10) },
    [S1]: { name: 'Без настроек 5д', active: true, paid_until: tsIn(30) },
    [S2]: { name: 'Без настроек 5д №2', active: true, paid_until: tsIn(30) },
  };
  const reset = (...uids) => testEnv.withSecurityRulesDisabled(async (c) => {
    for (const u of uids) await setDoc(doc(c.firestore(), 'staff', u), PROFILES[u]);
  });
  const stamp = (who) => ({ updated_by: who, updated_at: sv() });
  const nameOf = (who) => (PROFILES[who].full_name ?? '').trim();
  const blk = (who) => blockFields(who, nameOf(who), PROFILES[who].is_superuser === true);
  const mark = (who) => ({ sessions_valid_after: nowSec() - 1, sessions_valid_after_by: who });
  let seq = 0;
  const uniq = (tag) => { seq += 1; return `p5d-${tag}-${RUN_5B}-${seq}`; };
  /** Новый профиль (создание) — как пишет клиент: без служебных ключей. */
  const newProfile = (who, over = {}) => {
    const d = {
      clinic_id: M, full_name: 'Новый 5д', email: 'n5d@clinic.kg', role: 'Кассир',
      role_ids: ['catalog:Кассир'], permissions: CASHIER, is_superuser: false, disabled: false,
      created_by: who, created_at: sv(), ...over,
    };
    for (const k of Object.keys(d)) if (d[k] === undefined) delete d[k];
    return d;
  };
  const create = (who, data, opts = {}) => staffWrite(who, uniq('st'), data, { create: true, ...opts });
  const upd = (who, uid, data, opts = {}) => staffWrite(who, uid, { ...data, ...stamp(who) }, opts);

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      for (const [id, d] of Object.entries(CLINICS)) await setDoc(doc(db, 'clinics', id), d);
      for (const cid of [M, O, S1, S2]) await deleteDoc(doc(db, 'clinic_settings', cid));
      // Настройки клиники управляющего и другой — для правки (создание — в S1/S2).
      await setDoc(doc(db, 'clinic_settings', M), {
        clinic_id: M, legal_name: 'ОсОО «Клиника 5д»', four_eyes: true,
        created_by: 'seed', created_at: Timestamp.now(), updated_by: 'seed', updated_at: Timestamp.now(),
      });
      await setDoc(doc(db, 'clinic_settings', O), {
        clinic_id: O, legal_name: 'ОсОО «Другая 5д»',
        created_by: 'seed', created_at: Timestamp.now(), updated_by: 'seed', updated_at: Timestamp.now(),
      });
      // Зеркала исполнителей.
      for (const u of ['p5d_rec', 'p5d_super2', 'p5d_otherRec', 'p5d_lateSuper', 'p5d_lateRec']) {
        await setDoc(doc(db, 'specialists', u), {
          clinic_id: PROFILES[u].clinic_id, full_name: nameOf(u), role: PROFILES[u].role,
          disabled: false, updated_at: Timestamp.now(),
        });
      }
      for (const u of ['p5d_cash', 'p5d_head']) await deleteDoc(doc(db, 'specialists', u));
      // Роль клиники M для правки и чтения; роль клиники O — для чтения чужим.
      for (const [rid, cid] of [[`${M}__seed_role`, M], [`${O}__seed_role`, O]]) {
        await setDoc(doc(db, 'roles', rid), {
          clinic_id: cid, key: 'seed_role', name: 'Роль 5д', permissions: ['patients.read'],
          base_role: null, archived: false, change_id: 'seed', created_by: 'seed',
          created_at: Timestamp.now(),
        });
      }
    });
    await reset(...Object.keys(PROFILES));
  });

  it('каталог: «Управляющий клиникой» несёт staff.manage и settings.manage и ни одного другого кода managerForbidden()', () => {
    assert.ok(MGR_CODES.includes('staff.manage') && MGR_CODES.includes('settings.manage'),
      'роль «Управляющий клиникой» не разобрана из role_catalog.dart');
    for (const c of ['cash.adjust', 'cash.override', 'lab.refs.approve', 'analyses.verify',
      'analyses.approve', 'clinics.manage']) {
      assert.ok(!MGR_CODES.includes(c), `у управляющего ${c}`);
    }
  });

  // ── staff: чтение ─────────────────────────────────────────────────────────

  it('чтение staff: управляющий — своя клиника (документ и список с clinic_id); чужая, без фильтра — отказ; рядовой — отказ', async () => {
    await assertSucceeds(getDoc(doc(ctx('p5d_mgr'), 'staff', 'p5d_rec')));
    await assertSucceeds(getDocs(query(collection(ctx('p5d_mgr'), 'staff'), where('clinic_id', '==', M))));
    await assertFails(getDoc(doc(ctx('p5d_mgr'), 'staff', 'p5d_otherRec')));
    await assertFails(getDocs(query(collection(ctx('p5d_mgr'), 'staff'), where('clinic_id', '==', O))));
    await assertFails(getDocs(collection(ctx('p5d_mgr'), 'staff')));
    // Узкий держатель (Ресепшен + staff.manage, без dashboard.view и
    // payroll.manage) читает только благодаря staff.manage.
    await assertSucceeds(getDoc(doc(ctx('p5d_mgrN'), 'staff', 'p5d_cash')));
    await assertSucceeds(getDocs(query(collection(ctx('p5d_mgrN'), 'staff'), where('clinic_id', '==', M))));
    // Без staff.manage (и без dashboard.view/payroll.manage) — нет.
    await assertFails(getDoc(doc(ctx('p5d_rec'), 'staff', 'p5d_cash')));
    // Держатель только settings.manage — нет.
    await assertFails(getDoc(doc(ctx('p5d_setmgr'), 'staff', 'p5d_cash')));
    // Управляющий в «только просмотр» читает (чтение оплаты не требует).
    await assertSucceeds(getDoc(doc(ctx('p5d_mgrLate'), 'staff', 'p5d_lateRec')));
  });

  // ── staff: создание управляющим ───────────────────────────────────────────

  describe('создание профиля держателем staff.manage', () => {
    it('в пределах своих кодов, с ролями, телефоном и приглашением, с журналом — да', async () => {
      await assertSucceeds(create('p5d_mgr', newProfile('p5d_mgr', {
        phone: '+996 555 000 111', invited_at: sv(),
        role_ids: ['catalog:Кассир', `${M}__seed_role`],
      })));
      await assertSucceeds(create('p5d_mgrN', newProfile('p5d_mgrN', {
        role: 'Ресепшен', role_ids: ['catalog:Ресепшен'], permissions: RECEPTION,
      })));
    });

    it('код, которого нет у себя — отказ; свой — да', async () => {
      await assertFails(create('p5d_mgrN', newProfile('p5d_mgrN', {
        permissions: [...CASHIER, 'finance.view'],
      })));
      await assertSucceeds(create('p5d_mgrN', newProfile('p5d_mgrN', {
        permissions: [...CASHIER, 'reports.view'],
      })));
    });

    it('staff.manage, settings.manage, явный код, cash.adjust, cash.override — отказ (каждый); супер такого заводит', async () => {
      for (const c of ['staff.manage', 'settings.manage', 'analyses.approve', 'analyses.verify',
        'lab.refs.approve', 'cash.adjust', 'cash.override']) {
        await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { permissions: [...CASHIER, c] })), c);
      }
      await assertSucceeds(create('p5d_super', newProfile('p5d_super', {
        permissions: [...CASHIER, 'cash.override', 'staff.manage'],
      })));
    });

    it('супер, владелец платформы, роль «Супер-админ», ставка процента — отказ; без них — да', async () => {
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { is_superuser: true })));
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { is_platform_admin: true })));
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { role: 'Супер-админ' })));
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { salary_percent: 10 })));
      await assertSucceeds(create('p5d_mgr', newProfile('p5d_mgr', { is_platform_admin: false })));
    });

    it('чужая клиника; без журнала; служебный ключ; в «только просмотр» — отказ', async () => {
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { clinic_id: O })));
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr'), { noAudit: true }));
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { blocked_reason: 'x' })));
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { sessions_valid_after: nowSec() - 1 })));
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { temp_until: {} })));
      await assertFails(create('p5d_mgr', newProfile('p5d_mgr', { invited_at: Timestamp.fromMillis(Date.now() - 864e5) })));
      await assertFails(create('p5d_mgrLate', newProfile('p5d_mgrLate', { clinic_id: LATE })));
      await assertSucceeds(create('p5d_mgr', newProfile('p5d_mgr')));
    });

    it('role_ids: больше 5, не строка, null, не список — отказ; 5 строк, пустой список — да (управляющий и супер)', async () => {
      const ids = (n) => Array.from({ length: n }, (_, i) => `catalog:Роль ${i}`);
      for (const who of ['p5d_mgr', 'p5d_super']) {
        await assertFails(create(who, newProfile(who, { role_ids: ids(6) })), who);
        await assertFails(create(who, newProfile(who, { role_ids: ['catalog:Кассир', 7] })), who);
        await assertFails(create(who, newProfile(who, { role_ids: [1, 2, 3, 4, 'x'] })), who);
        await assertFails(create(who, newProfile(who, { role_ids: null })), who);
        await assertFails(create(who, newProfile(who, { role_ids: 'catalog:Кассир' })), who);
        await assertSucceeds(create(who, newProfile(who, { role_ids: ids(5) })), who);
        await assertSucceeds(create(who, newProfile(who, { role_ids: [] })), who);
      }
    });
  });

  // ── staff: правка управляющим ─────────────────────────────────────────────

  describe('правка профиля держателем staff.manage', () => {
    it('свой код, роль и роли, телефон, должность — да; чужой код — отказ', async () => {
      await reset('p5d_cash');
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash', {
        permissions: [...CASHIER, 'finance.view'], role: 'Кассир',
        role_ids: ['catalog:Кассир', `${M}__seed_role`], phone: '+996 555 222 333', position: 'кассир',
      }));
      await reset('p5d_cash');
      await assertFails(upd('p5d_mgrN', 'p5d_cash', { permissions: [...CASHIER, 'finance.view'] }));
      await assertSucceeds(upd('p5d_mgrN', 'p5d_cash', { permissions: [...CASHIER, 'patients.create'] }));
      await reset('p5d_cash');
    });

    it('переименовать заведующего с analyses.approve — да; снять analyses.approve или lab.refs.approve — отказ', async () => {
      await reset('p5d_head');
      await assertSucceeds(upd('p5d_mgr', 'p5d_head', { full_name: 'Заведующий (переименован)' }));
      await assertFails(upd('p5d_mgr', 'p5d_head', {
        permissions: HEAD.filter((c) => c !== 'analyses.approve'),
      }));
      await assertFails(upd('p5d_mgr', 'p5d_head', {
        permissions: HEAD.filter((c) => c !== 'lab.refs.approve'),
      }));
      await reset('p5d_head');
    });

    it('снять cash.adjust или cash.override у Директора — отказ; снять свой код у профиля с явными и cash.* — да', async () => {
      await reset('p5d_dir', 'p5d_heavy');
      await assertFails(upd('p5d_mgr', 'p5d_dir', { permissions: DIRECTOR.filter((c) => c !== 'cash.adjust') }));
      await assertFails(upd('p5d_mgr', 'p5d_dir', { permissions: DIRECTOR.filter((c) => c !== 'cash.override') }));
      await assertSucceeds(upd('p5d_mgr', 'p5d_dir', { permissions: DIRECTOR.filter((c) => c !== 'payments.read') }));
      await assertSucceeds(upd('p5d_mgr', 'p5d_heavy', { permissions: HEAVY.filter((c) => c !== 'payments.read') }));
      await reset('p5d_dir', 'p5d_heavy');
    });

    it('выдать staff.manage, settings.manage, cash.override, явный код — отказ (каждый); свой код — да', async () => {
      await reset('p5d_cash');
      for (const c of ['staff.manage', 'settings.manage', 'cash.override', 'analyses.approve']) {
        await assertFails(upd('p5d_mgr', 'p5d_cash', { permissions: [...CASHIER, c] }), c);
      }
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash', { permissions: [...CASHIER, 'dashboard.view'] }));
      await reset('p5d_cash');
    });

    it('тронуть супера или владельца платформы — отказ; супер правит того же — да', async () => {
      await reset('p5d_super2', 'p5d_ownerHome');
      await assertFails(upd('p5d_mgr', 'p5d_super2', { full_name: 'Супер переименован' }));
      await assertFails(upd('p5d_mgr', 'p5d_ownerHome', { full_name: 'Владелец переименован' }));
      await assertFails(upd('p5d_mgr', 'p5d_super2', blk('p5d_mgr'), { audit: { reason: 'нарушение' } }));
      await assertSucceeds(upd('p5d_super', 'p5d_super2', { full_name: 'Супер переименован' }));
      await reset('p5d_super2', 'p5d_ownerHome');
    });

    it('супер и владелец с подписью «Директор» — отказ по флагу; рядовой Директор — да', async () => {
      await reset('p5d_superLbl', 'p5d_ownerLbl', 'p5d_dir');
      await assertFails(upd('p5d_mgr', 'p5d_superLbl', { full_name: 'Х' }));
      await assertFails(upd('p5d_mgr', 'p5d_ownerLbl', { full_name: 'Х' }));
      await assertSucceeds(upd('p5d_mgr', 'p5d_dir', { full_name: 'Х' }));
      await assertSucceeds(upd('p5d_super', 'p5d_superLbl', { full_name: 'Х' }));
      await reset('p5d_superLbl', 'p5d_ownerLbl', 'p5d_dir');
    });

    it('сделать цель супером (флаг, роль-подпись), владельцем — отказ; другая роль — да', async () => {
      await reset('p5d_cash');
      await assertFails(upd('p5d_mgr', 'p5d_cash', { is_superuser: true }));
      await assertFails(upd('p5d_mgr', 'p5d_cash', { role: 'Супер-админ' }));
      await assertFails(upd('p5d_mgr', 'p5d_cash', { is_platform_admin: true }));
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash', { role: 'Регистратор' }));
      await reset('p5d_cash');
    });

    it('править себя — отказ (ФИО, права, роли); своя должность своей веткой — да', async () => {
      await reset('p5d_mgr');
      await assertFails(upd('p5d_mgr', 'p5d_mgr', { full_name: 'Управляющий себе' }));
      await assertFails(upd('p5d_mgr', 'p5d_mgr', { permissions: MGR_CODES.filter((c) => c !== 'kkm.manage') }));
      await assertFails(upd('p5d_mgr', 'p5d_mgr', { role_ids: ['catalog:Директор'] }));
      await assertSucceeds(updateDoc(doc(ctx('p5d_mgr'), 'staff', 'p5d_mgr'), {
        position: 'управляющий', ...stamp('p5d_mgr'),
      }));
      await reset('p5d_mgr');
    });

    it('ставка, клиника, факсимиле, последний вход, temp_until, invited_at, почта, автор — отказ (каждый); то же без ключа — да', async () => {
      await reset('p5d_cash');
      const bad = {
        salary_percent: 15,
        clinic_id: O,
        signature_png: 'iVBORw0KGgo=',
        last_login_at: sv(),
        temp_until: { 'payments.create': tsIn(3) },
        invited_at: sv(),
        email: 'other@clinic.kg',
        created_by: 'p5d_mgr',
      };
      for (const [k, v] of Object.entries(bad)) {
        await assertFails(upd('p5d_mgr', 'p5d_cash', { full_name: 'Кассир (правка)', [k]: v }), k);
      }
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash', { full_name: 'Кассир (правка)' }));
      // invite_sent_at — только временем сервера.
      await assertFails(upd('p5d_mgr', 'p5d_cash', { invite_sent_at: Timestamp.fromMillis(Date.now() - 864e5) }));
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash', { invite_sent_at: sv() }));
      await reset('p5d_cash');
    });

    it('блокировка: с видом и причиной — да (и деактивация); без причины, без вида, чужой blocked_by, blocked_at не сервера, blocked_by_super true, чужое имя — отказ', async () => {
      await reset('p5d_cash');
      const good = blk('p5d_mgr');
      const bads = [
        { ...good, blocked_reason: undefined },
        { ...good, disabled_kind: undefined },
        { ...good, blocked_by: 'p5d_super' },
        { ...good, blocked_at: Timestamp.fromMillis(Date.now() - 60e3) },
        { ...good, blocked_by_super: true },
        { ...good, blocked_by_name: 'Супер 5д' },
      ];
      for (const b of bads) {
        for (const k of Object.keys(b)) if (b[k] === undefined) delete b[k];
        await assertFails(upd('p5d_mgr', 'p5d_cash', b, { audit: { reason: 'нарушение порядка работы' } }),
          JSON.stringify(Object.keys(b)));
      }
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash', good, { audit: { reason: 'нарушение порядка работы' } }));
      await reset('p5d_cash');
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash',
        blockFields('p5d_mgr', nameOf('p5d_mgr'), false, 'deactivated'), { audit: { reason: 'уволен' } }));
      await reset('p5d_cash');
    });

    it('снять СВОЮ блокировку (вид «заблокирован», не супером) со свежей меткой и причиной — да; без метки, без причины — отказ', async () => {
      await reset('p5d_blkMgr');
      await assertFails(upd('p5d_mgr', 'p5d_blkMgr', { disabled: false }, { audit: { reason: 'ошибка блокировки' } }));
      await assertFails(upd('p5d_mgr', 'p5d_blkMgr', { disabled: false, ...mark('p5d_mgr') }));
      await assertSucceeds(upd('p5d_mgr', 'p5d_blkMgr', { disabled: false, ...mark('p5d_mgr') },
        { audit: { reason: 'ошибочная блокировка' } }));
      await reset('p5d_blkMgr');
    });

    it('включить деактивированного, заблокированного супером, отключённого до 5б — отказ; супер включает — да', async () => {
      for (const u of ['p5d_deact', 'p5d_blkSuper', 'p5d_old', 'p5d_oldBlk']) {
        await reset(u);
        await assertFails(upd('p5d_mgr', u, { disabled: false, ...mark('p5d_mgr') },
          { audit: { reason: 'вернуть на работу' } }), u);
        await assertSucceeds(upd('p5d_super', u, { disabled: false, ...mark('p5d_super') },
          { audit: { reason: 'вернуть на работу' } }), u);
        await reset(u);
      }
    });

    it('правка отключённого (не включая) — да; поля блокировки у отключённого — отказ', async () => {
      await reset('p5d_blkSuper');
      await assertSucceeds(upd('p5d_mgr', 'p5d_blkSuper', { full_name: 'Кассир (уволен)' }));
      await assertFails(upd('p5d_mgr', 'p5d_blkSuper', { blocked_by_super: false }));
      await reset('p5d_blkSuper');
    });

    it('завершить сеансы: свежая метка — да; будущая, чужой автор — отказ', async () => {
      await reset('p5d_cash');
      await assertFails(upd('p5d_mgr', 'p5d_cash', { ...mark('p5d_mgr'), sessions_valid_after: nowSec() + 600 }));
      await assertFails(upd('p5d_mgr', 'p5d_cash', { ...mark('p5d_mgr'), sessions_valid_after_by: 'p5d_super' }));
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash', mark('p5d_mgr')));
      await reset('p5d_cash');
    });

    it('role_ids: больше 5, не строка, null, удаление — отказ; 5 строк, пустой — да (управляющий и супер)', async () => {
      const ids = (n) => Array.from({ length: n }, (_, i) => `catalog:Роль ${i}`);
      for (const who of ['p5d_mgr', 'p5d_super']) {
        await reset('p5d_cash');
        await assertFails(upd(who, 'p5d_cash', { role_ids: ids(6) }), who);
        await assertFails(upd(who, 'p5d_cash', { role_ids: [1] }), who);
        await assertFails(upd(who, 'p5d_cash', { role_ids: ['a', 'b', 'c', 'd', 5] }), who);
        await assertFails(upd(who, 'p5d_cash', { role_ids: null }), who);
        await assertSucceeds(upd(who, 'p5d_cash', { role_ids: ids(5) }), who);
        await assertFails(upd(who, 'p5d_cash', { role_ids: deleteField() }), who);
        await assertSucceeds(upd(who, 'p5d_cash', { role_ids: [] }), who);
      }
      await reset('p5d_cash');
    });

    it('без журнала, журнал про другого, подложная пара прав, старый change_id — отказ; с журналом — да', async () => {
      await reset('p5d_cash');
      await assertFails(upd('p5d_mgr', 'p5d_cash', { full_name: 'Х' }, { noAudit: true }));
      await assertFails(upd('p5d_mgr', 'p5d_cash', { full_name: 'Х' }, { audit: { entity_id: 'p5d_rec' } }));
      await assertFails(upd('p5d_mgr', 'p5d_cash', { permissions: [...CASHIER, 'finance.view'] },
        { audit: { changes: { permissions: { from: CASHIER, to: CASHIER } } } }));
      await assertFails(upd('p5d_mgr', 'p5d_cash', { role_ids: ['catalog:Кассир'] },
        { audit: { changes: { role_ids: { from: null, to: [] } } } }));
      const old = newAuditId();
      await assertSucceeds(upd('p5d_mgr', 'p5d_cash', { full_name: 'Х1' }, { auditId: old }));
      // Тот же id ещё раз: запись журнала уже есть — !exists отказывает.
      await assertFails(upd('p5d_mgr', 'p5d_cash', { full_name: 'Х2' }, { auditId: old }));
      await reset('p5d_cash');
    });

    it('«только просмотр» (оплата истекла): управляющий — отказ; супер отключает другого — да', async () => {
      await reset('p5d_lateRec');
      await assertFails(upd('p5d_mgrLate', 'p5d_lateRec', { full_name: 'Х' }));
      await assertFails(upd('p5d_mgrLate', 'p5d_lateRec', blk('p5d_mgrLate'), { audit: { reason: 'нарушение' } }));
      await assertSucceeds(upd('p5d_lateSuper', 'p5d_lateRec', blk('p5d_lateSuper'), { audit: { reason: 'нарушение' } }));
      await reset('p5d_lateRec');
    });

    it('чужая клиника — отказ; управляющий той клиники — да', async () => {
      await reset('p5d_otherRec');
      await assertFails(upd('p5d_mgr', 'p5d_otherRec', { full_name: 'Х' }));
      await assertSucceeds(upd('p5d_mgrO', 'p5d_otherRec', { full_name: 'Х' }));
      await reset('p5d_otherRec');
    });

    it('отсечка супера и владельца: их запись проходит при ветке staff.manage (роль, блокировка, себе ФИО, коды)', async () => {
      await reset('p5d_cash', 'p5d_super', 'p5d_otherRec');
      await assertSucceeds(upd('p5d_super', 'p5d_cash', { role: 'Регистратор', permissions: CATALOG_ROLES['Регистратор'] }));
      await assertSucceeds(upd('p5d_super', 'p5d_cash', blk('p5d_super'), { audit: { reason: 'нарушение' } }));
      await assertSucceeds(upd('p5d_super', 'p5d_super', { full_name: 'Супер 5д (себе)' }));
      await assertSucceeds(upd('p5d_owner', 'p5d_otherRec', { permissions: [...RECEPTION, 'cash.adjust'] }));
      await reset('p5d_cash', 'p5d_super', 'p5d_otherRec');
    });
  });

  // ── specialists: зеркало ──────────────────────────────────────────────────

  describe('зеркало specialists', () => {
    const mirror = (u, over = {}) => ({
      clinic_id: PROFILES[u].clinic_id, full_name: nameOf(u), role: PROFILES[u].role,
      disabled: false, updated_at: sv(), ...over,
    });
    it('управляющий: зеркало своего сотрудника — создать и править да; супера и чужой клиники — отказ', async () => {
      await assertSucceeds(setDoc(doc(ctx('p5d_mgr'), 'specialists', 'p5d_cash'), mirror('p5d_cash')));
      await assertSucceeds(setDoc(doc(ctx('p5d_mgr'), 'specialists', 'p5d_rec'),
        mirror('p5d_rec'), { merge: true }));
      await assertFails(setDoc(doc(ctx('p5d_mgr'), 'specialists', 'p5d_super2'),
        mirror('p5d_super2', { full_name: 'Х' }), { merge: true }));
      await assertFails(setDoc(doc(ctx('p5d_mgr'), 'specialists', 'p5d_otherRec'),
        mirror('p5d_otherRec', { full_name: 'Х' }), { merge: true }));
      await assertFails(setDoc(doc(ctx('p5d_mgr'), 'specialists', 'p5d_otherRec'),
        mirror('p5d_otherRec', { clinic_id: M }), { merge: true }));
      // Супер — зеркало другого супера своей клиники, как раньше.
      await assertSucceeds(setDoc(doc(ctx('p5d_super'), 'specialists', 'p5d_super2'),
        mirror('p5d_super2', { full_name: 'Супер 5д №2' }), { merge: true }));
      // Рядовой без staff.manage — нет; управляющий — да.
      await assertFails(setDoc(doc(ctx('p5d_rec'), 'specialists', 'p5d_head'), mirror('p5d_head')));
      await assertSucceeds(setDoc(doc(ctx('p5d_mgr'), 'specialists', 'p5d_head'), mirror('p5d_head')));
    });

    // Ревью 5д: зеркало — отражение профиля. Управляющий не «включает» через
    // него уволенного супером (Б9) и не переписывает подпись роли; каждая
    // сверка mgrMirrorOk проверена мутантом (budget.md, «Фаза 5д»).
    it('управляющий: зеркало только как профиль — включить уволенного супером, чужая роль/имя, «Супер-админ», лишний ключ — отказ', async () => {
      const ref = (u) => doc(ctx('p5d_mgr'), 'specialists', u);
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await setDoc(doc(c.firestore(), 'specialists', 'p5d_blkSuper'), {
          clinic_id: M, full_name: nameOf('p5d_blkSuper'), role: PROFILES.p5d_blkSuper.role,
          disabled: true, updated_at: Timestamp.now(),
        });
        await setDoc(doc(c.firestore(), 'specialists', 'p5d_rec'), {
          clinic_id: M, full_name: nameOf('p5d_rec'), role: PROFILES.p5d_rec.role,
          disabled: false, updated_at: Timestamp.now(),
        });
        await deleteDoc(doc(c.firestore(), 'specialists', 'p5d_dir'));
      });
      await reset('p5d_blkSuper', 'p5d_rec', 'p5d_dir');
      // Находка ревью: disabled:false + роль «Супер-админ» одним updateDoc.
      await assertFails(updateDoc(ref('p5d_blkSuper'),
        { disabled: false, role: 'Супер-админ', updated_at: sv() }));
      await assertFails(updateDoc(ref('p5d_blkSuper'), { disabled: false, updated_at: sv() }));
      // Отключённому — переименовать как в профиле можно (disabled совпадает).
      await assertSucceeds(updateDoc(ref('p5d_blkSuper'),
        { full_name: nameOf('p5d_blkSuper'), disabled: true, updated_at: sv() }));
      // Работающего «отключить» в зеркале мимо профиля — отказ.
      await assertFails(updateDoc(ref('p5d_rec'), { disabled: true, updated_at: sv() }));
      // Роль и имя — только как в профиле; «Супер-админ» — никогда.
      await assertFails(updateDoc(ref('p5d_rec'), { role: 'Кассир', updated_at: sv() }));
      await assertFails(updateDoc(ref('p5d_rec'), { role: 'Супер-админ', updated_at: sv() }));
      await assertFails(updateDoc(ref('p5d_rec'), { full_name: 'Другой человек', updated_at: sv() }));
      await assertSucceeds(updateDoc(ref('p5d_rec'),
        { role: PROFILES.p5d_rec.role, full_name: nameOf('p5d_rec'), updated_at: sv() }));
      // Лишний ключ (не поле зеркала) — отказ.
      await assertFails(updateDoc(ref('p5d_rec'), { permissions: ['cash.adjust'], updated_at: sv() }));
      // Создание: disabled обязан совпасть с профилем, роль — с профилем.
      await assertFails(setDoc(ref('p5d_dir'), mirror('p5d_dir', { disabled: true })));
      await assertFails(setDoc(ref('p5d_dir'), mirror('p5d_dir', { role: 'Кассир' })));
      await assertFails(setDoc(ref('p5d_dir'), mirror('p5d_dir', { note: 'x' })));
      await assertSucceeds(setDoc(ref('p5d_dir'), mirror('p5d_dir')));
      // Зеркало с чужой подписью «Супер-админ» (записано мимо клиента):
      // управляющий не правит его, не исправив роль; самолечение (роль как в
      // профиле) — да.
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await setDoc(doc(c.firestore(), 'specialists', 'p5d_cash'), {
          clinic_id: M, full_name: nameOf('p5d_cash'), role: 'Супер-админ',
          disabled: false, updated_at: Timestamp.now(),
        });
      });
      await reset('p5d_cash');
      await assertFails(updateDoc(ref('p5d_cash'), { disabled: false, updated_at: sv() }));
      await assertSucceeds(setDoc(ref('p5d_cash'), mirror('p5d_cash'), { merge: true }));
      // Супер и владелец платформы с подписью «Директор» — по флагам, не по
      // подписи (у супера с подписью «Супер-админ» отказ дал бы и запрет роли).
      await reset('p5d_ownerLbl', 'p5d_superLbl');
      await assertFails(setDoc(ref('p5d_ownerLbl'), mirror('p5d_ownerLbl'), { merge: true }));
      await assertFails(setDoc(ref('p5d_superLbl'), mirror('p5d_superLbl'), { merge: true }));
      // Супер снимает свою блокировку и в зеркале — как раньше.
      await assertSucceeds(updateDoc(doc(ctx('p5d_super'), 'specialists', 'p5d_blkSuper'),
        { disabled: false, updated_at: sv() }));
    });

    it('зеркало супера создать управляющим — отказ', async () => {
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await deleteDoc(doc(c.firestore(), 'specialists', 'p5d_super'));
      });
      await assertFails(setDoc(doc(ctx('p5d_mgr'), 'specialists', 'p5d_super'), mirror('p5d_super')));
      await assertSucceeds(setDoc(doc(ctx('p5d_super2'), 'specialists', 'p5d_super'), mirror('p5d_super')));
    });

    it('«только просмотр»: супер отключает зеркало другого — да; своё — отказ', async () => {
      await assertFails(updateDoc(doc(ctx('p5d_lateSuper'), 'specialists', 'p5d_lateSuper'),
        { disabled: true, updated_at: sv() }));
      await assertSucceeds(updateDoc(doc(ctx('p5d_lateSuper'), 'specialists', 'p5d_lateRec'),
        { disabled: true, updated_at: sv() }));
    });
  });

  // ── roles: роли клиники ───────────────────────────────────────────────────

  describe('роли клиники (roles)', () => {
    const key = () => { seq += 1; return `k${seq}_${RUN_5B}`; };
    const roleDoc = (who, cid, k, over = {}) => {
      const d = {
        clinic_id: cid, key: k, name: `Роль ${k}`, permissions: ['patients.read', 'visits.read'],
        base_role: 'Регистратор', archived: false, created_by: who, created_at: sv(),
        updated_by: who, updated_at: sv(), ...over,
      };
      for (const x of Object.keys(d)) if (d[x] === undefined) delete d[x];
      return d;
    };
    /** Запись роли пакетом с журналом (module 'roles', entity_id — id роли). */
    const roleWrite = async (who, rid, data, opts = {}) => {
      const prev = opts.create ? null : await storedDoc('roles', rid);
      const id = opts.auditId ?? newAuditId();
      const entry = {
        clinic_id: data.clinic_id ?? prev?.clinic_id, module: 'roles', entity: 'role', entity_id: rid,
        action: opts.create ? 'create' : 'update', summary: 'Роль клиники',
        created_by: who, created_at: sv(), ...(opts.audit ?? {}),
      };
      for (const k of Object.keys(entry)) if (entry[k] === undefined) delete entry[k];
      const db = ctx(who);
      const b = writeBatch(db);
      if (opts.create) b.set(doc(db, 'roles', rid), { ...data, change_id: id });
      else b.update(doc(db, 'roles', rid), { ...data, change_id: id });
      if (!opts.noAudit) b.set(doc(db, 'audit', id), entry);
      return b.commit();
    };
    const createRole = (who, cid, over = {}, opts = {}) => {
      const k = key();
      return roleWrite(who, `${cid}__${k}`, roleDoc(who, cid, k, over), { create: true, ...opts });
    };
    const editRole = (who, rid, data, opts) => roleWrite(who, rid, { ...data, ...stamp(who) }, opts);
    const SEED = `${M}__seed_role`;

    it('создают: супер своей клиники, владелец в чужой, управляющий из своих кодов — да', async () => {
      await assertSucceeds(createRole('p5d_super', M, { permissions: ['cash.adjust', 'analyses.approve', 'staff.manage'] }));
      await assertSucceeds(createRole('p5d_owner', M));
      await assertSucceeds(createRole('p5d_mgr', M, {
        permissions: MGR_CODES.filter((c) => c !== 'staff.manage' && c !== 'settings.manage'),
      }));
      await assertSucceeds(createRole('p5d_mgrN', M, { permissions: ['patients.read', 'reports.view'], base_role: null }));
    });

    it('неизвестный код; больше 45 кодов; не список — отказ; известные — да', async () => {
      await assertFails(createRole('p5d_super', M, { permissions: ['patients.read', 'payments.refnd'] }));
      await assertFails(createRole('p5d_super', M, { permissions: ['clinics.manage'] }));
      await assertFails(createRole('p5d_super', M, { permissions: Array(46).fill('patients.read') }));
      await assertFails(createRole('p5d_super', M, { permissions: 'patients.read' }));
      await assertSucceeds(createRole('p5d_super', M, { permissions: Array(45).fill('patients.read') }));
      await assertSucceeds(createRole('p5d_super', M, { permissions: [] }));
    });

    it('имя «Супер-админ», «Владелец платформы» (и с пробелами), пустое, длиннее 60 — отказ; обычное — да', async () => {
      for (const n of ['Супер-админ', ' Супер-админ ', 'Владелец платформы', '   ', '', 'Я'.repeat(61), 7]) {
        await assertFails(createRole('p5d_super', M, { name: n }), String(n));
      }
      await assertSucceeds(createRole('p5d_super', M, { name: 'Я'.repeat(60) }));
      await assertSucceeds(createRole('p5d_super', M, { name: 'Супер-админ клиники' }));
    });

    it('id не своей клиники или не по ключу, ключ не по форме, лишний ключ, base_role и archived не того типа — отказ', async () => {
      const k = key();
      await assertFails(roleWrite('p5d_super', `${O}__${k}`, roleDoc('p5d_super', M, k), { create: true }));
      await assertFails(roleWrite('p5d_super', `${M}__x${k}`, roleDoc('p5d_super', M, k), { create: true }));
      await assertFails(roleWrite('p5d_super', `${M}__A_${k}`, roleDoc('p5d_super', M, `A_${k}`), { create: true }));
      await assertFails(roleWrite('p5d_super', `${M}__x`, roleDoc('p5d_super', M, 'x'), { create: true }));
      await assertFails(createRole('p5d_super', M, { color: 'red' }));
      await assertFails(createRole('p5d_super', M, { base_role: 5 }));
      await assertFails(createRole('p5d_super', M, { archived: 'нет' }));
      await assertSucceeds(roleWrite('p5d_super', `${M}__${k}`, roleDoc('p5d_super', M, k), { create: true }));
    });

    it('чужая клиника: супер и управляющий — отказ; владелец и управляющий той клиники — да', async () => {
      await assertFails(createRole('p5d_super', O));
      await assertFails(createRole('p5d_mgr', O));
      await assertFails(createRole('p5d_mgrO', M));
      await assertSucceeds(createRole('p5d_mgrO', O));
      await assertSucceeds(createRole('p5d_owner', O));
    });

    it('управляющий: staff.manage, settings.manage, cash.*, явный код, чужой код — отказ (каждый); свой — да', async () => {
      for (const c of ['staff.manage', 'settings.manage', 'cash.adjust', 'cash.override', 'analyses.approve']) {
        await assertFails(createRole('p5d_mgr', M, { permissions: ['patients.read', c] }), c);
      }
      await assertFails(createRole('p5d_mgrN', M, { permissions: ['patients.read', 'finance.view'] }));
      await assertSucceeds(createRole('p5d_mgrN', M, { permissions: ['patients.read', 'services.manage'] }));
      // Правка роли супера с cash.adjust управляющим — отказ, супером — да.
      const k = key();
      await assertSucceeds(roleWrite('p5d_super', `${M}__${k}`,
        roleDoc('p5d_super', M, k, { permissions: ['cash.adjust'] }), { create: true }));
      await assertFails(editRole('p5d_mgr', `${M}__${k}`, { name: 'Переименована' }));
      await assertSucceeds(editRole('p5d_super', `${M}__${k}`, { name: 'Переименована' }));
    });

    it('правка: архив и права управляющим — да; без журнала, журнал не той роли/модуля/клиники, старый change_id — отказ', async () => {
      await assertSucceeds(editRole('p5d_mgr', SEED, { archived: true }));
      await assertSucceeds(editRole('p5d_mgr', SEED, { archived: false, permissions: ['patients.read', 'visits.read'] }));
      await assertFails(editRole('p5d_mgr', SEED, { name: 'Без журнала' }, { noAudit: true }));
      await assertFails(editRole('p5d_mgr', SEED, { name: 'Не та роль' }, { audit: { entity_id: `${M}__other` } }));
      await assertFails(editRole('p5d_mgr', SEED, { name: 'Не тот модуль' }, { audit: { module: 'staff' } }));
      await assertFails(editRole('p5d_owner', SEED, { name: 'Не та клиника' }, { audit: { clinic_id: O } }));
      const old = newAuditId();
      await assertSucceeds(editRole('p5d_mgr', SEED, { name: 'Роль 5д (1)' }, { auditId: old }));
      await assertFails(editRole('p5d_mgr', SEED, { name: 'Роль 5д (2)' }, { auditId: old }));
      // Тот же старый change_id без новой записи журнала: запись журнала уже
      // есть и подходит по модулю, роли и клинике — отказ только по !exists.
      await assertFails(editRole('p5d_mgr', SEED, { name: 'Роль 5д (3)' }, { auditId: old, noAudit: true }));
      await assertFails(createRole('p5d_super', M, {}, { noAudit: true }));
      await assertFails(createRole('p5d_super', M, {}, { audit: { module: 'clinics' } }));
    });

    it('правка: ключ, клиника, автор и время создания неизменны; кто и когда — вошедший и сервер', async () => {
      await assertFails(editRole('p5d_super', SEED, { created_by: 'p5d_super' }));
      await assertFails(editRole('p5d_super', SEED, { created_at: sv() }));
      await assertFails(editRole('p5d_super', SEED, { key: 'other_key' }));
      await assertFails(editRole('p5d_super', SEED, { clinic_id: O }));
      await assertFails(roleWrite('p5d_super', SEED, { name: 'Х', updated_by: 'p5d_mgr', updated_at: sv() }));
      await assertFails(roleWrite('p5d_super', SEED, {
        name: 'Х', updated_by: 'p5d_super', updated_at: Timestamp.fromMillis(Date.now() - 60e3),
      }));
      await assertFails(roleWrite('p5d_super', SEED, { name: 'Х' }));
      await assertSucceeds(editRole('p5d_super', SEED, { name: 'Роль 5д' }));
      // Создание: автор — вошедший, время — сервер.
      await assertFails(createRole('p5d_super', M, { created_by: 'p5d_mgr' }));
      await assertFails(createRole('p5d_super', M, { created_at: Timestamp.fromMillis(Date.now() - 60e3) }));
      await assertFails(createRole('p5d_super', M, { updated_by: 'p5d_mgr' }));
      await assertSucceeds(createRole('p5d_super', M, { updated_by: undefined, updated_at: undefined }));
    });

    it('рядовой, держатель только settings.manage, управляющий в «только просмотр» — запись отказ', async () => {
      await assertFails(createRole('p5d_rec', M));
      await assertFails(createRole('p5d_setmgr', M));
      await assertFails(createRole('p5d_mgrLate', LATE));
      await assertFails(editRole('p5d_rec', SEED, { name: 'Х' }));
      await assertSucceeds(createRole('p5d_mgr', M));
    });

    it('удаление — отказ всем', async () => {
      for (const who of ['p5d_super', 'p5d_owner', 'p5d_mgr']) {
        await assertFails(deleteDoc(doc(ctx(who), 'roles', SEED)), who);
      }
    });

    it('чтение: супер, управляющий своей клиники, владелец — да; рядовой, чужая клиника, без фильтра — отказ', async () => {
      const list = (who, cid) => getDocs(query(collection(ctx(who), 'roles'), where('clinic_id', '==', cid)));
      await assertSucceeds(getDoc(doc(ctx('p5d_super'), 'roles', SEED)));
      await assertSucceeds(getDoc(doc(ctx('p5d_mgr'), 'roles', SEED)));
      await assertSucceeds(list('p5d_mgr', M));
      await assertSucceeds(list('p5d_super', M));
      await assertSucceeds(list('p5d_owner', M));
      await assertSucceeds(getDoc(doc(ctx('p5d_owner'), 'roles', SEED)));
      await assertFails(getDoc(doc(ctx('p5d_rec'), 'roles', SEED)));
      await assertFails(list('p5d_rec', M));
      await assertFails(getDoc(doc(ctx('p5d_mgr'), 'roles', `${O}__seed_role`)));
      await assertFails(list('p5d_mgr', O));
      await assertFails(getDocs(collection(ctx('p5d_mgr'), 'roles')));
      await assertFails(getDoc(doc(ctx('p5d_mgrO'), 'roles', SEED)));
    });
  });

  // ── clinic_settings: журнал и право settings.manage ──────────────────────

  describe('настройки клиники: журнал на каждой записи, право settings.manage', () => {
    const base = (who, cid, over = {}) => {
      const d = {
        clinic_id: cid, legal_name: 'ОсОО «Клиника»', address: 'Бишкек',
        created_by: who, created_at: sv(), updated_by: who, updated_at: sv(), ...over,
      };
      for (const k of Object.keys(d)) if (d[k] === undefined) delete d[k];
      return d;
    };
    const createS = (who, cid, over, opts = {}) =>
      settingsWrite(who, cid, base(who, cid, over), { create: true, ...opts });
    const edit = (who, cid, data, opts) => settingsWrite(who, cid, { ...data, ...stamp(who) }, opts);
    const clearSettings = (cid) => testEnv.withSecurityRulesDisabled(async (c) => {
      await deleteDoc(doc(c.firestore(), 'clinic_settings', cid));
    });

    it('settings.manage создаёт документ своей клиники без «четырёх глаз» с журналом — да; с four_eyes, без журнала, не тот модуль, чужая клиника — отказ', async () => {
      await clearSettings(S1);
      await assertFails(createS('p5d_setmgrS1', S1, { four_eyes: false }));
      await assertFails(createS('p5d_setmgrS1', S1, { four_eyes: true }));
      await assertFails(createS('p5d_setmgrS1', S1, { platform_medical_read_until: tsIn(3) }));
      await assertFails(createS('p5d_setmgrS1', S1, {}, { noAudit: true }));
      await assertFails(createS('p5d_setmgrS1', S1, {}, { audit: { module: 'clinics' } }));
      await assertFails(createS('p5d_setmgr', S1));
      await assertSucceeds(createS('p5d_setmgrS1', S1));
      await clearSettings(S1);
    });

    it('settings.manage правит реквизиты своей клиники с журналом — да; four_eyes, без журнала, чужая — отказ', async () => {
      await assertSucceeds(edit('p5d_setmgr', M, { legal_name: 'ОсОО «Клиника 5д» (правка)' }));
      await assertSucceeds(edit('p5d_mgr', M, { phones: ['+996 555 000 001'] }));
      await assertFails(edit('p5d_setmgr', M, { four_eyes: false }));
      await assertFails(edit('p5d_setmgr', M, { legal_name: 'Х', four_eyes: null }));
      await assertFails(edit('p5d_setmgr', M, { four_eyes: deleteField() }));
      // Прежнее значение «четырёх глаз» в записи — не правка ключа (diff его
      // не видит): клиент, пишущий документ целиком, не получает отказ.
      await assertSucceeds(edit('p5d_setmgr', M, { legal_name: 'ОсОО «Клиника 5д»', four_eyes: true }));
      await assertFails(edit('p5d_setmgr', M, { platform_medical_read_until: tsIn(3) }));
      await assertFails(edit('p5d_setmgr', M, { legal_name: 'Без журнала' }, { noAudit: true }));
      await assertFails(edit('p5d_setmgr', O, { legal_name: 'Чужая' }));
      await assertFails(edit('p5d_mgrO', M, { legal_name: 'Чужая' }));
      await assertSucceeds(edit('p5d_mgrO', O, { legal_name: 'ОсОО «Другая 5д»' }));
    });

    it('без settings.manage (рядовой, только staff.manage), в «только просмотр» — отказ', async () => {
      await assertFails(edit('p5d_rec', M, { legal_name: 'Х' }));
      await assertFails(edit('p5d_mgrN', M, { legal_name: 'Х' }));
      await assertFails(createS('p5d_mgrLate', LATE));
    });

    it('супер и владелец: без журнала — отказ, с журналом — да (и «четыре глаза» супером); журнал не той клиники/модуля/id, старый — отказ', async () => {
      await assertFails(edit('p5d_super', M, { four_eyes: false }, { noAudit: true }));
      await assertSucceeds(edit('p5d_super', M, { four_eyes: false }));
      await assertSucceeds(edit('p5d_super', M, { four_eyes: true }));
      await assertFails(edit('p5d_owner', M, { receipt_footer: 'Х' }, { noAudit: true }));
      await assertSucceeds(edit('p5d_owner', M, { receipt_footer: 'Спасибо!' }));
      await assertFails(edit('p5d_super', M, { legal_name: 'Х' }, { audit: { module: 'clinics' } }));
      await assertFails(edit('p5d_super', M, { legal_name: 'Х' }, { audit: { entity_id: O } }));
      await assertFails(edit('p5d_owner', M, { legal_name: 'Х' }, { audit: { clinic_id: O } }));
      const old = newAuditId();
      await assertSucceeds(edit('p5d_super', M, { legal_name: 'ОсОО «Клиника 5д»' }, { auditId: old }));
      await assertFails(edit('p5d_super', M, { legal_name: 'ОсОО «Клиника 5д» 2' }, { auditId: old }));
      // Старый change_id без новой записи журнала (прежняя подходит по форме) — отказ.
      await assertFails(edit('p5d_super', M, { legal_name: 'ОсОО «Клиника 5д» 3' }, { auditId: old, noAudit: true }));
    });

    it('создание супером и владельцем: без журнала — отказ, с журналом — да', async () => {
      await clearSettings(S2);
      await assertFails(createS('p5d_superS2', S2, { four_eyes: true }, { noAudit: true }));
      await assertSucceeds(createS('p5d_superS2', S2, { four_eyes: true }));
      await clearSettings(S2);
      await assertFails(createS('p5d_owner', S2, {}, { noAudit: true }));
      await assertSucceeds(createS('p5d_owner', S2));
      await clearSettings(S2);
    });
  });

  // ── Сведение 5д: ТОЧНАЯ форма записей клиента (разрешено) ────────────────
  // Каждая запись — так, как её строит клиент: roles — clinicRoleCreateChange
  // (пакет без чтения) и clinicRoleUpdateChange (транзакция с чтением);
  // staff — writeStaffChange (транзакция: чтение профиля, профиль + журнал),
  // createStaffProfile (пакет), зеркало specialists (set merge после пакета);
  // clinic_settings — clinicSettingsChange в транзакции. Журнал — ключи
  // auditDocData (автор, имя, сеанс, раздел, браузер, сборка, role_change_id).

  describe('точная форма записей клиента 5д — разрешено', () => {
    const AT = nowSec() - 90;
    const meta = (uid, section = '/staff') => ({
      created_by: uid, created_by_name: nameOf(uid) || uid, created_at: sv(),
      session_id: `${uid}__${AT}`, section,
      user_agent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)', build_id: '2026-12-09-p5d',
    });
    const db = (who) => ctxAt(who, AT);
    const ROLE_SEED = `${M}__seed_role`;
    /** writeStaffChange: транзакция «прочитать профиль — профиль + журнал». */
    const txStaff = (who, uid, fieldsOf, auditOf) => {
      const d = db(who);
      const a = uniq('au');
      return runTransaction(d, async (tx) => {
        const snap = await tx.get(doc(d, 'staff', uid));
        const before = snap.data();
        const fields = fieldsOf(before);
        tx.update(doc(d, 'staff', uid), {
          ...fields, updated_by: who, updated_at: sv(), change_id: a,
        });
        tx.set(doc(d, 'audit', a), auditOf(before, fields));
      });
    };
    /** auditDiff: пары изменённых ключей (служебные и время сервера — нет). */
    const diff = (before, fields) => {
      const out = {};
      for (const [k, v] of Object.entries(fields)) {
        if (v != null && typeof v === 'object' && !Array.isArray(v)) continue;
        const was = before?.[k] ?? null;
        if (JSON.stringify(was) === JSON.stringify(v ?? null)) continue;
        out[k] = { from: was, to: v ?? null };
      }
      return out;
    };
    const staffEntry = (who, uid, action, summary, before, fields, extra = {}) => ({
      clinic_id: before.clinic_id, module: 'staff', entity: 'staff', entity_id: uid,
      action, summary, changes: diff(before, fields), ...extra, ...meta(who),
    });
    const mirror = (who, uid, data) => setDoc(doc(db(who), 'specialists', uid),
      { ...data, updated_at: sv() }, { merge: true });

    it('роль клиники: создание пакетом без чтения — супер, управляющий, владелец в чужой клинике; чтение несуществующей роли — отказ (поэтому клиент её не читает)', async () => {
      const createRoleLikeClient = (who, cid, perms, baseRole) => {
        const d = db(who);
        const k = `r${uniq('k').replace(/[^a-z0-9]/g, '').slice(-9)}`;
        const rid = `${cid}__${k}`;
        const a = uniq('au');
        const name = `Старший кассир ${k}`;
        const b = writeBatch(d);
        b.set(doc(d, 'roles', rid), {
          clinic_id: cid, key: k, name, permissions: perms,
          ...(baseRole ? { base_role: baseRole } : {}),
          archived: false, created_by: who, created_at: sv(), updated_by: who, updated_at: sv(),
          change_id: a,
        });
        b.set(doc(d, 'audit', a), {
          clinic_id: cid, module: 'roles', entity: 'roles', entity_id: rid, action: 'create',
          summary: `Создана роль клиники «${name}» (${perms.length} прав)`,
          changes: { name: { from: null, to: name }, permissions: { from: null, to: perms } },
          ...meta(who, '/staff/roles'),
        });
        return b.commit();
      };
      await assertSucceeds(createRoleLikeClient('p5d_super', M, [...CASHIER, 'cash.adjust'], 'Кассир'));
      await assertSucceeds(createRoleLikeClient('p5d_mgr', M, CASHIER, 'Кассир'));
      await assertSucceeds(createRoleLikeClient('p5d_mgrN', M, ['patients.read'], null));
      await assertSucceeds(createRoleLikeClient('p5d_owner', M, ['patients.read', 'visits.read'], null));
      // Транзакция «прочитать, потом создать» у супера и управляющего не
      // прошла бы: правило чтения сверяет клинику по resource.data.
      await assertFails(getDoc(doc(db('p5d_super'), 'roles', `${M}__nope_${RUN_5B}`)));
      await assertFails(getDoc(doc(db('p5d_mgr'), 'roles', `${M}__nope_${RUN_5B}`)));
    });

    it('роль клиники: правка транзакцией (права; архив и обратно) — супер, управляющий, владелец; список ролей своей клиники', async () => {
      const editRoleLikeClient = (who, fields, action) => {
        const d = db(who);
        const a = uniq('au');
        return runTransaction(d, async (tx) => {
          const snap = await tx.get(doc(d, 'roles', ROLE_SEED));
          const was = snap.data();
          tx.update(doc(d, 'roles', ROLE_SEED), {
            ...fields, updated_by: who, updated_at: sv(), change_id: a,
          });
          tx.set(doc(d, 'audit', a), {
            clinic_id: was.clinic_id, module: 'roles', entity: 'roles', entity_id: ROLE_SEED,
            action, summary: `Изменена роль клиники «${was.name}»`, changes: diff(was, fields),
            ...meta(who, '/staff/roles'),
          });
        });
      };
      await assertSucceeds(editRoleLikeClient('p5d_mgr', { name: 'Роль 5д', permissions: ['patients.read', 'visits.read'] }, 'update'));
      await assertSucceeds(editRoleLikeClient('p5d_super', { permissions: ['patients.read', 'visits.read', 'cash.adjust'] }, 'update'));
      await assertSucceeds(editRoleLikeClient('p5d_owner', { archived: true }, 'archive'));
      await assertSucceeds(editRoleLikeClient('p5d_super', { archived: false }, 'unarchive'));
      await assertSucceeds(editRoleLikeClient('p5d_super', { permissions: ['patients.read'] }, 'update'));
      const list = (who) => getDocs(query(collection(db(who), 'roles'), where('clinic_id', '==', M)));
      await assertSucceeds(list('p5d_mgr'));
      await assertSucceeds(list('p5d_mgrN'));
    });

    it('сотрудник: смена ролей управляющим (role, permissions, is_superuser, role_ids — одним пакетом, причина при конфликте); профиль без флага — без is_superuser', async () => {
      await reset('p5d_xRole', 'p5d_xNoFlag');
      const roles = ['catalog:Кассир', 'catalog:Кладовщик'];
      const union = [...new Set([...CASHIER, ...CATALOG_ROLES['Кладовщик']])];
      await assertSucceeds(txStaff('p5d_mgr', 'p5d_xRole',
        () => ({ role: 'Кассир', permissions: union, is_superuser: false, role_ids: roles }),
        (b, f) => staffEntry('p5d_mgr', 'p5d_xRole', 'role_change',
          'Роль сотрудника «Кассир сведение 5д»: «Кассир» → «Кассир, Кладовщик»', b, f,
          { reason: 'совмещает кассу и склад' })));
      // Роль клиники первой, затем одна роль каталога (role_ids уже лежит).
      await assertSucceeds(txStaff('p5d_mgr', 'p5d_xRole',
        () => ({ role: 'Роль 5д', permissions: ['patients.read'], is_superuser: false, role_ids: [ROLE_SEED] }),
        (b, f) => staffEntry('p5d_mgr', 'p5d_xRole', 'role_change', 'Роль сотрудника', b, f)));
      await assertSucceeds(txStaff('p5d_super', 'p5d_xRole',
        () => ({ role: 'Кассир', permissions: CASHIER, is_superuser: false, role_ids: ['catalog:Кассир'] }),
        (b, f) => staffEntry('p5d_super', 'p5d_xRole', 'role_change', 'Роль сотрудника', b, f)));
      // Одна роль каталога у профиля без role_ids и без is_superuser: клиент
      // пишет role и permissions (roleAssignmentFields, hadSuperFlag: false).
      await assertSucceeds(txStaff('p5d_mgr', 'p5d_xNoFlag',
        () => ({ role: 'Кладовщик', permissions: CATALOG_ROLES['Кладовщик'] }),
        (b, f) => staffEntry('p5d_mgr', 'p5d_xNoFlag', 'role_change', 'Роль сотрудника', b, f)));
      // Зеркало — после пакета.
      await assertSucceeds(mirror('p5d_mgr', 'p5d_xNoFlag', { role: 'Кладовщик' }));
      // Добавь клиент is_superuser: false — ветка управляющего откажет (ключа
      // нет в перечне mgrUpdOk); поэтому клиент его не добавляет.
      await assertFails(txStaff('p5d_mgr', 'p5d_xNoFlag',
        () => ({ role: 'Кассир', permissions: CASHIER, is_superuser: false }),
        (b, f) => staffEntry('p5d_mgr', 'p5d_xNoFlag', 'role_change', 'Роль сотрудника', b, f)));
      await reset('p5d_xRole', 'p5d_xNoFlag');
    });

    it('сотрудник: «Привести к роли…» (rights_reset с причиной), правка прав с причиной конфликта, разнос правки роли (role_change_id) — управляющий и супер', async () => {
      await reset('p5d_xRole', 'p5d_xHolder');
      // Индивидуальный «+»: кассир + services.manage — с причиной (конфликт).
      await assertSucceeds(txStaff('p5d_mgr', 'p5d_xRole',
        () => ({ permissions: [...CASHIER, 'services.manage'] }),
        (b, f) => staffEntry('p5d_mgr', 'p5d_xRole', 'update', 'Права сотрудника', b, f,
          { reason: 'временно ведёт прайс' })));
      await assertSucceeds(txStaff('p5d_mgr', 'p5d_xRole',
        () => ({ permissions: CASHIER }),
        (b, f) => staffEntry('p5d_mgr', 'p5d_xRole', 'rights_reset',
          'Права сотрудника «Кассир сведение 5д» приведены к ролям', b, f,
          { reason: 'прайс снова у ресепшена' })));
      // Разнос: у носителя роли клиники права по новой версии роли,
      // запись журнала ссылается на запись правки роли.
      const roleChange = uniq('au-role');
      for (const who of ['p5d_mgr', 'p5d_super']) {
        await assertSucceeds(txStaff(who, 'p5d_xHolder',
          (b) => ({ permissions: [...b.permissions.filter((c) => c !== 'visits.read'),
            ...(who === 'p5d_mgr' ? ['inventory.read'] : ['visits.read'])] }),
          (b, f) => staffEntry(who, 'p5d_xHolder', 'role_propagate',
            'Права сотрудника «Носитель роли 5д» — по новой версии роли «Роль 5д»', b, f,
            { role_change_id: roleChange })));
      }
      await reset('p5d_xRole', 'p5d_xHolder');
    });

    it('сотрудник: заведение управляющим (createStaffProfile; паролем и приглашением) и зеркало после пакета', async () => {
      for (const invite of [false, true]) {
        const uid = uniq('new');
        const d = db('p5d_mgr');
        const a = uniq('au');
        const fields = {
          full_name: 'Новая кассирша', email: `${uid}@clinic.kg`, role: 'Кассир',
          permissions: CASHIER, is_superuser: false, disabled: false, clinic_id: M,
          ...(invite ? { phone: '+996 555 123 456' } : {}),
        };
        const b = writeBatch(d);
        b.set(doc(d, 'staff', uid), {
          ...fields, ...(invite ? { invited_at: sv() } : {}),
          created_at: sv(), created_by: 'p5d_mgr', change_id: a,
        });
        b.set(doc(d, 'audit', a), {
          clinic_id: M, module: 'staff', entity: 'staff', entity_id: uid, action: 'create',
          summary: `${invite ? 'Приглашён' : 'Заведён'} сотрудник «Новая кассирша», роль: Кассир`,
          changes: diff(null, fields), ...meta('p5d_mgr'),
        });
        await assertSucceeds(b.commit());
        await assertSucceeds(mirror('p5d_mgr', uid,
          { full_name: 'Новая кассирша', role: 'Кассир', clinic_id: M, disabled: false }));
      }
    });

    it('сотрудник: блокировка и разблокировка управляющим (поля блокировки, метка сеансов, причина) и зеркало', async () => {
      await reset('p5d_xBlock');
      await assertSucceeds(txStaff('p5d_mgr', 'p5d_xBlock',
        () => ({
          disabled: true, disabled_kind: 'blocked', blocked_reason: 'недостача в кассе',
          blocked_at: sv(), blocked_by: 'p5d_mgr', blocked_by_name: nameOf('p5d_mgr'),
          blocked_by_super: false,
        }),
        (b, f) => staffEntry('p5d_mgr', 'p5d_xBlock', 'block', 'Блокировка: «Блокируемый 5д»', b, f,
          { reason: 'недостача в кассе' })));
      await assertSucceeds(mirror('p5d_mgr', 'p5d_xBlock', { disabled: true }));
      await assertSucceeds(txStaff('p5d_mgr', 'p5d_xBlock',
        (b) => ({
          disabled: false,
          sessions_valid_after: Math.max(nowSec() - 1, (b.sessions_valid_after ?? 0) + 1),
          sessions_valid_after_by: 'p5d_mgr',
        }),
        (b, f) => staffEntry('p5d_mgr', 'p5d_xBlock', 'unblock', 'Доступ восстановлен: «Блокируемый 5д»', b, f,
          { reason: 'недостача не подтвердилась' })));
      await assertSucceeds(mirror('p5d_mgr', 'p5d_xBlock', { disabled: false }));
      await reset('p5d_xBlock');
    });

    it('сотрудники управляющего: список своей клиники (clinic_id ==) — да', async () => {
      await assertSucceeds(getDocs(query(collection(db('p5d_mgr'), 'staff'), where('clinic_id', '==', M))));
      await assertSucceeds(getDocs(query(collection(db('p5d_mgrN'), 'staff'), where('clinic_id', '==', M))));
    });

    it('настройки клиники: транзакция «прочитать — документ + журнал» — settings.manage создаёт и правит, супер и владелец правят (с «четырьмя глазами»)', async () => {
      const txSettings = (who, cid, build) => {
        const d = db(who);
        const a = uniq('au');
        return runTransaction(d, async (tx) => {
          const snap = await tx.get(doc(d, 'clinic_settings', cid));
          const before = snap.exists() ? snap.data() : null;
          const { data, changes } = build(before);
          if (before == null) {
            tx.set(doc(d, 'clinic_settings', cid), { ...data, change_id: a });
          } else {
            tx.update(doc(d, 'clinic_settings', cid), { ...data, change_id: a });
          }
          tx.set(doc(d, 'audit', a), {
            clinic_id: cid, module: 'clinic_settings', entity: 'clinic_settings', entity_id: cid,
            action: before == null ? 'create' : 'update', summary: 'Настройки клиники',
            changes, ...meta(who, '/clinic-settings'),
          });
        });
      };
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await deleteDoc(doc(c.firestore(), 'clinic_settings', S1));
      });
      await assertSucceeds(txSettings('p5d_setmgrS1', S1, () => ({
        data: {
          clinic_id: S1, legal_name: 'ОсОО «Без настроек»', phones: ['+996 312 000 000'],
          created_by: 'p5d_setmgrS1', created_at: sv(), updated_by: 'p5d_setmgrS1', updated_at: sv(),
        },
        changes: {
          legal_name: { from: null, to: 'ОсОО «Без настроек»' },
          phones: { from: null, to: ['+996 312 000 000'] },
        },
      })));
      await assertSucceeds(txSettings('p5d_setmgrS1', S1, (b) => ({
        data: { legal_name: 'ОсОО «Без настроек» (правка)', phones: deleteField(),
          updated_by: 'p5d_setmgrS1', updated_at: sv() },
        changes: {
          legal_name: { from: b.legal_name, to: 'ОсОО «Без настроек» (правка)' },
          phones: { from: b.phones, to: null },
        },
      })));
      await assertSucceeds(txSettings('p5d_setmgr', M, (b) => ({
        data: { receipt_footer: 'Спасибо за визит', updated_by: 'p5d_setmgr', updated_at: sv() },
        changes: { receipt_footer: { from: b.receipt_footer ?? null, to: 'Спасибо за визит' } },
      })));
      await assertSucceeds(txSettings('p5d_super', M, (b) => ({
        data: { four_eyes: !(b.four_eyes === true), updated_by: 'p5d_super', updated_at: sv() },
        changes: { four_eyes: { from: b.four_eyes ?? null, to: !(b.four_eyes === true) } },
      })));
      await assertSucceeds(txSettings('p5d_owner', M, (b) => ({
        data: { four_eyes: true, updated_by: 'p5d_owner', updated_at: sv() },
        changes: { four_eyes: { from: b.four_eyes ?? null, to: true } },
      })));
      await testEnv.withSecurityRulesDisabled(async (c) => {
        await deleteDoc(doc(c.firestore(), 'clinic_settings', S1));
      });
    });
  });
});
