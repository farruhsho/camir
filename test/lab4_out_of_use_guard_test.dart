import 'dart:io';

import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/lab_revision.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сторожа редакций (фаза 4 «Ибн Сина»).
///
/// 1. «Проверил гашение — забыл замену». Заменённый редакцией результат
///    выбывает из расчётов, графиков, выгрузки и печати ТАК ЖЕ, как
///    погашенный (`AnalysisRecord.outOfUse`). Мест, где код спрашивает
///    `.voided`, — десятки, и каждое новое место, проверившее одно гашение,
///    молча вернуло бы исправленное значение (АЛТ 900 вместо 90) на кривую,
///    в FIB-4 или на бланк. Внимательностью это не держится — сторож
///    находит каждое чтение `.voided` в коде, работающем с анализами, рядом
///    с которым (±[kOutOfUseWindow] строк) не решён вопрос замены, кроме
///    мест из [kVoidOnlyReads], где речь именно о гашении (с причиной
///    почему).
/// 2. Ключи пакета редакции и замка назначения названы в `firestore.rules`
///    теми же именами, а границы причины совпадают с правилами: ключ,
///    названный иначе, проходит все тесты Dart и роняет исправление у
///    клиники одним «Недостаточно прав» (так в фазе 3 должность
///    утверждающего писалась под чужим именем).

/// Сколько строк вокруг чтения `.voided` смотрит сторож: проверка гашения и
/// следом проверка замены (`if (r.voided) {…} if (r.isSuperseded) {…}`)
/// считаются одним решением.
const int kOutOfUseWindow = 16;

/// Чтения `.voided` без решения о замене, которые ЗАКОННЫ: файл → строка
/// (после `trim()`) → почему. Новая строка здесь — только с причиной.
const Map<String, Map<String, String>> kVoidOnlyReads = {
  'lib/features/analyses/domain/result_writes.dart': {
    'final voidedBefore = forOrder.any((r) => r.voided);':
        'пояснение «прежний погашен» над бланком — о гашении; заменённый '
        'без действующей редакции решает замок назначения выше',
  },
  'lib/features/analyses/domain/trend.dart': {
    'if (f.voided) continue;': 'FibroscanRecord — у эластометрии редакций нет',
  },
  'lib/features/followup/domain/followup.dart': {
    'if (f.voided) continue;': 'FibroscanRecord — у эластометрии редакций нет',
  },
  'lib/features/analyses/presentation/analyses_screen.dart': {
    'r.voided &&':
        '«Внести заново по назначению» — только после гашения; заменённый '
        'исправлен редакцией, вносить заново нечего',
  },
  'lib/features/patients/presentation/patients_screen.dart': {
    'voided: r.voided,': 'FibroscanRecord (история эластометрии в карте)',
    'if (r.voided || lsm == null) return null;': 'FibroscanRecord',
    'if (r.voided || cap == null) return null;': 'FibroscanRecord',
    "if (r.voided) return 'Причина: \${r.voidReason ?? 'не указана'}';":
        'FibroscanRecord (у анализов строка рядом с решением о замене)',
    'if (r.voided) ...[': 'FibroscanRecord (детальный лист эластометрии)',
    'strong: !r.voided,': 'FibroscanRecord',
    'if (!r.voided && r.lsm != null && stage == null)': 'FibroscanRecord',
  },
};

/// Чтение признака гашения: `x.voided`, `x?.voided`, `data['voided']`.
/// Получатель — с маленькой буквы: `LabIssueValidityKind.voided` — имя
/// значения перечисления, а не чтение записи.
final RegExp _voidRead = RegExp(
  r"\b[a-z_][A-Za-z0-9_]*[?!]?\.voided\b|\[\s*'voided'\s*\]",
);

/// Решение о замене в коде (не в комментарии): `isSuperseded`, `outOfUse`,
/// ключи `superseded_*`.
final RegExp _supersededDecided = RegExp(
  r'supersed|outOfUse',
  caseSensitive: false,
);

class VoidRead {
  const VoidRead(this.path, this.line, this.text);
  final String path;
  final int line;
  final String text;

  @override
  String toString() => '$path:$line: $text';
}

