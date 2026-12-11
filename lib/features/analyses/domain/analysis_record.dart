import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

import 'analysis_value.dart';

/// Запись лабораторного анализа (коллекция Firestore `analyses`).
///
/// Пациент может быть выбран из картотеки ([patientId] заполнен) либо введён
/// вручную (ФИО / год рождения / телефон без ссылки на карту). [result] и
/// [phone] необязательны; [date] хранится строкой в ISO-формате `YYYY-MM-DD`
/// (экран показывает её как ДД.ММ.ГГГГ).
///
/// РЕЗУЛЬТАТ хранится двумя способами:
///  * [result] — одна строка, как было исторически: для одиночных видов
///    анализа (АЛТ, HBSAg маркер) этого достаточно;
///  * [results] — список показателей ПАНЕЛИ ([AnalysisValue]): ОАК, биохимия
///    печени и всё, что прибор отдаёт десятками значений. Без него нельзя было
///    ни посчитать FIB-4, ни построить график динамики показателя, ни принять
///    выгрузку с анализатора.
///
/// Класс написан вручную (`fromJson`/`toJson`), как `Patient`, `Visit` и
/// `Payment`. Раньше он был единственной freezed-моделью среди них — перевод
/// выравнивает модели между собой и снимает зависимость журнала анализов от
/// кодогенерации. Имена `fromJson`/`toJson` и все ключи документа сохранены
/// один-в-один, поэтому репозиторий и существующие тесты не менялись.
class AnalysisRecord {
  const AnalysisRecord({
    required this.id,
    this.patientId,
    required this.fullName,
    required this.birthYear,
    this.phone,
    required this.analysisType,
    this.result,
    this.results = const <AnalysisValue>[],
    this.orderId,
    required this.date,
    this.voided = false,
    this.voidReason,
    this.voidKind,
    this.analysisTypeId,
    this.templateTracked = false,
    this.templateVersion,
    this.resultValue,
    this.status,
    this.visitId,
    this.studyNo,
    this.studyYear,
    this.collectedAt,
    this.performedBy,
    this.performedByName,
    this.performedAt,
    this.verifiedBy,
    this.verifiedByName,
    this.verifiedAt,
    this.approvedBy,
    this.approvedByName,
    this.approvedByPosition,
    this.approvedAt,
    this.labComment,
    this.labCommentBy,
    this.labCommentAt,
    this.conclusion,
    this.conclusionBy,
    this.conclusionAt,
    this.createdBy,
    this.valueEditors = const <String>[],
    this.supersedesId,
    this.supersededById,
    this.supersededAt,
    this.supersededBy,
    this.revision,
    this.correctionReason,
    this.issuedAncestorId,
    this.header = const <String, String>{},
  });

  final String id;
  final String? patientId;
  final String fullName;
  final int birthYear;
  final String? phone;

  /// Название вида анализа (совпадает с `AnalysisType.name`).
  final String analysisType;

  /// Результат одиночного вида анализа одной строкой.
  final String? result;

  /// Показатели панели со снимком единицы, референса и флага отклонения.
  /// Пустой список — обычный одиночный анализ (значение в [result]).
  final List<AnalysisValue> results;

  /// Назначение (`orders/{id}`), по которому выполнено исследование.
  ///
  /// Обратная сторона связи: по заказу видно, каким документом он закрыт, а по
  /// результату — по какому назначению он сделан. `null` у записей, заведённых
  /// вручную без назначения (журнальный ввод остаётся допустимым).
  final String? orderId;

  final String date;

  /// Запись погашена: заведена ошибочно и аннулирована с указанием причины.
  ///
  /// Раньше такую запись УДАЛЯЛИ, и значение, по которому уже могли посчитать
  /// FIB-4 и назначить терапию, исчезало бесследно. Теперь оно остаётся в
  /// карте — видимым, перечёркнутым и с причиной, — но выбывает из всех
  /// расчётов: см. [isUsable].
  final bool voided;

  /// Почему погашена. Обязательна при гашении (проверяют и правила Firestore).
  final String? voidReason;

