// Подделки Firestore реализуют запечатанные классы SDK — как и
// test/cash_stale_view_fakes.dart: иначе вход не проверить без эмулятора.
// ignore_for_file: subtype_of_sealed_class

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';

/// Подделки Firebase для тестов подэтапа 5а (права из профиля, вход,
/// подписка на свой профиль).
///
/// Реализовано ровно то, что трогают вход и подписка: `staff/{uid}` —
/// чтение, запись (её ПИШУТ в журнал [FakeStaffDb.writes], чтобы тест мог
/// сказать «вход ничего не записал»), поток снимков; вход и выход
/// [FakeFirebaseAuth]. Всё остальное — `Fake`: незнакомый вызов падает
/// UnimplementedError, а не отвечает правдоподобно.
class FakeStaffDb extends Fake implements FirebaseFirestore {
  FakeStaffDb([Map<String, Map<String, dynamic>?>? docs])
    : docs = docs ?? <String, Map<String, dynamic>?>{};

  /// Документы по полному пути (`staff/<uid>`). `null` — документа нет.
  final Map<String, Map<String, dynamic>?> docs;

  /// Каждая запись: `set staff/<uid>` или `update staff/<uid>`.
  final List<String> writes = <String>[];

  /// Данные каждой записи — в том же порядке, что [writes] (фаза 5в:
  /// тесты истории входов сверяют ключи).
  final List<Map<Object?, Object?>> writeData = <Map<Object?, Object?>>[];

  /// Записи, которые НЕ являются следом входа 5в: всё, кроме
  /// `set login_events/…` и `update staff/<uid>` ровно с `last_login_at`.
  /// Вход 5а не пишет в `staff` ничего — с 5в только свою отметку входа.
  List<String> get writesBesidesLoginTrail => <String>[
    for (var i = 0; i < writes.length; i++)
      if (!(writes[i].startsWith('set login_events/') ||
          (writes[i].startsWith('update staff/') &&
              writeData[i].keys.toSet().length == 1 &&
              writeData[i].containsKey('last_login_at'))))
        writes[i],
  ];

  /// Сколько раз читали документ (`get`).
  final List<String> reads = <String>[];

  /// Документ уже лежит в локальном кэше: подписка сначала отдаёт его из
  /// кэша (`fromCache: true`), а подтверждение сервера того же документа —
  /// ОТДЕЛЬНЫМ событием, только если просили метаданные. Ровно правило SDK
  /// (`QueryListener.shouldRaiseEvent`, @firebase/firestore 4.8.0): смена
  /// одного лишь «из кэша → с сервера» без includeMetadataChanges не
  /// поднимается.
  bool cachedFirst = false;

  /// С каким includeMetadataChanges подписывались (`snapshots`).
  final List<bool> metadataFlags = <bool>[];

  /// Что ответит `waitForPendingWrites` (очередь записей); `null` — сразу.
  Future<void> Function()? pendingWrites;

  /// Сколько раз ждали очередь записей (`waitForPendingWrites`).
  int pendingWaits = 0;

  /// Сколько раз стирали локальный кэш (`clearPersistence`).
  int clears = 0;

  @override
  Future<void> waitForPendingWrites() {
    pendingWaits++;
    return pendingWrites?.call() ?? Future<void>.value();
  }

  @override
  Future<void> clearPersistence() async {
    clears++;
  }

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _FakeCollection(this, path);
}

class _FakeCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _FakeCollection(this.db, this.path);

  final FakeStaffDb db;

  @override
  final String path;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? id]) =>
      _FakeDoc(db, '$path/$id');
}

class _FakeDoc extends Fake implements DocumentReference<Map<String, dynamic>> {
  _FakeDoc(this.db, this.path);

  final FakeStaffDb db;

  @override
  final String path;