/// Чтения `.voided` в [source] (файл [path]), рядом с которыми замена не
/// решена. Комментарии не считаются ни чтением, ни решением.
List<VoidRead> undecidedVoidReads(String path, String source) {
  final lines = source.split('\n');
  bool isComment(String l) => l.trimLeft().startsWith('//');
  final out = <VoidRead>[];
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (isComment(l) || !_voidRead.hasMatch(l)) continue;
    final from = i - kOutOfUseWindow < 0 ? 0 : i - kOutOfUseWindow;
    final to = i + kOutOfUseWindow >= lines.length
        ? lines.length - 1
        : i + kOutOfUseWindow;
    var decided = false;
    for (var j = from; j <= to && !decided; j++) {
      if (!isComment(lines[j]) && _supersededDecided.hasMatch(lines[j])) {
        decided = true;
      }
    }
    if (!decided) out.add(VoidRead(path, i + 1, l.trim()));
  }
  return out;
}

/// Код, работающий с записями анализов: ссылается на модель или репозиторий.
/// Сама модель (`analysis_record.dart`) определяет `outOfUse` и не
/// проверяется; сгенерированные файлы — тоже.
bool _touchesAnalyses(String path, String source) =>
    !path.endsWith('analyses/domain/analysis_record.dart') &&
    !path.endsWith('.g.dart') &&
    !path.endsWith('.freezed.dart') &&
    (source.contains('AnalysisRecord') ||
        source.contains('analysis_record.dart') ||
        source.contains('analyses_repository.dart'));

