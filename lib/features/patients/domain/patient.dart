import 'package:cloud_firestore/cloud_firestore.dart';

// С префиксом: у карты есть свой геттер `referralLabel`, и без префикса вызов
// общей функции внутри класса разрешился бы в него.
import '../../referrals/domain/referral_kind.dart' as referrals;

/// Пол пациента (значения поля `sex` в Firestore).
///
/// Нужен НЕ для анкеты: почти все лабораторные референсы (гемоглобин,
/// гематокрит, эритроциты, ферритин, креатинин, СОЭ) различаются по полу, а
/// индексы фиброза считаются от них. Пока пола нет, «норма/выше/ниже» в
/// результатах анализов заведомо приблизительна.
///
/// Поле необязательное: у карт, заведённых раньше, его нет, и заставлять
/// регистратуру задним числом дозаполнять картотеку нельзя.
const String kSexMale = 'm';
const String kSexFemale = 'f';

const Map<String, String> kSexLabels = <String, String>{
  kSexMale: 'Мужской',
  kSexFemale: 'Женский',
};

/// Порядок для выпадашки пола.
const List<String> kSexValues = <String>[kSexMale, kSexFemale];

/// Группа крови по AB0 и резус-фактор — хранятся отдельными полями
/// (`blood_group`, `rh_factor`), чтобы искать по группе без разбора строки.
///
/// Оба необязательны: у карт, заведённых раньше, их нет, а выдумывать
/// клинические данные задним числом нельзя.
const String kBloodO = 'O';
const String kBloodA = 'A';
const String kBloodB = 'B';
const String kBloodAB = 'AB';

/// Порядок для выпадашки. Подписи — с римской нумерацией, как в направлениях.
const Map<String, String> kBloodGroupLabels = <String, String>{
  kBloodO: 'O (I)',
  kBloodA: 'A (II)',
  kBloodB: 'B (III)',
  kBloodAB: 'AB (IV)',
};

const String kRhPositive = '+';
const String kRhNegative = '-';

const Map<String, String> kRhLabels = <String, String>{
  kRhPositive: 'Rh+ (положительный)',
  kRhNegative: 'Rh− (отрицательный)',
};

/// Персональный номер гражданина КР — ровно 14 цифр.
const int kPinLength = 14;

/// Ключи направлений, которые были в коде до справочника клиники
/// (`referral_kinds`, lib/features/referrals). Остаются ради истории: ими
/// подписаны старые карты и приёмы, и по ним ищется раздел после оплаты.
/// [kReferralAnalyses] СНЯТ (решение владельца) — выбрать его нельзя, но
/// старая запись по-прежнему показывает «Анализы».
const String kReferralFibroscan = 'fibroscan';
const String kReferralAnalyses = 'analyses';
const String kReferralConsult = 'consultation';

/// Подписи направлений ПРЕЖНИХ версий — только для истории.
///
/// НЕ список выбора: раньше Регистратура и карта строили выпадашку прямо из
/// этой карты, и «Анализы» нельзя было убрать без выпуска программы. Список
/// выбора — справочник клиники (`activeReferralKindsProvider`), подпись —
/// [Patient.referralLabel] / `referralLabel()` из referral_kind.dart.
const Map<String, String> kReferralLabels = referrals.kLegacyReferralLabels;

/// Карточка пациента гематологического центра «Цадмир».
///
/// Простой immutable-класс с [fromMap]/[toMap] под коллекцию Firestore
/// `patients` — без Dio/бэкенда. Ключи документа хранятся в snake_case.
///
/// Модель даты рождения хранит **полную дату** [birthDate] (когда она известна)
/// и сохраняет обратную совместимость со старым полем `birth_year`:
///  * [birthDate] — `DateTime?`, разбирается из ISO `birth_date` (`ГГГГ-ММ-ДД`);
///  * [birthYear] — производный год: `birthDate?.year ?? legacy birth_year`
///    (0, если неизвестен) — на него опираются денормализация визитов и поиск
///    по фиброскану;
///  * [age] — полных лет от [birthDate] до текущего момента (`null`, если дата
///    неизвестна);
///  * [birthDisplay] — человекочитаемая подпись: `ДД.ММ.ГГГГ` при полной дате,
///    иначе `г.р. ГГГГ`, либо пустая строка, если год неизвестен.
///
/// [toMap] всегда пишет `birth_year` (int) для обратной совместимости и
/// дополнительно `birth_date` (ISO) — когда полная дата известна. [fromMap]
/// читает `birth_date`, если он есть, иначе — устаревший `birth_year`.
class Patient {
  const Patient({
    required this.id,
    required this.mrn,
    required this.lastName,
    required this.firstName,
    this.middleName,
    this.sex,
    this.address,
    this.pin,
    this.email,
    this.bloodGroup,
    this.rhFactor,
    this.allergies,
    this.icdCode,
    int birthYear = 0,
    this.birthDate,
    this.phone,
    this.disease,
    this.referral,
    this.consultation,
    this.registeredAt,
    this.messagingConsent,
  }) : _birthYear = birthYear;

  final String id;

