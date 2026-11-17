import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/formatters.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/cash_expense.dart';
import '../domain/expense_category.dart';
import 'open_shift.dart';
import 'payments_repository.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/server_ack.dart';
import '../domain/payment.dart';

/// Встроенные статьи затрат — показываются в выпадашке всегда. UI объединяет их
/// с пользовательскими статьями из [ExpensesRepository.categories] (без
/// дублей). Read-only: в Firestore не сидируются.
const List<String> kDefaultExpenseCategories = <String>[
  'Аренда',
  'Зарплата',
  'Коммунальные',
  'Расходные материалы',
  'Реклама',
  'Налоги',
  'Прочее',
];

final expensesRepositoryProvider = Provider<ExpensesRepository>(
  (ref) => ExpensesRepository(FirebaseFirestore.instance),
);

/// Расходы, оформленные СЕГОДНЯ (по полю `day`), свежие сверху — расход из
/// сегодняшней кассы. Живая подписка, как и остальные источники расчёта кассы:
/// иначе сводка на экране собиралась бы из данных разной свежести.
final todayExpensesProvider = StreamProvider<List<CashExpense>>(
  (ref) => ref.watch(expensesRepositoryProvider).watchExpensesToday(),
);

/// Пользовательские статьи затрат клиники (по алфавиту). UI объединяет их с
/// [kDefaultExpenseCategories] для выпадашки.
final expenseCategoriesProvider = FutureProvider<List<ExpenseCategory>>(
  (ref) => ref.watch(expensesRepositoryProvider).categories(),
);

/// Расходы кассы «Цадмир» и статьи затрат в **Firestore** (коллекции
/// `cash_expenses`, `expense_categories`). Ключи snake_case. Валюта — KGS «сом».
/// Учёт append-only: расход править/удалять нельзя. Дневной день (`day`) берём
/// из [PaymentsRepository.todayIso] — единый формат по всей кассе. Остаток в
/// денежном ящике уменьшают только НАЛИЧНЫЕ расходы (`method == cash`);
/// безналичный расход влияет на прибыль, но не на сверку смены.
class ExpensesRepository {
  ExpensesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _expenses =>
      _db.collection('cash_expenses');
  CollectionReference<Map<String, dynamic>> get _cats =>
      _db.collection('expense_categories');

