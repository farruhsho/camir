/// Автосписание расходников по нормам при оказании услуги.
///
/// ЗАЧЕМ. Нормы расхода уже есть — по ним считается себестоимость и маржа. Но
/// склад до сих пор списывали руками: медсестра в конце дня вспоминала, сколько
/// реактивов ушло. Отсюда две расходящиеся реальности — остаток в системе и
/// остаток на полке, — и обе используются для принятия решений о закупке.
///
/// ГЛАВНОЕ ПРАВИЛО, вокруг которого всё построено: НЕХВАТКА НА СКЛАДЕ НЕ
/// БЛОКИРУЕТ МЕДИЦИНСКУЮ РАБОТУ. Анализ выполнен, результат внесён — это факт,
/// и учёт не имеет права его отменить. Если списывать нечего, система спишет
/// то, что есть, и СКАЖЕТ об остатке; она не откажет во внесении результата и
/// не уведёт остаток в минус.
library;

import '../../inventory/domain/stock_math.dart';
import 'service_material.dart';

/// Что надо списать при оказании одной услуги.
class WriteOffPlan {
  const WriteOffPlan({required this.lines, required this.serviceId});

  final String serviceId;
  final List<WriteOffLine> lines;

  bool get isEmpty => lines.isEmpty;
}

/// Одна позиция списания.
class WriteOffLine {
  const WriteOffLine({
    required this.productId,
    required this.productName,
    required this.qty,
  });

  final String productId;
  final String productName;
  final num qty;
}

/// Строит план списания по нормам услуги.
///
/// [times] — сколько раз услуга оказана (количество в строке чека). Норма
/// умножается на него: два ОАК расходуют вдвое больше реактива.
///
/// Пустой план — нормальный случай: у услуги может не быть норм (консультация),
/// и это не ошибка, а отсутствие расходников.
WriteOffPlan planWriteOff({
  required String serviceId,
  required List<ServiceMaterial> materials,
  int times = 1,
}) {
  if (times <= 0) {
    throw const WarehouseException('Количество должно быть больше нуля.');
  }
  final lines = <WriteOffLine>[
    for (final m in materials)
      // Архивную норму не списываем: её убрали из состава услуги.
      if (m.serviceId == serviceId && !m.archived)
        WriteOffLine(
          productId: m.productId,
          productName: m.productName,
          qty: m.qtyPerService * times,
        ),
  ];
  return WriteOffPlan(serviceId: serviceId, lines: lines);
}

/// Итог фактического списания.
class WriteOffOutcome {
  const WriteOffOutcome({
    required this.written,
    required this.failed,
    this.error,
  });

  /// Списание не выполнялось ВООБЩЕ из-за сбоя — нет прав, нет связи, упал
  /// запрос. Текст ошибки для оператора.
  ///
  /// Отличается от пустого результата: «норм расхода нет» и «списать не
  /// получилось» выглядели одинаково (оба давали `null`), и отказ по правам
  /// проходил как «нечего списывать». Лаборант закрывал анализы всю смену,
  /// реагенты не списывались ни разу, экран рапортовал об успехе, а остаток
  /// на складе расходился с полкой молча.
  final String? error;

  /// Позиции, списанные полностью.
  final List<WriteOffLine> written;

  /// Позиции, которые списать не удалось, с причиной.
  ///
  /// Отдельный список, а не молчаливый пропуск: расхождение между системой и
  /// полкой должно быть видно тому, кто его создал, в момент создания.
  final List<({WriteOffLine line, String reason})> failed;

  bool get isComplete => failed.isEmpty && error == null;

  bool get isEmpty => written.isEmpty && failed.isEmpty && error == null;

  /// Строка для сообщения оператору.
  String get summary {
    if (error != null) {
      return 'Расходники НЕ списаны: $error. Остаток на складе больше не '
          'соответствует полке — спишите вручную или позовите кладовщика.';
    }
    if (isEmpty) return 'Расходники по норме не заданы';
    if (isComplete) {
      return 'Списано со склада: ${written.length} позиций';
    }
    final names = failed.map((f) => f.line.productName).join(', ');
    return 'Списано ${written.length}, НЕ списано: $names. '
        'Остаток на складе и на полке разошёлся — проверьте.';
  }
}
