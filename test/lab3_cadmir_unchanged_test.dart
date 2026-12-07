import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/search/patient_search_index.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Цадмир (основная)» после фазы 3 — как раньше, на настоящих формах её
/// данных: документ новой записи байт в байт прежний, журнал правки
/// прежний, права на запись без статуса — ровно `analyses.write`, ни одного
/// поля процесса.
///
/// Прежний построитель документа (`AnalysesRepository.create` до фазы 3)
/// повторён здесь дословно: новый общий построитель обязан давать то же.

Map<String, dynamic> _oldCreateDoc({
  required String? clinicId,
  required String? uid,
  String? patientId,
  required String fullName,
  required int birthYear,
  String? phone,
  required String analysisType,
  String? result,
  List<AnalysisValue> results = const <AnalysisValue>[],
  String? orderId,
  required String date,
  String? analysisTypeId,
  bool trackTemplate = false,
  int? templateVersion,
  AnalysisValue? resultValue,
  required Object serverTime,
}) {
  final filled = results.where((v) => v.hasValue).toList();
  return <String, dynamic>{
    'clinic_id': clinicId,
    if (patientId != null && patientId.isNotEmpty) 'patient_id': patientId,
    'full_name': fullName,
    'full_name_norm': normalizeForSearch(fullName),
    'birth_year': birthYear,
    if (phone != null && phone.isNotEmpty) 'phone': phone,
    'analysis_type': analysisType,
    if (result != null && result.isNotEmpty) 'result': result,
    if (filled.isNotEmpty) 'results': filled.map((v) => v.toMap()).toList(),
    if (orderId != null && orderId.isNotEmpty) 'order_id': orderId,
    'date': date,
    if (analysisTypeId != null && analysisTypeId.isNotEmpty)
      'analysis_type_id': analysisTypeId,
    if (trackTemplate) 'template_version': templateVersion,
    if (trackTemplate && resultValue != null && resultValue.hasValue)
      'result_value': resultValue.toMap(),
    'created_by': uid,
    'created_at': serverTime,
  };
}

const _oak = <AnalysisValue>[
  AnalysisValue(
    code: 'HGB',
    name: 'Гемоглобин',
    value: 100,
    unit: 'г/л',
    flag: 'low',
    refLabel: '130–170',
  ),
  AnalysisValue(code: 'PLT', name: 'Тромбоциты', value: 200),
  AnalysisValue(code: 'WBC', name: 'Лейкоциты'),
];

