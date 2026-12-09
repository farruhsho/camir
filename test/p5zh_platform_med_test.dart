// ignore_for_file: subtype_of_sealed_class

import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_session.dart';
import 'package:cadmir/core/auth/platform_med_access.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/error_messages.dart';
import 'package:cadmir/core/widgets/app_shell.dart'
    show kOffMenuRoutePermissions, kRouteModule;
import 'package:cadmir/core/widgets/async_value_widget.dart';
import 'package:cadmir/features/access_log/data/access_log_repository.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/attachments/data/attachments_repository.dart';
import 'package:cadmir/features/audit/data/audit_repository.dart';
import 'package:cadmir/features/audit/data/audit_writer.dart';
import 'package:cadmir/features/audit/domain/all_clinics_audit.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinic_settings/data/clinic_settings_repository.dart';
import 'package:cadmir/features/clinic_settings/domain/clinic_settings.dart';
import 'package:cadmir/features/clinic_settings/presentation/platform_med_access_card.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/encounters/data/encounters_repository.dart';
import 'package:cadmir/features/fibroscan/data/fibroscan_repository.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/finance_repository.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart'
    show kSecInvoices, kSecVisits;
import 'package:cadmir/features/lab_docs/data/lab_documents_repository.dart';
import 'package:cadmir/features/notices/data/notices_repository.dart';
import 'package:cadmir/features/patients/data/patients_repository.dart';
import 'package:cadmir/features/payments/data/awaiting_visits_repository.dart';
import 'package:cadmir/features/payments/data/cash_register_repository.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/data/invoices_repository.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/platform_marks.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/platform_marks_ui.dart';
import 'package:cadmir/features/staff/presentation/staff_card_extras.dart';
import 'package:cadmir/features/therapy/data/courses_repository.dart';
import 'package:cadmir/features/visit_journal/data/visit_journal_repository.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Фаза 5ж «Ибн Сина» (PHASE5_TZ 4.7, 5.11, 5.12, 7 «5ж — готово, когда»):
/// медданные клиники владельцу платформы — только по разрешению её
/// супер-админа. Клиентская часть:
///  * что «закрыто» и кому (сотрудники клиник и домашняя клиника владельца —
///    никогда);
///  * экран «закрыто» вместо раздела и вместо ошибки;
///  * коллекции без разрешения НЕ запрашиваются (подставная база
///    записывает каждое обращение);
///  * журнал без разрешения — только записи о сотрудниках, ролях, клинике и
///    настройках (`module in`), «Все клиники» — с пометкой по клинике;
///  * «Финансы»: приёмы и счета не читаются, платежи — как обычно;
///  * запись разрешения — точная форма под правило `medGrantOk`;
///  * отметки «создан или повышен владельцем платформы» у супера клиники;
///  * константы клиента равны правилам (сторож проверен поломкой).

const _home = 'default';
const _ibn = 'ibn';

void _scope({
  required bool owner,
  String? current = _ibn,
  String? home = _home,
  String? grantFor,
  DateTime? grantUntil,
}) {
  ClinicScope.clear();
  ClinicScope.isPlatformAdmin = owner;
  ClinicScope.current = current;
  ClinicScope.homeClinic = home;
  ClinicScope.medGrantClinic = grantFor;
  ClinicScope.medGrantUntil = grantUntil;
}

// ── Подставная база: пишет каждое обращение ────────────────────────────────

class _Call {
  _Call(this.collection, this.method, this.args, this.named);
  final String collection;
  final String method;
  final List<Object?> args;
  final Map<Symbol, Object?> named;
  @override
  String toString() => '$collection.$method($args $named)';
}

class _RecDb implements FirebaseFirestore {
  _RecDb({this.denied = false});

  /// Запросы отвечают отказом правил (FirebaseException), а не StateError:
  /// для читателей, которые сбой раздела глотают и помечают.
  final bool denied;

  final List<_Call> log = <_Call>[];

  Set<String> get collections => {for (final c in log) c.collection};

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) {
    log.add(_Call(path, 'collection', const [], const {}));
    return _RecQuery(this, path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('обращение к базе: ${invocation.memberName}');
}

class _RecQuery implements CollectionReference<Map<String, dynamic>> {
  _RecQuery(this.db, this.name);
  final _RecDb db;
  final String name;

  @override
  dynamic noSuchMethod(Invocation i) {
    final path = name;
    final m = i.memberName.toString().replaceAll(RegExp(r'Symbol\("|"\)'), '');
    db.log.add(_Call(path, m, i.positionalArguments, i.namedArguments));
    switch (m) {
      case 'where':
      case 'orderBy':
      case 'limit':
      case 'startAfterDocument':
        return this;
      case 'get':
        return Future<QuerySnapshot<Map<String, dynamic>>>.error(
          db.denied
              ? FirebaseException(plugin: 'test', code: 'permission-denied')
              : StateError('запрос ушёл в базу: $path'),
        );
      case 'snapshots':
        return Stream<QuerySnapshot<Map<String, dynamic>>>.error(
          StateError('подписка ушла в базу: $path'),
        );
    }
    throw StateError('обращение к базе: $path.$m');
  }
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);
  final AuthUser? user;
  @override
  AuthState build() => AuthState(
    user == null ? AuthStatus.unauthenticated : AuthStatus.authenticated,
    user,
  );
}

const _owner = AuthUser(
  id: 'owner1',
  email: 'o@x.kg',
  fullName: 'Владелец',
  isSuperuser: true,
  isPlatformAdmin: true,
  clinicId: _home,
);

const _ibnSuper = AuthUser(
  id: 'super1',
  email: 's@x.kg',
  fullName: 'Супер Ибн Сина',
  isSuperuser: true,
  clinicId: _ibn,
);

class _FakeSettingsRepo implements ClinicSettingsRepository {
  final List<({String clinicId, DateTime? until})> grants = [];

