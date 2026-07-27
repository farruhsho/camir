import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/formatters.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/cash_expense.dart';
import '../domain/expense_category.dart';
import 'payments_repository.dart';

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

/// Расходы наличных, оформленные СЕГОДНЯ (по полю `day`), свежие сверху —
/// расход из сегодняшней кассы.
final todayExpensesProvider = FutureProvider<List<CashExpense>>(
  (ref) => ref.watch(expensesRepositoryProvider).expensesToday(),
);

/// Пользовательские статьи затрат клиники (по алфавиту). UI объединяет их с
/// [kDefaultExpenseCategories] для выпадашки.
final expenseCategoriesProvider = FutureProvider<List<ExpenseCategory>>(
  (ref) => ref.watch(expensesRepositoryProvider).categories(),
);

/// Расходы кассы «Цадмир» и статьи затрат в **Firestore** (коллекции
/// `cash_expenses`, `expense_categories`). Ключи snake_case. Валюта — KGS «сом».
/// Учёт append-only: расход править/удалять нельзя. Дневной день (`day`) берём
/// из [PaymentsRepository.todayIso] — единый формат по всей кассе. Расход
/// уменьшает остаток «В кассе» на всю сумму; `method` пишется только для
/// отчётности.
class ExpensesRepository {
  ExpensesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _expenses =>
      _db.collection('cash_expenses');
  CollectionReference<Map<String, dynamic>> get _cats =>
      _db.collection('expense_categories');

  /// Расходы за сегодня (по полю `day`), свежие сверху. Запрос по
  /// `clinic_id` + `day` (single/составной индекс), сортировка на клиенте по
  /// времени создания (как у изъятий).
  Future<List<CashExpense>> expensesToday() async {
    final snap = await _expenses
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isEqualTo: PaymentsRepository.todayIso())
        .get();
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

  /// Оформляет расход наличных по статье [category]. [amount] > 0 (защита и на
  /// уровне репозитория). [description] сохраняем только непустой. [method] —
  /// один из [kPayMethods] (передаёт экран, по умолчанию наличные) — пишется
  /// для отчётности, из остатка кассы вычитается вся [amount].
  Future<void> addExpense({
    required num amount,
    required String category,
    String? description,
    required String method,
  }) async {
    if (amount <= 0) {
      throw ArgumentError.value(amount, 'amount', 'Сумма должна быть больше 0');
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final cat = category.trim();
    final desc = description?.trim();
    final hasDesc = desc != null && desc.isNotEmpty;
    final ref = await _expenses.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'amount': amount,
      'category': cat,
      if (hasDesc) 'description': desc,
      'method': method,
      'day': PaymentsRepository.todayIso(),
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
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
