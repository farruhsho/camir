import 'dart:io' show Platform;

String auditUserAgent() {
  try {
    return '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
  } catch (_) {
    return '';
  }
}
