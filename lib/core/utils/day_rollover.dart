import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/clinic_session.dart';

/// Сторож смены суток.
///
/// ЗАЧЕМ. Дневные запросы («платежи за сегодня», «очередь за сегодня») строятся
/// с ключом `day == сегодня`, вычисленным В МОМЕНТ СОЗДАНИЯ подписки. Подписки
/// живые и не пересоздаются сами, поэтому приложение, оставленное включённым
/// через полночь, продолжает показывать ВЧЕРАШНИЙ день — молча, без единого
/// признака на экране. Кассир видит вчерашнюю выручку и принимает её за
/// сегодняшнюю; сверка смены при этом опирается на те же данные.
///
/// Само по себе это чинилось только случайно: любая кнопка «Обновить» и любая
/// операция инвалидируют провайдер, и подписка пересоздаётся уже с новой датой.
/// То есть система выздоравливала от первого действия кассира — но ПОСЛЕ того,
/// как он успевал посмотреть на неверные цифры.
///
/// КАК. Два независимых триггера, потому что ночь бывает разной:
///   * возврат приложения из фона — машину на ночь усыпили или заблокировали;
///   * периодическая проверка — машина работала всю ночь, и события возврата
///     не будет вовсе.
/// Оба ведут в одну проверку, и она инвалидирует провайдеры ТОЛЬКО когда дата
/// действительно сменилась. Иначе на вебе, где возврат из фона происходит при
/// каждом переключении вкладки, мы переподписывались бы десятки раз в день —
/// а Firestore тарифицирует установку слушателя полным начальным снимком.
class DayRolloverGuard extends ConsumerStatefulWidget {
  const DayRolloverGuard({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<DayRolloverGuard> createState() => _DayRolloverGuardState();
}

class _DayRolloverGuardState extends ConsumerState<DayRolloverGuard>
    with WidgetsBindingObserver {
  late String _day = isoToday();
  Timer? _timer;

  /// Шаг проверки. Минута точности здесь не нужна: цена опоздания — несколько
  /// минут вчерашних цифр в момент, когда в клинике никого нет.
  static const Duration _tick = Duration(minutes: 5);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(_tick, (_) => _check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  void _check() {
    final now = isoToday();
    if (now == _day) return; // самый частый случай — ничего не делаем
    _day = now;
    // Полный сброс дневных срезов: подписки пересоздадутся с новым ключом дня.
    invalidateClinicScoped(ref.invalidate);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Сегодняшняя дата в ISO `YYYY-MM-DD` — том же формате, в котором дневной ключ
/// хранится в Firestore.
String isoToday() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
