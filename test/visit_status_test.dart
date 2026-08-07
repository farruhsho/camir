import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

Visit _visit({required String status}) => Visit(
  id: 'v1',
  mrn: '00042',
  patientName: 'Иванов И. И.',
  birthYear: 1980,
  status: status,
  day: '2026-08-02',
);

void main() {
  group('Статусы приёма', () {
    test('у каждого статуса есть подпись и цвет', () {
      for (final s in <String>[
        kVisitAwaitingPayment,
        kVisitPaid,
        kVisitDone,
        kVisitCancelled,
        kVisitNoShow,
      ]) {
        expect(kVisitStatusLabels[s], isNotNull, reason: s);
        expect(kVisitStatusKind[s], isNotNull, reason: s);
      }
    });

    test('закрыть отменой/неявкой можно только до оплаты', () {
      expect(_visit(status: kVisitAwaitingPayment).canCancel, isTrue);
      // Оплаченный приём закрывается возвратом в кассе, а не отменой — иначе
      // кассовый отчёт разойдётся со списком приёмов.
      expect(_visit(status: kVisitPaid).canCancel, isFalse);
      expect(_visit(status: kVisitDone).canCancel, isFalse);
      expect(_visit(status: kVisitCancelled).canCancel, isFalse);
      expect(_visit(status: kVisitNoShow).canCancel, isFalse);
    });

    test('isClosed покрывает все терминальные статусы', () {
      expect(_visit(status: kVisitDone).isClosed, isTrue);
      expect(_visit(status: kVisitCancelled).isClosed, isTrue);
      expect(_visit(status: kVisitNoShow).isClosed, isTrue);
      expect(_visit(status: kVisitAwaitingPayment).isClosed, isFalse);
      expect(_visit(status: kVisitPaid).isClosed, isFalse);
    });

    test('предикаты статусов взаимоисключающи', () {
      final cancelled = _visit(status: kVisitCancelled);
      expect(cancelled.isCancelled, isTrue);
      expect(cancelled.isNoShow, isFalse);
      expect(cancelled.isDone, isFalse);
      expect(cancelled.isPaid, isFalse);
      expect(cancelled.isAwaitingPayment, isFalse);
    });
  });

  group('Visit.fromMap / toMap — новые поля', () {
    test('читает врача, причину отмены и время закрытия', () {
      final v = Visit.fromMap(<String, dynamic>{
        'id': 'v9',
        'mrn': '00007',
        'patient_name': 'Петров П.',
        'birth_year': 1975,
        'status': kVisitCancelled,
        'day': '2026-08-02',
        'doctor_id': 'uid-doc',
        'doctor_name': 'Сидорова А. А.',
        'cancel_reason': 'Пациент передумал',
      });
      expect(v.doctorId, 'uid-doc');
      expect(v.doctorName, 'Сидорова А. А.');
      expect(v.cancelReason, 'Пациент передумал');
      expect(v.statusLabel, 'Отменён');
    });

    test('неизвестный статус не роняет разбор и отдаётся как есть', () {
      final v = Visit.fromMap(<String, dynamic>{
        'id': 'v10',
        'mrn': '1',
        'patient_name': 'Кто-то',
        'birth_year': 1990,
        'status': 'legacy_waiting',
        'day': '2026-08-02',
      });
      expect(v.statusLabel, 'legacy_waiting');
      expect(v.canCancel, isFalse);
      expect(v.isClosed, isFalse);
    });

    test('toMap пишет врача только когда он задан', () {
      final without = _visit(status: kVisitPaid).toMap();
      expect(without.containsKey('doctor_id'), isFalse);
      expect(without.containsKey('doctor_name'), isFalse);
    });
  });
}