  @override
  Future<bool> setPlatformMedGrant({
    required String clinicId,
    required DateTime? until,
  }) async {
    grants.add((clinicId: clinicId, until: until));
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Записывающий приёмник пакета (как у пакетного писателя журнала).
class _Sink implements AuditWriteSink {
  final Map<String, Map<String, dynamic>> sets = {};
  final Map<String, Map<String, dynamic>> updates = {};
  @override
  void set(String collection, String id, Map<String, dynamic> data) =>
      sets['$collection/$id'] = data;
  @override
  void update(String collection, String id, Map<String, dynamic> data) =>
      updates['$collection/$id'] = data;
}

String _lf(String s) => s.replaceAll('\r\n', '\n');

void main() {
  tearDown(ClinicScope.clear);

  group('что «закрыто» и кому', () {
    final now = DateTime(2026, 12, 9, 12);
    PlatformMedAccess of({
      bool owner = true,
      String? clinic = _ibn,
      String? home = _home,
      bool loaded = true,
      bool failed = false,
      DateTime? until,
    }) => platformMedAccessOf(
      isPlatformAdmin: owner,
      clinicId: clinic,
      homeClinic: home,
      settingsLoaded: loaded,
      settingsFailed: failed,
      until: until,
      now: now,
    );

    test('сотрудник клиники и владелец в домашней клинике — не касается', () {
      expect(of(owner: false).state, PlatformMedState.notApplicable);
      expect(of(owner: false, until: null).readable, isTrue);
      expect(of(clinic: _home).state, PlatformMedState.notApplicable);
    });

    test('владелец в чужой клинике: нет срока, null, прошёл — закрыто', () {
      expect(of().state, PlatformMedState.closed);
      expect(
        of(until: now).state,
        PlatformMedState.closed,
        reason: '< строгое',
      );
      expect(
        of(until: now.subtract(const Duration(minutes: 1))).state,
        PlatformMedState.closed,
      );
      final open = of(until: now.add(const Duration(hours: 1)));
      expect(open.state, PlatformMedState.open);
      expect(open.readable, isTrue);
    });

    test('настройки грузятся — ждём; не прочитались — закрыто с пометкой', () {
      expect(of(loaded: false).state, PlatformMedState.unknown);
      expect(of(loaded: false).readable, isFalse);
      final f = of(failed: true, loaded: false);
      expect(f.state, PlatformMedState.closed);
      expect(f.checkFailed, isTrue);
    });

    test('владелец без домашней клиники — чужой в любой', () {
      expect(of(home: null, clinic: _home).state, PlatformMedState.closed);
    });

    test(
      'клиника приостановлена — закрыто и при действующем сроке (ревью 5ж)',
      () {
        final a = platformMedAccessOf(
          isPlatformAdmin: true,
          clinicId: _ibn,
          homeClinic: _home,
          settingsLoaded: true,
          until: now.add(const Duration(days: 5)),
          now: now,
          clinicSuspended: true,
        );
        expect(a.state, PlatformMedState.closed);
        expect(a.suspended, isTrue);
        expect(a.readable, isFalse);
        // Сотруднику клиники и владельцу дома приостановка здесь ни при чём.
        expect(
          platformMedAccessOf(
            isPlatformAdmin: true,
            clinicId: _home,
            homeClinic: _home,
            settingsLoaded: true,
            now: now,
            clinicSuspended: true,
          ).state,
          PlatformMedState.notApplicable,
        );
      },
    );

    test('ClinicScope.medicalClosed: сотрудникам — никогда', () {
      // Сотрудник «Ибн Сина» в своей клинике, даже со странным статиком.
      _scope(owner: false, current: _ibn, home: _ibn);
      expect(ClinicScope.medicalClosed, isFalse);
      _scope(owner: false, current: _ibn, home: _home);
      expect(ClinicScope.medicalClosed, isFalse, reason: 'не владелец');
      expect(ensurePlatformMedReadable, returnsNormally);
    });

    test(
      'ClinicScope.medicalClosed: владелец — по разрешению ЭТОЙ клиники',
      () {
        _scope(owner: true, current: _home);
        expect(ClinicScope.medicalClosed, isFalse, reason: 'домашняя');
        _scope(owner: true);
        expect(
          ClinicScope.medicalClosed,
          isTrue,
          reason: 'разрешение не узнано',
        );
        expect(ensurePlatformMedReadable, throwsA(isA<PlatformMedClosed>()));
        final later = DateTime.now().add(const Duration(hours: 1));
        _scope(owner: true, grantFor: 'other', grantUntil: later);
        expect(ClinicScope.medicalClosed, isTrue, reason: 'чужое разрешение');
        _scope(
          owner: true,
          grantFor: _ibn,
          grantUntil: DateTime.now().subtract(const Duration(seconds: 1)),
        );
        expect(ClinicScope.medicalClosed, isTrue, reason: 'истекло');
        _scope(owner: true, grantFor: _ibn, grantUntil: later);
        expect(ClinicScope.medicalClosed, isFalse);
        ClinicScope.clear();
        expect(ClinicScope.medGrantClinic, isNull);
        expect(ClinicScope.medGrantUntil, isNull);
      },
    );
  });

  group('тексты: «закрыто» — не ошибка и не «Недостаточно прав»', () {
    test('friendlyError', () {
      expect(friendlyError(const PlatformMedClosed()), kPlatformMedClosedText);
      _scope(owner: true);
      final denied = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
      );
      expect(friendlyError(denied), contains(kPlatformMedClosedText));
      _scope(owner: true, current: _home);
      expect(friendlyError(denied), isNot(contains(kPlatformMedClosedText)));
    });

    test('текст ТЗ 5.11 дословно', () {
      expect(
        kPlatformMedClosedText,
        'Медданные этой клиники закрыты для владельца платформы. Доступ '
        'открывает супер-админ клиники в «Настройках клиники».',
      );
    });

    testWidgets('AsyncValueWidget: экран «закрыто», без «Повторить»', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AsyncValueWidget<int>(
              value: const AsyncValue<int>.error(
                PlatformMedClosed(),
                StackTrace.empty,
              ),
              onRetry: () {},
              builder: (_) => const Text('данные'),
            ),
          ),
        ),
      );
      expect(find.text(kPlatformMedClosedText), findsOneWidget);
      expect(find.text('Повторить'), findsNothing);
      expect(find.byIcon(Icons.error_outline), findsNothing);
    });

    test('последнее действие сотрудника у владельца без разрешения', () {
      final t = staffLastActionText(
        const AsyncValue<AuditEntry?>.error(
          PlatformMedClosed(),
          StackTrace.empty,
        ),
      );
      expect(t, kStaffLastActionMedClosed);
      expect(t, isNot(contains('нет права')));
      expect(t, isNot(contains('действий нет')));
    });
  });

  group('разделы: закрытый раздел не строится', () {
    test('каждый закрываемый раздел — настоящий маршрут оболочки', () {
      for (final r in kPlatformMedClosedRoutes.keys) {
        expect(
          kRouteModule.containsKey(r) ||
              kOffMenuRoutePermissions.containsKey(r),
          isTrue,
          reason: '$r нет среди маршрутов оболочки',
        );
      }
    });

    test('медицинские разделы закрыты, структурные и «Финансы» — нет', () {
      const closed = PlatformMedAccess(PlatformMedState.closed);
      for (final r in <String>[
        '/patients',
        '/patients/abc',
        '/analyses',
        '/fibroscan',
        '/reception',
        '/visit-journal',
        '/orders',
        '/lab',
        '/notices',
        '/followup',
        '/access-log',
        '/debts',
        '/payments',
        '/dashboard',
      ]) {
        expect(
          platformMedGateFor(r, closed),
          isA<PlatformMedClosedView>(),
          reason: r,
        );
      }
      for (final r in <String>[
        '/staff',
        '/clinic-settings',
        '/clinics',
        '/audit',
        '/finance',
        '/payroll',
        '/my-signature',
        '/inventory',
        '/icd',
        '/patientsx',
      ]) {
        expect(platformMedGateFor(r, closed), isNull, reason: r);
      }
      for (final a in <PlatformMedAccess>[
        PlatformMedAccess.notApplicable,
        PlatformMedAccess(PlatformMedState.open, until: DateTime(2100)),
      ]) {
        expect(platformMedGateFor('/patients', a), isNull);
      }
      expect(
        platformMedGateFor(
          '/patients',
          const PlatformMedAccess(PlatformMedState.unknown),
        ),
        isA<Scaffold>(),
        reason: 'пока не узнано — ожидание, не «закрыто» и не раздел',
      );
    });

    testWidgets('раздел за гейтом не строится — его запросы не уходят', (
      tester,
    ) async {
      var built = 0;
      Widget page(PlatformMedAccess a) => MaterialApp(
        home:
            platformMedGateFor('/patients', a) ??
            Builder(
              builder: (_) {
                built++;
                return const Text('картотека');
              },
            ),
      );
      await tester.pumpWidget(
        page(const PlatformMedAccess(PlatformMedState.closed)),
      );
      expect(built, 0);
      expect(find.text(kPlatformMedClosedText), findsOneWidget);
      await tester.pumpWidget(
        page(
          const PlatformMedAccess(PlatformMedState.closed, checkFailed: true),
        ),
      );
      expect(find.text(kPlatformMedUncheckedText), findsOneWidget);
      expect(built, 0);
      await tester.pumpWidget(page(PlatformMedAccess.notApplicable));
      expect(built, 1);
      expect(find.text('картотека'), findsOneWidget);
    });
  });

  group('коллекции без разрешения не запрашиваются', () {
    final range = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 9));
    final repos = <String, Future<Object?> Function(FirebaseFirestore db)>{
      'patients': (db) => PatientsRepository(db).recent(),
      'encounters': (db) => EncountersRepository(db).listForPatient('p1'),
      'attachments': (db) => AttachmentsRepository(db).forPatient('p1'),
      'analyses': (db) => AnalysesRepository(db).list(),
      'fibroscan': (db) => FibroscanRepository(db).list(),
      'emergency_notices': (db) => NoticesRepository(db).list(),
      'treatment_courses': (db) => CoursesRepository(db).openAndRecent(),
      'visits': (db) => VisitRepository(db).listToday(),
      'visits (журнал посещений)': (db) =>
          VisitJournalRepository(db).periodPage(range),
      'visits (ждут оплаты)': (db) async =>
          AwaitingVisitsRepository(db).watch(DateRange.lastDays(3)).first,
      'invoices': (db) => InvoicesRepository(db).outstanding(),
      'document_issues': (db) => LabDocumentsRepository(db).getIssue('d1'),
      'access_log': (db) => AccessLogRepository(
        () => db,
        clinicId: () => _ibn,
        uid: () => 'owner1',
      ).forPeriod(range),
    };

    for (final e in repos.entries) {
      test('${e.key}: владелец без разрешения — отказ ДО запроса', () async {
        _scope(owner: true);
        final db = _RecDb();
        await expectLater(e.value(db), throwsA(isA<PlatformMedClosed>()));
        expect(db.log, isEmpty, reason: 'обращения: ${db.log}');
      });
      test('${e.key}: сотрудник клиники — запрос как раньше', () async {
        _scope(owner: false, current: _ibn, home: _ibn);
        final db = _RecDb();
        try {
          await e.value(db);
        } catch (_) {
          // Подставная база отвечает ошибкой — важно лишь, что запрос был.
        }
        expect(db.log, isNotEmpty, reason: 'сотрудник не должен закрываться');
      });
    }
  });

  group('журнал', () {
    final range = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 9));
    bool moduleIn(List<_Call> log) => log.any(
      (c) =>
          c.method == 'where' &&
          c.args.first == 'module' &&
          _sameList(c.named[#whereIn], kPlatformAuditAlwaysModules),
    );

    test(
      'без разрешения: module in [staff, roles, clinics, clinic_settings]',
      () async {
        _scope(owner: true);
        final db = _RecDb();
        await expectLater(
          AuditRepository(db).forPeriod(range, medClosed: true),
          throwsStateError,
        );
        expect(moduleIn(db.log), isTrue, reason: '${db.log}');
        final db2 = _RecDb();
        await expectLater(
          AuditRepository(db2).recent(medClosed: true),
          throwsStateError,
        );
        expect(moduleIn(db2.log), isTrue);
      },
    );

    test('с разрешением и у сотрудников — без фильтра модуля', () async {
      final db = _RecDb();
      await expectLater(AuditRepository(db).forPeriod(range), throwsStateError);
      expect(
        db.log.any((c) => c.args.isNotEmpty && c.args.first == 'module'),
        isFalse,
      );
    });

    test(
      '«Все клиники»: клиника без разрешения — фильтр модуля и пометка',
      () async {
        final db = _RecDb();
        final feed = await AuditRepository(db).clinicPage(
          const ClinicAuditFeed(
            clinicId: _ibn,
            clinicName: 'Ибн Сина',
            medClosed: true,
          ),
          range,
        );
        expect(moduleIn(db.log), isTrue);
        expect(feed.medClosed, isTrue, reason: 'сбой чтения не теряет признак');
        final notes = allClinicsNotes([feed]);
        expect(notes.first, contains('нет разрешения клиники на медданные'));
        // Порция дописана — признак тот же.
        expect(feed.append(const [], hasMore: false).medClosed, isTrue);
      },
    );

    test('история сотрудника без разрешения — только модуль staff', () async {
      final db = _RecDb();
      await expectLater(
        AuditRepository(db).staffHistoryOf(clinicId: _ibn, entityId: 'u1'),
        throwsStateError,
      );
      expect(
        db.log.any(
          (c) =>
              c.method == 'where' &&
              c.args.first == 'module' &&
              c.named[#isEqualTo] == 'staff',
        ),
        isTrue,
      );
      expect(
        db.log.any((c) => c.args.isNotEmpty && c.args.first == 'entity_id'),
        isFalse,
        reason: 'индекса (clinic_id, module, entity_id) нет — отбор в памяти',
      );
    });
  });

  group('«Финансы»: приёмы и счета не читаются, платежи — как обычно', () {
    final range = DateRange(DateTime(2026, 11, 1), DateTime(2026, 11, 30));
    final today = DateTime(2026, 12, 9);

    test('medClosed — ни visits, ни invoices', () async {
      final db = _RecDb();
      final raw = await FinanceRepository(db).readClinic(
        const FinanceSources(clinicId: _ibn, medClosed: true),
        range,
        today,
      );
      expect(db.collections.contains('visits'), isFalse);
      expect(db.collections.contains('invoices'), isFalse);
      expect(db.collections.contains('payments'), isTrue);
      expect(raw.medClosed, isTrue);
      final load = buildClinicLoad(raw, range: range, today: today);
      expect(
        load.notes.any((n) => n.contains('закрыты для владельца платформы')),
        isTrue,
      );
      // Ревью 5ж: точный текст счетов — ««Долги» выключены» (прежняя
      // проверка искала обратный порядок слов и проходила впустую).
      expect(
        load.info.any(
          (n) =>
              n.contains('«Долги» выключены') ||
              n.contains('выключены «Долги»'),
        ),
        isFalse,
        reason: 'не выдавать закрытое за выключенный модуль',
      );
      // Счета не читались — раздел непосчитан, а не «ноль счетов».
      expect(load.input.completeness.isFailed(kSecInvoices), isTrue);
      expect(load.input.completeness.isFailed(kSecVisits), isTrue);
    });

    test(
      '«Долги» выключены (без закрытия) — прежний текст, счета не помечены сбоем',
      () async {
        final db = _RecDb();
        final raw = await FinanceRepository(db).readClinic(
          const FinanceSources(clinicId: _ibn, debts: false),
          range,
          today,
        );
        expect(db.collections.contains('invoices'), isFalse);
        final load = buildClinicLoad(raw, range: range, today: today);
        expect(
          load.info,
          contains('«Долги» выключены: счета в долг не учитываются.'),
        );
        expect(load.input.completeness.isFailed(kSecInvoices), isFalse);
      },
    );

    test('без закрытия — приёмы и счета читаются, как раньше', () async {
      final db = _RecDb();
      await FinanceRepository(
        db,
      ).readClinic(const FinanceSources(clinicId: _ibn), range, today);
      expect(db.collections, containsAll(<String>['visits', 'invoices']));
    });

    test('признак входит в ключ загрузки', () {
      expect(
        const FinanceSources(clinicId: _ibn) ==
            const FinanceSources(clinicId: _ibn, medClosed: true),
        isFalse,
      );
    });
  });

  group('запись разрешения — форма правила medGrantOk', () {
    final until = DateTime(2026, 12, 10, 12);

    test('создание документа: ровно эти ключи, журнал клиники', () {
      final c = platformMedGrantChange(
        clinicId: _ibn,
        current: null,
        until: until,
        uid: 'super1',
      )!;
      expect(c.target.create, isTrue);
      expect(c.target.collection, 'clinic_settings');
      expect(c.target.id, _ibn);
      expect(c.target.data.keys.toSet(), <String>{
        'clinic_id',
        kPlatformMedUntilKey,
        'created_by',
        'created_at',
        'updated_by',
        'updated_at',
      });
      expect(c.target.data['clinic_id'], _ibn);
      expect(c.target.data[kPlatformMedUntilKey], Timestamp.fromDate(until));
      expect(c.target.data['created_by'], 'super1');
      expect(c.target.data['updated_by'], 'super1');
      expect(kClinicSettingsKeys.containsAll(c.target.data.keys), isTrue);
      expect(c.audit.module, 'clinic_settings');
      expect(c.audit.entity, 'clinic_settings');
      expect(c.audit.entityId, _ibn);
      expect(c.audit.clinicId, _ibn);
      expect(c.audit.action, 'med_access_open');
      expect(c.audit.summary, contains('открыт до 10.12.2026 12:00'));
      expect(c.audit.changes, {
        kPlatformMedUntilKey: {'from': null, 'to': '10.12.2026 12:00'},
      });
      // Пакет: change_id документа = id записи журнала этого пакета.
      final sink = _Sink();
      stageAuditedChange(
        sink,
        c,
        auditId: 'a1',
        createdBy: 'super1',
        sessionId: null,
      );
      expect(sink.sets['clinic_settings/$_ibn']!['change_id'], 'a1');
      expect(sink.sets['audit/a1']!['module'], 'clinic_settings');
      expect(sink.sets['audit/a1']!['entity_id'], _ibn);
      expect(sink.sets['audit/a1']!['clinic_id'], _ibn);
    });

    test('правка: только ключ разрешения и updated_*; закрыть — null', () {
      final before = Timestamp.fromDate(DateTime(2026, 12, 9, 12));
      final current = <String, dynamic>{
        'clinic_id': _ibn,
        'legal_name': 'ОсОО',
        kPlatformMedUntilKey: before,
      };
      final open = platformMedGrantChange(
        clinicId: _ibn,
        current: current,
        until: until,
        uid: 'super1',
      )!;
      expect(open.target.create, isFalse);
      expect(open.target.data.keys.toSet(), <String>{
        kPlatformMedUntilKey,
        'updated_by',
        'updated_at',
      });
      expect(open.audit.summary, contains('было: до 09.12.2026 12:00'));
      final close = platformMedGrantChange(
        clinicId: _ibn,
        current: current,
        until: null,
        uid: 'super1',
      )!;
      expect(close.target.data.containsKey(kPlatformMedUntilKey), isTrue);
      expect(
        close.target.data[kPlatformMedUntilKey],
        isNull,
        reason: 'null, а не удаление ключа',
      );
      expect(close.audit.action, 'med_access_close');
      expect(close.audit.changes, {
        kPlatformMedUntilKey: {'from': '09.12.2026 12:00', 'to': null},
      });
    });

    test('закрыть закрытое — писать нечего', () {
      for (final current in <Map<String, dynamic>?>[
        null,
        {'clinic_id': _ibn},
        {'clinic_id': _ibn, kPlatformMedUntilKey: null},
      ]) {
        expect(
          platformMedGrantChange(
            clinicId: _ibn,
            current: current,
            until: null,
            uid: 'super1',
          ),
          isNull,
          reason: '$current',
        );
      }
      // Мусор вместо срока — закрытие пишется явно.
      expect(
        platformMedGrantChange(
          clinicId: _ibn,
          current: {'clinic_id': _ibn, kPlatformMedUntilKey: 'завтра'},
          until: null,
          uid: 'super1',
        ),
        isNotNull,
      );
    });

    test('кто выдаёт: только супер своей клиники, не владелец', () {
      bool allowed({
        bool sup = true,
        bool owner = false,
        String? c = _ibn,
        String? home = _ibn,
      }) => platformMedGrantAllowed(
        isSuperuser: sup,
        isPlatformAdmin: owner,
        clinicId: c,
        homeClinic: home,
      );
      expect(allowed(), isTrue);
      expect(allowed(owner: true), isFalse, reason: 'выдал бы сам себе');
      expect(allowed(owner: true, c: _home, home: _home), isFalse);
      expect(allowed(sup: false), isFalse, reason: 'settings.manage — нет');
      expect(allowed(home: _home), isFalse, reason: 'чужая клиника');
    });

    test('настройки: срок читается, в форму и сверку «устарело» не входит', () {
      final s = ClinicSettings.fromMap(_ibn, {
        'clinic_id': _ibn,
        'legal_name': 'ОсОО',
        kPlatformMedUntilKey: Timestamp.fromDate(until),
      });
      expect(s.platformMedicalReadUntil, until);
      expect(s.fields.containsKey(kPlatformMedUntilKey), isFalse);
      final without = ClinicSettings.fromMap(_ibn, {
        'clinic_id': _ibn,
        'legal_name': 'ОсОО',
      });
      expect(
        clinicSettingsStale(without, s),
        isFalse,
        reason: 'выданное разрешение не делает правку реквизитов устаревшей',
      );
      expect(
        ClinicSettings.fromMap(_ibn, {
          kPlatformMedUntilKey: null,
        }).platformMedicalReadUntil,
        isNull,
      );
    });

    test('новые действия журнала — с подписями', () {
      expect(kAuditActionLabels['med_access_open'], isNotNull);
      expect(kAuditActionLabels['med_access_close'], isNotNull);
    });
  });

  group('провайдер доступа клиники сессии', () {
    ProviderContainer container(AuthUser user, ClinicSettings? s) {
      final c = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(() => _FakeAuth(user)),
          clinicSettingsProvider.overrideWith(
            (ref) => Stream<ClinicSettings?>.value(s),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('разрешение открыто — разделы открыты, статик выставлен', () async {
      _scope(owner: true);
      final until = DateTime.now().add(const Duration(hours: 2));
      final c = container(
        _owner,
        ClinicSettings(clinicId: _ibn, platformMedicalReadUntil: until),
      );
      expect(c.read(platformMedAccessProvider).state, PlatformMedState.unknown);
      await c.read(clinicSettingsProvider.future);
      final a = c.read(platformMedAccessProvider);
      expect(a.state, PlatformMedState.open);
      expect(ClinicScope.medicalClosed, isFalse);
    });

    test('документа настроек нет — закрыто', () async {
      _scope(owner: true);
      final c = container(_owner, null);
      await c.read(clinicSettingsProvider.future);
      expect(c.read(platformMedAccessProvider).state, PlatformMedState.closed);
      expect(ClinicScope.medicalClosed, isTrue);
    });

    test('настройки ПРЕЖНЕЙ клиники — ещё не знаем', () async {
      _scope(owner: true);
      final c = container(
        _owner,
        ClinicSettings(
          clinicId: _home,
          platformMedicalReadUntil: DateTime(2100),
        ),
      );
      await c.read(clinicSettingsProvider.future);
      expect(c.read(platformMedAccessProvider).state, PlatformMedState.unknown);
    });

    test('супер клиники — не касается', () async {
      _scope(owner: false, current: _ibn, home: _ibn);
      final c = container(_ibnSuper, null);
      expect(
        c.read(platformMedAccessProvider),
        PlatformMedAccess.notApplicable,
      );
    });

    test('сбрасывается при переключении клиники', () {
      expect(kClinicScopedProviders, contains(platformMedAccessProvider));
    });
  });

  group('ревью 5ж: приостановка и выключенный журнал', () {
    Clinic clinic({bool active = true, Set<String> modules = const {}}) =>
        Clinic(
          id: _ibn,
          name: 'Ибн Сина',
          type: 'hematology',
          subtitle: '',
          modules: modules,
          active: active,
        );

    test(
      'провайдер: клиника приостановлена — закрыто с причиной, срок не помогает',
      () async {
        _scope(owner: true);
        final c = ProviderContainer(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(_owner)),
            clinicSettingsProvider.overrideWith(
              (ref) => Stream<ClinicSettings?>.value(
                ClinicSettings(
                  clinicId: _ibn,
                  platformMedicalReadUntil: DateTime.now().add(
                    const Duration(days: 2),
                  ),
                ),
              ),
            ),
            currentClinicProvider.overrideWith(
              (ref) => Stream<Clinic?>.value(clinic(active: false)),
            ),
          ],
        );
        addTearDown(c.dispose);
        c.listen(platformMedAccessProvider, (_, _) {});
        await c.read(clinicSettingsProvider.future);
        await c.read(currentClinicProvider.future);
        final a = c.read(platformMedAccessProvider);
        expect(a.state, PlatformMedState.closed);
        expect(a.suspended, isTrue);
        expect(ClinicScope.medicalClosed, isTrue);
      },
    );

    testWidgets('экран «закрыто» у приостановленной клиники называет причину', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: PlatformMedClosedView(suspended: true)),
      );
      expect(find.text(kPlatformMedSuspendedText), findsOneWidget);
      expect(find.text(kPlatformMedClosedText), findsNothing);
    });

    test(
      'отметки владельца: модуль журнала выключен — запроса нет, причина честная',
      () async {
        _scope(owner: false, current: _ibn, home: _ibn);
        final c = ProviderContainer(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(_ibnSuper)),
            currentClinicProvider.overrideWith(
              (ref) => Stream<Clinic?>.value(clinic(modules: const {})),
            ),
            // Запрос к журналу или к списку сотрудников был бы ошибкой теста.
            staffListProvider.overrideWith(
              (ref) async => throw StateError('запроса быть не должно'),
            ),
          ],
        );
        addTearDown(c.dispose);
        c.listen(platformOwnerMarksProvider, (_, _) {});
        await c.read(currentClinicProvider.future);
        final m = await c.read(platformOwnerMarksProvider.future);
        expect(m, isNotNull);
        expect(m!.auditModuleOff, isTrue);
        expect(m.marks, isEmpty);
        expect(kPlatformMarksAuditOffNote, contains('«Журнал изменений»'));
        expect(kPlatformMarksAuditOffNote, isNot(kPlatformMarksFailedNote));
        // Обещание карточки «Настроек» — с оговоркой про модуль.
        expect(kPlatformMedHonestNote, contains('«Журнал изменений»'));
      },
    );
  });

  group('ревью 5ж: карточка смены из «Финансов» не запрашивает счета', () {
    const shift = CashShift(
      id: 'sh1',
      day: '2026-12-08',
      openingAmount: 0,
      status: kShiftClosed,
    );

    test(
      'владелец без разрешения — invoices не запрашиваются, пометка есть',
      () async {
        _scope(owner: true);
        expect(ClinicScope.medicalClosed, isTrue);
        final db = _RecDb(denied: true);
        final load = await CashRegisterRepository(
          db,
          uid: () => 'owner1',
        ).loadShiftDocs(shift);
        expect(db.collections.contains('invoices'), isFalse);
        expect(db.collections.contains('payments'), isTrue);
        expect(load.invoicesMedClosed, isTrue);
        expect(load.completeness.isFailed(kSecInvoices), isFalse);
        // Живая подписка экрана кассы — тоже без счетов.
        final db2 = _RecDb(denied: true);
        CashRegisterRepository(
          db2,
          uid: () => 'owner1',
        ).watchLinkedShiftDocs('sh1');
        expect(db2.collections.contains('invoices'), isFalse);
      },
    );

    test(
      'сотрудник клиники и владелец с разрешением — счета запрашиваются, как раньше',
      () async {
        _scope(owner: false, current: _ibn, home: _ibn);
        final db = _RecDb(denied: true);
        final load = await CashRegisterRepository(
          db,
          uid: () => 'u1',
        ).loadShiftDocs(shift);
        expect(db.collections.contains('invoices'), isTrue);
        expect(load.invoicesMedClosed, isFalse);
        _scope(
          owner: true,
          grantFor: _ibn,
          grantUntil: DateTime.now().add(const Duration(hours: 1)),
        );
        expect(ClinicScope.medicalClosed, isFalse);
        final db2 = _RecDb(denied: true);
        await CashRegisterRepository(
          db2,
          uid: () => 'owner1',
        ).loadShiftDocs(shift);
        expect(db2.collections.contains('invoices'), isTrue);
      },
    );
  });

  group('блок «Доступ владельца платформы к медданным»', () {
    Future<_FakeSettingsRepo> pump(
      WidgetTester tester,
      AuthUser user, {
      DateTime? until,
      List<StaffMember> staff = const [],
    }) async {
      final repo = _FakeSettingsRepo();
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(user)),
            clinicSettingsProvider.overrideWith(
              (ref) => Stream<ClinicSettings?>.value(
                ClinicSettings(clinicId: _ibn, platformMedicalReadUntil: until),
              ),
            ),
            clinicSettingsRepositoryProvider.overrideWithValue(repo),
            staffListProvider.overrideWith((ref) async => staff),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: PlatformMedAccessCard(clinicId: _ibn),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return repo;
    }

    testWidgets('супер клиники: «закрыт», открыть на 24 часа — запись', (
      tester,
    ) async {
      _scope(owner: false, current: _ibn, home: _ibn);
      final repo = await pump(tester, _ibnSuper);
      expect(
        find.text('Доступ владельца платформы к медданным: закрыт'),
        findsOneWidget,
      );
      expect(find.text('Открыть на 24 часа'), findsOneWidget);
      expect(find.text('На 7 дней'), findsOneWidget);
      final closeBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Закрыть'),
      );
      expect(closeBtn.onPressed, isNull, reason: 'закрыто — закрывать нечего');
      final before = DateTime.now();
      await tester.tap(find.text('Открыть на 24 часа'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      expect(repo.grants, hasLength(1));
      expect(repo.grants.single.clinicId, _ibn);
      final u = repo.grants.single.until!;
      expect(
        u.difference(before).inMinutes,
        inInclusiveRange(24 * 60 - 1, 24 * 60 + 1),
      );
      expect(find.text(kPlatformMedHonestNote), findsOneWidget);
    });

    testWidgets('супер клиники: открыт — «Закрыть» пишет null', (tester) async {
      _scope(owner: false, current: _ibn, home: _ibn);
      final until = DateTime.now().add(const Duration(days: 2));
      final repo = await pump(tester, _ibnSuper, until: until);
      expect(find.textContaining('открыт до'), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
      expect(repo.grants.single.until, isNull);
    });

    testWidgets('владелец платформы: кнопок нет, сказано, кто открывает', (
      tester,
    ) async {
      _scope(owner: true);
      await pump(tester, _owner);
      expect(find.text('Открыть на 24 часа'), findsNothing);
      expect(find.text('Закрыть'), findsNothing);
      expect(
        find.textContaining('разрешение себе выдать не можете'),
        findsOneWidget,
      );
    });

    testWidgets(
      'владелец — сотрудник этой клиники: сказано, что разрешение на него не действует',
      (tester) async {
        _scope(owner: false, current: _ibn, home: _ibn);
        await pump(
          tester,
          _ibnSuper,
          staff: const [
            StaffMember(
              uid: 'owner1',
              email: 'o@x.kg',
              fullName: 'Владелец',
              role: '',
              clinicId: _ibn,
              isPlatformAdmin: true,
            ),
          ],
        );
        expect(find.text(kPlatformMedHomeNote), findsOneWidget);
      },
    );
  });

  group('отметки «создан или повышен владельцем платформы»', () {
    AuditEntry e(
      String id, {
      required String by,
      required String target,
      String action = 'update',
      Map<String, dynamic> changes = const {},
      DateTime? at,
      String module = 'staff',
    }) => AuditEntry(
      id: id,
      module: module,
      entity: 'staff',
      entityId: target,
      action: action,
      changes: changes,
      createdBy: by,
      createdByName: by == 'owner1' ? 'Владелец' : 'Супер',
      createdAt: at,
      clinicId: _ibn,
    );
    const staff = <StaffMember>[
      StaffMember(
        uid: 'super1',
        email: '',
        fullName: 'С',
        role: '',
        clinicId: _ibn,
        isSuperuser: true,
      ),
      StaffMember(
        uid: 'u1',
        email: '',
        fullName: 'А',
        role: '',
        clinicId: _ibn,
      ),
      StaffMember(
        uid: 'u2',
        email: '',
        fullName: 'Б',
        role: '',
        clinicId: _ibn,
      ),
      StaffMember(
        uid: 'u3',
        email: '',
        fullName: 'В',
        role: '',
        clinicId: _ibn,
      ),
    ];

    test(
      'создание и повышение автором не из клиники — отметка; своим — нет',
      () {
        final m = platformOwnerMarksOf(
          clinicId: _ibn,
          staff: staff,
          entries: [
            e(
              '5',
              by: 'owner1',
              target: 'u2',
              changes: {
                'is_superuser': {'from': false, 'to': true},
              },
              at: DateTime(2026, 12, 9, 10),
            ),
            e(
              '4',
              by: 'owner1',
              target: 'u1',
              action: 'create',
              at: DateTime(2026, 12, 8),
            ),
            e('3', by: 'super1', target: 'u3', action: 'create'),
            e(
              '2',
              by: 'owner1',
              target: 'u3',
              changes: {
                'permissions': {
                  'from': [],
                  'to': ['audit.read'],
                },
              },
            ),
            e(
              '1',
              by: 'owner1',
              target: 'u2',
              module: 'clinics',
              action: 'create',
            ),
            e(
              '0',
              by: 'owner1',
              target: 'u3',
              changes: {
                'role': ['Ресепшен', 'Супер-админ'],
              },
            ),
          ],
        );
        expect(m.marks.keys.toSet(), {'u1', 'u2', 'u3'});
        expect(m.marks['u1']!.created, isTrue);
        expect(m.marks['u2']!.promoted, isTrue);
        expect(
          m.marks['u2']!.created,
          isFalse,
          reason: 'запись модуля clinics не в счёт',
        );
        expect(
          m.marks['u3']!.promoted,
          isTrue,
          reason: 'старая пара [было, стало]',
        );
        expect(
          platformOwnerMarkText(m.marks['u1']!),
          'Профиль создан владельцем платформы (Владелец) 08.12',
        );
        expect(
          platformOwnerMarkText(m.marks['u2']!),
          startsWith('Профиль повышен до супер-админа владельцем платформы'),
        );
      },
    );

    test('в домашней клинике владельца отметок нет (он её сотрудник)', () {
      final m = platformOwnerMarksOf(
        clinicId: _ibn,
        staff: [
          ...staff,
          const StaffMember(
            uid: 'owner1',
            email: '',
            fullName: 'В',
            role: '',
            clinicId: _ibn,
            isPlatformAdmin: true,
          ),
        ],
        entries: [e('1', by: 'owner1', target: 'u1', action: 'create')],
      );
      expect(m.marks, isEmpty);
    });
  });

  group('константы клиента = правила (сторож проверен поломкой)', () {
    final rules = _lf(File('firestore.rules').readAsStringSync());

    test('сторож на текущих правилах чист', () {
      final p = _rulesProblems(rules);
      expect(p, isEmpty, reason: p.join('\n'));
    });

    test('сторож видит то, что охраняет', () {
      String spoil(String from, String to) {
        expect(rules, contains(from), reason: 'фрагмент для порчи: $from');
        return rules.replaceFirst(from, to);
      }

      // Медицинская коллекция больше не закрыта разрешением — клиент
      // закрывал бы то, что сервер отдаёт (или правила закрыли новую, а
      // клиент о ней не знает).
      expect(
        _rulesProblems(
          spoil(
            "allow read: if hasPerm('patients.read')\n        && (sameClinic() || platformMedRead(",
            "allow read: if hasPerm('patients.read')\n        && (sameClinic() || isPlatform() || zz(",
          ),
        ),
        isNotEmpty,
      );
      // Список «всегда видно» журнала разошёлся с клиентом.
      expect(
        _rulesProblems(
          spoil(
            "in ['staff', 'roles', 'clinics', 'clinic_settings']",
            "in ['staff', 'roles', 'clinics']",
          ),
        ),
        isNotEmpty,
      );
      // Предел срока разрешения разошёлся с клиентом.
      expect(
        _rulesProblems(
          spoil(
            "platform_medical_read_until <= request.time + duration.value(31, 'd')",
            "platform_medical_read_until <= request.time + duration.value(40, 'd')",
          ),
        ),
        isNotEmpty,
      );
      // Новая коллекция закрыта разрешением, а клиент о ней не знает.
      expect(
        _rulesProblems(
          spoil(
            '    match /clinics/{id} {',
            "    match /lab_notes/{id} {\n      allow read: if sameClinic() || platformMedRead(resource.data.get('clinic_id', ''));\n    }\n    match /clinics/{id} {",
          ),
        ),
        isNotEmpty,
      );
    });
  });

  test('индекс 5ж объявлен: audit (clinic_id, module, created_at ↓)', () {
    final idx = File(
      'firestore.indexes.json',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), '');
    expect(
      idx,
      contains(
        '"collectionGroup":"audit","queryScope":"COLLECTION","fields":[{"fieldPath":"clinic_id","order":"ASCENDING"},{"fieldPath":"module","order":"ASCENDING"},{"fieldPath":"created_at","order":"DESCENDING"}]',
      ),
    );
  });
}

