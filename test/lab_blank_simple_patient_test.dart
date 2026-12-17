// Простой режим, ввод пациента вручную (жалоба «Ибн Сина» 17.12.2026:
// «не выходит сохранённые пациенты»): из ФИО одной строкой и полной даты
// рождения заводится карта пациента.

import 'package:cadmir/features/analyses/presentation/analyses_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final birth = DateTime(1990, 3, 14);

  test('ФИО делится на фамилию, имя и отчество', () {
    final d = simplePatientDraft(
      fullName: '  Асанова   Айгуль Бакытовна ',
      birthDate: birth,
      phone: '+996700123456',
    )!;
    expect(d.lastName, 'Асанова');
    expect(d.firstName, 'Айгуль');
    expect(d.middleName, 'Бакытовна');
    expect(d.birthIso, '1990-03-14');
    expect(d.phone, '+996700123456');
  });

  test('отчество из нескольких слов и без отчества', () {
    expect(
      simplePatientDraft(
        fullName: 'Иванов Иван Бакыт уулу',
        birthDate: birth,
      )!.middleName,
      'Бакыт уулу',
    );
    expect(
      simplePatientDraft(fullName: 'Иванов Иван', birthDate: birth)!.middleName,
      isNull,
    );
  });

  test('одно слово — карты нет', () {
    expect(simplePatientDraft(fullName: 'Иванов', birthDate: birth), isNull);
    expect(simplePatientDraft(fullName: '   ', birthDate: birth), isNull);
  });
}
