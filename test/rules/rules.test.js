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
  collection,
  getDocs,
  query,
  where,
  setLogLevel,
  serverTimestamp,
} from 'firebase/firestore';

setLogLevel('error');

const CLINIC_A = 'clinic-a';
const CLINIC_B = 'clinic-b';

/** Дневной ключ в том же формате, что пишет клиент (`YYYY-MM-DD`). */
const dayKey = (offsetDays = 0) => {
  const d = new Date();
  d.setUTCDate(d.getUTCDate() + offsetDays);
  return d.toISOString().slice(0, 10);
};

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

before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: 'cadmir-rules-test',
    firestore: { rules: readFileSync('../../firestore.rules', 'utf8') },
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
    day,
    total: 500,
    items: [{ service: 'ОАК', price: 500, qty: 1 }],
    method: 'cash',
    patient_name: 'Иванов И.',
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
});

describe('Касса: возврат', () => {
  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'pay-ref'), {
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
      });
    });
  });

  it('возврат без изменения состава проходит', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'payments', 'pay-ref'), {
        status: 'refunded',
        refund_day: dayKey(),
      }),
    );
  });

  it('двойной возврат отклоняется', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'pay-ref'), {
        status: 'refunded',
        refund_day: dayKey(),
      }),
    );
  });

  it('подмена splits при возврате отклоняется', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'pay-splits'), {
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
      });
    });
    // Наличный остаток кассы считается именно из splits — подмена позволила бы
    // вынуть наличные, не создав недостачи при сверке смены.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'pay-splits'), {
        status: 'refunded',
        refund_day: dayKey(),
        splits: { cash: 1000 },
      }),
    );
  });

  it('кассир без payments.refund вернуть не может', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'pay-b'), {
        clinic_id: CLINIC_B,
        status: 'paid',
        created_by: 'cashierB',
        created_at: new Date(),
        day: dayKey(),
        total: 100,
        items: [],
        method: 'cash',
        patient_name: 'Без карты',
      });
    });
    await assertFails(
      updateDoc(doc(ctx('cashierB'), 'payments', 'pay-b'), {
        status: 'refunded',
        refund_day: dayKey(),
      }),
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

  it('awaiting_payment → paid разрешён', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-pay'), visit('awaiting_payment'));
    });
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'visits', 'v-pay'), { status: 'paid' }),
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

  it('перенос приёма в другой день отклоняется', async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'visits', 'v-move'), visit('awaiting_payment'));
    });
    await assertFails(
      updateDoc(doc(ctx('regA'), 'visits', 'v-move'), {
        status: 'paid',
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
        status: 'paid',
        queue_number: 999,
      }),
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
      }),
    );
  });
});