  /// № карты — последовательный номер, сгенерированный счётчиком при создании.
  final String mrn;
  final String lastName;
  final String firstName;
  final String? middleName;

  /// Пол ([kSexMale]/[kSexFemale]) либо `null` — «не указан» (старые карты).
  final String? sex;

  /// Адрес проживания — нужен для направлений, выписок и извещений.
  final String? address;

  /// Персональный номер (ПИН КР, [kPinLength] цифр). Идентификатор пациента для
  /// государственных форм; для дедупа НЕ используется — вводится не всегда.
  final String? pin;

  final String? email;

  /// Группа крови по AB0 ([kBloodGroupLabels]) и резус ([kRhLabels]).
  final String? bloodGroup;
  final String? rhFactor;

  /// Аллергологический анамнез — свободный текст. Показывается в карте
  /// предупреждением: это то, что обязано попасться врачу на глаза до
  /// назначения.
  final String? allergies;

  /// Основной диагноз кодом МКБ-10 («B18.2»).
  ///
  /// Существует ВМЕСТЕ со свободным [disease], а не вместо него: старые карты
  /// заполнены только текстом, и обнулять их нельзя. Именно код делает
  /// картотеку диспансерным регистром — по нему считаются когорты («сколько
  /// пациентов с ВГС»), чего свободная строка не позволяла в принципе.
  final String? icdCode;

  /// Группа крови одной строкой: «A (II) Rh+» либо `null`, если не заполнена.
  String? get bloodDisplay {
    final g = bloodGroup;
    if (g == null) return null;
    final label = kBloodGroupLabels[g] ?? g;
    final rh = rhFactor;
    if (rh == null) return label;
    return '$label ${rh == kRhNegative ? 'Rh−' : 'Rh+'}';
  }

  /// Есть ли отмеченная аллергия (для предупреждающей плашки в карте).
  bool get hasAllergies => (allergies ?? '').trim().isNotEmpty;

  /// Устаревший хранимый год рождения (`birth_year`). Используется как запасной
  /// источник для [birthYear], когда полная [birthDate] неизвестна. Не читать
  /// напрямую — брать производный геттер [birthYear].
  final int _birthYear;

  /// Полная дата рождения (`birth_date`, ISO `ГГГГ-ММ-ДД`) — `null`, если
  /// известен только год или дата не заполнена.
  final DateTime? birthDate;

  /// Телефон в формате `+996XXXXXXXXX`.
  final String? phone;

  /// Согласие пациента на сообщения в мессенджеры.
  ///
  /// ТРИ состояния, и различать их обязательно: `true` — согласился,
  /// `false` — отказался, `null` — не спрашивали. Свести `null` к `false`
  /// значило бы приписать пациенту отказ, которого он не давал; свести к
  /// `true` — отправлять сообщения без согласия. У всех карт, заведённых до
  /// появления поля, здесь `null`, и это честно.
  final bool? messagingConsent;

  /// Вид болезни (первичное направление гематолога).
  final String? disease;

  /// Ключ направления (`ReferralKind.key`) при ПЕРВОЙ регистрации. Старые
  /// карты могут нести снятое [kReferralAnalyses].
  final String? referral;

  /// Заметка консультации, оставленная при регистрации.
  final String? consultation;

  /// Когда пациент зарегистрирован (`created_at` из Firestore).
  final DateTime? registeredAt;

  /// Год рождения: из полной даты, иначе — устаревший `birth_year` (0, если
  /// неизвестен). На него опираются денормализация визитов и поиск фиброскана.
  int get birthYear => birthDate?.year ?? _birthYear;

  /// Полных лет от [birthDate] до сегодняшнего дня (`null`, если дата неизвестна).
  int? get age {
    final d = birthDate;
    if (d == null) return null;
    final now = DateTime.now();
    var years = now.year - d.year;
    if (now.month < d.month || (now.month == d.month && now.day < d.day)) {
      years--;
    }
    return years < 0 ? 0 : years;
  }

  /// Человекочитаемая дата рождения: `ДД.ММ.ГГГГ` при полной дате, иначе
  /// `г.р. ГГГГ`; пустая строка, если год рождения неизвестен.
  String get birthDisplay {
    final d = birthDate;
    if (d != null) {
      final dd = d.day.toString().padLeft(2, '0');
      final mm = d.month.toString().padLeft(2, '0');
      final yyyy = d.year.toString().padLeft(4, '0');
      return '$dd.$mm.$yyyy';
    }
    final y = birthYear;
    return y > 0 ? 'г.р. $y' : '';
  }

  /// ФИО одной строкой «Фамилия Имя Отчество» (пустые части опускаются).
  String get fullName => <String>[
    lastName,
    firstName,
    ?middleName,
  ].where((p) => p.trim().isNotEmpty).join(' ');

  /// Инициалы для аватара (Фамилия + Имя).
  String get initials {
    final a = lastName.isNotEmpty ? lastName[0] : '';
    final b = firstName.isNotEmpty ? firstName[0] : '';
    return '$a$b'.toUpperCase();
  }

