// Тесты правил Firebase Storage «Цадмир».
//
// ЗАЧЕМ ОТДЕЛЬНЫЙ ФАЙЛ. storage.rules — ВТОРАЯ граница безопасности проекта
// (сами файлы вложений: выписки, снимки, результаты сторонних лабораторий), и
// до сих пор она не проверялась НИ ОДНИМ тестом: тестовое окружение получало
// только firestore.rules, а эмулятор Storage в firebase.json даже не был
// объявлен. Именно поэтому в правилах годами жила опечатка в имени поля
// супер-флага (`superuser` вместо `is_superuser`), из-за которой isSuper() был
// всегда ложным: супер-админ не мог ни открыть, ни загрузить файл пациента, а
// удалить вложение не мог никто. Ошибка не падала — отсутствующий ключ через
// .get() даёт значение по умолчанию, то есть молча запрещала.
//
// Правила Storage читают Firestore напрямую (firestore.get по staff/{uid}),
// поэтому окружению нужны ОБА набора правил: профили сотрудников живут в
// Firestore, а проверяем доступ к файлам.
import { strict as assert } from 'node:assert';
import { before, after, describe, it } from 'node:test';
import { readFileSync } from 'node:fs';

import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  ref,
  getBytes,
  uploadBytes,
  deleteObject,
} from 'firebase/storage';
import { doc, setDoc, setLogLevel, Timestamp } from 'firebase/firestore';

setLogLevel('error');

const CLINIC_A = 'clinic-a';
const CLINIC_B = 'clinic-b';

/// Профили сотрудников для ЭТОГО файла.
///
/// Имена с префиксом `st_` — не косметика. Оба файла тестов правил работают
/// против ОДНОГО эмулятора и одной базы Firestore, поэтому профили с теми же
/// uid, что в rules.test.js, перетирали чужие фикстуры: половина тестов кассы
/// падала, потому что кассир внезапно терял права. Поймано сразу после
/// подключения этого файла.
///
/// Поле супер-флага называется `is_superuser` — именно его имя и проверяет
/// этот файл.
const STAFF = {
  st_doctorA: {
    clinic_id: CLINIC_A,
    role: 'Врач',
    permissions: ['attachments.read', 'attachments.write'],
  },
  st_nurseA: {
    clinic_id: CLINIC_A,
    role: 'Медсестра',
    // Смотрит файлы врача, но своих не загружает.
    permissions: ['attachments.read'],
  },
  st_cashierA: {
    clinic_id: CLINIC_A,
    role: 'Кассир',
    permissions: ['payments.read'],
  },
  st_root: {
    clinic_id: CLINIC_A,
    role: 'Супер-админ',
    is_superuser: true,
    permissions: [],
  },
  st_doctorB: {
    clinic_id: CLINIC_B,
    role: 'Врач',
    permissions: ['attachments.read', 'attachments.write'],
  },
  st_disabledA: {
    clinic_id: CLINIC_A,
    role: 'Врач',
    disabled: true,
    permissions: ['attachments.read', 'attachments.write'],
  },
  // Клиники с модулем, приостановкой и оплатой — см. блок в конце файла.
  st_doc_noatt: {
    clinic_id: 'st-noatt',
    role: 'Врач',
    permissions: ['attachments.read', 'attachments.write'],
  },
  st_doc_v1: {
    clinic_id: 'st-v1',
    role: 'Врач',
    permissions: ['attachments.read', 'attachments.write'],
  },
  st_doc_off: {
    clinic_id: 'st-off',
    role: 'Врач',
    permissions: ['attachments.read', 'attachments.write'],
  },
  st_doc_late: {
    clinic_id: 'st-late',
    role: 'Врач',
    permissions: ['attachments.read', 'attachments.write'],
  },
  st_doc_paid: {
    clinic_id: 'st-paid',
    role: 'Врач',
    permissions: ['attachments.read', 'attachments.write'],
  },
  st_root_late: {
    clinic_id: 'st-late',
    role: 'Супер-админ',
    is_superuser: true,
    permissions: [],
  },
  st_platform_off: {
    clinic_id: 'st-off',
    role: 'Владелец платформы',
    is_superuser: true,
    is_platform_admin: true,
    permissions: [],
  },
};

const DAY_MS = 864e5;
const tsIn = (days) => Timestamp.fromDate(new Date(Date.now() + days * DAY_MS));

