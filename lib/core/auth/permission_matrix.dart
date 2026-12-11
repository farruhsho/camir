/// Матрица прав (фаза 5д «Ибн Сина», docs/ibn_sina/PHASE5_TZ.md 5.8):
/// строки — разделы, столбцы — действия. Клетка — переключатель, только
/// если за ней стоит код права; клетка без кода — серая подпись «нет
/// отдельного права: входит в «…»» или «—» (такого действия в разделе нет).
/// Кнопок без действия нет.
///
/// Раскладка кодов по клеткам — ОДНА константа [kPermissionMatrix]. Сторож
/// (test/p5d_roles_client_test.dart, группа «матрица прав (5.8)»): каждый
/// код мастер-списка (`kAssignablePermissions`) стоит ровно в одной клетке,
/// и в матрице нет кодов вне мастер-списка.
library;

/// Столбец матрицы — действие.
enum MatrixAction {
  view('Просмотр'),
  create('Создание'),
  edit('Правка'),
  cancel('Аннулирование'),
  confirm('Подтверждение'),
  export('Экспорт'),
  print('Печать'),
  refund('Возврат'),
  finance('Финансы'),
  staff('Сотрудники'),
  settings('Настройки');

  const MatrixAction(this.label);

  final String label;

  /// Подпись под заголовком столбца. «Экспорт» и «печать» — ограничение
  /// интерфейса: правила видят только чтение, кто читает — тот может
  /// сохранить и напечатать (ТЗ раздел 0). Исключение — номерной бланк
  /// анализа: его выдачу проверяют правила (своя клетка, [kMatrixRulesPrint]).
  String? get note => switch (this) {
    MatrixAction.export || MatrixAction.print => 'ограничение интерфейса',
    _ => null,
  };
}

/// Строка матрицы — раздел.
class PermissionMatrixRow {
  const PermissionMatrixRow(
    this.section, {
    this.codes = const <MatrixAction, String>{},
    this.notes = const <MatrixAction, String>{},
  });

  final String section;

  /// Клетки с кодом права.
  final Map<MatrixAction, String> codes;

  /// Клетки БЕЗ отдельного кода, но с действием: куда оно входит.
  final Map<MatrixAction, String> notes;
}

/// Подпись клетки «печать» у номерного бланка анализа: выдачу бланка
/// проверяют правила (счётчик номеров и запись выдачи), а не только экран.
const String kMatrixRulesPrint = 'проверяют правила';

/// Раскладка кодов по клеткам. Каждый код — ровно в одной клетке.
const List<PermissionMatrixRow> kPermissionMatrix = <PermissionMatrixRow>[
  PermissionMatrixRow('Дашборд', codes: {MatrixAction.view: 'dashboard.view'}),
  PermissionMatrixRow(
    'Пациенты',
    codes: {
      MatrixAction.view: 'patients.read',
      MatrixAction.create: 'patients.create',
      MatrixAction.edit: 'patients.update',
    },
    notes: {MatrixAction.print: 'входит в «Пациенты: просмотр»'},
  ),
  PermissionMatrixRow(
    'Визиты (регистратура)',
    codes: {
      MatrixAction.view: 'visits.read',
      MatrixAction.create: 'visits.create',
      MatrixAction.edit: 'visits.update',
    },
  ),
  PermissionMatrixRow(
    'Назначения',
    codes: {
      MatrixAction.view: 'orders.read',
      MatrixAction.create: 'orders.write',
    },
    notes: {MatrixAction.cancel: 'входит в «Назначения: оформление»'},
  ),
  PermissionMatrixRow(
    'Приёмы врача',
    codes: {
      MatrixAction.view: 'encounters.read',
      MatrixAction.create: 'encounters.write',
    },
    notes: {MatrixAction.print: 'входит в «Приёмы врача: просмотр»'},
  ),
  PermissionMatrixRow(
    'Анализы',
    codes: {
      MatrixAction.view: 'analyses.read',
      MatrixAction.create: 'analyses.write',
      MatrixAction.confirm: 'analyses.approve',
    },
    notes: {
      MatrixAction.cancel: 'входит в «Анализы: ввод результатов»',
      MatrixAction.print:
          'входит в «Анализы: просмотр»; номерной бланк — $kMatrixRulesPrint',
    },
  ),
  PermissionMatrixRow(
    'Анализы — проверка',
    codes: {MatrixAction.confirm: 'analyses.verify'},
  ),
  PermissionMatrixRow(
    'Нормы (референсы)',
    codes: {MatrixAction.confirm: 'lab.refs.approve'},
  ),
  PermissionMatrixRow(
    'Справочники',
    codes: {MatrixAction.edit: 'catalog.manage'},
  ),
  PermissionMatrixRow(
    'Фиброскан',
    codes: {
      MatrixAction.view: 'fibroscan.read',
      MatrixAction.create: 'fibroscan.write',
    },
    notes: {
      MatrixAction.print: 'входит в «Фиброскан: просмотр»',
      MatrixAction.export: 'входит в «Фиброскан: просмотр»',
    },
  ),
  PermissionMatrixRow(
    'Вложения',
    codes: {
      MatrixAction.view: 'attachments.read',
      MatrixAction.create: 'attachments.write',
    },
  ),
  PermissionMatrixRow(
    'Склад',
    codes: {
      MatrixAction.view: 'inventory.read',
      MatrixAction.edit: 'inventory.manage',
      MatrixAction.cancel: 'inventory.write_off',
    },
  ),
  PermissionMatrixRow(
    'Услуги и прайс',
    codes: {
      MatrixAction.view: 'services.read',
      MatrixAction.edit: 'services.manage',
    },
  ),
  PermissionMatrixRow(
    'Касса',
    codes: {
      MatrixAction.view: 'payments.read',
      MatrixAction.create: 'payments.create',
      MatrixAction.refund: 'payments.refund',
      MatrixAction.finance: 'payments.discount',
    },
    notes: {MatrixAction.print: 'чек — входит в «Касса: приём оплаты»'},
  ),
  PermissionMatrixRow(
    'Касса — остаток и сторно',
    codes: {MatrixAction.edit: 'cash.adjust'},
  ),
  PermissionMatrixRow(
    'Касса — без открытой смены',
    codes: {MatrixAction.finance: 'cash.override'},
  ),
  PermissionMatrixRow('ККМ', codes: {MatrixAction.finance: 'kkm.manage'}),
  PermissionMatrixRow(
    'Финансы',
    codes: {
      MatrixAction.view: 'finance.view',
      MatrixAction.export: 'finance.export',
    },
    notes: {MatrixAction.print: 'входит в «Финансы: выгрузка»'},
  ),
  PermissionMatrixRow(
    'Выработка',
    codes: {MatrixAction.finance: 'payroll.manage'},
  ),
  PermissionMatrixRow('Отчёты', codes: {MatrixAction.view: 'reports.view'}),
  PermissionMatrixRow(
    'Наблюдение',
    codes: {MatrixAction.view: 'followup.view'},
  ),
  PermissionMatrixRow(
    'Журнал изменений',
    codes: {MatrixAction.view: 'audit.read'},
  ),
  PermissionMatrixRow(
    'Сотрудники',
    codes: {MatrixAction.staff: 'staff.manage'},
  ),
  PermissionMatrixRow(
    'Настройки клиники',
    codes: {MatrixAction.settings: 'settings.manage'},
  ),
];

/// Все коды матрицы (с повторами, если они есть — их ловит сторож).
List<String> permissionMatrixCodes([
  List<PermissionMatrixRow> matrix = kPermissionMatrix,
]) => <String>[for (final r in matrix) ...r.codes.values];
