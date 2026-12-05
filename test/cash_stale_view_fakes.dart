// cloud_firestore помечает ссылки и снимки `@sealed` (meta): приложению их
// реализовывать незачем. Подделке — нужно: иначе поведение SDK, ради
// которого она написана, в Dart-тесте не воспроизвести (так же устроен и
// пакет fake_cloud_firestore). Только этот файл и только в тестах.
// ignore_for_file: subtype_of_sealed_class

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

/// Firestore в памяти, повторяющий ОДНУ особенность настоящего SDK на web
/// (Firebase JS SDK 12.17.0, его грузит firebase_core_web 3.10.0), из-за
/// которой 05.12.2026 у «Ибн Сина» не открылась первая смена.
///
/// Как устроено в JS SDK (сверено по исходнику):
///  * `getDoc`/`getDocFromServer` читают документ ЧЕРЕЗ подписку
///    (`readDocumentViaSnapshotListener`). Если на этот же документ уже есть
///    живая подписка, новая подписка не идёт на сервер, а сразу получает её
///    последний СИНХРОНИЗИРОВАННЫЙ вид (`eventManagerListen` →
///    `listener.onViewSnapshot(queryInfo.viewSnap)`; вид не «из кэша» —
///    событие отдаётся немедленно);
///  * транзакция читает и фиксирует прямо на сервере (`invokeCommitRpc`) и
///    локальные виды НЕ обновляет: вид подписки узнаёт о записи только
///    тогда, когда сервер пришлёт изменение по watch-потоку;
///  * обычная запись (пакет) видна подписке сразу — локальная компенсация
///    задержки, но ПОВЕРХ ВИДА, а не сервера: `set` (без условий) — да;
///    `update` (условие «документ существует») к документу, которого у
///    вида «нет», SDK локально не применяет — вид остаётся «документа нет»
///    до watch-потока. Сверено настоящим SDK на эмуляторе с задержанным
///    watch: после пакета «смена + замок» к кассе, заведённой транзакцией,
///    подписка не получила ни одного события до watch (05.12.2026, проба
///    проверяющего). Первая версия подделки копировала в вид сервер после
///    любого пакета — и тест «операция сразу после первого открытия» видел
///    бы кассу там, где настоящий SDK её не видит.
///
/// Отсюда и модель: [server] — истина на сервере; у документа с живой
/// подпиской есть «вид», который догоняет сервер только по [deliverWatch]
/// (а пакет меняет его, как сказано выше). Чтение документа при живой
/// подписке отдаёт ВИД, без подписки — сервер. Всё, что подделка не
/// моделирует, падает (`Fake`), а не отвечает правдоподобно.
class StaleViewFirestore extends Fake implements FirebaseFirestore {
  /// Документы на сервере: путь → поля.
  final Map<String, Map<String, dynamic>> server =
      <String, Map<String, dynamic>>{};

  /// Вид живой подписки на документ: путь → поля (`null` — «документа нет»).
  final Map<String, Map<String, dynamic>?> _views =
      <String, Map<String, dynamic>?>{};
  final Map<
    String,
    List<StreamController<DocumentSnapshot<Map<String, dynamic>>>>
  >
  _subs =
      <
        String,
        List<StreamController<DocumentSnapshot<Map<String, dynamic>>>>
      >{};

  /// Нет связи: любое чтение и транзакция — `unavailable`.
  bool offline = false;

  /// Связь есть, но транзакция падает `unavailable` (оборвалась на фиксации).
  bool txUnavailable = false;

  /// Вызывается в начале каждой транзакции — «другое рабочее место» успевает
  /// записать между чтением этого места и его транзакцией.
  void Function()? beforeTransaction;

  /// «Правила» на фиксации транзакции: вернуть исключение — фиксация
  /// отклонена и ничего не записано.
  FirebaseException? Function(Map<String, Map<String, dynamic>> writes)?
  onTxCommit;

