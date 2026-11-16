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
import { doc, setDoc, setLogLevel } from 'firebase/firestore';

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
      rules: readFileSync('../../firestore.rules', 'utf8'),
      host: '127.0.0.1',
      port: 8080,
    },
    storage: {
      rules: readFileSync('../../storage.rules', 'utf8'),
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
  });

  // Готовый файл для проверок чтения и удаления.
  await testEnv.withSecurityRulesDisabled(async (c) => {
    const s = c.storage();
    await uploadBytes(ref(s, pathOf(CLINIC_A, 'pat-1', 'att-read')), pdf, meta);
    await uploadBytes(ref(s, pathOf(CLINIC_A, 'pat-1', 'att-del')), pdf, meta);
    await uploadBytes(ref(s, pathOf(CLINIC_A, 'pat-1', 'att-del2')), pdf, meta);
    await uploadBytes(ref(s, pathOf(CLINIC_A, 'pat-1', 'att-upd')), pdf, meta);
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
