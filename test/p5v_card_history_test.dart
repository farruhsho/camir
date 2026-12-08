import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/staff/presentation/staff_card_extras.dart';
import 'package:flutter_test/flutter_test.dart';

/// Карточка сотрудника, фаза 5в (ТЗ 5.3): строка «Истории изменений» —
/// журнал клиники по `entity_id` сотрудника.
void main() {
  test('строка истории изменений: действие, кратко, когда, кто', () {
    final e = AuditEntry(
      id: 'a1',
      module: 'staff',
      entity: 'staff',
      entityId: 'u1',
      action: 'invite_sent',
      summary: 'Отправлено письмо-приглашение: «Кассир»',
      createdBy: 'boss',
      createdByName: 'Супер Админ',
      createdAt: DateTime(2026, 12, 9, 10, 5),
    );
    expect(
      staffChangeLine(e),
      '${e.actionLabel}: Отправлено письмо-приглашение: «Кассир» · '
      '09.12.2026 10:05 · Супер Админ',
    );
  });

  test('без краткого описания и имени — действие и uid автора', () {
    final e = AuditEntry(
      id: 'a2',
      module: 'staff',
      entity: 'staff',
      action: 'update',
      createdBy: 'boss',
    );
    expect(staffChangeLine(e), '${e.actionLabel} · — · boss');
  });
}
