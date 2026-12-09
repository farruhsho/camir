import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/formatters.dart';
import '../../audit/data/audit_repository.dart';
import '../application/rejected_write.dart';
import '../domain/cash_expense.dart';
import '../domain/expense_category.dart';
import '../domain/payment.dart' show kPayMethodLabels;
import 'cash_docs.dart';
import 'cash_register_repository.dart';
import 'payments_repository.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/server_ack.dart';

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
  (ref) => ExpensesRepository(
    FirebaseFirestore.instance,
    registers: ref.watch(cashRegisterRepositoryProvider),
  ),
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
  ExpensesRepository(this._db, {CashRegisterRepository? registers})
    : _registers = registers ?? CashRegisterRepository(_db);

  final FirebaseFirestore _db;
  final CashRegisterRepository _registers;

  static String _clinic() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      throw const PaymentException('Клиника не выбрана — войдите заново.');
    }
    return c;
  }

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

  /// Оформляет расход по статье [category]. [amount] > 0. [description]
  /// сохраняем только непустой. [method] — один из [kPayMethods].
  ///
  /// Остаток в денежном ящике уменьшает только расход, оплаченный НАЛИЧНЫМИ:
  /// карта и перевод физически деньги из кассы не вынимают (расчёт — в
  /// `CashSummary`). Но СМЕНА нужна при любом способе (правило
  /// `cash_expenses`): раньше расход картой проводился без смены и не
  /// попадал ни в одну сверку — «нет смены — нет денег» было «нет смены —
  /// только наличных».
  ///
  /// [overrideReason] — расход при закрытой кассе по праву `cash.override`
  /// (от 10 символов); при открытой смене не используется.
  ///
  /// Выплата процента сюда НЕ идёт: она уходит одним пакетом с отметкой
  /// начисления (`PayrollRepository`), а обычный расход со ссылкой на
  /// начисление правила отклонят.
  Future<void> addExpense({
    required num amount,
    required String category,
    String? description,
    required String method,
    String? overrideReason,
  }) async {
    final lock = await _registers.lockForMoney(
      overrideReason: overrideReason,
      rights: const <String>['payments.create'],
    );
    final clinic = _clinic();
    final doc = buildExpenseDoc(
      clinicId: clinic,
      amount: amount,
      category: category,
      description: description,
      method: method,
      day: PaymentsRepository.todayIso(),
      lock: lock,
      createdBy: FirebaseAuth.instance.currentUser?.uid,
      serverTime: FieldValue.serverTimestamp(),
    );
    final cat = doc['category'] as String;
    final desc = doc['description'] as String?;
    final tail = lock.isOverride
        ? ' · без смены (исключение): ${lock.overrideReason}'
        : '';
    final DocumentReference<Map<String, dynamic>> ref;
    // При отсутствии связи запись в очереди и уйдёт сама — запись журнала
    // ставится в ту же очередь. Раньше WriteNotConfirmed пролетал мимо
    // logAudit, и денежная операция не оставляла в журнале ни следа.
    final money = formatMoney(amount.toString());
    final how = kPayMethodLabels[method] ?? method;
    try {
      ref = await addConfirmed(
        _expenses,
        doc,
        what: 'расход',
        // Как у изъятия: расход без связи, отклонённый сервером ПОЗЖЕ (смену
        // закрыли на другом месте), раньше исчезал молча.
        onRejected: rejectedMoneyWrite(
          operation: 'expense_rejected',
          entity: 'cash_expense',
          clinicId: clinic,
          summary:
              'Расход $money · $cat ($how) НЕ принят сервером после '
              'восстановления связи (смену, вероятно, уже закрыли). '
              '${method == 'cash' ? 'Наличные выданы' : 'Расход оплачен'}, а '
              'записи нет — оформите расход заново в открытой смене или '
              'объясните расхождение при сверке.$tail',
          changes: <String, dynamic>{
            'amount': amount,
            'category': cat,
            'method': method,
            'shift_id': lock.shiftId,
            if (lock.isOverride) 'override_reason': lock.overrideReason,
          },
        ),
      );
    } on WriteNotConfirmed {
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'cash_expense',
          action: lock.isOverride ? 'override' : 'create',
          summary:
              'Расход ${formatMoney(amount.toString())} · $cat '
              '(без связи, ожидает отправки)$tail',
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
      action: lock.isOverride ? 'override' : 'create',
      summary: desc != null
          ? 'Расход ${formatMoney(amount.toString())} · $cat · $desc$tail'
          : 'Расход ${formatMoney(amount.toString())} · $cat$tail',
      changes: lock.isOverride
          ? <String, dynamic>{'override_reason': lock.overrideReason}
          : null,
    );
  }

  /// Расходы смены [shiftId] по ссылке (два равенства — индекс не нужен).
  Future<List<CashExpense>> forShift(String shiftId) async {
    final snap = await _expenses
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('shift_id', isEqualTo: shiftId)
        .get();
    return _parse(snap);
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