  /// Категория гашения (`void_kind`) как записана: [kVoidKindWrongPatient]
  /// или `null` — обычное гашение. Читать — через [wrongPatientVoid]: сырое
  /// значение у записи, которую правила с категорией не гасят, ничего не
  /// значит.
  final String? voidKind;

  /// Вид анализа по id справочника (`analysis_types/{id}`).
  ///
  /// Раньше запись знала вид только по НАЗВАНИЮ ([analysisType]): переименуй
  /// вид — и у его старых результатов пропадали единица, норма и флаг.
  /// Пишется у НОВЫХ результатов в любой клинике, когда вид известен; правила
  /// не дают его сменить. У старых записей `null` — они ищут вид по
  /// названию, как раньше ([findAnalysisTypeFor]).
  final String? analysisTypeId;

  /// Запись внесена в клинике с «Лабораторным процессом»: ключ
  /// `template_version` в документе ЕСТЬ (числом или `null`).
  ///
  /// Отличает «нормы не утверждены» ([normsNotApproved]) от старой записи
  /// «Цадмир», у которой ключа нет вовсе и нормы брались из справочника.
  final bool templateTracked;

  /// Номер УТВЕРЖДЁННОЙ версии норм вида (`analysis_type_versions/
  /// {analysisTypeId}__v{N}`), по которой выставлены нормы и флаги этой
  /// записи. `null` при [templateTracked] — версии на момент ввода не было:
  /// флагов нет, норм нет, печать только черновиком.
  final int? templateVersion;

  /// Снимок ОДИНОЧНОГО результата (единица, норма, флаг, квалификатор) — у
  /// записей клиники с «Лабораторным процессом».
  ///
  /// У одиночного вида флаг до сих пор считался на лету от ТЕКУЩЕГО
  /// справочника: правка нормы меняла трактовку выданного результата. Снимок
  /// закрывает это так же, как у показателей панели. `null` у старых записей
  /// — они показываются по-прежнему.
  final AnalysisValue? resultValue;

  // ── Статус результата (фаза 3 «Ибн Сина», контракт P3) ──────────────────
  //
  // Только у записей клиники с «Лабораторным процессом». У записей «Цадмир»
  // и у записей лаборатории, внесённых до фазы 3, ключа `status` нет —
  // [status] `null`, «статус не вёлся» (`result_status.dart`). Такая запись
  // НИКОГДА не считается утверждённой: иначе старый результат без подписи
  // «Утвердил» ушёл бы пациенту номерным бланком как проверенный.

  /// `draft` / `done` / `verified` / `approved` или `null` — статус не вёлся.
  /// Значение вне списка тоже `null`: неизвестное слово в документе не
  /// должно выдавать себя ни за какой статус, тем более за «утверждено».
  final String? status;

  /// Приём, по которому назначено исследование (копия из назначения).
  final String? visitId;

  /// Номер исследования (`counters/<клиника>__lab-<год>`, присвоен при
  /// взятии материала, копия из назначения) и его год. Показ —
  /// `formatStudyNo` (`orders/domain/study_number.dart`).
  final int? studyNo;
  final int? studyYear;

  /// Когда взят материал (копия из назначения).
  final DateTime? collectedAt;

  /// Кто завёл запись (`created_by`). Только для «четырёх глаз»: результат
  /// лаборатории не утверждает и тот, кто его завёл (интеграция фазы 3), —
  /// иначе заведующий, внёсший цифры и отдавший «готово» лаборанту на
  /// одну правку комментария, утверждал бы свои значения сам. В [toJson] не
  /// пишется: он служит журналу «было → стало», а автор записи не меняется.
  final String? createdBy;

  /// Все, кто вносил ЗНАЧЕНИЯ результата лаборатории (`value_editors`), —
  /// в том числе в черновик. Только для «четырёх глаз» (ревью фазы 3):
  /// черновик правился без подписи, и заведующий, вписавший цифры в
  /// черновик лаборанта, после «Готово» лаборанта утверждал их сам. Как и
  /// [createdBy], в [toJson] не пишется: список ведут правила (дописать
  /// можно только себя), а журнал «было → стало» он не объясняет.
  final List<String> valueEditors;

