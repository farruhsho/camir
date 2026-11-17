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
#   1. сборка — если она падает, ничего не выкатываем;
#   2. индексы → ЖДЁМ, пока ВСЕ станут READY;
#   3. правила Firestore (и Storage, если он инициализирован) — до
#      приложения: новый клиент может читать коллекцию, на которую в старых
#      правилах доступа нет;
#   4. приложение — последним, когда всё, что ему нужно, уже на месте:
#      Firebase Hosting И Netlify. С реальными данными клиника работает по
#      ссылке Netlify (та же база cadmir-erp), и обновлять только одну из
#      ссылок нельзя: на другой осталась бы старая версия поверх новых правил.
#
# Запуск из корня репозитория:   bash tool/deploy.sh
set -euo pipefail

PROJECT="${PROJECT:-cadmir-erp}"
# Сайт Netlify, по которому работает клиника (cozy-squirrel-3e5059).
NETLIFY_SITE="${NETLIFY_SITE:-5aadf550-a23e-44df-be40-9c1cfe2e2343}"
WAIT_SECONDS="${WAIT_SECONDS:-900}"

step() { printf '\n== %s ==\n' "$1"; }

step "1/6 Проверки и сборка"
flutter analyze
flutter test --concurrency=1
flutter build web --release

step "2/6 Индексы"
firebase deploy --only firestore:indexes --project "$PROJECT" --non-interactive

step "3/6 Ждём построения индексов (до ${WAIT_SECONDS} с)"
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
    echo "Приложение НЕ выкатываю — иначе экраны упадут с failed-precondition."
    exit 1
  fi
  echo "  строится: $building из $total — жду 20 с"
  sleep 20
done

step "4/6 Правила"
firebase deploy --only firestore:rules --project "$PROJECT" --non-interactive
# Storage может быть не инициализирован на проекте (это делается один раз в
# консоли с выбором региона). Тогда правила Storage не выкатываются, и об
# этом говорится громко: вложения к картам пациентов без них не работают.
if ! firebase deploy --only storage --project "$PROJECT" --non-interactive; then
  echo "ВНИМАНИЕ: правила Storage не выкачены — Firebase Storage на проекте"
  echo "не инициализирован. Вложения к картам пациентов не работают."
fi

step "5/6 Приложение: Firebase Hosting"
firebase deploy --only hosting --project "$PROJECT" --non-interactive

step "6/6 Приложение: Netlify"
# Вход в Netlify — один раз на компьютере: `netlify login` (владелец
# подтверждает в браузере). Без него сайт клиники остался бы на старой
# версии — об этом говорится громко, и скрипт завершается с ошибкой.
# Вход проверяется запросом к API, а не `netlify status`: тот завершается с
# ошибкой в любой папке, не привязанной к сайту (а эта не привязана — сайт
# задан явно через --site), и принимал вошедшего владельца за невошедшего.
if command -v netlify >/dev/null 2>&1 && netlify api getCurrentUser >/dev/null 2>&1; then
  netlify deploy --prod --dir build/web --site "$NETLIFY_SITE"     --message "$(git log --oneline -1 2>/dev/null || echo deploy)"
else
  echo "ВНИМАНИЕ: Netlify НЕ обновлён — нет netlify CLI или не выполнен вход"
  echo "(netlify login). Клиника работает по ссылке Netlify и видит СТАРУЮ"
  echo "версию. Войдите и запустите: netlify deploy --prod --dir build/web --site $NETLIFY_SITE"
  exit 2
fi

echo
echo "Готово: https://${PROJECT}.web.app и Netlify (сайт $NETLIFY_SITE)"
