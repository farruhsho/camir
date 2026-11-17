import 'dart:async';

/// Проверка «можно ли уйти»: `true` — уходить можно (правки сохранены или
/// сознательно брошены), `false` — человек решил остаться.
typedef LeaveCheck = FutureOr<bool> Function();

/// Экраны с несохранённым вводом, которые нельзя закрыть молча.
///
/// ЗАЧЕМ. Приём врача открывается поверх раздела (Navigator.push), и его
/// PopScope ловит только «назад» в шапке и системный «назад». Переход в другой
/// раздел через боковое или нижнее меню и кнопка «назад» браузера меняют
/// страницу маршрутизатора, и экран просто исчезал вместе с набранными
/// жалобами и осмотром. Маршрутизатор перед любым уходом со страницы
/// спрашивает здесь (GoRoute.onExit в lib/app/router.dart).
///
/// Хранилище — статическое, а не провайдер: оно не держит данных клиники,
/// только ссылки на проверки живых экранов, и каждый экран снимает свою в
/// dispose.
abstract final class LeaveGuards {
  static final List<LeaveCheck> _checks = <LeaveCheck>[];

  /// Регистрирует проверку экрана. Снимать — [remove] в dispose.
  static void add(LeaveCheck check) => _checks.add(check);

  static void remove(LeaveCheck check) => _checks.remove(check);

  /// Есть ли зарегистрированные проверки — для тестов и отладки.
  static bool get isEmpty => _checks.isEmpty;

  /// Спрашивает все экраны, начиная с верхнего. Первый «остаться» отменяет
  /// уход.
  ///
  /// Без проверок отвечает синхронно: переход между разделами не должен
  /// ждать даже микрозадачу, когда спрашивать некого.
  static FutureOr<bool> confirmLeave() {
    if (_checks.isEmpty) return true;
    return _askFrom(List<LeaveCheck>.of(_checks.reversed));
  }

  static Future<bool> _askFrom(List<LeaveCheck> checks) async {
    for (final check in checks) {
      if (!await check()) return false;
    }
    return true;
  }
}