  /// Русская подпись направления (или `null`, если не задано): подписи
  /// прежних версий и стандартного набора, для неизвестного ключа —
  /// «Направление «key»» (раньше выводился сам английский слаг).
  String? get referralLabel =>
      referralLabelIn(const <referrals.ReferralKind>[]);

  /// То же, с поиском по справочнику клиники [kinds] (включая скрытые):
  /// своё направление клиники подписывается её названием.
  String? referralLabelIn(Iterable<referrals.ReferralKind> kinds) {
    if (referral == null || referral!.trim().isEmpty) return null;
    return referrals.referralLabel(referral, kinds);
  }

  /// Русская подпись пола («Не указан» — для карт без поля).
  String get sexLabel => kSexLabels[sex] ?? 'Не указан';

  /// Принимает значение, только если оно есть в справочнике; мусор трактуем
  /// как «не заполнено», а не роняем разбор карты.
  static String? _oneOf(dynamic v, Iterable<String> allowed) {
    final s = v?.toString().trim();
    if (s == null || s.isEmpty) return null;
    return allowed.contains(s) ? s : null;
  }

  /// Нормализует значение пола из документа: принимаем только известные коды,
  /// мусор трактуем как «не указан», а не роняем разбор карты.
  static String? _readSex(dynamic v) {
    final s = v?.toString().trim().toLowerCase();
    if (s == null || s.isEmpty) return null;
    return kSexValues.contains(s) ? s : null;
  }

  factory Patient.fromMap(Map<String, dynamic> map) {
    DateTime? readTs(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      if (v is String) return DateTime.tryParse(v);
      return null;
    }

    /// Полная дата рождения из `birth_date`: ISO-строка `ГГГГ-ММ-ДД`
    /// (или Timestamp/DateTime на всякий случай). Дату нормализуем до
    /// «календарной» (без времени/таймзоны).
    DateTime? readBirthDate(dynamic v) {
      DateTime? parsed;
      if (v is Timestamp) {
        parsed = v.toDate();
      } else if (v is DateTime) {
        parsed = v;
      } else if (v is String && v.trim().isNotEmpty) {
        parsed = DateTime.tryParse(v.trim());
      }
      if (parsed == null) return null;
      return DateTime(parsed.year, parsed.month, parsed.day);
    }

    int readYear(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('${v ?? ''}') ?? 0;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    return Patient(
      id: map['id']?.toString() ?? '',
      mrn: map['mrn']?.toString() ?? '',
      lastName: map['last_name']?.toString() ?? '',
      firstName: map['first_name']?.toString() ?? '',
      middleName: str(map['middle_name']),
      sex: _readSex(map['sex']),
      address: str(map['address']),
      pin: str(map['pin']),
      email: str(map['email']),
      bloodGroup: _oneOf(map['blood_group'], kBloodGroupLabels.keys),
      rhFactor: _oneOf(map['rh_factor'], kRhLabels.keys),
      allergies: str(map['allergies']),
      icdCode: str(map['icd_code']),
      birthDate: readBirthDate(map['birth_date']),
      birthYear: readYear(map['birth_year']),
      phone: str(map['phone']),
      messagingConsent: map['messaging_consent'] is bool
          ? map['messaging_consent'] as bool
          : null,
      disease: str(map['disease']),
      referral: str(map['referral']),
      consultation: str(map['consultation']),
      registeredAt: readTs(map['created_at']),
    );
  }

  /// Поля для записи в Firestore (без `id`/`created_at` — их ставит репозиторий).
  ///
  /// `birth_year` пишется всегда (обратная совместимость с денормализацией
  /// визитов и поиском фиброскана), `birth_date` (ISO `ГГГГ-ММ-ДД`) — только
  /// когда известна полная дата.
  Map<String, dynamic> toMap() {
    final d = birthDate;
    return <String, dynamic>{
      'mrn': mrn,
      'last_name': lastName,
      'first_name': firstName,
      if (middleName != null && middleName!.isNotEmpty)
        'middle_name': middleName,
      if (sex != null) 'sex': sex,
      if (address != null && address!.isNotEmpty) 'address': address,
      if (pin != null && pin!.isNotEmpty) 'pin': pin,
      if (email != null && email!.isNotEmpty) 'email': email,
      if (bloodGroup != null) 'blood_group': bloodGroup,
      if (rhFactor != null) 'rh_factor': rhFactor,
      if (allergies != null && allergies!.isNotEmpty) 'allergies': allergies,
      if (icdCode != null && icdCode!.isNotEmpty) 'icd_code': icdCode,
      'birth_year': birthYear,
      if (d != null)
        'birth_date':
            '${d.year.toString().padLeft(4, '0')}-'
            '${d.month.toString().padLeft(2, '0')}-'
            '${d.day.toString().padLeft(2, '0')}',
      if (phone != null && phone!.isNotEmpty) 'phone': phone,
      'messaging_consent': ?messagingConsent,
      if (disease != null && disease!.isNotEmpty) 'disease': disease,
      if (referral != null && referral!.isNotEmpty) 'referral': referral,
      if (consultation != null && consultation!.isNotEmpty)
        'consultation': consultation,
    };
  }
}