void main() {
  group('Сторож «гашение без замены»', () {
    final files = <String, String>{
      for (final f
          in Directory('lib')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart')))
        f.path.replaceAll('\\', '/'): f.readAsStringSync().replaceAll(
          '\r\n',
          '\n',
        ),
    };
    final scanned = {
      for (final e in files.entries)
        if (_touchesAnalyses(e.key, e.value)) e.key: e.value,
    };

    test('каждое чтение .voided в коде анализов решает и замену редакцией', () {
      final problems = <String>[];
      var reads = 0;
      for (final e in scanned.entries) {
        reads += _voidRead
            .allMatches(
              e.value
                  .split('\n')
                  .where((l) => !l.trimLeft().startsWith('//'))
                  .join('\n'),
            )
            .length;
        final allowed = kVoidOnlyReads[e.key] ?? const <String, String>{};
        for (final r in undecidedVoidReads(e.key, e.value)) {
          if (!allowed.containsKey(r.text)) problems.add('$r');
        }
      }
      // Разбор, нашедший подозрительно мало, — слепой сторож, а не чистый
      // код: молча «пройти», ничего не проверив, он не должен.
      expect(
        scanned.length,
        greaterThan(15),
        reason: 'сторож нашёл мало файлов кода анализов — разбор сломан',
      );
      expect(
        reads,
        greaterThan(25),
        reason: 'сторож нашёл мало чтений .voided — разбор сломан',
      );
      expect(
        problems,
        isEmpty,
        reason:
            'Здесь проверяется только гашение. Заменённый редакцией '
            'результат (isSuperseded) должен выбывать отсюда так же — '
            'используйте outOfUse или решите замену рядом; если речь именно '
            'о гашении (причина, «внести заново», эластометрия) — внесите '
            'строку в kVoidOnlyReads с причиной:\n${problems.join('\n')}',
      );
    });

    test('список исключений не устарел: каждая строка в нём ещё есть', () {
      final stale = <String>[];
      kVoidOnlyReads.forEach((path, lines) {
        final src = files[path];
        for (final line in lines.keys) {
          final present =
              src != null &&
              undecidedVoidReads(path, src).any((r) => r.text == line);
          if (!present) stale.add('$path: $line');
        }
      });
      expect(
        stale,
        isEmpty,
        reason:
            'Этих строк больше нет (или замена рядом уже решена) — уберите '
            'их из kVoidOnlyReads, иначе список врёт о коде:\n'
            '${stale.join('\n')}',
      );
    });

    test('сторож видит то, что охраняет', () {
      // Новый потребитель, проверивший одно гашение, — находка.
      const forgot = '''
for (final r in records) {
  if (r.voided) continue;
  sum += r.value;
}''';
      expect(
        undecidedVoidReads('x.dart', forgot).single.text,
        'if (r.voided) continue;',
      );
      // Сырой документ — тоже.
      expect(
        undecidedVoidReads('x.dart', "if (data?['voided'] == true) {}"),
        hasLength(1),
      );
      // Решение о замене рядом — не находка.
      const paired = '''
if (r.voided) return 'погашен';
if (r.isSuperseded) return 'заменён';''';
      expect(undecidedVoidReads('x.dart', paired), isEmpty);
      expect(
        undecidedVoidReads('x.dart', 'if (r.outOfUse) continue;'),
        isEmpty,
      );
      // Замена, упомянутая только в комментарии, решением не считается.
      const onlyComment = '''
// здесь и superseded, и outOfUse — словами
if (r.voided) continue;''';
      expect(undecidedVoidReads('x.dart', onlyComment), hasLength(1));
      // Значение перечисления — не чтение записи.
      expect(
        undecidedVoidReads('x.dart', 'k == LabIssueValidityKind.voided'),
        isEmpty,
      );
      // Далеко от решения о замене — находка.
      final far = [
        'if (r.voided) continue;',
        for (var i = 0; i < kOutOfUseWindow + 2; i++) 'x();',
        'if (r.isSuperseded) continue;',
      ].join('\n');
      expect(undecidedVoidReads('x.dart', far), hasLength(1));
    });
  });

  group('Ключи редакции и замка назначения — в правилах', () {
    final rules = File('firestore.rules').readAsStringSync();
    final old = AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'r1',
      'clinic_id': 'c',
      'patient_id': 'p',
      'full_name': 'Иванов',
      'birth_year': 1970,
      'analysis_type': 'АЛТ',
      'analysis_type_id': 't',
      'template_version': 1,
      'date': '2026-12-01',
      'order_id': 'o',
      'study_no': 1,
      'study_year': 2026,
      'status': 'approved',
      'result': '40',
    });
    const order = ResultOrderLink(
      orderId: 'o',
      status: 'resulted',
      patientId: 'p',
      studyNo: 1,
      studyYear: 2026,
      analysisTypeId: 't',
      resultId: 'r1',
    );
    final plan = buildRevisionWrites(
      old,
      RevisionValues.copyOf(old),
      'ошибка ввода',
      const ResultSigner(uid: 'u', name: 'Имя'),
      newId: 'r2',
      order: order,
      forOrder: [old],
      clinicId: 'c',
      done: true,
      serverTime: 0,
      oldIssued: false,
      // Значения те же — редакция исправляет комментарий (иначе отказ
      // «редакция ничего не меняет»).
      labComment: 'Гемолиз',
    );

    test('пакет собран', () => expect(plan.refusal, isNull));

    test('каждый ключ редакции назван в правилах', () {
      // Ключи создания результата фазы 3 сверяет lab3_result_keys_guard;
      // здесь — то, что добавила редакция, пометка старого и замок.
      final keys = <String>{
        ...plan.newResult!.keys.where(
          (k) => const {
            'supersedes_id',
            'revision',
            'correction_reason',
          }.contains(k),
        ),
        ...plan.oldUpdate!.keys,
        ...plan.orderUpdate!.keys,
      };
      expect(keys, contains('supersedes_id'));
      final missing = [
        for (final k in keys)
          if (!rules.contains("'$k'")) k,
      ];
      expect(missing, isEmpty, reason: 'правила не знают ключей: $missing');
    });

    test('пометка «заменён» — ровно список правил (hasOnly и hasAll)', () {
      final m = RegExp(
        r"function labSupersedeOk[\s\S]*?touched\(\)\.hasOnly\(\[([^\]]*)\]\)",
      ).firstMatch(rules);
      expect(
        m,
        isNotNull,
        reason: 'в правилах нет labSupersedeOk — сторож слеп',
      );
      final listed = {
        for (final s in RegExp(r"'([a-z_]+)'").allMatches(m!.group(1)!))
          s.group(1)!,
      };
      expect(plan.oldUpdate!.keys.toSet(), listed);
    });

    test('замок назначения без смены статуса — правится только им и '
        'подписью правки', () {
      final m = RegExp(
        r"was == now && touched\(\)\.hasAny\(\['result_id'\]\)\s*&& "
        r"touched\(\)\.hasOnly\(\[([^\]]*)\]\)",
      ).firstMatch(rules);
      expect(m, isNotNull, reason: 'в правилах нет ветки замка — сторож слеп');
      final listed = {
        for (final s in RegExp(r"'([a-z_]+)'").allMatches(m!.group(1)!))
          s.group(1)!,
      };
      // Статус и клиника пишутся прежними — правилами они не «тронуты».
      final changed = plan.orderUpdate!.keys.toSet()
        ..removeAll(<String>{'status', 'clinic_id'});
      expect(changed.difference(listed), isEmpty);
    });

    test('границы причины исправления — как в правилах', () {
      expect(
        rules,
        contains('correction_reason.size() <= $kCorrectionReasonMax'),
      );
      expect(
        rules,
        contains('correction_reason.trim().size() >= $kCorrectionReasonMin'),
      );
    });
  });
}