  /// Кто выполнил: ставится, когда результат становится «готово», — тот,
  /// кто вошёл (`performed_by == auth.uid`), имя — из его профиля.
  final String? performedBy;
  final String? performedByName;
  final DateTime? performedAt;

  /// Кто проверил (явное право `analyses.verify`).
  final String? verifiedBy;
  final String? verifiedByName;
  final DateTime? verifiedAt;

  /// Кто утвердил (явное право `analyses.approve`) — его ФИО и должность
  /// печатаются в строке «Утвердил» бланка, а не того, кто нажал «Печать».
  final String? approvedBy;
  final String? approvedByName;
  final String? approvedByPosition;
  final DateTime? approvedAt;

  /// Комментарий лаборанта — с автором и временем.
  final String? labComment;
  final String? labCommentBy;
  final DateTime? labCommentAt;

  /// Заключение специалиста — пишет только утверждающий.
  final String? conclusion;
  final String? conclusionBy;
  final DateTime? conclusionAt;

  // ── Редакции (фаза 4 «Ибн Сина», контракт Q1) ──────────────────────────
  //
  // Утверждённый результат лаборатории не правится на месте: исправление —
  // НОВЫЙ документ-редакция с причиной, который снова проходит «готово →
  // проверено → утверждено». До фазы 4 ошибку утверждённого исправляли
  // гашением и новой записью, и в карте не было видно, что новая запись
  // исправляет старую, а старый бланк — чем он заменён. У записей «Цадмир»
  // этих ключей нет никогда.

  /// Какой результат исправляет эта редакция (`supersedes_id`).
  final String? supersedesId;

  /// Какой редакцией заменён этот результат (`superseded_by_id`). Заменённый
  /// остаётся видимым, но выбывает из расчётов, графиков, выгрузки и
  /// печати так же, как погашенный ([outOfUse]).
  final String? supersededById;

  /// Когда заменён — время сервера пакета редакции.
  final DateTime? supersededAt;

  /// Кто начал редакцию (uid; ФИО в этой записи не хранится — см.
  /// `revisionWhoLabel`).
  final String? supersededBy;

  /// Номер редакции (`revision`). У первой записи ключа нет — это редакция
  /// 1 ([revisionNo]); у исправления — N + 1.
  final int? revision;

  /// Причина исправления (`correction_reason`) — обязательна у редакции.
  final String? correctionReason;

  /// Ближайший прежний результат ЭТОГО исследования, по которому выдан
  /// номерной бланк (`issued_ancestor_id`, ревью фазы 4а). Тогда бланк этого
  /// результата выходит только «взамен» того: правила требуют выдачу
  /// `replacement` с номером из маркера предшественника. Ставится при
  /// создании (редакция — по заменяемому, результат заново — по погашенному)
  /// и не меняется. `null` — выданного предшественника нет.
  ///
  /// ЗАЧЕМ. Раньше «взамен» решала одна ссылка редакции `supersedes_id`:
  /// погашенный выданный результат, внесённый заново, и редакция 3 поверх
  /// невыданной редакции 2 получали обычный второй номер — у пациента два
  /// бланка одного исследования, и ни один не говорил, что другой
  /// недействителен.
  final String? issuedAncestorId;

  /// Поля шапки бланка, которые внесла лаборатория (`header`, сверка
  /// 09.12.2026): ключ из `kLabHeaderFields` → текст («Кем направлен»,
  /// «Учреждение», «Дата регистрации», «Метод», «Анализатор»). Какие поля
  /// спрашивать, решает шаблон утверждённой версии (`header_fields`); здесь —
  /// только внесённое. Пусто — шапку не заполняли (и у всех записей до
  /// сверки).
  final Map<String, String> header;

  /// Статус результата ведётся (ключ `status` со значением из списка).
  bool get statusTracked => status != null;