void main() {
  group('Документ новой записи «Цадмир» — байт в байт прежний', () {
    test('одиночный по карте, с назначением и id вида', () {
      final a = buildAnalysisCreateDoc(
        clinicId: 'default',
        uid: 'u1',
        patientId: 'p1',
        fullName: 'Алёшин  Пётр',
        birthYear: 1970,
        phone: '+996700000000',
        analysisType: 'АЛТ',
        result: '42',
        orderId: 'o1',
        date: '2026-12-01',
        analysisTypeId: 'alt',
        serverTime: 'T',
      );
      final b = _oldCreateDoc(
        clinicId: 'default',
        uid: 'u1',
        patientId: 'p1',
        fullName: 'Алёшин  Пётр',
        birthYear: 1970,
        phone: '+996700000000',
        analysisType: 'АЛТ',
        result: '42',
        orderId: 'o1',
        date: '2026-12-01',
        analysisTypeId: 'alt',
        serverTime: 'T',
      );
      expect(a.toString(), b.toString());
      expect(a.keys.toList(), b.keys.toList());
    });

    test('панель ОАК вручную без карты, телефона и вида; пустой '
        'показатель не пишется', () {
      final a = buildAnalysisCreateDoc(
        clinicId: 'default',
        uid: 'u2',
        fullName: 'Иванов Иван',
        birthYear: 1985,
        phone: '',
        analysisType: 'ОАК',
        results: _oak,
        date: '2026-11-30',
        serverTime: 'T',
      );
      final b = _oldCreateDoc(
        clinicId: 'default',
        uid: 'u2',
        fullName: 'Иванов Иван',
        birthYear: 1985,
        phone: '',
        analysisType: 'ОАК',
        results: _oak,
        date: '2026-11-30',
        serverTime: 'T',
      );
      expect(a.toString(), b.toString());
      expect((a['results'] as List), hasLength(2));
      for (final k in kLabProcessKeys) {
        expect(a.containsKey(k), isFalse, reason: k);
      }
    });

    test('клиника не выбрана (null) — как раньше null, не пустая строка', () {
      final a = buildAnalysisCreateDoc(
        clinicId: null,
        uid: null,
        fullName: 'Х',
        birthYear: 1990,
        analysisType: 'АСТ',
        date: '2026-12-01',
        serverTime: 'T',
      );
      expect(a.containsKey('clinic_id'), isTrue);
      expect(a['clinic_id'], isNull);
    });
  });

  group('Журнал правки «Цадмир» — прежние «было → стало»', () {
    // Документ правки — ТОТ, что пишет AnalysesRepository.update(), а не
    // словарь, собранный в тесте руками. Прежняя версия теста кормила
    // auditChanges своим словарём с 'result' и оставалась зелёной, когда
    // сама правка перестала писать значения (интеграция фазы 3).
    test('поля правки записи «Цадмир» — все в журнале, штампы — нет', () {
      final prev = <String, dynamic>{
        'result': '900',
        'phone': '+996700000000',
        'date': '2026-12-01',
        'full_name': 'Иванов',
        'birth_year': 1970,
      };
      final data = AnalysesRepository.buildUpdateDoc(
        uid: 'u1',
        serverTime: 'T',
        result: '40',
        phone: '',
        analysisType: 'АЛТ',
        date: '2026-12-02',
        fullName: 'Иванов',
        birthYear: 1971,
        clearResultValue: true,
      );
      expect(data, <String, dynamic>{
        'updated_by': 'u1',
        'updated_at': 'T',
        'result': '40',
        'phone': null,
        'analysis_type': 'АЛТ',
        'date': '2026-12-02',
        'full_name': 'Иванов',
        'full_name_norm': 'иванов',
        'birth_year': 1971,
        'result_value': null,
      });
      // Порядок ключей — как до фазы 3 (по нему идут строки журнала).
      expect(data.keys.toList(), <String>[
        'updated_by',
        'updated_at',
        'result',
        'phone',
        'analysis_type',
        'date',
        'full_name',
        'full_name_norm',
        'birth_year',
        'result_value',
      ]);
      expect(AnalysesRepository.auditChanges(prev, data), <String, dynamic>{
        'result': {'было': '900', 'стало': '40'},
        'phone': {'было': '+996700000000', 'стало': null},
        'analysis_type': {'было': null, 'стало': 'АЛТ'},
        'date': {'было': '2026-12-01', 'стало': '2026-12-02'},
        'birth_year': {'было': 1970, 'стало': 1971},
      });
    });

    test('правка пишет значения: строку, панель и снимок одиночного', () {
      // «Ожидается» → дозаполнили результат.
      expect(
        AnalysesRepository.buildUpdateDoc(
          uid: 'u',
          serverTime: 'T',
          result: ' 40 ',
        ),
        <String, dynamic>{'updated_by': 'u', 'updated_at': 'T', 'result': '40'},
      );
      // Пустая строка очищает поле.
      expect(
        AnalysesRepository.buildUpdateDoc(
          uid: 'u',
          serverTime: 'T',
          result: '',
        )['result'],
        isNull,
      );
      // Панель: пустые строки не пишутся, пустая панель стирается.
      final panel = AnalysesRepository.buildUpdateDoc(
        uid: 'u',
        serverTime: 'T',
        results: const [
          AnalysisValue(code: 'HGB', name: 'Гемоглобин', value: 130),
          AnalysisValue(code: 'RBC', name: 'Эритроциты'),
        ],
      );
      expect((panel['results'] as List).length, 1);
      expect((panel['results'] as List).single['code'], 'HGB');
      expect(
        AnalysesRepository.buildUpdateDoc(
          uid: 'u',
          serverTime: 'T',
          results: const [],
        ),
        containsPair('results', null),
      );
      // Снимок одиночного результата (клиника с модулем).
      final single = AnalysesRepository.buildUpdateDoc(
        uid: 'u',
        serverTime: 'T',
        resultValue: const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 40),
      );
      expect((single['result_value'] as Map)['value'], 40);
      // Ничего не передано — только штампы.
      expect(
        AnalysesRepository.buildUpdateDoc(uid: 'u', serverTime: 'T').keys,
        ['updated_by', 'updated_at'],
      );
    });
  });

  group(
    'Права на запись без статуса — по правам в любой клинике (фаза 5а)',
    () {
      final legacy = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'c1',
        'full_name': 'Иванов',
        'birth_year': 1970,
        'analysis_type': 'АЛТ',
        'result': '42',
        'date': '2026-12-01',
      });

      test('каждая роль каталога: правка и гашение — как пускают правила', () {
        for (final role in kCadmirRoles) {
          final u = AuthUser(
            id: role,
            email: 'r@c.kg',
            fullName: role,
            isSuperuser: isSuperRole(role),
            permissions: permissionsForRole(role),
          );
          final writes = u.can('analyses.write');
          // «Цадмир» (модуль выключен): с фазы 5а — по правам, как и
          // лаборатория. До 5а здесь действия были у каждого: права
          // клиента шли из РОЛИ, и врач с «Анализы: ввод результатов» по
          // галочке иначе терял форму (ревью фазы 3). Теперь права клиента
          // — сохранённые в профиле, и галочку клиент видит сам.
          expect(canEdit(legacy, u, labWorkflow: false), writes, reason: role);
          expect(canVoid(legacy, u, labWorkflow: false), writes, reason: role);
          expect(
            canLinkToCard(legacy, u, labWorkflow: false),
            writes,
            reason: role,
          );
          // В лаборатории — по роли, как пускают правила.
          expect(canEdit(legacy, u, labWorkflow: true), writes, reason: role);
          expect(canVoid(legacy, u, labWorkflow: true), writes, reason: role);
          // Проверять и утверждать у «Цадмир» нечего.
          expect(canVerify(legacy, u), isFalse, reason: role);
          expect(canApprove(legacy, u, fourEyes: false), isFalse, reason: role);
        }
      });

      test('запись «Цадмир» читается без статуса и полей процесса', () {
        expect(legacy.status, isNull);
        expect(legacy.statusTracked, isFalse);
        final json = legacy.toJson();
        for (final k in kLabProcessKeys) {
          expect(json.containsKey(k), isFalse, reason: k);
        }
      });
    },
  );
}

/// Ключи процесса исследования (P3) — ни одного у записи «Цадмир».
const List<String> kLabProcessKeys = <String>[
  'status',
  'visit_id',
  'study_no',
  'study_year',
  'collected_at',
  'performed_by',
  'performed_by_name',
  'performed_at',
  'verified_by',
  'verified_by_name',
  'verified_at',
  'approved_by',
  'approved_by_name',
  'approved_position',
  'approved_at',
  'lab_comment',
  'lab_comment_by',
  'lab_comment_at',
  'conclusion',
  'conclusion_by',
  'conclusion_at',
];