  /// Пути, записанные транзакциями (в порядке записи).
  final List<String> txWrites = <String>[];

  /// Сколько чтений документа ответил вид подписки, расходящийся с сервером.
  int staleReads = 0;

  int _auto = 0;

  /// Метка «серверного времени» для `FieldValue.serverTimestamp()`.
  static final Timestamp serverNow = Timestamp.fromDate(
    DateTime.utc(2026, 12, 5, 3, 26, 56),
  );

  static FirebaseException unavailable() => FirebaseException(
    plugin: 'cloud_firestore',
    code: 'unavailable',
    message: 'The service is currently unavailable.',
  );

  static FirebaseException permissionDenied() => FirebaseException(
    plugin: 'cloud_firestore',
    code: 'permission-denied',
    message: 'Missing or insufficient permissions.',
  );

  /// Сервер прислал изменения по watch-потоку: виды догоняют сервер.
  void deliverWatch() {
    for (final path in _views.keys.toList()) {
      _views[path] = _copy(server[path]);
      _emit(path);
    }
  }

  /// Вид подписки на [path] (для проверки самой подделки).
  bool hasView(String path) => _views.containsKey(path);

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) =>
      FakeCollection(this, collectionPath);

  @override
  WriteBatch batch() => _FakeBatch(this);

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    if (offline) throw unavailable();
    beforeTransaction?.call();
    final tx = _FakeTx(this);
    final out = await transactionHandler(tx);
    if (txUnavailable) throw unavailable();
    final rejected = onTxCommit?.call(
      Map<String, Map<String, dynamic>>.of(tx.writes),
    );
    if (rejected != null) throw rejected;
    tx.writes.forEach((path, data) {
      server[path] = _resolve(data);
      txWrites.add(path);
    });
    // Виды подписок НЕ трогаем: транзакция их не обновляет.
    return out;
  }

  // ─────────────────────────── внутреннее ───────────────────────────

  String nextId() => 'auto-${++_auto}';

  Future<DocumentSnapshot<Map<String, dynamic>>> getDoc(
    String path,
    GetOptions? options,
  ) async {
    if (offline) throw unavailable();
    if (_views.containsKey(path)) {
      final view = _views[path];
      final truth = server[path];
      if ((view == null) != (truth == null) ||
          (view != null && truth != null && !_sameMap(view, truth))) {
        staleReads++;
      }
      return FakeDocSnapshot(path, _copy(view));
    }
    return FakeDocSnapshot(path, _copy(server[path]));
  }

  void _listen(
    String path,
    StreamController<DocumentSnapshot<Map<String, dynamic>>> c,
  ) {
    if (!_views.containsKey(path)) _views[path] = _copy(server[path]);
    (_subs[path] ??=
            <StreamController<DocumentSnapshot<Map<String, dynamic>>>>[])
        .add(c);
    c.add(FakeDocSnapshot(path, _copy(_views[path])));
  }

  void _unlisten(
    String path,
    StreamController<DocumentSnapshot<Map<String, dynamic>>> c,
  ) {
    final list = _subs[path];
    list?.remove(c);
    if (list == null || list.isEmpty) {
      _subs.remove(path);
      _views.remove(path);
    }
  }

  void _emit(String path) {
    for (final c in List.of(
      _subs[path] ??
          const <StreamController<DocumentSnapshot<Map<String, dynamic>>>>[],
    )) {
      c.add(FakeDocSnapshot(path, _copy(_views[path])));
    }
  }

  /// Пакет: сервер и — сразу — виды подписок (компенсация задержки) так,
  /// как это делает SDK: запись ложится на ВИД, а не копирует сервер.
  /// `set` заменяет вид; `update` дописывает поля к виду, а к виду
  /// «документа нет» не применяется вовсе (условие «документ существует»
  /// не выполнено) — вид ждёт watch-потока.
  void _applyBatch(List<_Op> ops) {
    for (final op in ops) {
      if (op.update && server[op.path] == null) {
        throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'not-found',
          message: 'No document to update: ${op.path}',
        );
      }
    }
    for (final op in ops) {
      server[op.path] = op.update
          ? <String, dynamic>{...server[op.path]!, ..._resolve(op.data)}
          : _resolve(op.data);
      if (!_views.containsKey(op.path)) continue;
      final view = _views[op.path];
      if (!op.update) {
        _views[op.path] = _resolve(op.data);
      } else if (view != null) {
        _views[op.path] = <String, dynamic>{...view, ..._resolve(op.data)};
      } else {
        continue;
      }
      _emit(op.path);
    }
  }

  Future<QuerySnapshot<Map<String, dynamic>>> query(
    String collection,
    List<MapEntry<String, Object?>> equals,
  ) async {
    if (offline) throw unavailable();
    final docs = <FakeQueryDocSnapshot>[];
    final prefix = '$collection/';
    for (final e in server.entries) {
      if (!e.key.startsWith(prefix)) continue;
      if (e.key.substring(prefix.length).contains('/')) continue;
      if (equals.every((f) => e.value[f.key] == f.value)) {
        docs.add(FakeQueryDocSnapshot(e.key, _copy(e.value)!));
      }
    }
    return _FakeQuerySnapshot(docs);
  }

  static Map<String, dynamic> _resolve(Map<String, dynamic> data) =>
      <String, dynamic>{
        for (final e in data.entries)
          e.key: e.value is FieldValue ? serverNow : e.value,
      };

  static Map<String, dynamic>? _copy(Map<String, dynamic>? m) =>
      m == null ? null : Map<String, dynamic>.of(m);

  static bool _sameMap(Map<String, dynamic> a, Map<String, dynamic> b) =>
      a.length == b.length &&
      a.entries.every((e) => b.containsKey(e.key) && b[e.key] == e.value);
}

class FakeCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  FakeCollection(this.fs, this.path);

  final StaleViewFirestore fs;

  @override
  final String path;

  @override
  String get id => path;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) =>
      FakeDoc(fs, '${this.path}/${path ?? fs.nextId()}');

  @override
  Query<Map<String, dynamic>> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) => _FakeQuery(fs, path, const <MapEntry<String, Object?>>[]).where(
    field,
    isEqualTo: isEqualTo,
    isNotEqualTo: isNotEqualTo,
    isLessThan: isLessThan,
    isLessThanOrEqualTo: isLessThanOrEqualTo,
    isGreaterThan: isGreaterThan,
    isGreaterThanOrEqualTo: isGreaterThanOrEqualTo,
    arrayContains: arrayContains,
    arrayContainsAny: arrayContainsAny,
    whereIn: whereIn,
    whereNotIn: whereNotIn,
    isNull: isNull,
  );
}

class _FakeQuery extends Fake implements Query<Map<String, dynamic>> {
  _FakeQuery(this.fs, this.collection, this.equals);

  final StaleViewFirestore fs;
  final String collection;
  final List<MapEntry<String, Object?>> equals;

  @override
  Query<Map<String, dynamic>> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) {
    // Подделка знает только равенство: остальное — честное «не умею».
    if (isEqualTo == null ||
        isNotEqualTo != null ||
        isLessThan != null ||
        isLessThanOrEqualTo != null ||
        isGreaterThan != null ||
        isGreaterThanOrEqualTo != null ||
        arrayContains != null ||
        arrayContainsAny != null ||
        whereIn != null ||
        whereNotIn != null ||
        isNull != null) {
      throw UnimplementedError('StaleViewFirestore: только isEqualTo');
    }
    return _FakeQuery(fs, collection, <MapEntry<String, Object?>>[
      ...equals,
      MapEntry<String, Object?>(field as String, isEqualTo),
    ]);
  }

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      fs.query(collection, equals);
}

