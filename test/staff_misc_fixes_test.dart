import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/core/auth/clinic_types.dart'
    show kModAnalyses, kModFibroscan;
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/reports/domain/period_report.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart'
    show staffActionsAllowed;
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Репозиторию сотрудников экземпляры Firebase нужны только для записи;
// проверяемые здесь методы их не трогают.
class _NoDb extends Fake implements FirebaseFirestore {}

class _NoAuth extends Fake implements FirebaseAuth {}

/// Подмена AuthRepository: `currentUser()` ведёт себя как настоящий
/// `_userFromUid` — ставит `ClinicScope.current` в клинику ПРОФИЛЯ.
class _FakeAuthRepo extends Fake implements AuthRepository {
  _FakeAuthRepo(this.user);

  AuthUser user;

  /// Если задан — `currentUser()` ждёт его, имитируя чтение профиля по сети.
  Completer<void>? gate;

  @override
  Future<AuthUser?> currentUser() async {
    final g = gate;
    if (g != null) await g.future;
    ClinicScope.current = user.clinicId;
    ClinicScope.isPlatformAdmin = user.isPlatformAdmin;
    return user;
  }

  @override
  Future<void> logout() async => ClinicScope.clear();
}

const _owner = AuthUser(
  id: 'owner',
  email: 'owner@example.com',
  fullName: 'Владелец',
  isSuperuser: true,
  clinicId: 'A',
  isPlatformAdmin: true,
);