/// Клиники для проверки модуля «Вложения», приостановки и оплаты. Префикс
/// `st-` — по той же причине, что и у сотрудников: база эмулятора общая с
/// rules.test.js, и clinic-a/clinic-b трогать нельзя.
const ST_CLINICS = {
  'st-noatt': {
    name: 'Без вложений',
    modules_v: 2,
    modules: ['patients', 'reception', 'payments', 'encounters', 'analyses'],
  },
  // Старый список без modules_v: «вложения» — модуль версии 2, включены.
  'st-v1': { name: 'Старый список', modules: ['patients', 'reception'] },
  'st-off': { name: 'Приостановлена', active: false },
  'st-late': { name: 'Просрочена', paid_until: tsIn(-10) },
  'st-paid': {
    name: 'Оплачена',
    modules_v: 2,
    modules: ['patients', 'attachments'],
    paid_until: tsIn(30),
  },
};

let testEnv;

const pdf = new Uint8Array([0x25, 0x50, 0x44, 0x46]); // «%PDF»
const meta = { contentType: 'application/pdf' };

/// Контекст сотрудника: Storage + Firestore под его uid.
const storageOf = (uid) => testEnv.authenticatedContext(uid).storage();

const pathOf = (clinic, patient, id) =>
  `clinics/${clinic}/patients/${patient}/${id}`;

before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: 'cadmir-rules-test',
    firestore: {
      rules: readFileSync(process.env.CADMIR_RULES || '../../firestore.rules', 'utf8'),
      host: '127.0.0.1',
      port: 8080,
    },
    storage: {
      rules: readFileSync(process.env.CADMIR_STORAGE_RULES || '../../storage.rules', 'utf8'),
      host: '127.0.0.1',
      port: 9199,
    },
  });

  // Профили сотрудников нужны в Firestore: правила Storage читают их оттуда.
  await testEnv.withSecurityRulesDisabled(async (c) => {
    const db = c.firestore();
    for (const [uid, data] of Object.entries(STAFF)) {
      await setDoc(doc(db, 'staff', uid), data);
    }
    for (const [id, data] of Object.entries(ST_CLINICS)) {
      await setDoc(doc(db, 'clinics', id), data);
    }
  });

  // Готовый файл для проверок чтения и удаления.
  await testEnv.withSecurityRulesDisabled(async (c) => {
    const s = c.storage();
    await uploadBytes(ref(s, pathOf(CLINIC_A, 'pat-1', 'att-read')), pdf, meta);
    await uploadBytes(ref(s, pathOf(CLINIC_A, 'pat-1', 'att-del')), pdf, meta);
    await uploadBytes(ref(s, pathOf(CLINIC_A, 'pat-1', 'att-del2')), pdf, meta);
    await uploadBytes(ref(s, pathOf(CLINIC_A, 'pat-1', 'att-upd')), pdf, meta);
    for (const c of Object.keys(ST_CLINICS)) {
      await uploadBytes(ref(s, pathOf(c, 'pat-1', 'att-r')), pdf, meta);
    }
  });
});

after(async () => {
  await testEnv?.cleanup();
});

