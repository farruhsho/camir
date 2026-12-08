import 'dart:io';

import 'package:cadmir/features/audit/domain/all_clinics_audit.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/audit/presentation/audit_changes_text.dart';
import 'package:cadmir/features/audit/presentation/audit_log_screen.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter_test/flutter_test.dart';

/// Экран журнала фазы 5б (ТЗ 5.10, 7): русские поля, права «добавлены /
/// сняты», список из двух — не переход, старые «было/стало» — парой, «Все
/// клиники» у владельца: слияние по времени и честные пометки.

AuditEntry _e(String id, DateTime? at, {String clinic = 'c1'}) => AuditEntry(
  id: id,
  module: 'staff',
  entity: 'staff',
  action: 'update',
  createdAt: at,
  clinicId: clinic,
);

void main() {
  test('старые записи «disable» (до 5б): русская подпись, красный бейдж, поиск', () {
    // Ревью 5б: код 'disable' убрали из словаря — старые отключения и
    // включения показали бы латиницу, нейтральный бейдж и не нашлись бы
    // поиском по «Отключение».
    const e = AuditEntry(
      id: 'old',
      module: 'staff',
      entity: 'staff',
      action: 'disable',
      createdAt: null,
      clinicId: 'c1',
    );
    expect(e.actionLabel, isNot('disable'));
    expect(e.actionLabel, contains('Отключение'));
    expect(auditActionBadgeKind('disable'), BadgeKind.danger);
    expect(auditEntryMatches(e, 'отключение'), isTrue);
    // Новые коды — как были.
    expect(auditActionBadgeKind('block'), BadgeKind.danger);
    expect(auditActionBadgeKind('unblock'), BadgeKind.success);
  });

  group('«Изменения» записи', () {
    test('русские названия полей вместо кодов', () {
      expect(auditFieldLabel('permissions'), 'Права');
      expect(auditFieldLabel('salary_percent'), 'Ставка процента');
      expect(auditFieldLabel('disabled_kind'), 'Вид отключения');
      expect(auditFieldLabel('modules'), 'Модули');
      // Настройки клиники — из их словаря.
      expect(auditFieldLabel('inn'), 'ИНН');
      // Неизвестное — код как есть (расследуемо), а не пусто.
      expect(auditFieldLabel('zzz_new'), 'zzz_new');
    });

    test('права — «добавлены: …; сняты: …» русскими подписями', () {
      final text = auditChangeText('permissions', <String, Object?>{
        'from': <Object?>['payments.create', 'payments.refund'],
        'to': <Object?>['payments.create', 'audit.read'],
      });
      expect(
        text,
        'добавлены: ${kPermissionLabels['audit.read']}; '
        'сняты: ${kPermissionLabels['payments.refund']}',
      );
      expect(text.contains('payments.'), isFalse);
      expect(
        auditChangeText('permissions', <String, Object?>{
          'from': null,
          'to': <Object?>['audit.read'],
        }),
        'добавлены: ${kPermissionLabels['audit.read']}',
      );
    });

    test('список из двух элементов — не переход', () {
      // До 5б права «касса, возврат» читались как «касса → возврат».
      final text = auditChangeText('permissions', <Object?>[
        'payments.create',
        'payments.refund',
      ]);
      expect(text.contains('→'), isFalse);
      expect(text, contains(kPermissionLabels['payments.create']!));
      expect(text, contains(kPermissionLabels['payments.refund']!));
      expect(auditChangeText('tags', <Object?>['a', 'b']), 'a, b');
      expect(auditPairOf(<Object?>['a', 'b']), isNull);
    });

    test('старые записи «было/стало» — парой; новые from/to — парой', () {
      expect(
        auditChangeText('result', <String, Object?>{
          'было': '900',
          'стало': '40',
        }),
        '900 → 40',
      );
      expect(
        auditChangeText('salary_percent', <String, Object?>{
          'from': 20,
          'to': null,
        }),
        '20% → —',
      );
      expect(
        auditChangeText('disabled', <String, Object?>{
          'from': false,
          'to': true,
        }),
        'нет → да',
      );
      expect(
        auditChangeText('disabled_kind', <String, Object?>{
          'from': null,
          'to': 'blocked',
        }),
        '— → заблокирован',
      );
      // Карта с посторонними ключами — не пара.
      expect(auditPairOf(<String, Object?>{'from': 1, 'note': 'x'}), isNull);
    });

    test('модули — «включены / выключены»', () {
      final t = auditChangeText('modules', <String, Object?>{
        'from': <Object?>['patients'],
        'to': <Object?>['patients', 'payments'],
      });
      expect(t, startsWith('включены: '));
      expect(t.contains('выключены'), isFalse);
    });

    test('сеанс записи — время входа', () {
      expect(auditSessionText('u1__0'), startsWith('от '));
      expect(auditSessionText('мусор'), 'мусор');
    });
  });

  group('«Все клиники»: слияние и пометки', () {
    final t0 = DateTime(2026, 12, 8, 12);
    DateTime at(int min) => t0.subtract(Duration(minutes: min));

    test('слияние по времени, свежие сверху; неподтверждённые — первыми', () {
      final a = ClinicAuditFeed(
        clinicId: 'c1',
        clinicName: 'Цадмир',
        entries: [_e('a1', at(1)), _e('a2', at(10)), _e('a3', at(30))],
      );
      final b = ClinicAuditFeed(
        clinicId: 'ibs',
        clinicName: 'Ибн Сина',
        entries: [
          _e('b0', null, clinic: 'ibs'),
          _e('b1', at(5), clinic: 'ibs'),
        ],
      );
      expect(mergeClinicAudit([a, b]).map((e) => e.id), <String>[
        'b0',
        'a1',
        'b1',
        'a2',
        'a3',
      ]);
    });

    test('прочитано всё — пометок нет, граница — нет', () {
      final a = ClinicAuditFeed(
        clinicId: 'c1',
        clinicName: 'Цадмир',
        entries: [_e('a1', at(1))],
      );
      expect(allClinicsNotes([a]), isEmpty);
      expect(allClinicsHorizon([a]), isNull);
    });

    test('прочитаны не все — честная пометка по клинике и граница полноты', () {
      final busy = ClinicAuditFeed(
        clinicId: 'c1',
        clinicName: 'Цадмир',
        entries: [_e('a1', at(1)), _e('a2', at(10))],
        hasMore: true,
      );
      final quiet = ClinicAuditFeed(
        clinicId: 'ibs',
        clinicName: 'Ибн Сина',
        entries: [_e('b1', at(100), clinic: 'ibs')],
      );
      final failed = const ClinicAuditFeed(
        clinicId: 'eye',
        clinicName: 'Глаз',
        failed: true,
      );
      final notes = allClinicsNotes([busy, quiet, failed]);
      expect(notes, hasLength(2));
      expect(notes[0], contains('«Цадмир»: прочитаны не все'));
      expect(notes[0], contains('последние 2'));
      expect(notes[1], contains('«Глаз»: журнал не прочитан'));
      // Старше 10 минут назад у «Цадмир» могут быть непрочитанные записи.
      expect(allClinicsHorizon([busy, quiet, failed]), at(10));
    });

    test('упавшее «Загрузить ещё»: прочитанное в ленте, пометка не врёт, '
        'кнопка повторяет', () {
      // Ревью 5б: clinicPage при сбое сохраняет прочитанное и курсор и
      // ставит failed. Пометка говорила «записей этой клиники в ленте нет»
      // над 200 её строками, а кнопка пропадала.
      final failedMore = ClinicAuditFeed(
        clinicId: 'c1',
        clinicName: 'Цадмир',
        entries: [_e('a1', at(1)), _e('a2', at(10))],
        hasMore: true,
        cursor: 'k1',
        failed: true,
      );
      final notes = allClinicsNotes([failedMore]);
      expect(notes, hasLength(1));
      expect(notes.single, contains('прочитаны последние 2'));
      expect(notes.single, contains('дальше чтение не удалось'));
      expect(notes.single, isNot(contains('Записей этой клиники в ленте нет')));
      expect(mergeClinicAudit([failedMore]).map((e) => e.id), ['a1', 'a2']);
      expect(clinicFeedWantsMore(failedMore), isTrue);
      expect(allClinicsHorizon([failedMore]), at(10));
      // Пустая упавшая — «нет записей», и тоже повторяется кнопкой.
      const failedEmpty = ClinicAuditFeed(
        clinicId: 'eye',
        clinicName: 'Глаз',
        failed: true,
      );
      expect(allClinicsNotes([failedEmpty]).single,
          contains('Записей этой клиники в ленте нет'));
      expect(clinicFeedWantsMore(failedEmpty), isTrue);
      // Прочитанная до конца — не дочитывается.
      final done = ClinicAuditFeed(
        clinicId: 'ibs',
        clinicName: 'Ибн Сина',
        entries: [_e('b1', at(5), clinic: 'ibs')],
      );
      expect(clinicFeedWantsMore(done), isFalse);
      // Повтор удался — пометка о сбое уходит (append снимает failed).
      final retried = failedMore.append([_e('a3', at(20))], hasMore: false);
      expect(retried.failed, isFalse);
      expect(allClinicsNotes([retried]), isEmpty);
    });

    test('экран дочитывает и кнопку показывает по clinicFeedWantsMore', () {
      // Сторож исходника: прежнее `f.hasMore && !f.failed` пропускало
      // упавшую клинику.
      final src = File(
        'lib/features/audit/presentation/audit_log_screen.dart',
      ).readAsStringSync();
      expect(src, isNot(contains('f.hasMore && !f.failed')));
      expect(RegExp(r'clinicFeedWantsMore').allMatches(src).length, 2);
    });

    test('«Загрузить ещё» дописывает порцию к прочитанному', () {
      final f = ClinicAuditFeed(
        clinicId: 'c1',
        clinicName: 'Цадмир',
        entries: [_e('a1', at(1))],
        hasMore: true,
        cursor: 'k1',
      );
      final next = f.append([_e('a2', at(2))], hasMore: false, cursor: 'k2');
      expect(next.entries.map((e) => e.id), <String>['a1', 'a2']);
      expect(next.hasMore, isFalse);
      expect(next.cursor, 'k2');
      expect(allClinicsNotes([next]), isEmpty);
      expect(kAllClinicsAuditPage, 200);
    });
  });

  test('новые действия журнала подписаны по-русски', () {
    expect(auditActionLabel('block'), 'Блокировка');
    expect(auditActionLabel('deactivate'), 'Деактивация');
    expect(auditActionLabel('unblock'), 'Разблокировка');
    expect(auditModuleLabel('audit'), 'Журнал изменений');
  });

  test('запись журнала читает поля 5б', () {
    final e = AuditEntry.fromMap(<String, dynamic>{
      'id': 'x',
      'module': 'staff',
      'entity': 'staff',
      'action': 'block',
      'clinic_id': 'c1',
      'reason': 'нарушение',
      'session_id': 'u1__5',
      'section': '/staff',
      'user_agent': 'Chrome',
      'build_id': 'abc',
    });
    expect(e.clinicId, 'c1');
    expect(e.reason, 'нарушение');
    expect(e.sessionId, 'u1__5');
    expect(e.section, '/staff');
    expect(e.userAgent, 'Chrome');
    expect(e.buildId, 'abc');
  });
}
