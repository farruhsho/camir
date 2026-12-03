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
// rules.test.js.
const ROLE_LAB_HEAD = [
  'analyses.read', 'analyses.write', 'patients.read', 'visits.read',
  'catalog.manage', 'lab.refs.approve', 'inventory.read', 'inventory.write_off',
];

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

async function seed(db, variant = 'base') {
  await setDoc(doc(db, 'clinics', C), {
    name: 'Старый список, оплачена', active: true, modules: V1_MODULES,
    paid_until: tsIn(30), ...VARIANTS[variant],
  });
  await setDoc(doc(db, 'staff', 'gt_rec_v1paid'), {
    clinic_id: C, role: 'Ресепшен', permissions: ROLE_RECEPTION,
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
  await setDoc(doc(db, 'payments', 'pay-inv2-m'), {
    clinic_id: C, patient_name: 'Петров', total: 3000, invoice_id: 'inv2-m',
    items: [{ service: 'Оплата долга', price: 3000, qty: 1 }],
    method: 'mixed', splits: { cash: 1000, card: 1500, transfer: 500 },
    status: 'paid', day: dayKey(), created_by: 'gt_rec_v1paid', ...inShift,
  });
}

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

// Кто делает запрос пути (по умолчанию — Ресепшен, gt_rec_v1paid).
const PATH_UID = {
  visitPayOverride: 'gt_adm_v1paid',
  visitCreateOverride: 'gt_adm_v1paid',
  refundByInvoiceOverride: 'gt_adm_v1paid',
  invoicePaydownOverride: 'gt_adm_v1paid',
  approveNorms: 'gt_head_v1paid',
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
  analysesCreate: "allow create: if hasPerm('analyses.write') && moduleOn('analyses')",
  versionCreate: 'allow create: if request.resource.data.keys().hasOnly(versionKeys())',
  typeApprove: "allow update: if touched().hasOnly(['current_version',",
  catalogCreate: "allow create: if hasPerm('catalog.manage') && moduleOn('analyses')",
  // Правка вида: в фазе 2 проверка «номер версии не тронут» встала первой;
  // до фазы 2 оператор начинался с hasPerm. Берётся тот вариант, что есть.
  catalogUpdate: [
    'allow update: if !touched().hasAny(typeVersionKeys())',
    "allow update: if hasPerm('catalog.manage') && moduleOn('analyses')",
  ],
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
];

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
    try {
      const uid = PATH_UID[pathKey] ?? 'gt_rec_v1paid';
      await PATHS[pathKey](env.authenticatedContext(uid).firestore());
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
const files = args.filter((a) => !a.startsWith('--'));
if (files.length === 0) files.push('../../firestore.rules');
const results = [];
for (const f of files) {
  const rules = readFileSync(f, 'utf8').replace(/\r\n/g, '\n');
  for (const [path, docName, pathKey, anchorKey, variant] of CASES) {
    if (only && !only.test(path)) continue;
    const r = await measure(rules, pathKey, anchorKey, variant);
    results.push({ file: f, path, doc: docName, ...r });
    console.log(`${f}\t${path}\t${docName}\t${r.headroom ?? '—'}\t${r.note}`);
  }
}
console.log('\nИТОГ (запас в единицах набивки `1 == 1`):');
for (const r of results) {
  console.log(`  ${r.path.padEnd(28)} ${r.doc.padEnd(8)} ${String(r.headroom ?? '—').padStart(4)}  ${r.file}${r.note ? '  ' + r.note : ''}`);
}
