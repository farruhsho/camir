import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import 'build_id.dart';
import 'reload_plan.dart';
import 'update_platform.dart';

/// Полоса «Вышла новая версия» над всем приложением.
///
/// ЗАЧЕМ. Вкладка, открытая до выкатки, продолжает работать старой сборкой.
/// После выкатки новых правил она не проводит денег («недостаточно прав»),
/// а обычный F5 снова открывает её же из кэша service worker'а. Раньше об
/// этом знал только тот, кто выкатывал. Теперь вкладка сама сверяет свою
/// сборку с опубликованной (build_id.dart) и просит обновиться.
///
/// КОГДА ПРОВЕРЯЕТ. Сразу после запуска (так ловится и F5, отдавший старую
/// сборку), раз в [checkEvery] и при возврате на вкладку — не чаще раза в
/// [minGap]: на вебе «возврат» случается при каждом переключении окна.
///
/// Свой идентификатор не вшит (локальная разработка, тесты) — виджет
/// прозрачен: ни запросов, ни полосы. Опубликованный не узнать — полосы нет.
///
/// Вшит — к названию вкладки браузера добавляется время сборки
/// ([tabTitleWithBuild]): по нему на любом рабочем месте и у любой роли
/// видно, что вкладка перешла на новую версию.
///
/// Полоса стоит СВЕРХУ над деревом приложения, а не поверх него: экран
/// сдвигается, но ничего не перекрыто. Поддерево приложения при появлении
/// полосы сохраняется (ключ ниже) — иначе введённое в форму исчезло бы ровно
/// в тот момент, когда полоса просит эту работу сохранить.
class NewVersionBanner extends StatefulWidget {
  const NewVersionBanner({
    super.key,
    required this.child,
    this.embeddedBuildId = kEmbeddedBuildId,
    this.fetchPublished = fetchPublishedBuildId,
    this.reload = reloadToPublishedBuild,
    this.checkEvery = const Duration(minutes: 5),
    this.minGap = const Duration(seconds: 30),
    this.now = DateTime.now,
  });

  final Widget child;

  /// Идентификатор этой сборки; в приложении — вшитый при сборке.
  final String embeddedBuildId;

  /// Опубликованный идентификатор или null («не знаем»).
  final Future<String?> Function() fetchPublished;

  /// Переход на опубликованную сборку (кнопка «Обновить»).
  final Future<ReloadOutcome> Function() reload;

  final Duration checkEvery;
  final Duration minGap;
  final DateTime Function() now;

  @override
  State<NewVersionBanner> createState() => _NewVersionBannerState();
}

class _NewVersionBannerState extends State<NewVersionBanner>
    with WidgetsBindingObserver {
  static const Key _appKey = ValueKey<String>('new-version-banner-app');

  late final bool _enabled = parseBuildId(widget.embeddedBuildId) != null;
  Timer? _timer;
  DateTime? _lastCheck;
  bool _checking = false;
  bool _newVersion = false;
  bool _updating = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    if (!_enabled) return;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(widget.checkEvery, (_) => _check(force: true));
    WidgetsBinding.instance.addPostFrameCallback((_) => _check(force: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_enabled) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check({bool force = false}) async {
    if (!mounted || _newVersion || _checking) return;
    final now = widget.now();
    final last = _lastCheck;
    if (!force && last != null && now.difference(last) < widget.minGap) return;
    _lastCheck = now;
    _checking = true;
    String? published;
    try {
      published = await widget.fetchPublished();
    } catch (_) {
      published = null; // «не знаем» — молчим
    } finally {
      _checking = false;
    }
    if (!mounted) return;
    if (isNewBuildPublished(
      embedded: widget.embeddedBuildId,
      published: published,
    )) {
      // Новая сборка уже найдена — дальше спрашивать сервер незачем.
      _timer?.cancel();
      setState(() => _newVersion = true);
    }
  }

  Future<void> _update() async {
    setState(() {
      _updating = true;
      _problem = null;
    });
    ReloadOutcome outcome;
    try {
      outcome = await widget.reload();
    } catch (_) {
      outcome = ReloadOutcome.manual;
    }
    if (!mounted || outcome == ReloadOutcome.reloading) return;
    setState(() {
      _updating = false;
      _problem = reloadProblemText(outcome);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled) return widget.child;
    // Название вкладки — то же, что у приложения (Title из MaterialApp выше),
    // плюс время сборки. Этот Title глубже и строится после того, поэтому
    // название в браузере — его. Цвет — тот же, что у приложения.
    final app = context.findAncestorWidgetOfExactType<Title>();
    return Title(
      title: tabTitleWithBuild(app?.title ?? '', widget.embeddedBuildId),
      color: app?.color ?? Theme.of(context).primaryColor,
      child: _strips(),
    );
  }

  Widget _strips() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_newVersion)
          _BannerStrip(
            problem: _problem,
            updating: _updating,
            onUpdate: _update,
          ),
        Expanded(
          key: _appKey,
          child: MediaQuery.removePadding(
            context: context,
            removeTop: _newVersion,
            child: widget.child,
          ),
        ),
      ],
    );
  }
}

class _BannerStrip extends StatelessWidget {
  const _BannerStrip({
    required this.problem,
    required this.updating,
    required this.onUpdate,
  });

  final String? problem;
  final bool updating;
  final VoidCallback onUpdate;

  @override
  Widget build(BuildContext context) {
    // Цвета постоянные, а не из темы: полоса одинаково заметна и читаема в
    // светлой и тёмной теме.
    const ink = AppColors.ink;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Material(
        color: AppColors.amberBg,
        child: SafeArea(
          bottom: false,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(
                bottom: BorderSide(color: AppColors.amber, width: 2),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: <Widget>[
                  const Icon(Icons.system_update_alt, color: AppColors.amber),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Text(
                          'Вышла новая версия — сохраните работу и нажмите '
                          '«Обновить».',
                          style: TextStyle(
                            color: ink,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (problem != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              problem!,
                              style: const TextStyle(color: AppColors.red),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: updating ? null : onUpdate,
                    child: Text(updating ? 'Обновление…' : 'Обновить'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