  /// Запрос «расходы за сегодня» — общий для чтения и подписки.
  Query<Map<String, dynamic>> _todayQuery() => _expenses
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: PaymentsRepository.todayIso());

  static List<CashExpense> _parse(QuerySnapshot<Map<String, dynamic>> snap) {
    final items = snap.docs
        .map((d) => CashExpense.fromMap({...d.data(), 'id': d.id}))
        .toList();
    items.sort((a, b) {
      final ax = a.createdAt;
      final bx = b.createdAt;
      if (ax == null && bx == null) return 0;
      if (ax == null) return 1;
      if (bx == null) return -1;
      return bx.compareTo(ax);
    });
    return items;
  }

  /// Расходы за сегодня (по полю `day`), свежие сверху. Сортировка на клиенте
  /// по времени создания (как у изъятий).
  Future<List<CashExpense>> expensesToday() async =>
      _parse(await _todayQuery().get());

  /// Живая подписка на сегодняшние расходы.
  Stream<List<CashExpense>> watchExpensesToday() =>
      _todayQuery().snapshots().map(_parse);

  /// Расходы за период (обе границы включительно). Индекс `(clinic_id, day)`
  /// уже есть — диапазон по строковому ISO-дню новых индексов не требует.
  Future<List<CashExpense>> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _expenses
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .limit(limit)
        .get();
    return _parse(snap);
  }

  /// Оформляет расход по статье [category]. [amount] > 0 (защита и на уровне
  /// репозитория). [description] сохраняем только непустой. [method] — один из
  /// [kPayMethods] (передаёт экран, по умолчанию наличные).
  ///
  /// Остаток в денежном ящике уменьшает только расход, оплаченный НАЛИЧНЫМИ:
  /// карта и перевод физически деньги из кассы не вынимают (расчёт — в
  /// `CashSummary`). Расход штампуется `shift_id` открытой смены.
  static String? _blankToNull(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  Future<void> addExpense({
    required num amount,
    required String category,
    String? description,
    required String method,

    /// Начисление, выплатой по которому является этот расход.
    ///
    /// Нужно ПРАВИЛАМ: выплатной расход разрешён держателю `dashboard.view`
    /// (директору, который начислил) только по ссылке на существующее
    /// начисление и ровно на его сумму. Для обычных хозяйственных расходов
    /// остаётся `null`.
    String? payrollRunId,
  }) async {
    if (amount <= 0) {
      throw ArgumentError.value(amount, 'amount', 'Сумма должна быть больше 0');
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final cat = category.trim();
    final desc = description?.trim();
    final hasDesc = desc != null && desc.isNotEmpty;
    final day = PaymentsRepository.todayIso();
    final shiftId = await openShiftId(
      _db,
      clinicId: ClinicScope.current,
      day: day,
    );
    // Расход НАЛИЧНЫМИ уходит из ящика — только в открытой смене. Расход
    // картой или переводом ящика не касается и смены не требует.
    if (shiftId == null && method == kPayCash) {
      throw const PaymentException(kNoShiftMessage);
    }
    final DocumentReference<Map<String, dynamic>> ref;
    // При отсутствии связи запись в очереди и уйдёт сама — запись журнала
    // ставится в ту же очередь. Раньше WriteNotConfirmed пролетал мимо
    // logAudit, и денежная операция не оставляла в журнале ни следа.
    try {
      ref = await addConfirmed(_expenses, <String, dynamic>{
        'clinic_id': ClinicScope.current,
        'amount': amount,
        'category': cat,
        if (hasDesc) 'description': desc,
        'method': method,
        'day': day,
        'shift_id': ?shiftId,
        'payroll_run_id': ?_blankToNull(payrollRunId),
        'created_by': uid,
        'created_at': FieldValue.serverTimestamp(),
      }, what: 'расход');
    } on WriteNotConfirmed {
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'cash_expense',
          action: 'create',
          summary:
              'Расход ${formatMoney(amount.toString())} · $cat '
              '(без связи, ожидает отправки)',
        ),
      );
      rethrow;
    }
    // Расход наличными уменьшает ящик так же, как изъятие: неподтверждённая
    // запись превратится в недостачу при сверке смены.
    await logAudit(
      module: 'payments',
      entity: 'cash_expense',
      entityId: ref.id,
      action: 'create',
      summary: hasDesc
          ? 'Расход ${formatMoney(amount.toString())} · $cat · $desc'
          : 'Расход ${formatMoney(amount.toString())} · $cat',
    );
  }

  /// Пользовательские статьи затрат клиники по алфавиту (RU-aware, без учёта
  /// регистра). Запрос по одному полю `clinic_id` (авто-индекс), сортировка на
  /// клиенте. Встроенные статьи ([kDefaultExpenseCategories]) НЕ сидируются —
  /// их подмешивает UI.
  Future<List<ExpenseCategory>> categories() async {
    final snap = await _cats
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .get();
    final items = snap.docs
        .map((d) => ExpenseCategory.fromMap({...d.data(), 'id': d.id}))
        .toList();
    items.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return items;
  }

  /// Добавляет пользовательскую статью затрат. Пустое имя — ошибка. Дубли (по
  /// имени без учёта регистра относительно уже сохранённых) молча пропускаем.
  Future<void> addCategory(String name) async {
    final n = name.trim();
    if (n.isEmpty) {
      throw ArgumentError.value(
        name,
        'name',
        'Название статьи не может быть пустым',
      );
    }
    final existing = await categories();
    final lower = n.toLowerCase();
    if (existing.any((c) => c.name.toLowerCase() == lower)) {
      return; // уже есть такая статья — ничего не делаем
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = await _cats.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'name': n,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'payments',
      entity: 'expense_category',
      entityId: ref.id,
      action: 'create',
      summary: 'Добавлена статья затрат · $n',
    );
  }
}