  /// Результат утверждён. Только явный статус `approved`: запись без статуса
  /// («статус не вёлся») утверждённой не бывает никогда.
  bool get isApproved => status == 'approved';

  /// Нормы для этой записи не утверждены: внесена в клинике с
  /// «Лабораторным процессом», когда утверждённой версии норм вида не было.
  bool get normsNotApproved => templateTracked && templateVersion == null;

  /// Результат лаборатории ещё НЕ УТВЕРЖДЁН (черновик, «готово»,
  /// «проверено»). Запись без статуса («Цадмир», записи до модуля) — нет.
  ///
  /// В расчёты, график динамики, индексы фиброза и контроль наблюдения
  /// такое значение не идёт (ревью фазы 3): черновик с опечаткой (АЛТ 999
  /// вместо 99) ложился на кривую красной точкой рядом с утверждёнными и
  /// входил в FIB-4/APRI утверждённого результата, хотя его никто не
  /// проверял. До утверждения не считается ничего.
  bool get unapprovedLabResult => statusTracked && !isApproved;

  /// Результат заменён новой редакцией (фаза 4, контракт Q1).
  bool get isSuperseded => supersededById != null;

  /// Запись — исправление другой (редакция 2, 3, …).
  bool get isRevision => supersedesId != null;

  /// Погашена как «результат не этого пациента / ошибка назначения»
  /// (решение владельца 04.12.2026, D3): результат принадлежит ДРУГОМУ
  /// пациенту — перепутаны пробирки, внесён не в то назначение или не тот
  /// вид. Выданный по ней бланк — «Недействителен», и, если это последняя
  /// редакция цепочки, — бланки всех прежних редакций этого исследования
  /// тоже: редакция не меняет ни пациента, ни назначение.
  ///
  /// Категорию правила пишут ТОЛЬКО гашением утверждённого результата и
  /// редакции лаборатории (последняя ветка гашения analyses, labVoidingOk)
  /// и только этим переходом. Поэтому и читается она только у них: прежняя
  /// ветка правки «Цадмир» ключ `void_kind` не запрещает (оставлена байт в
  /// байт), и у записи без статуса он не значит ничего — экран «Цадмир» не
  /// меняется.
  bool get wrongPatientVoid =>
      voided && voidKind == kVoidKindWrongPatient && (isApproved || isRevision);

  /// Номер редакции: без ключа `revision` — первая.
  int get revisionNo => revision ?? 1;

  /// Номер редакции, которой заменена эта запись: следующий за её
  /// собственным (пакет редакции пишет `revision = N + 1`).
  int get replacedByRevisionNo => revisionNo + 1;

  /// Запись выбыла из учёта: погашена ИЛИ заменена редакцией.
  ///
  /// ЗАЧЕМ ОДИН ПРИЗНАК. Заменённый результат по сути — тот же
  /// недействительный: врач, исправивший АЛТ 900 на 90, не должен увидеть
  /// 900 на кривой, в FIB-4, в выгрузке журнала или на новом бланке. Каждое
  /// место, где проверяли `voided`, теперь обязано решить и про замену —
  /// сторож `lab4_out_of_use_guard_test.dart` падает на `.voided` без
  /// упоминания замены (кроме перечисленных в нём мест, где речь именно о
  /// гашении: причина, «внести заново», запись гашения).
  bool get outOfUse => voided || isSuperseded;

  /// Годна ли запись для клинических расчётов и графиков динамики.
  ///
  /// Отдельный признак, а не `hasResult`: результат у погашенной записи как
  /// раз ЕСТЬ — именно поэтому её нельзя молча оставить в выборке. Не
  /// утверждённый результат лаборатории ([unapprovedLabResult]) — тоже нет.
  /// Заменённый редакцией ([isSuperseded], фаза 4) — тоже нет: его значение
  /// признано ошибочным тем, кто его исправил.
  bool get isUsable => !outOfUse && hasResult && !unapprovedLabResult;

  /// Запись — панель (есть хотя бы один показатель).
  bool get isPanel => results.isNotEmpty;

