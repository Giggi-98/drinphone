import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// Handler piattaforma per aprire un URI Screen Pop (`http`/`https`).
typedef ScreenPopOpener = Future<bool> Function(Uri uri);

ScreenPopOpener? _platformScreenPopOpener;

/// Registra un opener di piattaforma (es. `Intent.ACTION_VIEW` / `url_launcher`
/// su Android o macOS/Linux) usato quando [openScreenPopUrl] non riceve override.
void registerScreenPopOpener(ScreenPopOpener? opener) {
  _platformScreenPopOpener = opener;
}

/// Costruisce un URI HTTP/HTTPS valido sostituendo `{number}` e `{name}` nel
/// modello configurato dall'utente. Schemi diversi o modelli non validi
/// restituiscono `null` (niente `javascript:`, `file:`, esecuzione locale).
Uri? buildScreenPopUri(
  String template, {
  required String number,
  String name = '',
}) {
  final raw = template.trim();
  if (raw.isEmpty || number.trim().isEmpty) return null;
  final resolved = raw
      .replaceAll('{number}', Uri.encodeQueryComponent(number.trim()))
      .replaceAll('{name}', Uri.encodeQueryComponent(name.trim()));
  final uri = Uri.tryParse(resolved);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri;
}

/// Apre un URI `http`/`https` nel browser predefinito di Windows via
/// `ShellExecuteW` oppure tramite opener registrato per altre piattaforme.
Future<bool> openScreenPopUrl(
  Uri uri, {
  bool Function(Uri)? opener,
}) async {
  if ((uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
    return false;
  }
  if (opener != null) return opener(uri);
  if (_platformScreenPopOpener != null) {
    return _platformScreenPopOpener!(uri);
  }
  if (!Platform.isWindows) return false;
  return _WindowsShellOpen.open(uri.toString());
}

/// Apre un URI `http`/`https` su Android tramite `MethodChannel('drinphone/platform')`.
Future<bool> openAndroidScreenPopUrl(
  Uri uri, {
  MethodChannel? channel,
}) async {
  if ((uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
    return false;
  }
  final ch = channel ?? const MethodChannel('drinphone/platform');
  try {
    final opened = await ch.invokeMethod<bool>('openUrl', {
      'url': uri.toString(),
    });
    return opened ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

class _WindowsShellOpen {
  static DynamicLibrary? _shell32Lib;
  static final _shellExecute = (_shell32Lib ??= DynamicLibrary.open(
    'shell32.dll',
  )).lookupFunction<
    IntPtr Function(
      Pointer<Void>,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Int32,
    ),
    int Function(
      Pointer<Void>,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Pointer<Utf16>,
      int,
    )
  >('ShellExecuteW');

  static bool open(String url) => using((a) {
    final op = 'open'.toNativeUtf16(allocator: a);
    final target = url.toNativeUtf16(allocator: a);
    // Win32 ShellExecuteW restituisce > 32 in caso di successo.
    return _shellExecute(nullptr, op, target, nullptr, nullptr, 1) > 32;
  });
}