  @override
  String get id => path.substring(path.lastIndexOf('/') + 1);

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async {
    db.reads.add(path);
    return FakeDocSnap(id, db.docs[path]);
  }

  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) {
    db.metadataFlags.add(includeMetadataChanges);
    late final StreamController<DocumentSnapshot<Map<String, dynamic>>> c;
    c = StreamController<DocumentSnapshot<Map<String, dynamic>>>(
      onListen: () {
        final data = db.docs[path];
        if (!db.cachedFirst) {
          c.add(FakeDocSnap(id, data));
          return;
        }
        c.add(FakeDocSnap(id, data, fromCache: true));
        if (includeMetadataChanges) c.add(FakeDocSnap(id, data));
      },
    );
    return c.stream;
  }

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) async {
    db.writes.add('set $path');
    db.writeData.add(Map<Object?, Object?>.of(data));
  }

  @override
  Future<void> update(Map<Object, Object?> data) async {
    db.writes.add('update $path');
    db.writeData.add(Map<Object?, Object?>.of(data));
  }
}

/// Снимок документа: [fromCache] — пришёл ли из локального кэша.
class FakeDocSnap extends Fake
    implements DocumentSnapshot<Map<String, dynamic>> {
  FakeDocSnap(this.id, this._data, {this.fromCache = false});

  @override
  final String id;

  final Map<String, dynamic>? _data;
  final bool fromCache;

  @override
  bool get exists => _data != null;

  @override
  Map<String, dynamic>? data() => _data;

  @override
  SnapshotMetadata get metadata => _FakeMeta(fromCache);
}

class _FakeMeta extends Fake implements SnapshotMetadata {
  _FakeMeta(this.isFromCache);

  @override
  final bool isFromCache;

  @override
  bool get hasPendingWrites => false;
}

/// Вход и выход. [claims] — клеймы токена текущего входа (`auth_time` и
/// прочие); [refreshedClaims] — что вернёт токен после принудительного
/// обновления (`getIdToken(true)`).
class FakeFirebaseAuth extends Fake implements FirebaseAuth {
  FakeFirebaseAuth({
    this.uid = 'u1',
    this.email = 'u1@clinic.kg',
    this.claims = const <String, dynamic>{},
    this.signedIn = false,
  }) {
    if (signedIn) _current = FakeUser(this, uid, email);
  }

  final String uid;
  final String email;
  Map<String, dynamic> claims;
  Map<String, dynamic>? refreshedClaims;
  final bool signedIn;

  /// Токен не приходит никогда (нет связи): вход не должен его ждать.
  bool tokenHangs = false;

  /// Сколько записей было в базе в момент каждого `signOut` (фаза 5в:
  /// попытка заблокированного пишется ДО выхода).
  final List<int> writesAtSignOut = <int>[];

  /// База, чьи записи считает [writesAtSignOut].
  FakeStaffDb? db;

  User? _current;
  int signOuts = 0;
  int forcedRefreshes = 0;

  @override
  User? get currentUser => _current;

  /// Как FlutterFire: новому слушателю сразу текущий вход.
  @override
  Stream<User?> authStateChanges() {
    late final StreamController<User?> c;
    c = StreamController<User?>(onListen: () => c.add(_current));
    return c.stream;
  }

  @override
  Future<UserCredential> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    final u = _current = FakeUser(this, uid, email);
    return _FakeCred(u);
  }

  @override
  Future<void> signOut() async {
    signOuts++;
    writesAtSignOut.add(db?.writes.length ?? -1);
    _current = null;
  }
}

class FakeUser extends Fake implements User {
  FakeUser(this.auth, this.uid, this.email);

  final FakeFirebaseAuth auth;

  @override
  final String uid;

  @override
  final String? email;

  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async {
    if (forceRefresh) {
      auth.forcedRefreshes++;
      final next = auth.refreshedClaims;
      if (next != null) auth.claims = next;
    }
    return 'token';
  }

  @override
  Future<IdTokenResult> getIdTokenResult([bool forceRefresh = false]) async {
    if (auth.tokenHangs) return Completer<IdTokenResult>().future;
    if (forceRefresh) await getIdToken(true);
    return _FakeTokenResult(auth.claims);
  }
}

class _FakeTokenResult extends Fake implements IdTokenResult {
  _FakeTokenResult(this.claims);

  @override
  final Map<String, dynamic>? claims;
}

class _FakeCred extends Fake implements UserCredential {
  _FakeCred(this.user);

  @override
  final User? user;
}

/// Пустой поток, который не закрывается (подписка, которой ещё нечего
/// сказать).
Stream<T> silentStream<T>() => StreamController<T>().stream;
