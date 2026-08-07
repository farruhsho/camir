/// Сообщения пациенту через мессенджер — без сервера.
///
/// Бота у системы нет и быть не может без Cloud Functions, поэтому здесь не
/// «отправка», а ПОДГОТОВКА: приложение открывает окно мессенджера с уже
/// набранным текстом, а отправляет его человек своей рукой. Это не обходной
/// путь, а полезное свойство — см. [PatientMessage].
///
/// ГЛАВНОЕ ОГРАНИЧЕНИЕ, вокруг которого построены все шаблоны: сообщение
/// уходит в мессенджер третьей стороны, на телефон, который может лежать
/// открытым, быть общим для семьи или принадлежать уже другому человеку.
/// Поэтому в тексте НЕТ и не должно быть:
///   * диагноза и кода МКБ;
///   * значений результатов;
///   * НАЗВАНИЯ исследования — «результат ПЦР на гепатит C готов» раскрывает
///     диагноз ничуть не хуже самого диагноза;
///   * профиля центра — по той же причине в подпись идёт только название
///     клиники, без строки «гепатологический центр».
///
/// Всё, что сообщение имеет право сказать: «есть повод прийти, позвоните».
library;

/// Канал связи. Пока один: Telegram-бот требует webhook, то есть сервера.
enum MessageChannel {
  whatsapp('WhatsApp');

  const MessageChannel(this.label);

  final String label;
}

/// Повод для сообщения.
enum MessageTemplate {
  resultReady('Результат готов'),
  visitReminder('Напоминание о визите'),
  followupInvite('Приглашение на контроль');

  const MessageTemplate(this.label);

  final String label;
}

/// Готовое сообщение: кому, по какому поводу и с каким текстом.
///
/// Отправку НЕ выполняет и выполнить не может: [url] открывает окно мессенджера
/// с набранным текстом, а кнопку «отправить» нажимает сотрудник. Это защита от
/// самой опасной ошибки — сообщения о медицинском факте, ушедшего постороннему
/// человеку по опечатке в номере: перед отправкой сотрудник видит и номер, и
/// имя в чате.
class PatientMessage {
  const PatientMessage({
    required this.phone,
    required this.text,
    required this.template,
    this.channel = MessageChannel.whatsapp,
  });

  /// Номер в том виде, как он хранится в карте (`+996XXXXXXXXX`).
  final String phone;

  final String text;
  final MessageTemplate template;
  final MessageChannel channel;

  /// Ссылка, открывающая мессенджер с набранным текстом.
  ///
  /// `wa.me` требует номер БЕЗ плюса и без разделителей — только цифры;
  /// текст обязан быть percent-encoded, иначе перевод строки и кириллица
  /// обрежут сообщение на первом же спецсимволе.
  String get url =>
      'https://wa.me/${digitsForWhatsApp(phone)}?text=${Uri.encodeComponent(text)}';
}

/// Приводит номер к виду, который понимает `wa.me`: только цифры, с кодом
/// страны и без «+».
///
/// Возвращает `null`, если цифр нет вовсе. Номер БЕЗ кода страны дополняем
/// кыргызским 996 — в карте телефоны хранятся как `+996XXXXXXXXX`, но записи
/// разных лет попадаются в разном виде.
String? digitsForWhatsApp(String? raw) {
  final digits = (raw ?? '').replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) return null;
  if (digits.startsWith('996')) return digits;
  // Локальный номер (9 цифр) — дописываем код страны.
  if (digits.length == 9) return '996$digits';
  // Всё остальное отдаём как есть: чужой код страны — тоже валидный случай
  // (пациент из Казахстана), и «чинить» его нашей догадкой нельзя.
  return digits;
}

/// Можно ли вообще написать по этому номеру.
bool canMessage(String? phone) => digitsForWhatsApp(phone) != null;

/// Собирает текст сообщения.
///
/// [clinicName] — название клиники БЕЗ специальности: подпись «гепатологический
/// центр» в мессенджере равносильна разглашению диагноза.
/// [clinicPhone] — телефон для обратной связи; без него сообщение выглядит как
/// рассылка от неизвестного отправителя, и пациент его проигнорирует.
///
/// [visitDate] используется только шаблоном [MessageTemplate.visitReminder].
/// Название исследования сюда не передаётся НАМЕРЕННО — его нет в сигнатуре,
/// чтобы его нельзя было подставить «на всякий случай».
String buildMessageText({
  required MessageTemplate template,
  required String clinicName,
  String? clinicPhone,
  String? visitDate,
}) {
  final signature = <String>[
    clinicName.trim(),
    if (clinicPhone != null && clinicPhone.trim().isNotEmpty)
      'тел. ${clinicPhone.trim()}',
  ].where((s) => s.isNotEmpty).join(', ');

  final body = switch (template) {
    MessageTemplate.resultReady =>
      'Здравствуйте! Ваш результат готов — можно забрать в клинике '
          'или уточнить по телефону.',
    MessageTemplate.visitReminder =>
      visitDate == null || visitDate.trim().isEmpty
          ? 'Здравствуйте! Напоминаем о вашей записи в клинику.'
          : 'Здравствуйте! Напоминаем о вашей записи '
                '${_dmy(visitDate.trim())}.',
    MessageTemplate.followupInvite =>
      'Здравствуйте! Подошёл срок планового контроля. '
          'Пожалуйста, запишитесь на приём.',
  };

  return signature.isEmpty ? body : '$body\n\n$signature';
}

/// Причины, по которым писать пациенту не следует.
///
/// Возвращает `null`, если препятствий нет. Это НЕ запрет: связаться с
/// пациентом бывает нужно и без записанного согласия. Но сотрудник обязан
/// увидеть, что берёт это на себя, — а не узнать об этом от проверяющего.
String? messagingCaution({required String? phone, required bool? consent}) {
  if (!canMessage(phone)) return 'В карте не указан телефон.';
  // `null` и `false` различаются: «не спрашивали» — это пробел в карте,
  // «отказался» — осознанное решение пациента, и относиться к ним одинаково
  // нельзя.
  if (consent == false) {
    return 'Пациент отказался от сообщений в мессенджеры. '
        'Свяжитесь по телефону.';
  }
  if (consent == null) {
    return 'Согласие на сообщения в мессенджеры в карте не отмечено. '
        'Убедитесь, что пациент не против.';
  }
  return null;
}

/// Согласие явно получено — можно писать без предупреждения.
bool hasMessagingConsent(bool? consent) => consent == true;

String _dmy(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}
