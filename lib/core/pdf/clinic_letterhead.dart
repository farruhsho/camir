/// Фирменная шапка анализов и правильное название клиники
/// ОсОО «Зеленый Мир».
///
/// ЗАЧЕМ. Клинику завели в базе под неверным названием — «Ибн Сина», — и оно
/// печаталось на анализах, которые пациент уносит с собой. Название в
/// свидетельстве о регистрации — ОсОО «Зеленый Мир». Базу владелец просил не
/// менять, поэтому исправление — здесь, в одном месте: программа читает
/// прежнее название и показывает правильное ([correctClinicName]). Когда
/// название исправят и в базе, эта замена просто перестанет срабатывать, а
/// шапка останется: её выбирает правильное название.
///
/// Реквизиты в коде — исключение из правила «шапка — из настроек клиники»
/// (`PdfBrand`): владелец задал её текст и вид дословно. Чужой клинике она
/// не достаётся: у клиники с другим названием [clinicLetterheadFor] — `null`,
/// и бланк печатается с прежней шапкой.
library;

import 'zeleny_mir_logo.dart';

/// Название клиники так, как его показывает программа.
const String kZelenyMirFullName = 'ОсОО «Зеленый Мир»';

/// Прежнее неверное название, в кавычках или без, с «ОсОО» или без, в любом
/// падеже («выбрали Ибн Сину» в подписи чека). Пробел съедается только ВНУТРИ
/// кавычек: иначе замена склеивалась бы с соседними словами.
final RegExp _wrongName = RegExp(
  '(?:ОсОО\\s*)?(?:[«"“„]\\s*)?'
  '(?:Ибн[\\s-]*Син[аыеу]|Ibn[\\s-]*Sina)(?![а-яёa-z])'
  '(?:\\s*[»"”“])?',
  caseSensitive: false,
  unicode: true,
);

final RegExp _rightName = RegExp(
  'зел[её]ный\\s+мир',
  caseSensitive: false,
  unicode: true,
);

/// [name] с правильным названием клиники вместо «Ибн Сина»; прочие названия
/// возвращаются без изменений.
String correctClinicName(String name) =>
    name.replaceAll(_wrongName, kZelenyMirFullName);

/// Фирменная шапка анализов клиники.
class ClinicLetterhead {
  const ClinicLetterhead({
    required this.legalForm,
    required this.name,
    required this.address,
    required this.email,
    required this.logoSvg,
    required this.logoPng,
  });

  /// Мелкая строка над названием.
  final String legalForm;

  /// Название — крупно.
  final String name;
  final String address;
  final String email;

  /// Логотип для PDF — вектор: на печати чёткий при любом разрешении.
  final String logoSvg;

  /// Он же растром (base64 PNG) — для Word-копии.
  final String logoPng;
}

const ClinicLetterhead kZelenyMirLetterhead = ClinicLetterhead(
  legalForm: 'Общество с ограниченной ответственностью',
  name: 'Зеленый Мир',
  address:
      'Кыргызская Республика, Баткенская область, Кадамжайский район, '
      'село Уч-Коргон, ул. Мамазияева, 1',
  email: 'greenworld2021@mail.ru',
  logoSvg: kZelenyMirLogoSvg,
  logoPng: kZelenyMirLogoPng,
);

/// Фирменная шапка клиники с названием [clinicName] (прежним или правильным);
/// `null` — у клиники её нет.
ClinicLetterhead? clinicLetterheadFor(String? clinicName) =>
    _rightName.hasMatch(correctClinicName(clinicName ?? ''))
    ? kZelenyMirLetterhead
    : null;
