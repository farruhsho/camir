# Ибн Сина — аудит: архитектура, модель данных, изоляция, вход, резервные копии, долг

Срез: ветка `claude/d-clinics-proposal-1458b8`, HEAD `e1897f2`. Только чтение; всё ниже проверено
по коду (`grep`/`sed`), пути — от корня репозитория.

## 0. Коротко (что важно владельцу)

1. **Клиника «Ибн Сина» заводится уже сегодня** штатным потоком «Клиники → + Клиника» — документ
   клиники, шаблон модулей по профилю, первый администратор. Изоляция данных между клиниками
   держится правилами (`sameClinic()/createSameClinic()`) на каждой коллекции и дублируется клиентом.
   Этап 2 по сути выполнен; найдено 2 дыры и 3 слабых места (см. §4).
2. **Филиалов нет вовсе** (ни поля, ни коллекции; `AuthUser.branchId` — мёртвое поле скелета KO'Z SHIFO).
3. **Права в клиенте и в правилах расходятся**: правила проверяют сохранённый `staff.permissions`,
   клиент — права, вычисленные из роли. Редактор «Права» сотрудника сегодня меняет только сервер,
   а «Привести к роли» его затирает. Это надо чинить ДО любой матрицы прав/собственных ролей.
4. **Резервных копий нет никаких** (ни экспорта, ни PITR) — `docs/ROADMAP_vs_DCLINICS.md:246`
   «Утрата базы невосстановима». Управляемые бэкапы/PITR требуют Blaze → BLOCKED; есть клиентская
   (точнее — «скрипт владельца по REST») альтернатива.
5. **Квота Spark общая на проект.** Вторая живая клиника делит 50 тыс. чтений/20 тыс. записей в сутки
   с «Цадмир (основная)»; правило-`get()` тоже тарифицируется как чтение. Перерасход останавливает
   ОБЕ клиники до сброса квоты (полночь по Тихоокеанскому = 13:00/14:00 по Бишкеку). Это главный риск
   «не сломать основную клинику», и в коде он не отслеживается.
6. Предел 1000 выражений: запас на оплате приёма — **34** условные единицы (самое узкое место).
   Любая проверка филиала/срока прав/обязательного аудита на денежных путях должна быть замерена.

## 1. Стек и структура

- Flutter (SDK ^3.10.7), Riverpod 2.6, go_router 17, freezed; `cloud_firestore` 6.7, `firebase_auth` 6.5,
  `pdf`/`printing`, `excel`; `firebase_storage` подключён в pubspec, но выключен (`lib/core/constants/features.dart:15`
  `kStorageEnabled = false`, Storage требует Blaze). Библиотеки DOCX нет.
- Проект Firebase один: `cadmir-erp` (firebase.json → `flutter.platforms`), хостинг Firebase + Netlify,
  выкатка только `bash tool/deploy.sh` (индексы → правила → Netlify → Hosting).
- `lib/` ≈ 100 670 строк, 263 файла без генерации. Крупнейшие фичи: finance 22.9k, payments 20.2k,
  analyses 4.6k, patients 4.3k, reception 3.9k, clinics 3.0k. Крупнейшие файлы:
  `finance/reports/report_definitions.dart` 4144, `payments/presentation/payments_screen.dart` 3456,
  `reception/presentation/reception_screen.dart` 3192.
- Каталоги: `lib/app` (router, theme), `lib/core/{auth,constants,export,navigation,pdf,search,storage,theme,update,utils,widgets,network}`,
  `lib/features/<feature>/{data,domain,application,presentation}` — 31 фича.
- `firestore.rules` 3111 строк, `storage.rules` 172, `firestore.indexes.json` — 64 составных индекса.
- Тесты: 123 файла `test/*.dart` + `test/rules/rules.test.js` (9029 строк, эмулятор). Сторожа:
  `clinic_scope_guard_test.dart`, `firestore_indexes_guard_test.dart`, `rules_modules_guard_test.dart`,
  `route_modules_guard_test.dart`, `audit_labels_guard_test.dart`.
- Миграции: `tool/migrate_finance_prod.js` (REST + токен gcloud, сухой прогон по умолчанию, фейк-сервер
  и тест) — образец для любых будущих миграций (филиалы и т.п.).

## 2. Коллекции Firestore (ключевые поля и связи)

Все операционные документы несут `clinic_id` (= id `clinics/{id}`). Дата события — строка `YYYY-MM-DD`.

| Коллекция | Ключевые поля | Связи / примечание |
|---|---|---|
| `clinics/{id}` | name, type, subtitle, modules[], modules_v, modules_at, active, paid_until, reception_payment, address, phone, license_no, stamp_png (base64), created_* | реестр арендаторов; пишет только `isPlatform()` (rules:3070) |
| `staff/{uid}` | full_name, email, role (строка-рус.), permissions[], is_superuser, is_platform_admin, clinic_id (ОДНА), disabled, salary_percent, signature_png, position, created_* | uid = Firebase Auth uid |
| `specialists/{uid}` | clinic_id, full_name, role, disabled | зеркало staff без ставок/прав для кассы (rules:2690) |
| `patients/{id}` | first/last/middle_name, birth_date+birth_year, sex, phone, mrn, pin, icd_code, search_prefixes[], search_v, full_name_norm, messaging_consent… | MRN из `counters/{clinic}__patients` |
| `visits/{id}` | patient_id, patient_name, mrn, phone, birth_year, day, queue_number, status (awaiting_payment/paid/done/cancelled/no_show), service_id/name/price, referral, doctor_id, cabinet_id, payment_id, register_id, override_reason | талон из `counters/{clinic}__queue-{day}` |
| `payments/{id}` | patient_id, visit_id XOR invoice_id, items[], total, gross_total, discount*, method/splits, cash/card/transfer_amount, register_id, shift_id, day, status, refunded_* , last_refund_id, fiscal_number, performer_id | денежный, не удаляется |
| `payment_refunds/{id}` | payment_id, amount, reason, refund_day, register_id, shift_id, override_reason | ведёт refunded_amount платежа через getAfter |
| `invoices/{id}` | patient_id, visit_id, items, total, paid_amount, status, settle_payment_id, cancel_reason, shift_id | долги |
| `cash_registers/{clinic}__{code}` | clinic_id, name, open_shift_id (замок), last_counted, last_closed_shift_id | `__main` создаётся при первой смене |
| `cash_shifts/{id}` | register_id, day, status, opening/expected/counted_amount, difference(+reason), report (снимок) | |
| `cash_adjustments`, `cash_withdrawals`, `cash_expenses` | amount, method, day, shift_id, register_id, reason/void_* | гасятся, не удаляются; выплата `<runId>__payout` |
| `kkm_shifts`, `kkm_locks/{rid}` | z_number, z_totals… | модуль `kkm` |
| `analyses/{id}` | patient_id, order_id, analysis_type, date, result/results[], voided, void_reason | гашение, не удаление |
| `analysis_types/{id}` | name, result_type, unit, ref_low/high, components[] (refs по полу/возрасту), options, active | **удаляется физически** (repo:145) |
| `orders/{id}` | patient_id, visit_id, payment_id, service_id, analysis_type_id/name, kind, status (ordered/paid/in_progress/resulted/cancelled), result_id, priority | рабочий список лаборатории |
| `fibroscan`, `fibroscan_refs`, `encounters`, `treatment_courses`, `emergency_notices`, `attachments`, `document_issues`, `counters/{clinic}__{kind}` | — | медицинские/служебные |
| `services/{id}` | name, price, category, referral, active | прайс; удаляется супером (rules:1872) |
| `referral_kinds/{clinic}__{key}` | key, name, active, order, target_module | id с клиникой (rules:2977) |
| `products`, `stock_movements`, `stock_batches`, `suppliers`, `product_categories`, `service_materials`, `devices`, `cabinets`, `payroll_runs`, `expense_categories`, `icd_codes` | — | склад/справочники |
| `audit/{id}` | clinic_id, module, entity, entity_id, action, summary, changes{}, created_by, created_by_name, created_at | append-only (rules:2878) |
| `client_errors/{id}` | clinic_id, uid, message… | append-only |

Связи «по id» (patient_id, visit_id в анализе/заказе) правилами на принадлежность той же клинике **не
проверяются** (в правилах нет ни одного `get(patients/…)`); проверяются только денежные связи
(payLinksOk → getAfter(visits|invoices)). Утечки чтения это не даёт (чужой документ не прочитать), но
целостность ссылок держится на клиенте.

## 3. Изоляция клиник от начала до конца

**Клиент.** `ClinicScope.current` (статик, `lib/core/auth/clinic_scope.dart:21`) ставится при входе из
`staff/{uid}.clinic_id` (`auth_repository.dart:117`). Репозитории штампуют `clinic_id` и фильтруют
`where('clinic_id', isEqualTo: ClinicScope.current)` — проверено по всем 41 коллекциям: списочные
запросы фильтр имеют; без фильтра только `.doc(id).get()` (правила проверяют `sameClinic()`) и реестры
`clinics`/`staff` у владельца. Смена клиники владельцем — `switchActiveClinic`
(`lib/core/auth/clinic_session.dart:177`): ре-скоуп + инвалидация `kClinicScopedProviders` (:51),
полнота списка — сторож `test/clinic_scope_guard_test.dart`. Диск: офлайн-кэш стирается на следующем
старте после выхода (`lib/core/utils/cache_reset.dart:25,41`), с ожиданием неотправленных записей.

**Правила.** `sameClinic()` (rules:332) — существующий документ своей клиники; `createSameClinic()`
(:337) — записываемое состояние своей клиники; на update нужны оба. `myClinic()` (:141) — `staff.clinic_id`.
`isPlatform()` (:165) — только явный `is_platform_admin` (дыра «любой супер = платформа» закрыта).
`isActive()/hasPerm()` (:95,:127) включают проверку клиники (active, оплата +3 дня) через `clinicAllows` (:182).
Модули — `moduleOn()` (:246) отдельным `&&` в каждом allow коллекции модуля, граф зависимостей `moduleDepsOk` (:314).
Касса: `cash_registers/{clinic}__{code}`, денежный документ обязан ссылаться на смену, которую держит касса
ЕГО клиники (`registerHolds`, rules:452). Счётчики — префикс id = клиника (rules:2641).
Запись владельца — только в ДОМАШНЕЙ клинике (sameClinic на create/update), чтение — во всех.

**Где может течь / слабые места (проверено):**

1. **Владелец платформы читает ВСЁ, включая медицинское, без журнала.** 40 коллекций читаются как
   `sameClinic() || isPlatform()` — пациенты, приёмы ЭМК, анализы, извещения ф.058, вложения. Любой
   аккаунт с `is_platform_admin` видит карты «Ибн Сина»; факт чтения нигде не фиксируется. По
   требованию «доступ к медданным журналируется / без разрешения» — это нарушение по умолчанию.
   Предложение: медицинские коллекции — `isPlatform() && clinicGrantsPlatform()` (срок, выставляемый
   супер-админом САМОЙ клиники в `clinic_settings`); ветка вычисляется только когда `sameClinic()` ложен,
   на путях сотрудников клиники стоимость нулевая.
2. **`specialists/{uid}` — захват чужой записи зеркала** (rules:2697): `allow write` проверяет только
   `request.resource.data.clinic_id == myClinic()`, но не `resource.data.clinic_id`. Супер-админ клиники А,
   знающий uid сотрудника клиники Б, может слиянием переписать его зеркало на клинику А (врач Б
   пропадает из списка исполнителей Б). Тест (rules.test.js:6447) проверяет только правку без смены
   clinic_id. Исправление: `(resource == null || resource.data.clinic_id == myClinic() || isPlatform())`.
   Статус — правдоподобно, тестом не воспроизведено (только чтение).
3. **Запрос без фильтра клиники молча смешивает данные — но только у владельца.** У сотрудника правила
   отвергнут запрос целиком (громкий сбой), у владельца `isPlatform()` вернёт документы ВСЕХ клиник,
   и экран (отчёт, дашборд) покажет сумму «Цадмир + Ибн Сина». Сторожа на «каждый запрос с
   `where('clinic_id')`» нет (есть только сторож индексов). Предложение: тест по образцу
   `firestore_indexes_guard_test.dart`.
4. **Владелец в чужой клинике видит кнопки записи, правила отклоняют.** Есть точечная проверка
   «дом == текущая» только в `search_index_healer.dart:18`. Нужен общий признак
   `ClinicScope.isForeign` + текст ошибки «вы в чужой клинике — только просмотр» в `friendlyError`.
5. Отключённый сотрудник (`disabled`) теряет доступ к данным мгновенно (правила читают профиль на
   каждый запрос), но открытая вкладка не разлогинивается (свой `staff/{uid}` не слушается), а смена
   роли доходит до интерфейса только после перезахода.
6. Мелкое: `audit_repository.forPeriod` строит границы периода по поясу устройства, а не Бишкека.

## 4. Вход и пользователи

- Firebase Auth email/пароль; профиль `staff/{uid}`; самостоятельная регистрация закрыта правилами
  (rules:2800). Заведение сотрудника — вторичное приложение Firebase (`staff_repository.dart:277,483`),
  у клиники — `clinics_repository.dart:509,577` (копия того же кода; первый админ НЕ пишет зеркало
  `specialists`, оно лечится при открытии «Сотрудников»).
- Флаги: `is_superuser` — всё внутри своей клиники; `is_platform_admin` — над клиниками (владелец
  обычно ещё и супер домашней клиники `default`, README:215).
- `disabled` — блок в правилах (`workingAs`), Auth-аккаунт не отключается (нужен Admin SDK).
- Нет: сброса пароля (нет `sendPasswordResetEmail` нигде), приглашений, последнего входа/активности,
  списка сессий, принудительного завершения, автоистечения, телефона/фото, статусов «приглашён/
  заблокирован/неактивен», нескольких клиник и нескольких ролей на сотрудника (`clinic_id` и `role` — скаляры).
- **Права: расхождение клиент/правила.** Клиент: `permissions = permissionsForRole(role)`
  (`auth_repository.dart:111`), `AuthUser.can()` смотрит их. Правила: `staff.permissions` (rules:133).
  Редактор «Права» (`staff_tile.dart:216` → `staff_repository.dart:409 updatePermissions`) пишет
  `staff.permissions` → сервер разрешает/запрещает одно, меню показывает другое; баннер «права
  расходятся с ролью» + «Привести к роли» (`staff_screen.dart:110,148` → `resyncPermissions`, repo:134)
  стирает индивидуальные права. Роли — константы Dart с русскими именами-ключами (`role_catalog.dart`),
  собственных ролей нет.

## 5. Что даёт создание «Ибн Сина» штатным потоком сегодня

`ClinicsScreen._addClinic` (`clinics_screen.dart:147`) → `ClinicsRepository.create` (`clinics_repository.dart:117`):
- `clinics/{autoId}`: name, type, subtitle профиля, `modules` = шаблон профиля, `modules_v: 2`, `modules_at`,
  `active: true`, created_*; `paid_until` не задан (= без ограничения), `reception_payment` нет (= через кассу).
  Аудит пишется в журнал НОВОЙ клиники.
- Сразу диалог первого администратора → Auth-аккаунт + `staff/{uid}` {role «Супер-админ», is_superuser,
  clinic_id = новая, is_platform_admin: false}.
- Потом из меню плитки: «Сотрудники», «Добавить администратора», «Модули» (тумблеры с зависимостями,
  «Привести к шаблону»), «Оплата» (оплачено по / без ограничения), «Оплата в Регистратуре»,
  «Переименовать / сменить тип» + реквизиты (адрес, телефон, лицензия, штамп PNG), «Приостановить».
- Профили (`clinic_types.dart:462`): гепатология, гематология, офтальмология, ЛОР, урология, гинекология,
  педиатрия, общий. **Подходящего (лаборатория/многопрофильная) нет** — ближайший «Общий профиль»
  (включает фиброскан — выключить руками). ККМ по шаблону выключена. Финансы — включены.
- Бланки берут название/подзаголовок/реквизиты/штамп из документа клиники (`core/pdf/pdf_brand.dart`) —
  «Ибн Сина» получит свою шапку. **Логотипа нет** (только штамп), подзаголовок задаётся только типом.

Чего не хватает для мастера онбординга:
- справочники пустые: прайс (`services`), виды анализов (кнопка `seedDefaults` наполняет
  ГЕПАТОЛОГИЧЕСКИМ списком `kAnalysisTypes` + панели ОАК/печень), направления
  (`kStandardReferralKinds` с «Фиброскан»), МКБ (`seedProfile` гепатологический), категории расходов;
- владелец НЕ может наполнить их сам: запись в чужую клинику правила запрещают (`createSameClinic`) —
  наполнять должен админ «Ибн Сина» (кнопки есть по экранам, мастера/чек-листа нет);
- нет шага «сотрудники по ролям» (только один админ), «параметры документов», «касса» (создаётся
  сама при первой смене `{clinic}__main`), логотип/контакты/руководитель/e-mail;
- реквизиты клиники правит ТОЛЬКО владелец платформы (rules:3070) — админ клиники свои реквизиты и
  штамп поменять не может.
Предложение: мастер = (а) у владельца: шаги существующих диалогов подряд (название+профиль → реквизиты →
модули → оплата → режим регистратуры → первый админ) без новых правил; (б) у админа клиники при
первом входе — чек-лист «наполнить справочники» с существующими seed-кнопками + новыми наборами
под профиль (лаборатория «Ибн Сина» по 7 бланкам), касса, сотрудники.

## 6. Филиалы: что нужно и наименее рискованный путь

Сегодня: нет ни `branches`, ни `branch_id`; отчёт «По клиникам (филиалам)»
(`finance/reports/report_definitions.dart:3140`) разрезает по клиникам. `docs/ROADMAP_vs_DCLINICS.md:947`
уже фиксирует развилку «клиника = арендатор, а не филиал».

Два варианта:
- **A. Филиал = отдельная клиника + организация над ними** (`clinics.org_id`). Вся изоляция,
  счётчики, кассы, индексы, правила работают как есть, стоимость правил на денежных путях — ноль.
  Минус: картотека между филиалами НЕ общая (две карты, две нумерации MRN); сотруднику нескольких
  филиалов нужно несколько клиник → `staff.clinic_ids[]` + переключаемый `staff.clinic_id`
  (самоправка только внутри списка; `myClinic()` остаётся одним чтением).
- **B. Филиал внутри клиники** (`branches/{clinic}__{code}`, необязательный `branch_id` на приёмах,
  платежах, возвратах, счетах, кассах, сменах, заказах, анализах). Картотека общая на клинику,
  касса — на филиал (кассы уже поддерживают несколько `{clinic}__{code}`). Ограничение филиала в
  правилах для «привязанных» сотрудников: `s.get('branch_ids', []).size() == 0 || … hasAny([d.branch_id])` —
  несколько выражений на КАЖДОМ денежном пути при запасе 34 на оплате приёма → обязательный замер.
Рекомендация: для запуска «Ибн Сина» филиалы не нужны — запускать как отдельную клинику (и так
изолирована). Филиалы делать вариантом B поэтапно: (1) справочник + штамп `branch_id` + разрезы в
отчётах без правил (граница остаётся клиникой); (2) ограничение филиала в правилах с замером бюджета.
Отсутствие `branch_id` у старых документов показывать словами «филиал не указан (до введения
филиалов)», не приписывать к «основному». Новые индексы — под каждый запрос `branch_id + orderBy`
(сторож индексов поймает).

## 7. Резервные копии и восстановление

Нет ничего: ни экспорта, ни PITR, ни скрипта, ни шага в `tool/deploy.sh`. Проект на Spark.
- Управляемый экспорт (`gcloud firestore export`), плановые бэкапы и PITR (7 дней) требуют включённого
  биллинга → **BLOCKED** решением о Blaze. Это сильнейший довод за Blaze: при двух живых клиниках
  потеря базы — потеря обеих.
- Клиентская альтернатива (без Cloud Functions): `tool/backup_firestore.js` по образцу
  `migrate_finance_prod.js` — REST + токен gcloud владельца (IAM, правила не мешают), постраничное
  чтение всех коллекций в NDJSON + манифест (количество, sha256), шифрование архива (медданные!),
  хранение вне ПК. Запуск — шаг 0 в `deploy.sh` (перед каждой выкаткой) и ежедневно планировщиком.
  `tool/restore_firestore.js`: сухой прогон по умолчанию, восстановление по клинике, без перезаписи
  существующих документов без флага. Ограничение: полное чтение тратит суточную квоту чтений Spark
  (50k) — при росте базы бэкап начнёт отнимать квоту у клиник. Нужен подсчёт документов.
- В приложении: выгрузка своей клиники владельцем (xlsx/JSON) — как дополнительный, не основной путь.

## 8. Предел 1000 выражений — горячие места

По замеру (`docs/finance/PLAN.md:253`, тесты rules.test.js «Пределы правил»), запас в единицах «добивки»
на самом дорогом документе клиники: оплата приёма — платёж **34**, приём 118; возврат по счёту —
возврат 55, платёж 79, счёт 95; погашение счёта — платёж 60, счёт 89; ККМ — 108–114, номер чека 51/73.
Всё, что добавляется в `hasPerm/permAs/workingAs` (срок прав, отзыв сессий, филиал), ложится на
КАЖДЫЙ запрос. Дешёвые приёмы: ставить новые проверки во вторую ветку `||`, которая вычисляется
только при отказе первой (временные права: `permissions.hasAny([p]) || (temp_permissions.hasAny([p])
&& request.time < temp_until)` — у обычного сотрудника стоимость ноль); документ профиля передавать
аргументом; обязательный аудит через `existsAfter` на денежных путях — не делать (доступ к документу +
выражения на самом узком месте).

## 9. Технический долг, относящийся к новой работе

1. Права клиента ≠ права правил (§4) — блокирует RBAC-матрицу и собственные роли.
2. `ClinicScope` — глобальный статик (не Riverpod), переключение держится на списке провайдеров
   (сторож есть). Для «нескольких клиник у сотрудника» станет основной точкой отказа.
3. Четыре копии «сегодня» по поясу УСТРОЙСТВА: `visit_repository.dart:316`, `encounters_repository.dart:38`,
   `orders_repository.dart:44`, `cash_docs.dart:959 localTodayIso` — а смена считается по Бишкеку
   (`clinicToday`). Пояс/валюта зашиты: `kClinicUtcOffset` (clinic_types.dart:539), правила `+6h`
   (rules:1994), «сом» — 104 литерала. Настройки «валюта/часовой пояс клиники» = переписывание.
4. Дубли: `_secondaryApp` и `_mapAuthError` в `clinics_repository` и `staff_repository` (+ в auth);
   `createClinicAdmin` — копия `createStaff` без зеркала specialists.
5. Удаление вопреки «не удалять»: правила разрешают удалить `staff` (rules:2859), `analysis_types`
   (2928, клиент удаляет — repo:145), `fibroscan_refs` (3011, repo:110), `icd_codes`, `services`,
   `stock_movements/batches`, `product_categories`, `expense_categories`, `cabinets`, `suppliers`,
   `service_materials` (repo:179). Для конструктора бланков и версий референсов — заменить на
   архивацию/версии.
6. Аудит: best-effort (ошибка глотается, `audit_repository.dart:153`), отдельной записью после операции
   (не атомарно), «было» почти нигде не пишется (экран умеет показывать `from/before`), нет
   `session_id`/раздела, IP недоступен.
7. Мёртвое: `AuthUser.branchId`, `AuthUser.cabinet` (`auth_user.dart:16`) — никогда не заполняются;
   `lib/core/network/page.dart` не импортируется; комментарии про «backend» (`formatters.dart:5`,
   `flow_labels.dart:2`, `auth_user.dart:6`). Шапка правил (rules:14-15) всё ещё пишет
   «is_platform_admin / is_superuser».
8. Справочники-по-умолчанию гепатологические (`kAnalysisTypes`, `kStandardReferralKinds`, МКБ seed) —
   для «Ибн Сина» нужны наборы по профилю.
9. Настройки клиники лежат в документе `clinics/{id}`, который правила читают на каждом запросе и
   который пишет только владелец; логотип туда класть нельзя (растёт каждый снимок живой подписки).

## 10. Что переиспользовать безопасно

ClinicScope/правила изоляции; механизм модулей (новый ключ модуля по умолчанию выключен у старых
документов — способ выкатывать функции «Ибн Сина», не трогая «Цадмир»); `ClinicsRepository.create/
createClinicAdmin`; кассы/смены/замок; счётчики `{clinic}__…`; `PdfBrand`/`pdfBrandHeader`;
`askReason()`; `awaitServerAck()`; `friendlyError/reportError`; `logAudit`; сторожа; шаблон миграции
`tool/migrate_finance_prod.js`; seed-методы справочников.

## 11. Изменения модели данных (предложение)

- `clinic_settings/{clinicId}` (новая): реквизиты, logo_png, контакты, руководитель, параметры бланков,
  кассовые параметры, `platform_medical_read_until`; пишет супер этой клиники и владелец.
- `clinics/{id}`: `status` (`active|suspended|archived`) + `archived_at/archive_reason` (сейчас только `active`);
  при варианте A — `org_id`.
- `branches/{clinic}__{code}` (вариант B): clinic_id, name, address, phone, active, created_*.
- `branch_id?` на visits, payments, payment_refunds, invoices, cash_registers, cash_shifts, cash_*, orders,
  analyses, document_issues.
- `staff/{uid}`: `roles[]` (несколько; `permissions[]` — плоское объединение), `branch_ids[]`,
  `clinic_ids[]` (вариант A), `temp_permissions[]` + `temp_until`, `sessions_revoked_at`, `status`,
  `phone`, `last_seen_at`, `invited_at`.
- `roles/{clinic}__{key}` (собственные роли): name, permissions[], created_*; разворачиваются в
  `staff.permissions` при назначении — правила не меняются.
- `audit`: `session_id`, `section`, `before{}`; правило `created_at == request.time`.
- `notifications/{id}`: clinic_id, target_uid|target_role, kind, priority, read_by[], created_*.
- Правила: specialists update — проверка `resource.data.clinic_id`; `staff` delete → `if false`;
  справочники — архивация вместо удаления; медколлекции — грант клиники владельцу.
