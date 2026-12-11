#!/usr/bin/env bash
# Выкатка «Цадмир» в прод — в ПРАВИЛЬНОМ порядке.
#
# ЗАЧЕМ СКРИПТ. Индексы, правила и приложение выкатывались одной командой.
# Новый индекс строится несколько минут, и всё это время запрос, которому он
# нужен, падает с failed-precondition. Приложение уже новое, индекса ещё нет —
# и касса превращалась в экран «Операция невозможна в текущем состоянии
# данных» с кнопкой «Повторить», которая ничего не меняла. Так и случилось
# 17.11 сразу после выкатки.
#
# Порядок здесь:
#   0. предусловия — ДО сборки и любой выкатки: подтверждён шаг миграции
#      staff, есть и залогинены flutter, firebase, gcloud, netlify, клиника
#      закрыта. Чего-то нет — выход, ничего не выкачено. Раньше вход в
#      Netlify проверялся только после правил: на компьютере без входа
#      правила и Hosting уходили, сайт клиники оставался старым, и касса
#      вставала («недостаточно прав»), пока кто-то не войдёт в Netlify;
#   1. сборка — если она падает, ничего не выкатываем. Сборка получает
#      идентификатор BUILD_ID (--dart-define) и кладёт его рядом в
#      build/web/build_id.txt: открытая вкладка сверяет свой идентификатор с
#      опубликованным и при расхождении просит обновиться (lib/core/update);
#   2. резервная копия базы (tool/backup_firestore.js) — ПОСЛЕ сборки, ДО
#      индексов, правил и приложения: снимок как можно ближе к выкатке, и
#      ни одной выкатки без проверенной копии. Копия снимается и сразу
#      проверяется отдельно (--verify: расшифровка, SHA-256, числа
#      манифеста, проект, возраст). Не снялась или не проверилась —
#      остановка, прод не тронут. Раньше копию снимали руками «как перед
#      каждым подэтапом» (PHASE5*.md), и забыть о ней было можно;
#   3. индексы → ЖДЁМ, пока ВСЕ станут READY;
#   4. правила Firestore (и Storage, если он инициализирован) — до
#      приложения: новый клиент может читать коллекцию, на которую в старых
#      правилах доступа нет;
#   5. приложение — последним, когда всё, что ему нужно, уже на месте:
#      Netlify (по нему клиника работает с реальными данными, та же база
#      cadmir-erp) и Firebase Hosting. Обновлять только одну из ссылок
#      нельзя: на другой осталась бы старая версия поверх новых правил.
#      Сбой после правил ловит trap: печатает, что клиника стоит, и точные
#      команды восстановления;
#   6. в конце — что делать СЕЙЧАС ЖЕ: жёсткая перезагрузка ВСЕХ рабочих мест
#      и шаги миграции после выкатки.
#
# ПОЧЕМУ ЖЁСТКАЯ ПЕРЕЗАГРУЗКА. Flutter регистрирует service worker
# (flutter_service_worker.js), и тот отдаёт flutter_bootstrap.js и
# main.dart.js из своего кэша, не спрашивая сервер. Обычный F5 после выкатки
# открывает СТАРУЮ сборку; service worker при этом в фоне скачивает новую, и
# она приходит только со ВТОРОЙ перезагрузки. Ctrl+Shift+R обходит service
# worker. Старая версия под новыми правилами не проводит ни платежей, ни
# смен, а операции, которые она не успела отправить без связи, сервер
# отклонит, — поэтому выкатка идёт при закрытой клинике.
#
# МИГРАЦИЯ ДАННЫХ («Финансы», docs/finance/PLAN.md §9). Правила берут права
# из сохранённого staff.permissions, а не из роли. Выкатка правил без шага
# staff оставляла действующих сотрудников без новых кодов: директор терял
# выплаты процента, кассир — экран ККМ. Поэтому скрипт НЕ начинает, пока
# оператор не подтвердит, что шаг staff выполнен (MIGRATION_ACK), и в конце
# печатает шаги, которые нужно выполнить СРАЗУ ПОСЛЕ выкатки. Сам миграцию
# не запускает: она пишет в прод и требует проверки вывода человеком.
#
# Запуск из корня репозитория, когда клиника закрыта:
#   MIGRATION_ACK=finance-2026-12 bash tool/deploy.sh
# Без терминала (подтверждение «клиника закрыта» не спросить) — ещё
# CLINIC_CLOSED=yes.
#
# РЕЗЕРВНАЯ КОПИЯ (шаг 2) снимается сама: TOKEN владельца из gcloud, ключ
# BACKUP_KEY_FILE, папка BACKUP_DIR (по умолчанию — те, с которыми снимались
# копии перед выкатками 04.12–08.12). Копия уже снята руками — пропустить
# шаг можно ТОЛЬКО ссылкой на файл:
#   BACKUP_DONE=D:/cadmir-backups/cadmir-erp_<момент>.cadmir-backup
# Файл проверяется так же (открывается ключом, проект тот, снимок не старше
# BACKUP_MAX_AGE_HOURS часов, по умолчанию 6). Просто «копию сделал» без
# файла не принимается. В копии НЕТ учётных записей входа (Firebase
# Authentication), файлов Storage, правил и индексов — см.
# tool/backup_firestore.js.
set -Eeuo pipefail