describe('Персонал', () => {
  it('сотрудник не выдаёт себе права', async () => {
    await assertFails(
      updateDoc(doc(ctx('regA'), 'staff', 'regA'), { is_superuser: true }),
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
      updateDoc(doc(ctx('regA'), 'staff', 'regA'), {
        signature_png: 'iVBORw0KGgo=',
        is_superuser: true,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('regA'), 'staff', 'regA'), {
        signature_png: 'iVBORw0KGgo=',
        permissions: ['payments.refund'],
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('regA'), 'staff', 'regA'), {
        signature_png: 'iVBORw0KGgo=',
        clinic_id: CLINIC_B,
      }),
    );
  });

  it('чужую подпись поставить нельзя', async () => {
    await assertFails(
      updateDoc(doc(ctx('regA'), 'staff', 'cashierA'), {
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
  const order = (status = 'ordered') => ({
    clinic_id: CLINIC_A,
    patient_id: 'p-a',
    patient_name: 'Иванов И.',
    kind: 'analysis',
    analysis_type_name: 'ОАК (панель)',
    status,
    priority: 'routine',
    day: dayKey(),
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
    await assertSucceeds(
      updateDoc(doc(ctx('regA'), 'orders', 'o-new'), { status: 'paid' }),
    );
    // paid → resulted напрямую запрещён: результат вносится из «в работе».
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
        status: 'paid',
        patient_id: 'p-other',
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('regA'), 'orders', 'o-swap'), {
        status: 'paid',
        analysis_type_name: 'Фиброскан',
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
    // продажи.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'f-refund-src'), {
        status: 'refunded', refund_day: dayKey(),
        fiscal_number: 'ККМ-подмена',
      }),
    );
  });

  it('смену с разрывом нельзя закрыть без объяснения', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'sh-gap'), {
        status: 'closed', counted_amount: 1000, expected_amount: 1000,
        difference: 0, fiscal_gap_count: 3,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'sh-gap'), {
        status: 'closed', counted_amount: 1000, expected_amount: 1000,
        difference: 0, fiscal_gap_count: 3, fiscal_gap_reason: 'ок',
      }),
    );
  });

  it('смена с разрывом закрывается с внятной причиной', async () => {
    // Запирать кассира в конце дня нельзя: уйти с открытой сменой тоже нельзя,
    // следующая откроется поверх и сверка развалится.
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'sh-gap2'), {
        status: 'closed', counted_amount: 1000, expected_amount: 1000,
        difference: 0, fiscal_gap_count: 3,
        fiscal_gap_reason: 'ККМ не работала с 14:00, чеки пробьём утром',
      }),
    );
  });

  it('смена без разрыва закрывается как раньше', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'cash_shifts', 'sh-clean'), {
        status: 'closed', counted_amount: 1000, expected_amount: 1000,
        difference: 0,
      }),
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
      updateDoc(doc(ctx('root'), 'staff', 'root'), { clinic_id: CLINIC_B }),
    );
  });

  it('супер клиники А НЕ выдаёт себе платформенный флаг', async () => {
    await assertFails(
      updateDoc(doc(ctx('root'), 'staff', 'root'), { is_platform_admin: true }),
    );
  });

  it('супер клиники А остаётся полновластным ВНУТРИ своей клиники', async () => {
    // Сужение isPlatform() не должно отобрать у него собственную клинику.
    await assertSucceeds(getDoc(doc(ctx('root'), 'staff', 'cashierA')));
    await assertSucceeds(
      updateDoc(doc(ctx('root'), 'staff', 'cashierA'), { role: 'Кассир' }),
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
  const pay = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов',
    items: [{ service: 'ОАК', price: 350, qty: 1 }],
    total: 350,
    method: 'cash',
    status: 'paid',
    day: dayKey(),
    created_by: 'cashierA',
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
    });
  });

  it('платёж в открытую смену своей клиники проходит', async () => {
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-ok'),
        pay({ shift_id: 'sh-open-a' })),
    );
  });

  it('платёж без смены по-прежнему проходит', async () => {
    // Иначе касса встала бы там, где смену просто не открыли, и легаси-записи
    // стали бы невалидными.
    await assertSucceeds(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-noshift'), pay()),
    );
  });

  it('платёж в ЗАКРЫТУЮ смену отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-closed'),
        pay({ shift_id: 'sh-closed-a' })),
    );
  });

  it('платёж в смену ЧУЖОЙ клиники отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-foreign'),
        pay({ shift_id: 'sh-open-b' })),
    );
  });

  it('платёж в несуществующую смену отклоняется', async () => {
    await assertFails(
      setDoc(doc(ctx('cashierA'), 'payments', 'p-ghost'),
        pay({ shift_id: 'нет-такой-смены' })),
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
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payments', 'd-refund'),
        pay({ total: 300, gross_total: 350, discount_reason: 'пенсионеру' }));
    });
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'd-refund'), {
        status: 'refunded', refund_day: dayKey(),
        discount_reason: 'другое основание',
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'd-refund'), {
        status: 'refunded', refund_day: dayKey(), gross_total: 300,
      }),
    );
  });
});

