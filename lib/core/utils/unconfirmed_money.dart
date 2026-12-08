/// Реестр денежных записей, которые сервер не подтвердил (фаза 5г,
/// docs/ibn_sina/PHASE5_TZ.md 5.12, ревью ТЗ В6).
///
/// ЗАЧЕМ. Сеанс может закончиться посреди очереди: блокировка, «Завершить
/// все сеансы», срок сеанса клиники. Денежная запись, по которой кассир уже
/// прочёл «Сервер не подтвердил … не проводите повторно», при выходе либо
/// ещё ждёт отправки, либо уже отвергнута правилами — и экран выхода обязан
/// назвать её суммой и пациентом, а не общей фразой. Раньше этого не знал
/// никто: обработчик отказа писал только журналы.
///
/// Как попадает запись: `awaitWriteConfirmed` при таймауте подтверждения
/// регистрирует её здесь, если обработчик отказа — денежный (его метит
/// [tagMoneyHandler], это делает `rejectedMoneyWrite`). Подтвердил сервер
/// позже — запись уходит из реестра; отверг — помечается «отвергнута».
///
/// Только в памяти этой вкладки: перезагрузка теряет и Future записи, и
/// реестр. На этот случай экран входа говорит общей фразой «могли остаться»
/// (заметка 5а) — список здесь только то, что вкладка знает наверняка.
library;

import 'dart:async';

/// Состояние неподтверждённой записи.
enum UnconfirmedMoneyState {
  /// В очереди: сервер не ответил.
  pending,

  /// Сервер отверг запись (правила): документа нет.
  rejected,
}

class UnconfirmedMoneyWrite {
  UnconfirmedMoneyWrite(
    this.label, {
    this.state = UnconfirmedMoneyState.pending,
  });

  /// «Платёж · Иванов И. · 1 500 сом» — что и на сколько.
  final String label;

  UnconfirmedMoneyState state;
}

class UnconfirmedMoneyWrites {
  UnconfirmedMoneyWrites._();

  static final List<UnconfirmedMoneyWrite> _entries = <UnconfirmedMoneyWrite>[];

  /// Записи в порядке появления (копия).
  static List<UnconfirmedMoneyWrite> get entries =>
      List<UnconfirmedMoneyWrite>.unmodifiable(_entries);

  /// Запись [write] с подписью [label] не подтверждена вовремя: ждём ответа
  /// сервера в фоне. Подтвердил — запись уходит из реестра; отверг —
  /// «отвергнута».
  static UnconfirmedMoneyWrite track(Future<void> write, String label) {
    final e = UnconfirmedMoneyWrite(label);
    _entries.add(e);
    unawaited(
      write.then<void>(
        (_) => _entries.remove(e),
        onError: (Object _) => e.state = UnconfirmedMoneyState.rejected,
      ),
    );
    return e;
  }

  /// После нового входа: отвергнутые уже показаны экраном выхода и больше
  /// не нужны; ждущие отправки остаются до ответа сервера.
  static void clearResolved() =>
      _entries.removeWhere((e) => e.state == UnconfirmedMoneyState.rejected);

  /// Только для тестов.
  static void clearAll() => _entries.clear();
}

final Expando<String> _moneyLabels = Expando<String>('money-label');

/// Помечает обработчик отказа [handler] как денежный с подписью [label]:
/// по метке `awaitWriteConfirmed` вносит неподтверждённую запись в реестр.
T tagMoneyHandler<T extends Function>(T handler, String label) {
  _moneyLabels[handler] = label;
  return handler;
}

/// Подпись денежного обработчика или `null` (не денежный).
String? moneyLabelOf(Function? handler) =>
    handler == null ? null : _moneyLabels[handler];

/// Строка экрана выхода (ТЗ 5.12) для записи [e].
String unconfirmedMoneyLine(UnconfirmedMoneyWrite e) => switch (e.state) {
  UnconfirmedMoneyState.rejected =>
    '${e.label} — НЕ записан: проведите заново после входа.',
  UnconfirmedMoneyState.pending =>
    '${e.label} — сервер не подтвердил: запись ждёт отправки и уйдёт, когда '
        'этот сотрудник снова войдёт в этом браузере при связи. НЕ проводите '
        'повторно — после входа проверьте, появилась ли она.',
};

/// Заголовок списка на экране выхода.
const String kUnconfirmedMoneyTitle =
    'Денежные записи этого сеанса, которые сервер не подтвердил:';