PROJECT="${PROJECT:-cadmir-erp}"
# Сайт Netlify, по которому работает клиника (cozy-squirrel-3e5059).
NETLIFY_SITE="${NETLIFY_SITE:-5aadf550-a23e-44df-be40-9c1cfe2e2343}"
WAIT_SECONDS="${WAIT_SECONDS:-900}"
# Резервная копия перед выкаткой (шаг 2). Ключ и копии — вне репозитория и
# в разных местах (tool/backup_firestore.js откажется иначе).
BACKUP_DIR="${BACKUP_DIR:-D:/cadmir-backups}"
BACKUP_KEY_FILE="${BACKUP_KEY_FILE:-C:/Users/Farruh/cadmir-backup-key/backup.key}"
BACKUP_MAX_AGE_HOURS="${BACKUP_MAX_AGE_HOURS:-6}"
BACKUP_DONE="${BACKUP_DONE:-}"
# Проверенный файл копии этой выкатки — называется в итоге и при сбое.
BACKUP_FILE=""
# Миграция, которую должен подтвердить оператор перед выкаткой правил.
MIGRATION_ID="finance-2026-12"
BUILD_ID=""
# Где оборвалась выкатка, если оборвалась: от этого зависит, что сказать
# оператору (см. on_deploy_error).
DEPLOY_STAGE="checks"

step() { printf '\n== %s ==\n' "$1"; }

# Проверка файла копии без сети: открывается ключом (AES-GCM), SHA-256 и
# числа манифеста сходятся, копия проекта $PROJECT, снимок не старше
# BACKUP_MAX_AGE_HOURS. Код не 0 — файлу верить нельзя.
verify_backup() {
  PROJECT="$PROJECT" node tool/backup_firestore.js \
    --key-file="$BACKUP_KEY_FILE" --verify="$1" \
    --max-age-hours="$BACKUP_MAX_AGE_HOURS"
}

# Шаги после выкатки — до открытия клиники. До них: касса не заведена (её
# заведёт первая операция в кассе), «Финансы» у клиники выключены, у старых
# счетов нет paid_amount (полностью оплаченный старый счёт не закроется), а
# «ждёт оплаты» с проведённым платежом висят в дебиторке. Запускает человек:
# вывод проверки нужно прочитать.
after_deploy_migration() {
  cat <<EOF

== ДО ОТКРЫТИЯ КЛИНИКИ: миграция данных ПОСЛЕ выкатки ==
  1) Проверка (ничего не пишет):
       TOKEN="\$(gcloud auth print-access-token)" \\
         node tool/migrate_finance_prod.js --after-deploy \\
         --steps=registers,finance,invoices,refunds,visits
     Шаг refunds должен показать «совпадает» по всем платежам (или «Возвратов
     новой схемы нет»): до выкатки таких возвратов не было. Любое «будет
     дописано» или «НЕ записано» — остановиться и разобраться.
  2) Вывод верный — то же с --execute. Код выхода не 0 — что-то НЕ записано
     (список в «Итоге»); запустите шаг ещё раз.
     Старые счета «оплачен, но долг вернулся» переоткрываются только с
     --reopen-legacy-paid, приёмы «ждёт оплаты» с проведённым платежом
     привязываются только с --link-visits — по решению владельца.