  /// Результат внесён: либо строка, либо хотя бы один показатель панели.
  /// Пустой результат — признак «Результат ожидается» на экране.
  bool get hasResult =>
      (result ?? '').trim().isNotEmpty || results.any((v) => v.hasValue);

  /// Показатели панели одной строкой — для выгрузок (Excel, PDF-журнал).
  ///
  /// `null`, если ни один показатель не внесён. Раньше выгрузки брали только
  /// строку `result`, а у панели её нет — и выполненный ОАК из 18 чисел
  /// уходил в файл как «ожидается»: документ утверждал, что анализа нет.
  ///
  /// Значение без оценки несёт причину словами («(оценка невозможна: пол не
  /// указан)»): журнал читают без экрана, и раньше неоценённое значение
  /// утверждённой версии было не отличить от нормального. У записей
  /// «Цадмир» причины нет — их строка прежняя.
  String? get panelLine {
    final filled = results.where((v) => v.hasValue);
    if (filled.isEmpty) return null;
    return filled
        .map(
          (v) => [
            v.name,
            v.display,
            if (v.isAbnormal)
              '(${v.flagLabel})'
            else if (v.unevaluatedNote != null)
              '(${v.unevaluatedNote})',
          ].join(' '),
        )
        .join('; ');
  }

  /// Показатели с отклонением — для сводки «5 из 22 вне нормы».
  List<AnalysisValue> get abnormal =>
      results.where((v) => v.isAbnormal).toList();

  /// Внесённые показатели БЕЗ оценки, у которых причина записана словами
  /// ([AnalysisValue.unevaluatedNote]) — для плашки «без оценки: N» в
  /// журнале: без неё панель, где креатинин не оценён, выглядела бы так же,
  /// как панель, где всё в норме.
  List<AnalysisValue> get unevaluated =>
      results.where((v) => v.unevaluatedNote != null).toList();

  /// Есть ли критические значения — повод немедленно связаться с врачом.
  bool get hasCritical => results.any((v) => v.isCritical);

  AnalysisRecord copyWith({
    String? id,
    String? patientId,
    String? fullName,
    int? birthYear,
    String? phone,
    String? analysisType,
    String? result,
    List<AnalysisValue>? results,
    String? orderId,
    String? date,
    bool? voided,
    String? voidReason,
    String? voidKind,
    String? analysisTypeId,
    AnalysisValue? resultValue,
  }) => AnalysisRecord(
    id: id ?? this.id,
    patientId: patientId ?? this.patientId,
    fullName: fullName ?? this.fullName,
    birthYear: birthYear ?? this.birthYear,
    phone: phone ?? this.phone,
    analysisType: analysisType ?? this.analysisType,
    result: result ?? this.result,
    results: results ?? this.results,
    orderId: orderId ?? this.orderId,
    date: date ?? this.date,
    voided: voided ?? this.voided,
    voidReason: voidReason ?? this.voidReason,
    voidKind: voidKind ?? this.voidKind,
    analysisTypeId: analysisTypeId ?? this.analysisTypeId,
    // Версия норм записи не переписывается копией: она закреплена правилами
    // и меняется только новой записью.
    templateTracked: templateTracked,
    templateVersion: templateVersion,
    resultValue: resultValue ?? this.resultValue,
    // Статус и подписи — как есть: копия для показа (без погашения в
    // выгрузке, без флагов неутверждённых норм) не должна терять, кто
    // выполнил и кто утвердил, и не может их подменить.
    status: status,
    visitId: visitId,
    studyNo: studyNo,
    studyYear: studyYear,
    collectedAt: collectedAt,
    performedBy: performedBy,
    performedByName: performedByName,
    performedAt: performedAt,
    verifiedBy: verifiedBy,
    verifiedByName: verifiedByName,
    verifiedAt: verifiedAt,
    approvedBy: approvedBy,
    approvedByName: approvedByName,
    approvedByPosition: approvedByPosition,
    approvedAt: approvedAt,
    labComment: labComment,
    labCommentBy: labCommentBy,
    labCommentAt: labCommentAt,
    conclusion: conclusion,
    conclusionBy: conclusionBy,
    conclusionAt: conclusionAt,
    createdBy: createdBy,
    valueEditors: valueEditors,
    // Редакция — как есть: копия для показа не может ни «отменить» замену,
    // ни приписать её (см. [withoutRetirementMarks] — только для ячейки
    // значений выгрузки, где пометка едет рядом).
    supersedesId: supersedesId,
    supersededById: supersededById,
    supersededAt: supersededAt,
    supersededBy: supersededBy,
    revision: revision,
    correctionReason: correctionReason,
    issuedAncestorId: issuedAncestorId,
    header: header,
  );