Future<(ProviderContainer, _FakeAuthRepo)> _signedIn() async {
  final repo = _FakeAuthRepo(_owner);
  final c = ProviderContainer(
    overrides: [authRepositoryProvider.overrideWithValue(repo)],
  );
  c.read(authControllerProvider);
  // _restore идёт микрозадачей — дожидаемся входа.
  await Future<void>.delayed(Duration.zero);
  expect(c.read(authControllerProvider).isAuthenticated, isTrue);
  return (c, repo);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  tearDown(ClinicScope.clear);

  group('Профиль владельца платформы в «Сотрудниках»', () {
    test('StaffMember читает is_platform_admin', () {
      final m = StaffMember.fromMap(const <String, dynamic>{
        'uid': 'owner',
        'is_platform_admin': true,
      });
      expect(m.isPlatformAdmin, isTrue);
      expect(StaffMember.fromMap(const {'uid': 'x'}).isPlatformAdmin, isFalse);
    });

    const owner = StaffMember(
      uid: 'owner',
      email: '',
      fullName: 'Владелец',
      role: '',
      isSuperuser: true,
      isPlatformAdmin: true,
    );
    const nurse = StaffMember(
      uid: 'n1',
      email: '',
      fullName: 'Медсестра',
      role: roleNurse,
    );

    test('супер-админ клиники не получает меню над владельцем', () {
      expect(
        staffActionsAllowed(owner, isSelf: false, viewerIsPlatformAdmin: false),
        isFalse,
      );
    });

    test('рядовой сотрудник у супер-админа клиники — с меню', () {
      expect(
        staffActionsAllowed(nurse, isSelf: false, viewerIsPlatformAdmin: false),
        isTrue,
      );
    });

    test('другой владелец платформы меню над владельцем получает', () {
      expect(
        staffActionsAllowed(owner, isSelf: false, viewerIsPlatformAdmin: true),
        isTrue,
      );
    });

    test('свой профиль — без меню у любого', () {
      expect(
        staffActionsAllowed(owner, isSelf: true, viewerIsPlatformAdmin: true),
        isFalse,
      );
      expect(
        staffActionsAllowed(nurse, isSelf: true, viewerIsPlatformAdmin: false),
        isFalse,
      );
    });

    test('расхождение прав с ролью у владельца не ищут и не «чинят»', () {
      final repo = StaffRepository(_NoDb(), _NoAuth());
      // Владелец без роли, но с правами: «привести к роли» сняло бы ему
      // супер-флаг (isSuperRole('') == false).
      const ownerStale = StaffMember(
        uid: 'owner',
        email: '',
        fullName: 'Владелец',
        role: '',
        isSuperuser: true,
        isPlatformAdmin: true,
        permissions: <String>['patients.read'],
      );
      // Тот же расклад у обычного сотрудника — расхождение есть.
      const nurseStale = StaffMember(
        uid: 'n1',
        email: '',
        fullName: 'Медсестра',
        role: roleNurse,
        permissions: <String>['clinics.manage'],
      );
      final stale = repo.withStalePermissions(const [ownerStale, nurseStale]);
      expect(stale.map((m) => m.uid), <String>['n1']);
    });
  });

  group('AuthController.refresh не меняет клинику сессии', () {
    test('владелец в клинике B после refresh остаётся в B', () async {
      final (c, repo) = await _signedIn();
      addTearDown(c.dispose);
      // switchActiveClinic: владелец работает изнутри клиники B.
      ClinicScope.current = 'B';
      repo.user = _owner.copyWith(position: 'гепатолог');

      await c.read(authControllerProvider.notifier).refresh();

      expect(ClinicScope.current, 'B');
      // Профиль при этом обновлён — ради этого refresh и вызывают.
      expect(c.read(authControllerProvider).user?.position, 'гепатолог');
    });

    test('выход во время refresh не отменяется', () async {
      final (c, repo) = await _signedIn();
      addTearDown(c.dispose);
      ClinicScope.current = 'B';
      final gate = repo.gate = Completer<void>();

      final notifier = c.read(authControllerProvider.notifier);
      final pending = notifier.refresh();
      // То, что делает AuthController.logout со скоупом и состоянием. Сам
      // logout здесь не зовём: сброс кэшей клиники в голом контейнере строит
      // провайдеры, которые слушают authControllerProvider, и отладочная
      // проверка Riverpod падает на круговой зависимости.
      await repo.logout();
      notifier.state = const AuthState(AuthStatus.unauthenticated);
      gate.complete();
      await pending;

      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      expect(ClinicScope.current, isNull);
      expect(ClinicScope.isPlatformAdmin, isFalse);
    });
  });

  group('Отчёт без «Кассы»: статус приёма', () {
    final range = DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 31));
    Visit visit(String id, String status) => Visit(
      id: id,
      mrn: '1',
      patientName: 'Иванов',
      birthYear: 1980,
      status: status,
      day: '2026-08-10',
    );
    final visits = [
      visit('v1', kVisitAwaitingPayment),
      visit('v2', kVisitAwaitingPayment),
      visit('v3', kVisitDone),
    ];

    String labelOf(PeriodReport r, String key) =>
        r.visitsByStatus.firstWhere((l) => l.key == key).label;

    test('без кассы — «Зарегистрирован», а не «Ожидает оплаты»', () {
      final r = buildPeriodReport(
        range: range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: visits,
        paymentsOn: false,
      );
      expect(labelOf(r, kVisitAwaitingPayment), 'Зарегистрирован');
      expect(
        r.visitsByStatus.map((l) => l.label),
        isNot(contains('Ожидает оплаты')),
      );
      // Число то же: меняется подпись, а не подсчёт.
      expect(
        r.visitsByStatus
            .firstWhere((l) => l.key == kVisitAwaitingPayment)
            .count,
        2,
      );
    });

    test('с кассой — «Ожидает оплаты», как было', () {
      final r = buildPeriodReport(
        range: range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: visits,
      );
      expect(labelOf(r, kVisitAwaitingPayment), 'Ожидает оплаты');
    });
  });

  // Раньше эта группа пинала три зашитые константы и kReferralLabels.length:
  // список направлений жил в коде, и «Анализы» нельзя было убрать без
  // выпуска программы. Теперь список — справочник клиники (`referral_kinds`),
  // и проверяем ОТБОР по нему (тот же в карте и в Регистратуре) и что
  // снятые «Анализы» в старой карте видны, а не пропадают молча.
  group('Направление в форме карты', () {
    List<String> keysOf(List<ReferralChoice> c) => [for (final x in c) x.key];
    bool allOn(String _) => true;

    test('«Анализы» не предлагаются: в стандартном списке их нет', () {
      final keys = keysOf(
        referralChoices(
          selectable: selectableReferralKinds(kStandardReferralKinds, allOn),
          all: kStandardReferralKinds,
        ),
      );
      expect(keys, isNot(contains(kReferralAnalyses)));
      expect(keys, <String>[
        'fibroscan',
        'vaccination',
        'test',
        'consultation',
        'medication',
        'custom',
      ]);
    });

    test('без «Фиброскана» направление в него не предлагается', () {
      final keys = keysOf(
        referralChoices(
          selectable: selectableReferralKinds(
            kStandardReferralKinds,
            (m) => m != kModFibroscan,
          ),
          all: kStandardReferralKinds,
        ),
      );
      expect(keys, isNot(contains(kReferralFibroscan)));
      // Направление без своего раздела показывается всегда.
      expect(keys, contains(kReferralConsult));
    });

    test('записанное в карту «analyses» остаётся — как «Анализы (архив)»', () {
      final choices = referralChoices(
        selectable: selectableReferralKinds(kStandardReferralKinds, allOn),
        all: kStandardReferralKinds,
        keep: const <String?>[kReferralAnalyses],
      );
      final kept = choices.singleWhere((c) => c.key == kReferralAnalyses);
      expect(kept.label, 'Анализы (архив)');
      expect(kept.retired, isTrue);
      // Выбираемые — без пометки.
      expect(
        choices.where((c) => c.key == kReferralFibroscan).single.retired,
        isFalse,
      );
    });

    test('направление клиники с разделом «Лаборатория» скрыто без неё', () {
      const lab = ReferralKind(
        id: 'c1__lab',
        key: 'lab',
        name: 'Лаборатория',
        targetModule: kModAnalyses,
      );
      final keys = keysOf(
        referralChoices(
          selectable: selectableReferralKinds(<ReferralKind>[
            lab,
            ...kStandardReferralKinds,
          ], (m) => m != kModAnalyses),
          all: kStandardReferralKinds,
        ),
      );
      expect(keys, isNot(contains('lab')));
    });

    test('скрытое направление в карте — под своим именем с пометкой', () {
      const hidden = ReferralKind(
        id: 'c1__vaccination',
        key: 'vaccination',
        name: 'Прививки',
        active: false,
      );
      final all = <ReferralKind>[hidden, ...kStandardReferralKinds.skip(2)];
      final choices = referralChoices(
        selectable: selectableReferralKinds(all, allOn),
        all: all,
        keep: const <String?>['vaccination'],
      );
      expect(
        choices.singleWhere((c) => c.key == 'vaccination').label,
        'Прививки (архив)',
      );
    });
  });
}