EOF
}

# Версия сборки так, как её пишет название вкладки браузера: «версия от
# 03.12.2026 16:15» — время сборки по Бишкеку (UTC+6). Тот же расчёт —
# buildTimeText в lib/core/update/build_id.dart: BUILD_ID кончается временем
# UTC ГГГГММДДччммсс. Время не разобрать — «версия <BUILD_ID>», как и там.
build_version_label() {
  local ts="${BUILD_ID##*-}" epoch=""
  if [[ "$ts" =~ ^[0-9]{14}$ ]] &&
    epoch="$(date -u -d "${ts:0:4}-${ts:4:2}-${ts:6:2} ${ts:8:2}:${ts:10:2}:${ts:12:2}" +%s 2>/dev/null)"; then
    printf 'версия от %s' "$(date -u -d "@$((epoch + 6 * 3600))" '+%d.%m.%Y %H:%M')"
  else
    printf 'версия %s' "$BUILD_ID"
  fi
}

# Что сделать на рабочих местах сразу после выкатки приложения.
#
# Признак новой версии — название вкладки: оно видно КАЖДОЙ роли. Раньше
# признаком был пункт меню «ККМ» «у кассира и регистратуры», но у роли
# «Регистратор» права kkm.manage нет (role_catalog.dart): регистратор не
# увидел бы «ККМ» и в новой версии и решил бы, что перезагрузка не удалась;
# врачу и лаборанту проверить было нечем вовсе.
reload_workplaces() {
  cat <<EOF

== ДО ОТКРЫТИЯ КЛИНИКИ: новая версия на ВСЕХ рабочих местах ==
  На КАЖДОМ компьютере клиники, в КАЖДОЙ вкладке с программой (ссылка
  Netlify и https://${PROJECT}.web.app):
    1) Ctrl+Shift+R (на Mac — Cmd+Shift+R) — жёсткая перезагрузка;
    2) когда программа загрузится — ещё раз F5.
  Обычный F5 без Ctrl+Shift+R НЕ подходит: service worker отдаёт прежнюю
  сборку из своего кэша, и первый F5 открывает СТАРУЮ версию. Старая версия
  под новыми правилами не проводит ни платежей, ни открытия и закрытия
  смены — «недостаточно прав».
  Признак новой версии — у ЛЮБОЙ роли, и на экране входа тоже: наведите
  мышь на вкладку браузера, её название —
      «Цадмир · $(build_version_label)»
  Просто «Цадмир» или другое время — вкладка на старой сборке: повторите
  1) и 2).
  Только https://${PROJECT}.web.app: значки в меню и на кнопках пустые
  (пустое место или квадрат вместо значка) — браузер держит в кэше старый
  шрифт значков, и Ctrl+Shift+R его не обновляет. Очистите кэш браузера:
  Ctrl+Shift+Delete (на Mac — Cmd+Shift+Delete) → «Временной диапазон: Всё
  время» → отметить ТОЛЬКО «Изображения и другие файлы, сохранённые в кэше»
  → «Удалить данные», затем снова Ctrl+Shift+R. «Файлы cookie и другие
  данные сайтов» НЕ отмечать: это выход из программы и потеря операций,
  которые она ещё не отправила. Или работайте по ссылке Netlify — там старых
  значков в кэше нет.
  Компьютер, выключенный сейчас, — так же, при первом включении, ДО любой
  работы в кассе.
  Дальше новые версии программа замечает сама: вверху появляется полоса
  «Вышла новая версия» с кнопкой «Обновить» (она обновляет и шрифты значков).
EOF
}

# Сбой команды после начала выкатки. Без этого `set -e` обрывал скрипт молча:
# правила уже новые, обе ссылки на старом клиенте, а команд восстановления и
# миграции после выкатки оператор не видел.
on_deploy_error() {
  local code=$?
  trap - ERR
  echo
  case "$DEPLOY_STAGE" in
    checks|build)
      echo "ОСТАНОВКА (код $code): выкатка не начиналась — прод не тронут."
      ;;
    backup)
      cat <<EOF