bool _sameList(Object? a, List<String> b) {
  if (a is! List || a.length != b.length) return false;
  for (var i = 0; i < b.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Расхождения клиента с правилами 5ж (пусто — совпадают):
///  * коллекции, чтение которых правила закрывают `platformMedRead`, —
///    ровно [kPlatformMedCollections];
///  * модули журнала «владелец видит всегда» — ровно
///    [kPlatformAuditAlwaysModules];
///  * ключ разрешения — [kPlatformMedUntilKey], предел — 31 день
///    ([kPlatformMedGrantMax]).
List<String> _rulesProblems(String rules) {
  final out = <String>[];
  final text = rules.replaceAll(RegExp(r'//[^\n]*'), '');
  final closed = <String>{};
  final block = RegExp(r'match /([a-z_]+)/\{[a-z]+\} \{');
  final starts = block.allMatches(text).toList();
  for (var i = 0; i < starts.length; i++) {
    final end = i + 1 < starts.length ? starts[i + 1].start : text.length;
    final body = text.substring(starts[i].end, end);
    final reads = RegExp(
      r'allow (?:read|get|list)[^;]*;',
      dotAll: true,
    ).allMatches(body).map((m) => m.group(0)!);
    if (reads.any((r) => r.contains('platformMedRead('))) {
      closed.add(starts[i].group(1)!);
    }
  }
  if (closed.length != kPlatformMedCollections.length ||
      !closed.containsAll(kPlatformMedCollections)) {
    out.add(
      'медицинские коллекции: правила ${closed.toList()..sort()}, клиент '
      '${kPlatformMedCollections.toList()..sort()}',
    );
  }
  final always = RegExp(
    r"isPlatform\(\)\s*&&\s*resource\.data\.get\('module', ''\) in \[([^\]]*)\]",
  ).firstMatch(text);
  if (always == null) {
    out.add('в правилах audit нет ветки «владелец видит всегда» по module');
  } else {
    final mods = RegExp(
      r"'([a-z_]+)'",
    ).allMatches(always.group(1)!).map((m) => m.group(1)!).toList();
    if (mods.join(',') != kPlatformAuditAlwaysModules.join(',')) {
      out.add('audit: правила $mods, клиент $kPlatformAuditAlwaysModules');
    }
  }
  final grant = RegExp(
    r'function medGrantOk\([^)]*\)\s*\{(.*?)\n    \}',
    dotAll: true,
  ).firstMatch(text);
  if (grant == null) {
    out.add('в правилах нет function medGrantOk');
  } else {
    final g = grant.group(1)!;
    if (!g.contains(kPlatformMedUntilKey)) {
      out.add('medGrantOk не про $kPlatformMedUntilKey');
    }
    final days = RegExp(r"duration\.value\((\d+), 'd'\)").firstMatch(g);
    if (days == null ||
        int.parse(days.group(1)!) != kPlatformMedGrantMax.inDays) {
      out.add(
        'medGrantOk: предел ${days?.group(1)} дн., клиент ${kPlatformMedGrantMax.inDays}',
      );
    }
  }
  return out;
}
