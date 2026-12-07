import 'dart:async';

import 'package:flutter/material.dart';

/// Текст окна, пока «Выйти» ждёт очередь записей.
///
/// «Не закрывайте вкладку» — ревью 07.12.2026: закрытая в эти секунды
/// вкладка обрывает ожидание, и записи остаются «неизвестно» до следующего
/// входа этого сотрудника. Вход Firebase в этом случае закрывает другая
/// открытая вкладка приложения в этом браузере через 8–10 с
/// (`AuthController._finishAbandonedExit`), а если её нет — следующий
/// старт приложения (`AuthController._finishInterruptedExit`).
const String kLogoutProgressText =
    'Выходим: отправляем на сервер записи, которые ещё не ушли… '
    'Не закрывайте вкладку, пока это окно не исчезнет.';

/// Выполняет [logout], показывая на это время неотменяемое окно
/// [kLogoutProgressText].
///
/// ЗАЧЕМ (решение владельца 07.12.2026). «Выйти» теперь до 5 секунд ждёт,
/// пока очередь записей Firestore уйдёт на сервер (`AuthController.logout`),
/// и всё это время экран открыт. Без окна нажатие «ничего не делало»
/// несколько секунд: человек нажимал снова, закрывал вкладку или продолжал
/// работать — а запись, сделанная в эти секунды, уже могла не попасть в
/// проверку очереди. Окно говорит, что идёт выход, и закрывает экран от
/// новых действий до его конца.
///
/// Окно снимается по ссылке на его маршрут, а не `Navigator.pop`: выход
/// уводит на `/login`, и маршрутизатор к этому моменту уже мог убрать окно
/// вместе со страницей под ним — `pop` закрыл бы тогда чужой маршрут.
Future<void> runLogoutWithProgress(
  BuildContext context,
  Future<void> Function() logout,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const PopScope(canPop: false, child: _LogoutProgress()),
  );
  unawaited(navigator.push(route));
  try {
    await logout();
  } finally {
    if (route.isActive) navigator.removeRoute(route);
  }
}

class _LogoutProgress extends StatelessWidget {
  const _LogoutProgress();

  @override
  Widget build(BuildContext context) {
    return const AlertDialog(
      key: Key('logout-progress'),
      content: Row(
        children: [
          SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
          SizedBox(width: 16),
          Expanded(child: Text(kLogoutProgressText)),
        ],
      ),
    );
  }
}