ОСТАНОВКА на резервной копии (код $code): копия не снята или не прошла
проверку. Индексы, правила и приложение НЕ выкатывались — прод не тронут.
Без проверенной копии не выкатываем. Причина — в выводе выше (квота чтений,
токен gcloud, ключ $BACKUP_KEY_FILE, папка $BACKUP_DIR). Устраните её и
запустите скрипт заново — или снимите копию руками и укажите файл:
  BACKUP_DONE=<файл .cadmir-backup> MIGRATION_ACK=$MIGRATION_ID bash tool/deploy.sh
EOF
      ;;
    indexes)
      echo "ОСТАНОВКА на индексах (код $code): правила и приложение НЕ выкатывались,"
      echo "клиника работает как раньше. Уже созданные индексы старому клиенту не"
      echo "мешают. Устраните причину и запустите скрипт заново."
      ;;
    rules)
      cat <<EOF
!! ВЫКАТКА ОБОРВАЛАСЬ НА ПРАВИЛАХ (код $code).
   Правила Firestore могли уже обновиться. Проверьте: консоль Firebase →
   Firestore → Правила (время последней публикации).
   - Правила НЕ обновились — прод не тронут; устраните причину и запустите
     скрипт заново.
   - Правила обновились — клиника на СТАРОМ клиенте, касса не работает.
     Выкатите приложение (сборка build/web готова, BUILD_ID=$BUILD_ID):
       netlify deploy --prod --dir build/web --site $NETLIFY_SITE
       firebase deploy --only hosting --project $PROJECT --non-interactive
     и выполните шаги ниже.
   Копия базы до выкатки: ${BACKUP_FILE:-(нет)}.
EOF
      reload_workplaces
      after_deploy_migration
      ;;
    app)
      cat <<EOF
!! ВЫКАТКА ОБОРВАЛАСЬ ПОСЛЕ ПРАВИЛ (код $code).
   Правила уже НОВЫЕ, клиника на СТАРОМ клиенте — касса не работает:
   платежи, открытие и закрытие смены получают «недостаточно прав».
   Клинику НЕ открывать, пока не выполнено всё ниже.
   1) Выкатите приложение (сборка build/web готова, BUILD_ID=$BUILD_ID) —
      обе команды, даже если одна из них уже прошла:
        netlify deploy --prod --dir build/web --site $NETLIFY_SITE
        firebase deploy --only hosting --project $PROJECT --non-interactive
   2) Не получается выкатить приложение — верните прежние правила: консоль
      Firebase → Firestore → Правила → история → предыдущая версия →
      «Опубликовать». Тогда старый клиент снова работает; миграцию после
      выкатки НЕ запускать, выкатку повторить позже целиком.
   Копия базы до выкатки: ${BACKUP_FILE:-(нет)} — данные выкатка не меняет,
   копия нужна, только если что-то пошло не так с самими документами.
EOF
      reload_workplaces
      after_deploy_migration
      ;;
  esac
  exit "$code"
}
trap on_deploy_error ERR

step "0/8 Предусловия — до сборки и любой выкатки"
cat <<EOF
ВЫКАТЫВАТЬ ТОЛЬКО КОГДА КЛИНИКА ЗАКРЫТА. После выкатки правил старая версия
программы не проводит ни платежей, ни смен, а операции, которые она не успела
отправить без связи, сервер ОТКЛОНИТ — деньги останутся без записи.
Перед запуском на КАЖДОМ рабочем месте:
  - кассовая смена закрыта штатно, с пересчётом; касса не работает;
  - есть интернет, и программа после последней операции открыта хотя бы
    минуту — всё, что она держала без связи, ушло на сервер;
  - если за день появлялось «Сервер не подтвердил … похоже, пропала связь» —
    эта запись уже видна в списке (платежи, расходы, журнал). Не видна — НЕ
    выкатывать, пока это место не выйдет в сеть с открытой программой.
EOF

if [ "${MIGRATION_ACK:-}" != "$MIGRATION_ID" ]; then
  cat <<EOF

ОСТАНОВКА: перед выкаткой правил нужен шаг миграции staff (новые права
сотрудникам по ролям; директору — по решению D-1 ещё приём оплаты, возвраты
и скидки). Без него после выкатки директор теряет выплаты процента, кассир —
экран ККМ: правила читают сохранённые права, а не роль.

  1) Проверка (ничего не пишет), из корня репозитория:
       TOKEN="\$(gcloud auth print-access-token)" \\
         node tool/migrate_finance_prod.js --steps=staff
  2) Вывод верный — запись:
       TOKEN="\$(gcloud auth print-access-token)" \\
         node tool/migrate_finance_prod.js --steps=staff --execute
  3) Выкатка (клиника закрыта):
       MIGRATION_ACK=$MIGRATION_ID bash tool/deploy.sh