describe('Storage: вложения к карте пациента', () => {
  it('врач своей клиники читает и загружает файл', async () => {
    await assertSucceeds(
      getBytes(ref(storageOf('st_doctorA'), pathOf(CLINIC_A, 'pat-1', 'att-read'))),
    );
    await assertSucceeds(
      uploadBytes(
        ref(storageOf('st_doctorA'), pathOf(CLINIC_A, 'pat-1', 'att-new')),
        pdf,
        meta,
      ),
    );
  });

  it('СУПЕР-АДМИН читает, загружает и удаляет', async () => {
    // Главный тест этого файла. Из-за опечатки в имени поля супер-флага
    // isSuper() был всегда ложным, и все три операции супер-админу
    // отказывались — молча, без ошибки в правилах.
    await assertSucceeds(
      getBytes(ref(storageOf('st_root'), pathOf(CLINIC_A, 'pat-1', 'att-read'))),
    );
    await assertSucceeds(
      uploadBytes(
        ref(storageOf('st_root'), pathOf(CLINIC_A, 'pat-1', 'att-st_root')),
        pdf,
        meta,
      ),
    );
    await assertSucceeds(
      deleteObject(
        ref(storageOf('st_root'), pathOf(CLINIC_A, 'pat-1', 'att-del')),
      ),
    );
  });

  it('удалять может ТОЛЬКО супер-админ', async () => {
    // Зачистка нужна при ошибочной загрузке ПДн чужого пациента, но это
    // ручная операция, а не рядовая кнопка в интерфейсе.
    await assertFails(
      deleteObject(
        ref(storageOf('st_doctorA'), pathOf(CLINIC_A, 'pat-1', 'att-del2')),
      ),
    );
  });

  it('чужая клиника закрыта в обе стороны', async () => {
    await assertFails(
      getBytes(ref(storageOf('st_doctorB'), pathOf(CLINIC_A, 'pat-1', 'att-read'))),
    );
    await assertFails(
      uploadBytes(
        ref(storageOf('st_doctorA'), pathOf(CLINIC_B, 'pat-b', 'att-x')),
        pdf,
        meta,
      ),
    );
  });

  it('без attachments.write загрузки нет, чтение остаётся', async () => {
    await assertSucceeds(
      getBytes(ref(storageOf('st_nurseA'), pathOf(CLINIC_A, 'pat-1', 'att-read'))),
    );
    await assertFails(
      uploadBytes(
        ref(storageOf('st_nurseA'), pathOf(CLINIC_A, 'pat-1', 'att-nurse')),
        pdf,
        meta,
      ),
    );
  });

  it('без attachments.read файл недоступен', async () => {
    await assertFails(
      getBytes(
        ref(storageOf('st_cashierA'), pathOf(CLINIC_A, 'pat-1', 'att-read')),
      ),
    );
  });

  it('отключённый сотрудник не имеет доступа', async () => {
    // `disabled` читается через .get(ключ, умолчание): профиль без этого поля
    // не должен ломать правило, а профиль с `true` — пускать.
    await assertFails(
      getBytes(
        ref(storageOf('st_disabledA'), pathOf(CLINIC_A, 'pat-1', 'att-read')),
      ),
    );
  });

  it('аноним закрыт', async () => {
    await assertFails(
      getBytes(
        ref(
          testEnv.unauthenticatedContext().storage(),
          pathOf(CLINIC_A, 'pat-1', 'att-read'),
        ),
      ),
    );
  });

  it('перезапись существующего файла запрещена', async () => {
    // Совпадение пути означает либо ошибку, либо попытку подменить уже
    // показанный врачу файл: id вложения генерируется заново на каждую
    // загрузку.
    await assertFails(
      uploadBytes(
        ref(storageOf('st_doctorA'), pathOf(CLINIC_A, 'pat-1', 'att-upd')),
        pdf,
        meta,
      ),
    );
  });

  it('тип файла ограничен перечнем', async () => {
    await assertFails(
      uploadBytes(
        ref(storageOf('st_doctorA'), pathOf(CLINIC_A, 'pat-1', 'att-exe')),
        pdf,
        { contentType: 'application/x-msdownload' },
      ),
    );
  });

  it('путь вне перечисленного закрыт всем, включая супер-админа', async () => {
    // Deny-by-default: без этого хранилище было бы открыто всем
    // аутентифицированным пользователям проекта.
    await assertFails(
      uploadBytes(ref(storageOf('st_root'), 'anything/else.pdf'), pdf, meta),
    );
    await assertFails(
      uploadBytes(
        ref(storageOf('st_doctorA'), `clinics/${CLINIC_A}/secret.pdf`),
        pdf,
        meta,
      ),
    );
  });

  it('набор правил, который деплоится, тот же, что проверяется', async () => {
    // Защита от расхождения: firebase.json деплоит storage.rules, и тест
    // обязан читать ровно этот файл. Иначе проверялась бы копия, а в прод
    // уходило бы непроверенное.
    const deployed = JSON.parse(readFileSync('../../firebase.json', 'utf8'));
    assert.equal(deployed.storage.rules, 'storage.rules');
    assert.ok(
      deployed.emulators.storage,
      'эмулятор Storage должен быть объявлен, иначе правила не загрузятся',
    );
  });
});

describe('Storage: модуль «Вложения», приостановка и оплата клиники', () => {
  // Карточка вложения закрыта в firestore.rules — но без той же проверки
  // здесь файл по прямой ссылке оставался бы доступен.
  const fileOf = (uid, clinic, id = 'att-r') =>
    ref(storageOf(uid), pathOf(clinic, 'pat-1', id));

  it('выключенный модуль закрывает файлы: ни чтения, ни загрузки', async () => {
    await assertFails(getBytes(fileOf('st_doc_noatt', 'st-noatt')));
    await assertFails(
      uploadBytes(fileOf('st_doc_noatt', 'st-noatt', 'att-new'), pdf, meta),
    );
    // Зеркало: модуль включён, оплачено.
    await assertSucceeds(getBytes(fileOf('st_doc_paid', 'st-paid')));
    await assertSucceeds(
      uploadBytes(fileOf('st_doc_paid', 'st-paid', 'att-new'), pdf, meta),
    );
  });

  it('старый список модулей без modules_v: вложения включены', async () => {
    await assertSucceeds(getBytes(fileOf('st_doc_v1', 'st-v1')));
  });

  it('приостановленная клиника: ни чтения, ни загрузки', async () => {
    await assertFails(getBytes(fileOf('st_doc_off', 'st-off')));
    await assertFails(
      uploadBytes(fileOf('st_doc_off', 'st-off', 'att-new'), pdf, meta),
    );
  });

  it('после льготного окна: файл открывается, загрузки и удаления нет', async () => {
    await assertSucceeds(getBytes(fileOf('st_doc_late', 'st-late')));
    await assertFails(
      uploadBytes(fileOf('st_doc_late', 'st-late', 'att-new'), pdf, meta),
    );
    await assertFails(deleteObject(fileOf('st_root_late', 'st-late')));
  });

  it('владелец платформы не блокируется приостановкой своей клиники', async () => {
    await assertSucceeds(getBytes(fileOf('st_platform_off', 'st-off')));
  });
});

