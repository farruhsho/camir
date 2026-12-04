import 'dart:io';

import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сторож: каждый ключ, который клиент пишет на шагах результата
/// лаборатории, назван в `firestore.rules` — а утверждение и проверка пишут
/// только ключи из списков, которые правила пропускают (`hasOnly`).
///
/// ЗАЧЕМ СТОРОЖ. Правила сверяют ключи переходов поимённо, а эмулятор
/// клиент не запускает: ключ, названный в клиенте иначе, чем в правилах,
/// проходит все тесты Dart и роняет утверждение у клиники одним
/// «Недостаточно прав». Именно так при сборке фазы 3 должность
/// утверждающего писалась под именем `approved_by_position`, а правила
/// ждали `approved_position` — каждое утверждение было бы отказом.
void main() {
  final rules = File('firestore.rules').readAsStringSync();

  test('каждый записываемый ключ назван в правилах', () {
    final missing = keysMissingInRules(_writtenKeys(), rules);
    expect(
      missing,
      isEmpty,
      reason:
          'Эти ключи клиент пишет в analyses/orders, а правила о них не '
          'знают — запись получит отказ: $missing',
    );
  });

  test('утверждение и проверка — подмножество списков правил (hasOnly)', () {
    final approve = rulesKeyList(rules, 'approveKeys');
    expect(
      approve,
      isNotEmpty,
      reason: 'в firestore.rules нет списка approveKeys() — сторож слеп',
    );
    final verify = <String>{'verified_by', 'verified_by_name', 'verified_at'};
    final approveWrite = resultStepFields(
      ResultStep.approve,
      signer: _signer,
      conclusion: 'заключение',
      serverTime: 0,
    ).keys.toSet();
    expect(approveWrite.difference(approve), isEmpty);
    final both = resultStepFields(
      ResultStep.verifyAndApprove,
      signer: _signer,
      conclusion: 'заключение',
      serverTime: 0,
    ).keys.toSet();
    expect(both.difference(approve.union(verify)), isEmpty);
  });

  // Ревью фазы 3: правка значений результата лаборатории закрыта списком
  // labWorkKeys (переподписать исполнителя правкой даты нельзя, value_editors
  // ведётся правилами). Ключ правки, которого в списке нет, — отказ на
  // каждом «Сохранить»; ключ личности записи в списке — дыра.
  test('правка результата лаборатории — подмножество labWorkKeys, личность '
      'записи в него не входит', () {
    final work = rulesKeyList(rules, 'labWorkKeys');
    expect(
      work,
      isNotEmpty,
      reason: 'в firestore.rules нет списка labWorkKeys() — сторож слеп',
    );
    final edit = <String>{
      'updated_by',
      'updated_at',
      // Значения — их пишет _putEditedValues репозитория.
      'result',
      'results',
      'result_value',
      for (final done in [true, false])
        for (final changed in [true, false])
          ...labResultEditFields(
            current: _draft,
            markDone: done,
            valuesChanged: changed,
            signer: _signer,
            labComment: 'к',
            serverTime: 0,
            editorAdded: (uid) => <String>[uid],
          ).keys,
    };
    expect(edit.difference(work), isEmpty);
    expect(work.intersection(kLabIdentityKeys), isEmpty);
  });

  test('сторож видит то, что охраняет', () {
    const fake =
        "function approveKeys() {\n"
        "  return ['status', 'approved_by'];\n}\n"
        "x == 'performed_by'";
    expect(keysMissingInRules({'status', 'performed_by', 'zzz'}, fake), [
      'zzz',
    ]);
    expect(rulesKeyList(fake, 'approveKeys'), {'status', 'approved_by'});
    // Прежнее имя должности правила не знают — сторож это видит.
    expect(keysMissingInRules({'approved_by_position'}, rules), [
      'approved_by_position',
    ]);
    // Ключ личности, попавший в список правки, сторож видит.
    const leaky = '''
function labWorkKeys() {
  return ['results', 'patient_id'];
}''';
    expect(rulesKeyList(leaky, 'labWorkKeys').intersection(kLabIdentityKeys), {
      'patient_id',
    });
  });
}

/// Ключи, которые правка значений результата лаборатории не трогает
/// никогда: личность записи, ссылка на вид и версию, подписи проверки и
/// утверждения, заключение, гашение (комментарий `labFrozenKeys` в
/// firestore.rules).
const Set<String> kLabIdentityKeys = <String>{
  'clinic_id',
  'created_by',
  'created_at',
  'patient_id',
  'analysis_type_id',
  'analysis_type',
  'template_version',
  'order_id',
  'visit_id',
  'study_no',
  'study_year',
  'collected_at',
  'date',
  'verified_by',
  'verified_by_name',
  'verified_at',
  'approved_by',
  'approved_by_name',
  'approved_position',
  'approved_at',
  'conclusion',
  'conclusion_by',
  'conclusion_at',
  'voided',
  'void_reason',
  'voided_by',
  'voided_at',
};

final _draft = AnalysisRecord.fromJson(<String, dynamic>{
  'id': 'r',
  'full_name': 'Иванов',
  'birth_year': 1970,
  'analysis_type': 'Глюкоза',
  'date': '2026-12-01',
  'status': 'draft',
});

const _signer = ResultSigner(uid: 'u', name: 'Имя', position: 'Должность');

/// Все ключи, которые пишут шаги результата лаборатории и назначения.
Set<String> _writtenKeys() {
  const order = ResultOrderLink(
    orderId: 'o',
    status: 'collected',
    patientId: 'p',
    visitId: 'v',
    studyNo: 1,
    studyYear: 2026,
    collectedAtRaw: 0,
  );
  final keys = <String>{
    ...labResultCreateFields(
      status: kResultDone,
      signer: _signer,
      order: order,
      labComment: 'к',
      serverTime: 0,
    ).keys,
    for (final step in ResultStep.values)
      ...resultStepFields(
        step,
        signer: _signer,
        conclusion: 'з',
        serverTime: 0,
      ).keys,
    ...planOrderStep(
      orderStatus: 'collected',
      done: true,
      resultId: 'r',
      clinicId: 'c',
      uid: 'u',
      serverTime: 0,
    ).withResult!.keys,
  };
  return keys;
}

/// Ключи из [keys], которых нет в тексте правил [rules] строкой в кавычках.
List<String> keysMissingInRules(Set<String> keys, String rules) => [
  for (final k in keys)
    if (!rules.contains("'$k'")) k,
]..sort();

/// Строки списка, который возвращает функция правил [name]
/// (`function name() { return [...]; }`); пусто — функции нет.
Set<String> rulesKeyList(String rules, String name) {
  final m = RegExp(
    'function\\s+$name\\(\\)\\s*\\{\\s*return\\s*\\[([^\\]]*)\\]',
  ).firstMatch(rules);
  if (m == null) return const <String>{};
  return {
    for (final s in RegExp(r"'([a-z_]+)'").allMatches(m.group(1)!)) s.group(1)!,
  };
}