Шаг staff уже выполнен раньше (повторный запуск ничего не меняет) —
сразу пункт 3.
EOF
  exit 3
fi
echo
echo "Шаг staff подтверждён (MIGRATION_ACK=$MIGRATION_ID)."

# Все инструменты и входы — СЕЙЧАС, а не на том шаге, где они понадобятся:
# сбой входа после правил оставлял клинику на старом клиенте.
missing=()
for tool in flutter firebase gcloud netlify git node; do
  command -v "$tool" >/dev/null 2>&1 || missing+=("нет программы «$tool» в PATH")
done
if command -v firebase >/dev/null 2>&1 &&
  ! firebase firestore:indexes --project "$PROJECT" --non-interactive >/dev/null 2>&1; then
  missing+=("firebase: нет входа или доступа к проекту $PROJECT — firebase login")
fi
if command -v gcloud >/dev/null 2>&1 &&
  ! gcloud firestore indexes composite list --project "$PROJECT" \
    --format='value(state)' >/dev/null 2>&1; then
  missing+=("gcloud: нет входа или доступа к проекту $PROJECT — gcloud auth login (нужен и для ожидания индексов)")
fi
# Вход в Netlify проверяется запросом к API, а не `netlify status`: тот
# завершается с ошибкой в любой папке, не привязанной к сайту (а эта не
# привязана — сайт задан явно через --site), и принимал вошедшего владельца
# за невошедшего. Второй запрос — что этой учётной записи доступен сам сайт.
if command -v netlify >/dev/null 2>&1; then
  if ! netlify api getCurrentUser >/dev/null 2>&1; then
    missing+=("netlify: не выполнен вход — netlify login (владелец подтверждает в браузере)")
  elif ! netlify api getSite --data "{\"site_id\":\"$NETLIFY_SITE\"}" >/dev/null 2>&1; then
    missing+=("netlify: учётной записи недоступен сайт $NETLIFY_SITE")
  fi
fi
# Резервная копия (шаг 2): ключ и папка — сейчас, а не после долгой сборки.
if [ ! -f "$BACKUP_KEY_FILE" ]; then
  missing+=("резервная копия: нет ключа $BACKUP_KEY_FILE — укажите BACKUP_KEY_FILE")
fi
if [ -n "$BACKUP_DONE" ]; then
  if [ ! -f "$BACKUP_DONE" ]; then
    missing+=("резервная копия: BACKUP_DONE=$BACKUP_DONE — такого файла нет")
  fi
elif [ ! -d "$BACKUP_DIR" ]; then
  missing+=("резервная копия: нет папки $BACKUP_DIR — подключите диск или укажите BACKUP_DIR")
fi
if [ "${#missing[@]}" -gt 0 ]; then
  echo
  echo "ОСТАНОВКА: ничего не собрано и не выкачено. Не хватает:"
  printf '  - %s\n' "${missing[@]}"
  exit 4
fi
echo "Инструменты и входы на месте: flutter, firebase, gcloud, netlify (сайт $NETLIFY_SITE), node."
# Копия, снятая руками, проверяется до сборки: старую или чужую копию
# оператор узнаёт сразу, а не через полчаса сборки и тестов.
if [ -n "$BACKUP_DONE" ]; then
  if ! verify_backup "$BACKUP_DONE"; then
    echo
    echo "ОСТАНОВКА: BACKUP_DONE=$BACKUP_DONE не прошёл проверку (вывод выше)."
    echo "Ничего не собрано и не выкачено. Снимите свежую копию или уберите"
    echo "BACKUP_DONE — тогда скрипт снимет копию сам."
    exit 6
  fi
fi

if [ "${CLINIC_CLOSED:-}" = "yes" ]; then
  echo "Клиника закрыта — подтверждено (CLINIC_CLOSED=yes)."