  /// Копия БЕЗ пометок «погашено»/«заменено» — только чтобы собрать ячейку
  /// значений выгрузки, к которой пометка дописывается рядом (журнал в
  /// Excel). Для расчётов и печати не годится: там такая копия выдала бы
  /// недействительное за действующее.
  AnalysisRecord withoutRetirementMarks() => AnalysisRecord(
    id: id,
    patientId: patientId,
    fullName: fullName,
    birthYear: birthYear,
    phone: phone,
    analysisType: analysisType,
    result: result,
    results: results,
    orderId: orderId,
    date: date,
    analysisTypeId: analysisTypeId,
    templateTracked: templateTracked,
    templateVersion: templateVersion,
    resultValue: resultValue,
    status: status,
    visitId: visitId,
    studyNo: studyNo,
    studyYear: studyYear,
    collectedAt: collectedAt,
    performedBy: performedBy,
    performedByName: performedByName,
    performedAt: performedAt,
    verifiedBy: verifiedBy,
    verifiedByName: verifiedByName,
    verifiedAt: verifiedAt,
    approvedBy: approvedBy,
    approvedByName: approvedByName,
    approvedByPosition: approvedByPosition,
    approvedAt: approvedAt,
    labComment: labComment,
    labCommentBy: labCommentBy,
    labCommentAt: labCommentAt,
    conclusion: conclusion,
    conclusionBy: conclusionBy,
    conclusionAt: conclusionAt,
    createdBy: createdBy,
    valueEditors: valueEditors,
    supersedesId: supersedesId,
    revision: revision,
    correctionReason: correctionReason,
    issuedAncestorId: issuedAncestorId,
    header: header,
  );

