import 'package:cloud_firestore/cloud_firestore.dart';

/// Статья затрат кассы «Цадмир» (коллекция Firestore `expense_categories`).
///
/// Простой immutable-класс. Пользовательские статьи хранятся в клинике; в
/// выпадашке расхода UI объединяет их со встроенным списком
/// `kDefaultExpenseCategories`. Append-only (правку/удаление не предполагаем).
class ExpenseCategory {
  const ExpenseCategory({
    required this.id,
    required this.name,
    this.createdBy,
    this.createdAt,
  });

  final String id;

  /// Название статьи (уникально в пределах клиники без учёта регистра).
  final String name;

  final String? createdBy;
  final DateTime? createdAt;

  factory ExpenseCategory.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    return ExpenseCategory(
      id: map['id']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      createdBy: str(map['created_by']),
      createdAt: ts(map['created_at']),
    );
  }
}