elif [ -t 0 ]; then
  printf '\nКлиника закрыта и всё перечисленное выше выполнено? Введите «да»: '
  read -r answer || answer=""
  case "$answer" in
    да|Да|ДА|yes) ;;
    *)
      echo "ОСТАНОВКА: не подтверждено — ничего не выкачено."
      exit 5
      ;;
  esac
else
  echo "ОСТАНОВКА: нет терминала, чтобы подтвердить, что клиника закрыта."
  echo "Запустите в терминале или задайте CLINIC_CLOSED=yes."
  exit 5
fi

DEPLOY_STAGE="build"
step "1/8 Проверки и сборка"
# Идентификатор сборки: коммит (+ -dirty, если в папке есть незакоммиченное)
# и время. Вшивается в приложение и лежит рядом файлом — открытая вкладка
# сверяет одно с другим (lib/core/update/build_id.dart; там же допустимые
# символы — их здесь и держим).
commit="$(git rev-parse --short=10 HEAD 2>/dev/null || echo nogit)"
dirty=""
if [ "$commit" != "nogit" ] && [ -n "$(git status --porcelain 2>/dev/null)" ]; then
  dirty="-dirty"
fi
BUILD_ID="${commit}${dirty}-$(date -u +%Y%m%d%H%M%S)"
echo "BUILD_ID=$BUILD_ID"
# Пакеты строго по pubspec.lock из git: прод собирается на тех же версиях,
# на которых прошли проверки. Расхождение lock и pubspec.yaml — остановка.
flutter pub get --enforce-lockfile
flutter analyze
# Переменные копии — не в тесты: test/deploy_backup_step_test.dart запускает
# этот же скрипт, и BACKUP_DONE оператора (рекомендованный путь после сбоя
# копии) пропускал там проверку папки — тест падал, выкатка вставала.
env -u BACKUP_DONE -u BACKUP_DIR -u BACKUP_KEY_FILE -u BACKUP_MAX_AGE_HOURS   flutter test --concurrency=1
flutter build web --release --dart-define=BUILD_ID="$BUILD_ID"
# Файл версии пишется ПОСЛЕ сборки: так его нет в списке service worker'а
# Flutter (RESOURCES), и тот не отдаёт его из своего кэша — вкладка всегда
# видит опубликованный, а не тот, с которым сама загрузилась.
printf '%s\n' "$BUILD_ID" > build/web/build_id.txt
# Netlify: файл версии не кэшируется ни браузером, ни CDN. Остальное Netlify
# по умолчанию отдаёт с max-age=0, must-revalidate. Firebase Hosting —
# заголовки в firebase.json.
# Начало файла — web/_headers (установщик «Цадмир на рабочем столе» отдаётся
# файлом, без кэша). Только правило версии, как было до установщика, молча
# затёрло бы правила из web/_headers, которые сборка уже скопировала сюда.
{
  cat web/_headers
  echo
  cat <<'EOF'
/build_id.txt
  Cache-Control: no-cache, no-store, must-revalidate
EOF
} > build/web/_headers
# Установщик «Цадмир на рабочем столе» — только с CRLF. cmd.exe читает .cmd с
# одними LF неверно: длинная строка загрузчика рвётся, куски base64
# выполняются как команды, и ярлык не появляется (проверено 03.12.2026). В
# рабочей копии с core.autocrlf=true файл и так CRLF, но выкатка из копии без
# него (или с Linux) раздала бы клинике сломанный установщик.
installer=build/web/desktop/cadmir-install.cmd
if [ ! -f "$installer" ]; then
  echo "ОСТАНОВКА: в сборке нет $installer — установщик «Цадмир на рабочем"
  echo "столе» не попал бы на сайт. Ничего не выкачено."
  exit 1
fi
awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }' "$installer" > "$installer.crlf"
mv "$installer.crlf" "$installer"
if ! grep -q -- "$BUILD_ID" build/web/main.dart.js; then
  echo "ОСТАНОВКА: в собранном main.dart.js нет BUILD_ID=$BUILD_ID — открытые"
  echo "вкладки не узнают о новой версии. Ничего не выкачено."
  exit 1
fi

DEPLOY_STAGE="backup"
step "2/8 Резервная копия базы — до индексов, правил и приложения"
if [ -n "$BACKUP_DONE" ]; then
  # Проверен на шаге 0; ещё раз — сборка шла долго, снимок мог устареть.
  echo "Копия снята заранее (BACKUP_DONE) — проверяю ещё раз."
  verify_backup "$BACKUP_DONE"
  BACKUP_FILE="$BACKUP_DONE"
