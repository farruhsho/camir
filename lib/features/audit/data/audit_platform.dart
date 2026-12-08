import 'audit_platform_io.dart'
    if (dart.library.js_interop) 'audit_platform_web.dart'
    as impl;

/// Строка браузера или системы для записи журнала (`user_agent`, ТЗ 3.3) —
/// со слов клиента, правилами не проверяется. Пусто — не знаем.
String auditUserAgent() => impl.auditUserAgent();