describe('Касса: счета и задолженность', () => {
  // Счёт говорит, что оказано и сколько должны; платёж — сколько денег пришло.
  // Правка суммы задним числом либо создала бы долг из ничего, либо списала бы
  // существующий, поэтому состав и сумма неизменны.
  const inv = (over = {}) => ({
    clinic_id: CLINIC_A,
    patient_name: 'Иванов',
    items: [{ service: 'Пакет', price: 5000, qty: 1 }],
    total: 5000,
    gross_total: 5000,
    status: 'open',
    day: dayKey(),
    created_by: 'cashierA',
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

  it('сумму и состав счёта переписать нельзя', async () => {
    // По счёту уже могли принять деньги: правка суммы создала бы долг из
    // ничего или списала бы существующий.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-1'), {
        status: 'paid', total: 100,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-1'), {
        status: 'paid', items: [{ service: 'Другое', price: 1, qty: 1 }],
      }),
    );
  });

  it('счёт закрывается оплатой', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-1'), { status: 'paid' }),
    );
  });

  it('аннулировать можно только с причиной', async () => {
    // Роль с правом скидки: само ПРАВО на списание проверяется отдельным
    // блоком ниже, здесь проверяется только обязательность причины. Раньше
    // тест был написан на `cashierA` и тем самым закреплял модель, в которой
    // долг списывает любой, кто принимает оплату.
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-2'), {
        status: 'cancelled',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-2'), {
        status: 'cancelled', cancel_reason: 'ошибка оформления',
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

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'payroll_runs', ID), run());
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

  it('отметка о выплате разрешена', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('directorA'), 'payroll_runs', ID), {
        paid_by: 'directorA',
      }),
    );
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

  it('кассир переводит приём в «оплачен»', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'visits', 'v-pay'), {
        ...visit(), status: 'paid',
      }),
    );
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
    // Ошибочный платёж гасится возвратом, и этот путь обязан работать.
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'payments', 'p-refund'), {
        status: 'refunded',
        refunded_at: serverTimestamp(),
        refunded_by: 'cashierA',
        refund_day: dayKey(),
        refund_reason: 'ошибочно проведён',
      }),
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
      setDoc(doc(ctx('directorA'), 'staff', 'new-uid'), {
        clinic_id: CLINIC_A, role: 'Врач', permissions: [],
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'staff', 'directorA'), {
        is_superuser: true,
      }),
    );
    await assertFails(
      updateDoc(doc(ctx('directorA'), 'staff', 'doctorA'), {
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

  it('кассир БЕЗ права скидки долг не списывает', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-cancel'), {
        status: 'cancelled', cancel_reason: 'договорились',
      }),
    );
  });

  it('кассир с правом скидки — списывает, но только с причиной', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-cancel'), {
        status: 'cancelled',
      }),
    );
    await assertSucceeds(
      updateDoc(doc(ctx('cashierDiscountA'), 'invoices', 'inv-cancel2'), {
        status: 'cancelled', cancel_reason: 'безнадёжный долг',
      }),
    );
  });

  it('принять оплату по счёту кассир по-прежнему может', async () => {
    // Обратная сторона: разделение не должно лишить кассу основной работы.
    // Пишем ровно то, что пишет клиент (`settleIfPaid` меняет только
    // статус): лишние поля в update — это уже другая операция, и проверять
    // надо настоящую.
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'invoices', 'inv-pay'), {
        status: 'paid',
      }),
    );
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
    ...over,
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

  it('директор проводит ВЫПЛАТУ расходом кассы', async () => {
    // Главное в этом блоке. Раньше директор создавал начисление и получал
    // отказ на расходе кассы (у него нет `payments.create`), оставаясь с
    // суммой, навсегда висящей как «начислено, не выплачено»: повторить
    // нельзя — идентификатор занят, закрыть нечем.
    await assertSucceeds(
      setDoc(doc(ctx('directorA'), 'cash_expenses', 'ex-payout'), payout()),
    );
  });

  it('послаблением нельзя завести обычный расход', async () => {
    // Директор по-прежнему не кассир: хозяйственный расход ему недоступен.
    await assertFails(
      setDoc(doc(ctx('directorA'), 'cash_expenses', 'ex-rent'), payout({
        category: 'Аренда',
        payroll_run_id: '',
      })),
    );
    await assertFails(
      setDoc(doc(ctx('directorA'), 'cash_expenses', 'ex-nolink'), payout({
        payroll_run_id: '',
      })),
    );
    // И не по чужому/несуществующему начислению.
    await assertFails(
      setDoc(doc(ctx('directorA'), 'cash_expenses', 'ex-ghost'), payout({
        payroll_run_id: `${CLINIC_A}__nobody__${FROM}_${TO}`,
      })),
    );
  });

  it('через выплату нельзя вынуть больше начисленного', async () => {
    await assertFails(
      setDoc(doc(ctx('directorA'), 'cash_expenses', 'ex-inflated'), payout({
        amount: 99999,
      })),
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
// из сегодняшней сверки: наличные ушли, а кассиру писали недостачу.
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
    created_at: serverTimestamp(),
    ...over,
  });
  const refund = (over = {}) => ({
    status: 'refunded',
    refunded_at: serverTimestamp(),
    refunded_by: 'cashierA',
    refund_day: dayKey(),
    refund_reason: 'ошибочно',
    ...over,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'cash_shifts', 'rs-open'), {
        clinic_id: CLINIC_A, day: dayKey(), status: 'open',
        opened_by: 'cashierA', opening_amount: 0,
      });
      await setDoc(doc(db, 'cash_shifts', 'rs-closed'), {
        clinic_id: CLINIC_A, day: dayKey(), status: 'closed',
        opened_by: 'cashierA', opening_amount: 0,
      });
      await setDoc(doc(db, 'cash_shifts', 'rs-other'), {
        clinic_id: CLINIC_B, day: dayKey(), status: 'open',
        opened_by: 'cashierB', opening_amount: 0,
      });
      for (const id of ['rp-1', 'rp-2', 'rp-3', 'rp-4']) {
        await setDoc(doc(db, 'payments', id), pay());
      }
    });
  });

  it('возврат в открытую смену своей клиники проходит', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'payments', 'rp-1'),
        refund({ refund_shift_id: 'rs-open' })),
    );
  });

  it('возврат без смены (смена не открыта) по-прежнему проходит', async () => {
    await assertSucceeds(
      updateDoc(doc(ctx('cashierA'), 'payments', 'rp-2'), refund()),
    );
  });

  it('в ЗАКРЫТУЮ смену возврат не оформить', async () => {
    // Иначе возврат уходил бы в уже сведённую смену, и наличные вынимались
    // бы из ящика без недостачи в текущей.
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'rp-3'),
        refund({ refund_shift_id: 'rs-closed' })),
    );
  });

  it('в смену ЧУЖОЙ клиники возврат не оформить', async () => {
    await assertFails(
      updateDoc(doc(ctx('cashierA'), 'payments', 'rp-4'),
        refund({ refund_shift_id: 'rs-other' })),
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
