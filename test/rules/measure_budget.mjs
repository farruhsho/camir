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
// — ровно gt-v1paid из rules.test.js.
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

import { readFileSync } from 'node:fs';
import { initializeTestEnvironment } from '@firebase/rules-unit-testing';
import {
  doc,
  setDoc,
  serverTimestamp,
  Timestamp,
  writeBatch,
  setLogLevel,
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

const REG = `${C}__main`;
const SH = `${C}-sh`;
const inShift = { register_id: REG, shift_id: SH };

const visit = (over = {}) => ({
  clinic_id: C, mrn: '77', patient_name: 'Петров', status: 'awaiting_payment',
  day: dayKey(), queue_number: 3, created_by: 'gt_reg_v1paid',
  service_price: 1000, ...over,
});

async function seed(db) {
  await setDoc(doc(db, 'clinics', C), {
    name: 'Старый список, оплачена', active: true, modules: V1_MODULES,
    paid_until: tsIn(30),
  });
  await setDoc(doc(db, 'staff', 'gt_rec_v1paid'), {
    clinic_id: C, role: 'Ресепшен', permissions: ROLE_RECEPTION,
  });
  await setDoc(doc(db, 'staff', 'gt_adm_v1paid'), {
    clinic_id: C, role: 'Администратор', permissions: ROLE_ADMINISTRATOR,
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
  await setDoc(doc(db, 'invoices', 'inv-m'), {
    clinic_id: C, status: 'open', total: 900, items: [], day: dayKey(),
    created_by: 'x',
  });
  await setDoc(doc(db, 'invoices', 'inv2-m'), {
    clinic_id: C, status: 'paid', total: 3000, items: [], day: dayKey(),
    created_by: 'x', paid_amount: 3000, settle_payment_id: 'pay-inv2-m',
  });
  await setDoc(doc(db, 'payments', 'pay-inv2-m'), {
    clinic_id: C, patient_name: 'Петров', total: 3000, invoice_id: 'inv2-m',
    items: [{ service: 'Оплата долга', price: 3000, qty: 1 }],
    method: 'mixed', splits: { cash: 1000, card: 1500, transfer: 500 },
    status: 'paid', day: dayKey(), created_by: 'gt_rec_v1paid', ...inShift,
  });
}

// Пути — ровно пакеты тестов «Пределы правил» из rules.test.js.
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
};

// Куда вставляется набивка: начало оператора allow, который пропускает
// документ. Якорь обязан встречаться в файле РОВНО один раз.
const ANCHORS = {
  paymentCreate: 'allow create: if request.resource.data.keys().hasOnly(paymentKeys())',
  visitStatus: 'allow update: if visitStatusOk(id)',
  refundCreate:
    "allow create: if request.resource.data.keys().hasOnly([\n            'clinic_id', 'payment_id', 'invoice_id',",
  paymentRefund: 'allow update: if (refundUpdate(id) || fiscalAttachUpdate())',
  invoiceRefund: 'allow update: if invoiceRefunding()',
  invoicePaying: 'allow update: if invoicePaying()',
};

const CASES = [
  ['Оплата приёма', 'платёж', 'visitPayment', 'paymentCreate'],
  ['Оплата приёма', 'приём', 'visitPayment', 'visitStatus'],
  ['Возврат по счёту', 'возврат', 'refundByInvoice', 'refundCreate'],
  ['Возврат по счёту', 'платёж', 'refundByInvoice', 'paymentRefund'],
  ['Возврат по счёту', 'счёт', 'refundByInvoice', 'invoiceRefund'],
  ['Погашение счёта', 'платёж', 'invoicePaydown', 'paymentCreate'],
  ['Погашение счёта', 'счёт', 'invoicePaydown', 'invoicePaying'],
];

function pad(n) {
  if (n === 1) return '1 == 1';
  const l = Math.floor(n / 2);
  return `(${pad(l)} && ${pad(n - l)})`;
}

function padded(rules, anchorKey, n) {
  const anchor = ANCHORS[anchorKey];
  const parts = rules.split(anchor);
  if (parts.length !== 2) {
    throw new Error(`якорь ${anchorKey} найден ${parts.length - 1} раз(а), нужен ровно 1`);
  }
  if (n === 0) return rules;
  const head = anchor.replace(/: if /, `: if (${pad(n)}) && `);
  return parts[0] + head + parts[1];
}

async function attempt(rules, pathKey) {
  const env = await initializeTestEnvironment({
    projectId: PROJECT,
    firestore: { rules },
  });
  try {
    await env.clearFirestore();
    await env.withSecurityRulesDisabled((c) => seed(c.firestore()));
    try {
      await PATHS[pathKey](env.authenticatedContext('gt_rec_v1paid').firestore());
      return { ok: true };
    } catch (e) {
      return { ok: false, message: String(e?.message ?? e) };
    }
  } finally {
    await env.cleanup();
  }
}

async function measure(rules, pathKey, anchorKey) {
  const base = await attempt(padded(rules, anchorKey, 0), pathKey);
  if (!base.ok) return { headroom: null, note: `без набивки отказ: ${base.message}` };
  // Ищем наибольшее N, при котором пакет проходит.
  let lo = 0; // проходит
  let hi = 1;
  let lastFail = '';
  for (;;) {
    const r = await attempt(padded(rules, anchorKey, hi), pathKey);
    if (!r.ok) { lastFail = r.message; break; }
    lo = hi;
    hi *= 2;
    if (hi > 4096) return { headroom: null, note: 'набивка 4096 прошла — якорь не на пути?' };
  }
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    const r = await attempt(padded(rules, anchorKey, mid), pathKey);
    if (r.ok) lo = mid; else { hi = mid; lastFail = r.message; }
  }
  const limitHit = /maximum of 1000 expressions/i.test(lastFail);
  return { headroom: lo, note: limitHit ? '' : `отказ не по пределу: ${lastFail.slice(0, 160)}` };
}

const files = process.argv.slice(2);
if (files.length === 0) files.push('../../firestore.rules');
const results = [];
for (const f of files) {
  const rules = readFileSync(f, 'utf8').replace(/\r\n/g, '\n');
  for (const [path, docName, pathKey, anchorKey] of CASES) {
    const r = await measure(rules, pathKey, anchorKey);
    results.push({ file: f, path, doc: docName, ...r });
    console.log(`${f}\t${path}\t${docName}\t${r.headroom ?? '—'}\t${r.note}`);
  }
}
console.log('\nИТОГ (запас в единицах набивки `1 == 1`):');
for (const r of results) {
  console.log(`  ${r.path.padEnd(18)} ${r.doc.padEnd(8)} ${String(r.headroom ?? '—').padStart(4)}  ${r.file}${r.note ? '  ' + r.note : ''}`);
}
