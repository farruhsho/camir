import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/payments/domain/payment.dart';

/// Последний выбранный способ оплаты — в пределах сессии.
///
/// Кассир, который весь день принимает картой, не должен каждый раз
/// переключать «Наличные» на «Карту». Запоминается в памяти приложения, а не
/// в браузере, и сбрасывается при выходе (kClinicScopedProviders): на общем
/// компьютере следующий кассир начнёт с наличных.
final lastPayMethodProvider = StateProvider<String>((_) => kPayCash);

/// Способ оплаты одним нажатием вместо выпадающего списка.
///
/// Выпадающий список — два нажатия и прицеливание на каждый платёж; кнопки в
/// ряд — одно. Высота 48 — палец попадает и на телефоне.
class PayMethodSelector extends StatelessWidget {
  const PayMethodSelector({
    super.key,
    required this.value,
    required this.onChanged,
    this.methods = kPayMethods,
  });

  final String value;
  final ValueChanged<String> onChanged;

  /// Какие способы показать. Смешанная оплата выбирается не здесь, а
  /// разбивкой суммы, поэтому её можно исключить.
  final List<String> methods;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: SegmentedButton<String>(
      showSelectedIcon: false,
      style: const ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(0, 48)),
        visualDensity: VisualDensity.standard,
      ),
      segments: [
        for (final m in methods)
          ButtonSegment<String>(
            value: m,
            label: Text(
              kPayMethodLabels[m] ?? m,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      selected: {methods.contains(value) ? value : methods.first},
      onSelectionChanged: (s) => onChanged(s.first),
    ),
  );
}
