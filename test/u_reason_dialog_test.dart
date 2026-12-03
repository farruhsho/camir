import 'package:cadmir/core/widgets/reason_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// K6: askReason с нижним порогом длины причины (по trim, как в правилах).
// Раньше диалог проверял только «не пусто»: причину «ош» правила отклоняли
// уже после нажатия — с текстом «недостаточно прав».

/// Открывает askReason с порогом [minLength] (результат здесь не нужен —
/// проверяется состояние окна).
Future<void> _open(WidgetTester tester, {int minLength = 1}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => askReason(
                context,
                title: 'Аннулировать счёт',
                message: 'Укажите причину',
                minLength: minLength,
              ),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await tester.pumpAndSettle();
}

FilledButton _confirm(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(const Key('reason-dialog-confirm')));

void main() {
  group('подсказка и порог', () {
    test('порог не задан — подсказки нет', () {
      expect(reasonLengthHint('', 1), isNull);
      expect(reasonIsEnough('а', 1), isTrue);
      expect(reasonIsEnough('   ', 1), isFalse);
    });

    test('длина по trim: пробелы причиной не считаются', () {
      expect(reasonIsEnough('   ош     ', 3), isFalse);
      expect(
        reasonLengthHint('   ош     ', 3),
        'Не короче 3 символов (сейчас 2)',
      );
      expect(reasonIsEnough(' ошибка ', 3), isTrue);
      expect(reasonLengthHint(' ошибка ', 3), isNull);
    });
  });

  testWidgets('кнопка неактивна, пока причина короче порога', (tester) async {
    await _open(tester, minLength: 10);
    final field = find.byKey(const Key('reason-dialog-field'));

    await tester.enterText(field, '  дубль   ');
    await tester.pump();
    expect(_confirm(tester).onPressed, isNull);
    expect(find.text('Не короче 10 символов (сейчас 5)'), findsOneWidget);

    await tester.enterText(field, '  дубликат счёта ');
    await tester.pump();
    expect(_confirm(tester).onPressed, isNotNull);
    expect(find.textContaining('Не короче'), findsNothing);
  });

  testWidgets('возвращает причину без пробелов по краям', (tester) async {
    String? got;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                got = await askReason(
                  context,
                  title: 'Списать долг',
                  message: 'Причина',
                  minLength: 3,
                );
              },
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('reason-dialog-field')),
      '  пациент умер  ',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('reason-dialog-confirm')));
    await tester.pumpAndSettle();
    expect(got, 'пациент умер');
  });

  testWidgets('без порога — прежнее поведение: непустая причина', (
    tester,
  ) async {
    await _open(tester);
    final field = find.byKey(const Key('reason-dialog-field'));
    await tester.enterText(field, '   ');
    await tester.pump();
    expect(_confirm(tester).onPressed, isNull);
    await tester.enterText(field, 'х');
    await tester.pump();
    expect(_confirm(tester).onPressed, isNotNull);
    expect(find.textContaining('Не короче'), findsNothing);
    // Закрываем окно, чтобы асинхронный askReason завершился.
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
  });
}
