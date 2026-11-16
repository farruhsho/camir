# Проверки перед фиксацией

Порядок важен: анализатор ловит то, что сломает тесты, а тесты — то, что сломает
сборку. Прогонять в обратном порядке значит ждать минуты вместо секунд.

```bash
dart format lib test
flutter analyze                      # должно быть «No issues found!»
flutter test                         # все тесты Dart
flutter build web --release          # релизная сборка
```

Правила менялись → **обязателен** прогон эмулятора (см. ниже). Менялись поля
freezed-модели → кодогенерация (см. ниже).

Числа для сообщения коммита («450 тестов, 187 правил») бери из вывода команд, а
не из памяти: после каждой правки они другие.

## Тесты правил на эмуляторе

Эмулятору Firestore нужна Java, и в PATH её по умолчанию нет. Без этого
`npm test` падает непрозрачно.

```bash
export PATH="/c/Program Files/Java/jdk-17/bin:$PATH"
cd test/rules && npm test
```

Запускается `firebase emulators:exec --only firestore` и внутри —
`node --test rules.test.js`. Полезное:

```bash
npm test 2>&1 | grep -E "tests |pass |fail |✖"      # только итог
npm test 2>&1 | tail -40                             # с подробностями падений
```

`firestore-debug.log` в `test/rules/` пишется эмулятором; смотреть туда стоит,
когда правило отказывает, а причина непонятна.

Локальная разработка приложения идёт против `firestore.rules.dev` (открытые
правила). **Прод деплоится строго с `firestore.rules`** — см. `firebase.json`.
Не путай: тесты гоняют продовый файл.

## Кодогенерация (freezed / json_serializable)

```bash
dart run build_runner build --delete-conflicting-outputs
```

Работает. В `pubspec.yaml` есть временный обход: `path_provider_foundation`
тянул `objective_c` с нативным build hook, которого не поддерживает
`dart compile`, и бутстрап build_runner падал с
«'dart compile' does not support build hooks». Если снова увидишь эту ошибку —
читай комментарий в `pubspec.yaml`, а не выпиливай зависимости наугад.

Ключи JSON у freezed-моделей — `snake_case`, но **не автоматически**: смотри
сгенерированный `*.g.dart`, чтобы узнать точные ключи, прежде чем писать
фикстуру теста. Например `FibroscanRecord` ждёт `full_name` и `birth_year`, а не
`fullName`.

Большинство моделей проекта написаны **руками** (`Patient`, `Visit`, `Payment`,
`AnalysisRecord`) — это осознанный курс: меньше зависимости от кодогенерации.
Новую модель пиши руками, если нет причины иначе.

## Оболочка: что здесь не работает

Основная оболочка — PowerShell, доступен и Bash (Git Bash).

**Длинный heredoc в Bash рвётся** на кавычках и обратных кавычках — проверено
не раз. Для многострочной правки файла надёжнее:

* `Write` для нового файла целиком;
* короткий Python-скрипт с явными `assert s.count(old) == 1` перед каждой
  заменой: ассерт ловит и «не нашлось», и «нашлось дважды», а `sed` молча
  заменит не то.

В PowerShell 5.1 нет `&&`, `||`, тернарника и `??`; `Set-Content` по умолчанию
пишет в ANSI — для файлов, которые читают другие инструменты, нужен
`-Encoding utf8`.

## Git в этом репозитории

Работа идёт в worktree:
`C:\project\cadmir\.claude\worktrees\system-architecture-orchestrator-cef64d`.
Все команды — оттуда, в корень исходного репозитория переходить не нужно.

Стек stash общий со всеми worktree, и другие сессии могут его трогать. Не
используй голые `git stash` / `git stash pop`; отложить работу надёжнее
временным коммитом.

Предупреждения `LF will be replaced by CRLF` при `git add` — норма для этого
репозитория, не признак проблемы.

Сообщение коммита: что было сломано → что увидел бы человек → что сделано.
Образцы — `git log`. Заканчивается строкой
`Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>`.

## Деплой

`firebase.json` настроен: `hosting.public = build/web`, `rewrites` на
`/index.html` (без этого F5 на внутреннем экране вроде `/payments` даёт 404 от
хостинга — go_router живёт на клиенте), `no-cache` на `index.html` и
`flutter_service_worker.js`, годовой immutable-кэш на хешированные ассеты.
Проект по умолчанию — в `.firebaserc`.

```bash
flutter build web --release
firebase deploy --only hosting
firebase deploy --only firestore:rules,storage:rules
```

Правила деплоятся из `firestore.rules` (не из `.dev`).

## Что пока не настроено

* Выход в прод требует `flutterfire configure` от владельца проекта.
* Бутстрап первого супер-админа — руками через консоль Firebase (README).

## Параллельные агенты и один worktree

Несколько агентов, одновременно вызывающих `flutter` в одном worktree,
перезаписывают `.dart_tool/hooks_runner` и ломают инкрементальную сборку: тесты
начинают падать с «Method not found» в сторонних пакетах, хотя код и
`pubspec.lock` не менялись. Это артефакт гонки, а не дефект кода.

Лечение — `flutter clean && flutter pub get`, но лучше не доводить: агентам
аудита давай только чтение (`cat`, `grep`, `sed`), а `flutter` вызывай сам,
когда они закончили.