  /// Разбор документа Firestore.
  ///
  /// Обязательные поля читаются ЖЁСТКО (`as String`, `as num`): на битом
  /// документе разбор обязан бросить, чтобы репозиторий поймал исключение и
  /// пропустил одну запись, а не отрисовал полупустую строку в журнале.
  /// Это поведение зафиксировано тестом `analyses_record_test.dart`.
  factory AnalysisRecord.fromJson(Map<String, dynamic> json) {
    final rawResults = json['results'];
    final rawValue = json['result_value'];
    final rawVersion = json['template_version'];
    final typeId = json['analysis_type_id'];
    return AnalysisRecord(
      id: json['id'] as String,
      patientId: json['patient_id'] as String?,
      fullName: json['full_name'] as String,
      birthYear: (json['birth_year'] as num).toInt(),
      phone: json['phone'] as String?,
      analysisType: json['analysis_type'] as String,
      result: json['result'] as String?,
      results: rawResults is List
          ? rawResults
                .whereType<Map>()
                .map((e) => AnalysisValue.fromMap(e.cast<String, dynamic>()))
                .toList()
          : const <AnalysisValue>[],
      orderId: (json['order_id'] as String?)?.trim().isEmpty ?? true
          ? null
          : (json['order_id'] as String).trim(),
      date: json['date'] as String,
      voided: json['voided'] == true,
      voidReason: (json['void_reason'] as String?)?.trim().isEmpty ?? true
          ? null
          : (json['void_reason'] as String).trim(),
      voidKind: _str(json['void_kind']),
      analysisTypeId: typeId is String && typeId.trim().isNotEmpty
          ? typeId.trim()
          : null,
      templateTracked: json.containsKey('template_version'),
      // Только целое ≥ 1: иное значение не указывает ни на какую версию, и
      // выдавать его за «утверждено» нельзя.
      templateVersion: rawVersion is num && rawVersion >= 1
          ? rawVersion.toInt()
          : null,
      resultValue: rawValue is Map
          ? AnalysisValue.fromMap(rawValue.cast<String, dynamic>())
          : null,
      status: kResultStatusKeys.contains(json['status'])
          ? json['status'] as String
          : null,
      visitId: _str(json['visit_id']),
      studyNo: _posInt(json['study_no']),
      studyYear: _posInt(json['study_year']),
      collectedAt: _ts(json['collected_at']),
      performedBy: _str(json['performed_by']),
      performedByName: _str(json['performed_by_name']),
      performedAt: _ts(json['performed_at']),
      verifiedBy: _str(json['verified_by']),
      verifiedByName: _str(json['verified_by_name']),
      verifiedAt: _ts(json['verified_at']),
      approvedBy: _str(json['approved_by']),
      approvedByName: _str(json['approved_by_name']),
      // Ключ правил — `approved_position` (сверяется с профилем). Прежнее
      // имя из текста контракта читается запасным: документ, записанный по
      // нему, иначе потерял бы должность на бланке.
      approvedByPosition:
          _str(json['approved_position']) ?? _str(json['approved_by_position']),
      approvedAt: _ts(json['approved_at']),
      labComment: _str(json['lab_comment']),
      labCommentBy: _str(json['lab_comment_by']),
      labCommentAt: _ts(json['lab_comment_at']),
      conclusion: _str(json['conclusion']),
      conclusionBy: _str(json['conclusion_by']),
      conclusionAt: _ts(json['conclusion_at']),
      createdBy: _str(json['created_by']),
      valueEditors: _strList(json['value_editors']),
      supersedesId: _str(json['supersedes_id']),
      supersededById: _str(json['superseded_by_id']),
      supersededAt: _ts(json['superseded_at']),
      supersededBy: _str(json['superseded_by']),
      // Только целое ≥ 1 (как номер версии норм): иное значение не
      // указывает ни на какую редакцию.
      revision: _posInt(json['revision']),
      correctionReason: _str(json['correction_reason']),
      issuedAncestorId: _str(json['issued_ancestor_id']),
      header: labHeaderValuesOf(json['header']),
    );
  }

  // Необязательные поля фазы 3 читаются МЯГКО, в отличие от обязательных
  // выше: битое значение статусного поля — это «не указано» (и запись не
  // утверждена), а не повод выбросить из журнала весь результат.
  static String? _str(dynamic v) {
    if (v is! String) return null;
    final t = v.trim();
    return t.isEmpty ? null : t;
  }

  static List<String> _strList(dynamic v) => v is List
      ? <String>[
          for (final e in v)
            if (e is String && e.trim().isNotEmpty) e.trim(),
        ]
      : const <String>[];

  static int? _posInt(dynamic v) =>
      v is num && v >= 1 && v == v.truncate() ? v.toInt() : null;