class FakeDoc extends Fake implements DocumentReference<Map<String, dynamic>> {
  FakeDoc(this.fs, this.path);

  final StaleViewFirestore fs;

  @override
  final String path;

  @override
  String get id => path.substring(path.lastIndexOf('/') + 1);

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      fs.getDoc(path, options);

  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) {
    late final StreamController<DocumentSnapshot<Map<String, dynamic>>> c;
    c = StreamController<DocumentSnapshot<Map<String, dynamic>>>(
      onListen: () => fs._listen(path, c),
      onCancel: () => fs._unlisten(path, c),
    );
    return c.stream;
  }
}

class FakeDocSnapshot extends Fake
    implements DocumentSnapshot<Map<String, dynamic>> {
  FakeDocSnapshot(this.path, this._data);

  final String path;
  final Map<String, dynamic>? _data;

  @override
  String get id => path.substring(path.lastIndexOf('/') + 1);

  @override
  bool get exists => _data != null;

  @override
  Map<String, dynamic>? data() => _data;

  @override
  SnapshotMetadata get metadata => _FakeMeta();
}

class FakeQueryDocSnapshot extends Fake
    implements QueryDocumentSnapshot<Map<String, dynamic>> {
  FakeQueryDocSnapshot(this.path, this._data);

  final String path;
  final Map<String, dynamic> _data;

  @override
  String get id => path.substring(path.lastIndexOf('/') + 1);

  @override
  bool get exists => true;

  @override
  Map<String, dynamic> data() => _data;

  @override
  SnapshotMetadata get metadata => _FakeMeta();
}

class _FakeQuerySnapshot extends Fake
    implements QuerySnapshot<Map<String, dynamic>> {
  _FakeQuerySnapshot(this.docs);

  @override
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;

  @override
  int get size => docs.length;

  @override
  SnapshotMetadata get metadata => _FakeMeta();
}

class _FakeMeta extends Fake implements SnapshotMetadata {
  @override
  bool get isFromCache => false;

  @override
  bool get hasPendingWrites => false;
}

class _FakeTx extends Fake implements Transaction {
  _FakeTx(this.fs);

  final StaleViewFirestore fs;

  /// Записи транзакции до фиксации: путь → поля.
  final Map<String, Map<String, dynamic>> writes =
      <String, Map<String, dynamic>>{};

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) async {
    if (fs.offline) throw StaleViewFirestore.unavailable();
    // Чтение в транзакции идёт мимо видов — прямо на сервер.
    final path = documentReference.path;
    return FakeDocSnapshot(path, StaleViewFirestore._copy(fs.server[path]))
        as DocumentSnapshot<T>;
  }

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) {
    // Слияние подделка не моделирует: молча записать целиком — значит
    // ответить правдоподобно, а не честно.
    if (options != null) throw UnimplementedError('StaleViewFirestore: merge');
    writes[documentReference.path] = Map<String, dynamic>.of(
      data as Map<String, dynamic>,
    );
    return this;
  }
}

class _Op {
  const _Op(this.path, this.data, {required this.update});

  final String path;
  final Map<String, dynamic> data;
  final bool update;
}

class _FakeBatch extends Fake implements WriteBatch {
  _FakeBatch(this.fs);

  final StaleViewFirestore fs;
  final List<_Op> _ops = <_Op>[];

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    if (options != null) throw UnimplementedError('StaleViewFirestore: merge');
    _ops.add(
      _Op(
        document.path,
        Map<String, dynamic>.of(data as Map<String, dynamic>),
        update: false,
      ),
    );
  }

  @override
  void update<T>(DocumentReference<T> document, T data) {
    _ops.add(
      _Op(
        document.path,
        Map<String, dynamic>.of(data as Map<String, dynamic>),
        update: true,
      ),
    );
  }

  @override
  Future<void> commit() async {
    if (fs.offline) throw StaleViewFirestore.unavailable();
    fs._applyBatch(_ops);
  }
}
