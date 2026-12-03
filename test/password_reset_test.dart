import 'dart:async';

import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/password_reset.dart';
import 'package:cadmir/features/auth/presentation/login_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// «Забыли пароль?» на экране входа (docs/ibn_sina/PLAN.md §2.9, фаза 0).
///
/// Главное, что держат эти тесты: ответ НЕ выдаёт, есть ли сотрудник с таким
/// адресом. Экран входа открыт любому у компьютера регистратуры, и разница
/// между «нет такого адреса» и «письмо ушло» превратила бы его в справочную
/// «кто здесь работает». Остальные исходы — ошибка в адресе, нет связи,
/// ограничение частоты, молчание сервера — сказаны словами, а не кодом.
void main() {
  group('AuthRepository.requestPasswordReset с поддельным FirebaseAuth', () {
    test('письмо уходит на обрезанный адрес, язык письма — русский', () async {
      final auth = _FakeAuth();
      final r = await _repo(auth).requestPasswordReset('  doc@mail.kg ');
      expect(r.outcome, PasswordResetOutcome.sent);
      expect(r.message, kPasswordResetSentMessage);
      // Язык — ДО отправки: шаблон письма берёт его в момент запроса.
      expect(auth.calls, <String>['lang:ru', 'send:doc@mail.kg']);
    });

    test('«нет такого пользователя» неотличим от успеха', () async {
      final ok = await _repo(_FakeAuth()).requestPasswordReset('a@b.kg');
      for (final code in <String>['user-not-found', 'user-disabled']) {
        final r = await _repo(
          _FakeAuth(error: FirebaseAuthException(code: code)),
        ).requestPasswordReset('a@b.kg');
        expect(r.outcome, ok.outcome, reason: code);
        expect(r.message, ok.message, reason: code);
      }
      expect(ok.message, startsWith('Если такой адрес зарегистрирован'));
    });

    test('неверный адрес — до сервера, сервер не спрашивается', () async {
      for (final bad in <String>[
        '',
        '   ',
        'doc',
        'doc@',
        'a b@c.kg',
        '@x.kg',
      ]) {
        final auth = _FakeAuth();
        final r = await _repo(auth).requestPasswordReset(bad);
        expect(r.outcome, PasswordResetOutcome.invalidEmail, reason: bad);
        expect(auth.calls, isEmpty, reason: '«$bad» не должен уйти на сервер');
      }
    });

    test('неверный адрес по мнению сервера — словами', () async {
      final r = await _repo(
        _FakeAuth(error: FirebaseAuthException(code: 'invalid-email')),
      ).requestPasswordReset('doc@mail.kg');
      expect(r.outcome, PasswordResetOutcome.invalidEmail);
      expect(r.message, contains('записан с ошибкой'));
    });

    test('ограничение частоты — словами, с советом подождать', () async {
      final r = await _repo(
        _FakeAuth(error: FirebaseAuthException(code: 'too-many-requests')),
      ).requestPasswordReset('doc@mail.kg');
      expect(r.outcome, PasswordResetOutcome.tooManyRequests);
      expect(r.message, contains('Слишком много запросов'));
      expect(r.message, contains('Подождите'));
    });

    test('нет связи — словами, без «отправлено»', () async {
      final r = await _repo(
        _FakeAuth(error: FirebaseAuthException(code: 'network-request-failed')),
      ).requestPasswordReset('doc@mail.kg');
      expect(r.outcome, PasswordResetOutcome.network);
      expect(r.message, contains('Нет связи'));
      expect(r.sent, isFalse);
    });

    test(
      'сервер молчит — «неизвестно, ушло ли», а не успех и не ошибка',
      () async {
        final r = await _repo(
          _FakeAuth(hang: true),
          timeout: const Duration(milliseconds: 20),
        ).requestPasswordReset('doc@mail.kg');
        expect(r.outcome, PasswordResetOutcome.timeout);
        expect(r.message, contains('неизвестно, ушло ли письмо'));
      },
    );

    test('прочий отказ — с кодом для администратора', () async {
      final r = await _repo(
        _FakeAuth(error: FirebaseAuthException(code: 'operation-not-allowed')),
      ).requestPasswordReset('doc@mail.kg');
      expect(r.outcome, PasswordResetOutcome.failed);
      expect(r.message, contains('operation-not-allowed'));
    });

    test('язык не выставился — письмо всё равно уходит', () async {
      final auth = _FakeAuth(languageFails: true);
      final r = await _repo(auth).requestPasswordReset('doc@mail.kg');
      expect(r.sent, isTrue);
      expect(auth.calls, contains('send:doc@mail.kg'));
    });

    test('не Firebase-ошибка — словами, не исключением', () async {
      final r = await _repo(
        _FakeAuth(error: StateError('boom')),
      ).requestPasswordReset('doc@mail.kg');
      expect(r.outcome, PasswordResetOutcome.failed);
      expect(r.message, startsWith('Письмо не отправлено'));
    });
  });

  group('экран входа: «Забыли пароль?»', () {
    testWidgets('адрес из поля входа, письмо, нейтральный ответ', (
      tester,
    ) async {
      final auth = _FakeAuth();
      await _pumpLogin(tester, auth);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Email').first,
        'doc@mail.kg',
      );
      await tester.tap(find.byKey(const Key('forgot-password')));
      await tester.pumpAndSettle();

      expect(find.text('Сброс пароля'), findsOneWidget);
      // Предупреждение о настоящем ящике — ДО отправки, а не после.
      expect(
        find.byKey(const Key('password-reset-mailbox-note')),
        findsOneWidget,
      );
      expect(find.textContaining('настоящий почтовый ящик'), findsOneWidget);
      final field = tester.widget<TextFormField>(
        find.byKey(const Key('password-reset-email')),
      );
      expect(field.controller!.text, 'doc@mail.kg');

      await tester.tap(find.byKey(const Key('password-reset-send')));
      await tester.pumpAndSettle();
      expect(auth.calls, <String>['lang:ru', 'send:doc@mail.kg']);
      expect(find.text(kPasswordResetSentMessage), findsOneWidget);
      // Отправлено — повторной кнопки нет, только «Готово».
      expect(find.byKey(const Key('password-reset-send')), findsNothing);
      await tester.tap(find.byKey(const Key('password-reset-done')));
      await tester.pumpAndSettle();
      expect(find.text('Сброс пароля'), findsNothing);
    });

    testWidgets('несуществующий адрес — тот же ответ, что и успех', (
      tester,
    ) async {
      await _pumpLogin(
        tester,
        _FakeAuth(error: FirebaseAuthException(code: 'user-not-found')),
      );
      await tester.tap(find.byKey(const Key('forgot-password')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('password-reset-email')),
        'nobody@mail.kg',
      );
      await tester.tap(find.byKey(const Key('password-reset-send')));
      await tester.pumpAndSettle();
      expect(find.text(kPasswordResetSentMessage), findsOneWidget);
      expect(find.textContaining('не найден'), findsNothing);
      expect(find.textContaining('не зарегистрирован'), findsNothing);
    });

    testWidgets('неверный адрес — подсказка у поля, сервер не трогается', (
      tester,
    ) async {
      final auth = _FakeAuth();
      await _pumpLogin(tester, auth);
      await tester.tap(find.byKey(const Key('forgot-password')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('password-reset-email')),
        'doc.mail.kg',
      );
      await tester.tap(find.byKey(const Key('password-reset-send')));
      await tester.pumpAndSettle();
      expect(find.textContaining('записан с ошибкой'), findsOneWidget);
      expect(auth.calls, isEmpty);
    });

    testWidgets('ограничение частоты и нет связи — словами, можно повторить', (
      tester,
    ) async {
      final auth = _FakeAuth(
        error: FirebaseAuthException(code: 'too-many-requests'),
      );
      await _pumpLogin(tester, auth);
      await tester.tap(find.byKey(const Key('forgot-password')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('password-reset-email')),
        'doc@mail.kg',
      );
      await tester.tap(find.byKey(const Key('password-reset-send')));
      await tester.pumpAndSettle();
      expect(find.text(kPasswordResetTooManyMessage), findsOneWidget);

      auth.error = FirebaseAuthException(code: 'network-request-failed');
      await tester.tap(find.byKey(const Key('password-reset-send')));
      await tester.pumpAndSettle();
      expect(find.text(kPasswordResetNetworkMessage), findsOneWidget);
      expect(find.text(kPasswordResetTooManyMessage), findsNothing);
      expect(auth.calls.where((c) => c.startsWith('send:')), hasLength(2));
    });

    testWidgets('экран входа не создаёт FirebaseAuth, пока не нажали', (
      tester,
    ) async {
      // Экран входа строится без Firebase (так его проверяет и
      // d7_desktop_install_sheet_test): провайдер репозитория читается только
      // по «Отправить письмо». Здесь он не подменён — и экран, и диалог
      // обязаны открыться без обращения к нему.
      SharedPreferences.setMockInitialValues(<String, Object>{});
      _tallView(tester);
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: LoginScreen())),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('forgot-password')));
      await tester.pumpAndSettle();
      expect(find.text('Сброс пароля'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

AuthRepository _repo(FirebaseAuth auth, {Duration? timeout}) => AuthRepository(
  auth,
  _FakeDb(),
  resetTimeout: timeout ?? kPasswordResetTimeout,
);

void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpLogin(WidgetTester tester, _FakeAuth auth) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  _tallView(tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [authRepositoryProvider.overrideWithValue(_repo(auth))],
      child: const MaterialApp(home: LoginScreen()),
    ),
  );
  await tester.pump();
}

/// Поддельный FirebaseAuth: только то, что нужно сбросу пароля. Любой
/// другой вызов — NoSuchMethodError, то есть тест сразу покажет, если сброс
/// начнёт трогать что-то ещё (вход, текущего пользователя).
class _FakeAuth implements FirebaseAuth {
  _FakeAuth({this.error, this.hang = false, this.languageFails = false});

  Object? error;
  final bool hang;
  final bool languageFails;

  /// Порядок вызовов: `lang:<код>`, `send:<адрес>`.
  final calls = <String>[];

  @override
  Future<void> setLanguageCode(String? languageCode) async {
    calls.add('lang:$languageCode');
    if (languageFails) throw UnimplementedError('нет на этой платформе');
  }

  @override
  Future<void> sendPasswordResetEmail({
    required String email,
    ActionCodeSettings? actionCodeSettings,
  }) async {
    calls.add('send:$email');
    if (hang) return Completer<void>().future;
    final e = error;
    if (e != null) throw e;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Firestore сбросу пароля не нужен вовсе: любой вызов — NoSuchMethodError.
class _FakeDb implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