  static DateTime? _ts(dynamic v) {
    if (v is Timestamp) return v.toDate();
    if (v is DateTime) return v;
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'patient_id': patientId,
    'full_name': fullName,
    'birth_year': birthYear,
    'phone': phone,
    'analysis_type': analysisType,
    'result': result,
    if (results.isNotEmpty) 'results': results.map((v) => v.toMap()).toList(),
    if (orderId != null) 'order_id': orderId,
    'date': date,
    if (voided) 'voided': true,
    if (voidReason != null) 'void_reason': voidReason,
    if (voidKind != null) 'void_kind': voidKind,
    // Новые ключи — только когда есть что писать: старая запись «Цадмир»
    // сериализуется байт в байт как раньше.
    if (analysisTypeId != null) 'analysis_type_id': analysisTypeId,
    if (templateTracked) 'template_version': templateVersion,
    if (resultValue != null) 'result_value': resultValue!.toMap(),
    // Поля фазы 3 — только когда есть: запись «Цадмир» сериализуется байт в
    // байт как раньше.
    if (status != null) 'status': status,
    if (visitId != null) 'visit_id': visitId,
    if (studyNo != null) 'study_no': studyNo,
    if (studyYear != null) 'study_year': studyYear,
    if (collectedAt != null) 'collected_at': collectedAt,
    if (performedBy != null) 'performed_by': performedBy,
    if (performedByName != null) 'performed_by_name': performedByName,
    if (performedAt != null) 'performed_at': performedAt,
    if (verifiedBy != null) 'verified_by': verifiedBy,
    if (verifiedByName != null) 'verified_by_name': verifiedByName,
    if (verifiedAt != null) 'verified_at': verifiedAt,
    if (approvedBy != null) 'approved_by': approvedBy,
    if (approvedByName != null) 'approved_by_name': approvedByName,
    if (approvedByPosition != null) 'approved_position': approvedByPosition,
    if (approvedAt != null) 'approved_at': approvedAt,
    if (labComment != null) 'lab_comment': labComment,
    if (labCommentBy != null) 'lab_comment_by': labCommentBy,
    if (labCommentAt != null) 'lab_comment_at': labCommentAt,
    if (conclusion != null) 'conclusion': conclusion,
    if (conclusionBy != null) 'conclusion_by': conclusionBy,
    if (conclusionAt != null) 'conclusion_at': conclusionAt,
    // Редакции (фаза 4) — только когда есть: запись «Цадмир» и запись
    // лаборатории без исправлений сериализуются байт в байт как раньше.
    if (supersedesId != null) 'supersedes_id': supersedesId,
    if (supersededById != null) 'superseded_by_id': supersededById,
    if (supersededAt != null) 'superseded_at': supersededAt,
    if (supersededBy != null) 'superseded_by': supersededBy,
    if (revision != null) 'revision': revision,
    if (correctionReason != null) 'correction_reason': correctionReason,
    if (issuedAncestorId != null) 'issued_ancestor_id': issuedAncestorId,
    if (header.isNotEmpty) 'header': header,
  };
}

/// Категория гашения «результат не этого пациента / ошибка назначения»
/// (`void_kind`, решение владельца 04.12.2026, D3) — единственная, которую
/// принимают правила (labVoidingOk); нет ключа — обычное гашение.
const String kVoidKindWrongPatient = 'wrong_patient';

/// Значения поля `status` результата (контракт P3) — в порядке маршрута.
///
/// Здесь, а не в `result_status.dart`: модель читает статус и обязана
/// отбросить слово вне списка, а `result_status.dart` знает о правах и
/// пользователе — модели это знать не нужно.
const List<String> kResultStatusKeys = <String>[
  'draft',
  'done',
  'verified',
  'approved',
];

/// Справочник видов анализов гематологического центра — источник для выпадашки
/// при создании записи. Порядок фиксированный (как задал профиль клиники).
const List<String> kAnalysisTypes = <String>[
  'АЛТ',
  'АСТ',
  'ОАМ',
  'ОАК',
  'Глюкоза крови',
  'HDV маркер',
  'HCV маркер',
  'HBSAg маркер',
  'ПЦР ВГВ количество',
  'ПЦР ВГС количество',
  'ПЦР ВГД количество',
  'Холестерин',
  'Триглицериды',
  'Anti-HBsAg титр',
  'АФП',
  'Альбумин',
  'Креатинин',
  'Мочевина',
  'Азот',
  'Витамин D',
  'Ферритин',
];

/// Поля шапки из документа: только строки с непустым текстом (битое значение
/// — нет поля, а не «null» на бланке).
Map<String, String> labHeaderValuesOf(Object? raw) {
  if (raw is! Map) return const <String, String>{};
  final out = <String, String>{};
  for (final e in raw.entries) {
    final v = e.value;
    if (e.key is String && v is String && v.trim().isNotEmpty) {
      out[e.key as String] = v.trim();
    }
  }
  return out;
}
