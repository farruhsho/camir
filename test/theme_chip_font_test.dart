import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/theme/app_typography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Подписи чипов (полоса периода над вкладками «Финансов», «Сравнивать с
/// прошлым периодом») — встроенным шрифтом приложения.
///
/// ЗАЧЕМ. Material 3 берёт `chipTheme.labelStyle` КАК ЕСТЬ, без слияния с
/// `textTheme` (flutter chip.dart), а у `ThemeData` своего семейства нет. В
/// стиле чипа не было `fontFamily` — и в вебе подписи чипов рисовались
/// шрифтом движка (Roboto, скачанный с Google Fonts), а не встроенным Golos
/// Text. Шрифты в сборке лежат ради рабочих мест без интернета: там подписи
/// чипов могли не отрисоваться вовсе.
void main() {
  for (final dark in <bool>[false, true]) {
    testWidgets('VISUAL-11: подпись ChoiceChip — Golos Text '
        '(${dark ? 'тёмная' : 'светлая'} тема)', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? KozTheme.dark() : KozTheme.light(),
          home: Scaffold(
            body: Wrap(
              children: <Widget>[
                ChoiceChip(
                  label: const Text('Этот месяц'),
                  selected: true,
                  onSelected: (_) {},
                ),
                FilterChip(
                  label: const Text('Сравнивать'),
                  selected: false,
                  onSelected: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      for (final label in const <String>['Этот месяц', 'Сравнивать']) {
        final rich = tester.widget<RichText>(
          find.descendant(
            of: find.text(label),
            matching: find.byType(RichText),
          ),
        );
        expect(rich.text.style?.fontFamily, AppTypography.golos, reason: label);
      }
    });
  }
}
