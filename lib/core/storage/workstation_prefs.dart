import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Настройки РАБОЧЕГО МЕСТА — этого компьютера (этого браузера), а не
/// клиники и не сотрудника.
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ КЛИНИКИ. Принтер стоит у конкретной кассы: на стойке
/// регистратуры — лента 58 мм, у кассира — 80 мм, в кабинете директора —
/// лазерный A4. Настройка в документе клиники заставила бы все места
/// печатать одним форматом. Поэтому — `shared_preferences` (на вебе это
/// localStorage сайта), как и `UiPrefs`.
///
/// Хранилище может отказать (приватный режим, запрет сайта, переполнение):
/// чтение тогда отдаёт умолчания и говорит об этом ([ReceiptSettingsRead.failed]),
/// а не роняет окно оплаты. Печать чека важнее его настроек.
final workstationPrefsProvider = Provider<WorkstationPrefs>(
  (ref) => WorkstationPrefs(),
);

/// Бумага чекового принтера.
enum ReceiptPaper {
  /// Чековая лента 80 мм — самый ходовой формат, по умолчанию.
  roll80,

  /// Узкая чековая лента 58 мм.
  roll58,

  /// Обычный лист A4 (лазерный или струйный принтер).
  a4,
}

/// Подписи форматов для экрана.
const Map<ReceiptPaper, String> kReceiptPaperLabels = <ReceiptPaper, String>{
  ReceiptPaper.roll80: 'Лента 80 мм',
  ReceiptPaper.roll58: 'Лента 58 мм',
  ReceiptPaper.a4: 'Лист A4',
};

/// Настройки печати чеков на этом рабочем месте.
class ReceiptPrintSettings {
  const ReceiptPrintSettings({
    this.paper = ReceiptPaper.roll80,
    this.autoPrint = false,
    this.copies = 1,
  });

  /// Умолчания: лента 80 мм, печать по кнопке, одна копия.
  static const ReceiptPrintSettings defaults = ReceiptPrintSettings();

  /// Допустимые числа копий: пациенту и, при желании, клинике.
  static const List<int> allowedCopies = <int>[1, 2];

  final ReceiptPaper paper;

  /// Печатать чек сразу после оплаты, не дожидаясь кнопки.
  ///
  /// По умолчанию ВЫКЛЮЧЕНО: пока на рабочем месте не настроен принтер,
  /// самопроизвольное окно печати после каждой оплаты мешало бы работать.
  final bool autoPrint;

  /// Сколько экземпляров печатать (1 или 2).
  final int copies;

  ReceiptPrintSettings copyWith({
    ReceiptPaper? paper,
    bool? autoPrint,
    int? copies,
  }) => ReceiptPrintSettings(
    paper: paper ?? this.paper,
    autoPrint: autoPrint ?? this.autoPrint,
    copies: copies ?? this.copies,
  );

  @override
  bool operator ==(Object other) =>
      other is ReceiptPrintSettings &&
      other.paper == paper &&
      other.autoPrint == autoPrint &&
      other.copies == copies;

  @override
  int get hashCode => Object.hash(paper, autoPrint, copies);
}

/// Результат чтения настроек: сами настройки и признак, что хранилище
/// отказало.
class ReceiptSettingsRead {
  const ReceiptSettingsRead(
    this.settings, {
    this.failed = false,
    this.unsaved = false,
  });

  final ReceiptPrintSettings settings;

  /// Хранилище этого компьютера отказало: [settings] — умолчания или (при
  /// [unsaved]) выбранное в этой вкладке.
  final bool failed;

  /// [settings] — выбранное в этой вкладке, но НЕ записанное (хранилище
  /// отказало при записи): действует до перезагрузки страницы. Отличается
  /// от «не прочиталось» — тогда показаны умолчания, и экран говорит иное.
  final bool unsaved;
}

/// Хранилище настроек рабочего места.
class WorkstationPrefs {
  WorkstationPrefs({Future<SharedPreferences> Function()? open})
    : _open = open ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _open;

  static const _paperKey = 'ws_receipt_paper';
  static const _autoKey = 'ws_receipt_auto_print';
  static const _copiesKey = 'ws_receipt_copies';

  /// Выбранное в этой вкладке, но не записанное (хранилище отказало).
  /// Держится до перезагрузки страницы — иначе кассир выбрал бы 58 мм, а
  /// следующий чек всё равно вышел бы на 80.
  ReceiptPrintSettings? _unsaved;

  /// Настройки печати чеков. Никогда не бросает.
  Future<ReceiptSettingsRead> readReceiptSettings() async {
    final pending = _unsaved;
    if (pending != null) {
      return ReceiptSettingsRead(pending, failed: true, unsaved: true);
    }
    try {
      final prefs = await _open();
      // Другая вкладка этого же компьютера могла поменять настройку:
      // плагин держит значения в памяти вкладки, перечитываем хранилище.
      try {
        await prefs.reload();
      } catch (_) {
        // Перечитать не вышло — остаются значения, прочитанные раньше.
      }
      return ReceiptSettingsRead(_decode(prefs));
    } catch (_) {
      return const ReceiptSettingsRead(
        ReceiptPrintSettings.defaults,
        failed: true,
      );
    }
  }

  /// Записывает настройки. Отказ хранилища — исключение (экран скажет, что
  /// настройка действует только до перезагрузки страницы), но в этой
  /// вкладке выбранное всё равно применяется.
  Future<void> writeReceiptSettings(ReceiptPrintSettings s) async {
    try {
      final prefs = await _open();
      final ok = await Future.wait<bool>(<Future<bool>>[
        prefs.setString(_paperKey, s.paper.name),
        prefs.setBool(_autoKey, s.autoPrint),
        prefs.setInt(_copiesKey, s.copies),
      ]);
      if (ok.contains(false)) {
        throw const WorkstationPrefsException();
      }
      _unsaved = null;
    } catch (e) {
      _unsaved = s;
      if (e is WorkstationPrefsException) rethrow;
      throw const WorkstationPrefsException();
    }
  }

  /// Разбор сохранённого. Незнакомое значение (испорченное руками, от
  /// будущей версии) — умолчание ЭТОГО поля, а не всех настроек сразу.
  static ReceiptPrintSettings _decode(SharedPreferences prefs) {
    const d = ReceiptPrintSettings.defaults;
    final raw = _safe(() => prefs.getString(_paperKey));
    final paper = ReceiptPaper.values.firstWhere(
      (p) => p.name == raw,
      orElse: () => d.paper,
    );
    final auto = _safe(() => prefs.getBool(_autoKey)) ?? d.autoPrint;
    final c = _safe(() => prefs.getInt(_copiesKey));
    final copies = (c != null && ReceiptPrintSettings.allowedCopies.contains(c))
        ? c
        : d.copies;
    return ReceiptPrintSettings(paper: paper, autoPrint: auto, copies: copies);
  }

  /// Значение ключа или `null`, если под ключом лежит значение другого типа
  /// (плагин тогда бросает ошибку приведения типа).
  static T? _safe<T>(T? Function() read) {
    try {
      return read();
    } catch (_) {
      return null;
    }
  }
}

/// Настройку рабочего места не удалось сохранить на этом компьютере.
class WorkstationPrefsException implements Exception {
  const WorkstationPrefsException();

  @override
  String toString() =>
      'Настройку не удалось сохранить на этом компьютере (браузер не дал '
      'записать). Она действует до перезагрузки страницы.';
}