// Фаза 5г «Ибн Сина» (PHASE5_TZ 4.4, шаг 5): метка сеансов — и в Storage.
// activeStaff() повторяет sessOk из firestore.rules: вход не позже метки
// sessions_valid_after (целые секунды) файла не читает и не загружает; поля
// нет — проходит любой токен, в том числе тестовый без auth_time.
describe('Фаза 5г: метка сеансов закрывает файлы завершённому входу', () => {
  const MARK = Math.floor(Date.now() / 1000) - 600;
  // Имена файлов — свои на каждый прогон: повторная загрузка того же пути —
  // уже перезапись (прогон мутантов в одном эмуляторе).
  const RUN = Date.now().toString(36);
  const storageAt = (uid, authTime) =>
    testEnv.authenticatedContext(uid, { auth_time: authTime }).storage();
  const fileAt = (uid, authTime, id = 'att-r') =>
    ref(storageAt(uid, authTime), pathOf('st-paid', 'pat-1', id));

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      await setDoc(doc(c.firestore(), 'staff', 'st_doc_marked'), {
        ...STAFF.st_doc_paid, sessions_valid_after: MARK,
      });
    });
  });

  it('вход раньше метки и в ту же секунду — ни чтения, ни загрузки; вход после метки — да', async () => {
    await assertFails(getBytes(fileAt('st_doc_marked', MARK - 60)));
    await assertFails(getBytes(fileAt('st_doc_marked', MARK)));
    await assertFails(uploadBytes(fileAt('st_doc_marked', MARK - 60, `att-5g-1-${RUN}`), pdf, meta));
    // Зеркало: тот же профиль, вход после метки.
    await assertSucceeds(getBytes(fileAt('st_doc_marked', MARK + 1)));
    await assertSucceeds(uploadBytes(fileAt('st_doc_marked', MARK + 1, `att-5g-2-${RUN}`), pdf, meta));
  });

  it('метки нет — проходит и тестовый токен без auth_time, и auth_time = 0', async () => {
    await assertSucceeds(getBytes(ref(storageOf('st_doc_paid'), pathOf('st-paid', 'pat-1', 'att-r'))));
    await assertSucceeds(getBytes(fileAt('st_doc_paid', 0)));
  });
});

// Фаза 5е «Ибн Сина» (PHASE5_TZ 4.6, 4.9 «5е»): hasPerm в Storage получает
// третью ветку permAs из firestore.rules — временный код по карте
// temp_until {код: Timestamp}. Срок в будущем — файл открывается; срок
// прошёл, ключа нет — как без права.
describe('Фаза 5е: временный код открывает файлы до срока', () => {
  const RUN = Date.now().toString(36);
  const fileOf5e = (uid, id = 'att-r') => ref(storageOf(uid), pathOf('st-paid', 'pat-1', id));
  // Медсестра без attachments.write; временный write / read — до срока или истёкший.
  const nurse = (temp) => ({
    clinic_id: 'st-paid', role: 'Медсестра', permissions: [], temp_until: temp,
  });

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (c) => {
      const db = c.firestore();
      await setDoc(doc(db, 'staff', 'st_temp_live'), nurse({
        'attachments.read': tsIn(1), 'attachments.write': tsIn(1),
      }));
      await setDoc(doc(db, 'staff', 'st_temp_expired'), nurse({
        'attachments.read': tsIn(-1), 'attachments.write': tsIn(-1),
      }));
      await setDoc(doc(db, 'staff', 'st_temp_other'), nurse({ 'payments.read': tsIn(1) }));
    });
  });

  it('временный код до срока — чтение и загрузка; истёкший и чужой код — отказ', async () => {
    await assertSucceeds(getBytes(fileOf5e('st_temp_live')));
    await assertSucceeds(uploadBytes(fileOf5e('st_temp_live', `att-5e-1-${RUN}`), pdf, meta));
    await assertFails(getBytes(fileOf5e('st_temp_expired')));
    await assertFails(uploadBytes(fileOf5e('st_temp_expired', `att-5e-2-${RUN}`), pdf, meta));
    await assertFails(getBytes(fileOf5e('st_temp_other')));
  });
});