else
  # Токен — только в окружение процесса копии: не печатается и не пишется.
  # Скрипт копии сам считает документы и откажется, если копия съест
  # больше --max-reads из суточной квоты Spark (общей с клиниками).
  backup_log="$(mktemp)"
  token="$(gcloud auth print-access-token)"
  TOKEN="$token" PROJECT="$PROJECT" node tool/backup_firestore.js \
    --key-file="$BACKUP_KEY_FILE" --out="$BACKUP_DIR" --execute | tee "$backup_log"
  token=""
  BACKUP_FILE="$(sed -n 's/^Записано: //p' "$backup_log" | tail -n 1 | tr -d '\r')"
  rm -f "$backup_log"
  if [ -z "$BACKUP_FILE" ]; then
    echo "ОСТАНОВКА: скрипт копии не назвал записанный файл — копии нет."
    false
  fi
  # Отдельная проверка тем же ключом, вне процесса, который файл писал.
  verify_backup "$BACKUP_FILE"
fi
echo "Копия перед выкаткой: $BACKUP_FILE"

DEPLOY_STAGE="indexes"
step "3/8 Индексы"
# Правила — копией без строк-комментариев (tool/rules_for_deploy.mjs):
# firestore.rules с пояснениями больше предела Firebase 262 144 байт, а
# сервер проверяет и компилирует правила уже на шаге индексов. Поэтому и
# индексы, и правила выкатываются с firebase.deploy.json, который указывает
# на build/deploy/firestore.rules. Hosting — с обычным firebase.json.
node tool/rules_for_deploy.mjs
firebase deploy --only firestore:indexes --config firebase.deploy.json   --project "$PROJECT" --non-interactive

step "4/8 Ждём построения индексов (до ${WAIT_SECONDS} с)"
deadline=$(( $(date +%s) + WAIT_SECONDS ))
while :; do
  states=$(gcloud firestore indexes composite list \
    --project "$PROJECT" --format='value(state)' 2>/dev/null || true)
  building=$(printf '%s\n' "$states" | grep -c -v '^READY$' || true)
  total=$(printf '%s\n' "$states" | grep -c . || true)
  if [ "$total" -gt 0 ] && [ "$building" -eq 0 ]; then
    echo "Все индексы готовы: $total"
    break
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "ОСТАНОВКА: индексы не построились за ${WAIT_SECONDS} с (не готово: $building из $total)."
    echo "Правила и приложение НЕ выкатываю — иначе экраны упадут с failed-precondition."
    exit 1
  fi
  echo "  строится: $building из $total — жду 20 с"
  sleep 20
done

DEPLOY_STAGE="rules"
step "5/8 Правила"
firebase deploy --only firestore:rules --config firebase.deploy.json   --project "$PROJECT" --non-interactive
DEPLOY_STAGE="app"
# Storage может быть не инициализирован на проекте (это делается один раз в
# консоли с выбором региона). Тогда правила Storage не выкатываются, и об
# этом говорится громко: вложения к картам пациентов без них не работают.
if ! firebase deploy --only storage --project "$PROJECT" --non-interactive; then
  echo "ВНИМАНИЕ: правила Storage не выкачены — Firebase Storage на проекте"
  echo "не инициализирован. Вложения к картам пациентов не работают."
fi

# Сначала Netlify: по нему клиника работает, и окно «новые правила, старый
# клиент» для неё должно быть как можно короче.
step "6/8 Приложение: Netlify (сайт клиники)"
netlify deploy --prod --dir build/web --site "$NETLIFY_SITE" \
  --message "$(git log --oneline -1 2>/dev/null || echo deploy) · $BUILD_ID"

step "7/8 Приложение: Firebase Hosting"
firebase deploy --only hosting --project "$PROJECT" --non-interactive

trap - ERR
step "8/8 Готово"
echo "Выкачено: Netlify (сайт $NETLIFY_SITE) и https://${PROJECT}.web.app — сборка $BUILD_ID"
echo "Копия базы до выкатки: $BACKUP_FILE (ключ — отдельно от неё; унесите копию с ПК)."
reload_workplaces
after_deploy_migration
