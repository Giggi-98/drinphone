import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';
import 'package:win32_registry/win32_registry.dart';

/// Ritorna true se l'orario di [now] cade nell'intervallo `[fromMinute, toMinute)`
/// (minuti dalla mezzanotte, 0..1439). Gestisce intervalli notturni es. 18:00 -> 09:00.
bool isWithinDndSchedule(DateTime now, int fromMinute, int toMinute) {
  final cur = now.hour * 60 + now.minute;
  final from = fromMinute.clamp(0, 1439);
  final to = toMinute.clamp(0, 1439);
  if (from == to) return false;
  if (from < to) return cur >= from && cur < to;
  return cur >= from || cur < to;
}

/// Normalizza un nome processo o eseguibile (`C:\...\Teams.exe` -> `teams.exe`).
String normalizeMicAppName(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  // ConsentStore NonPackaged usa `#` al posto di `\`.
  final parts = trimmed.split(RegExp(r'[\\/#]'));
  return parts.last.trim();
}

String _bareAppToken(String name) {
  var s = normalizeMicAppName(name).toLowerCase();
  if (s.endsWith('.exe')) s = s.substring(0, s.length - 4);
  // Package MSIX Store tipo `MSTeams_8wekyb3d8bbwe` -> `msteams`.
  final underscore = s.indexOf('_');
  if (underscore > 0 && s.length - underscore >= 10) {
    s = s.substring(0, underscore);
  }
  return s;
}

/// Ritorna true se [appName] corrisponde a una voce della [whitelist].
bool matchesMicWhitelist(String appName, Iterable<String> whitelist) {
  final bareApp = _bareAppToken(appName);
  if (bareApp.isEmpty) return false;
  final fullLower = normalizeMicAppName(appName).toLowerCase();
  for (final rawRule in whitelist) {
    final rule = rawRule.trim();
    if (rule.isEmpty) continue;
    final bareRule = _bareAppToken(rule);
    if (bareRule.isEmpty) continue;
    if (fullLower == rule.toLowerCase() || bareApp == bareRule) return true;
  }
  return false;
}

/// Elenca le applicazioni esterne (escluso DrinPhone e la [whitelist]) che
/// stanno usando il microfono su Windows adesso (WASAPI + ConsentStore).
List<String> activeExternalMicAppsWindows({
  Iterable<String> whitelist = const [],
}) {
  if (!Platform.isWindows) return const [];
  final found = <String>{};
  for (final app in _wasapiActiveCaptureApps()) {
    if (app.toLowerCase().contains('drinphone')) continue;
    if (!matchesMicWhitelist(app, whitelist)) found.add(app);
  }
  for (final app in _consentStoreActiveMicApps()) {
    if (app.toLowerCase().contains('drinphone')) continue;
    if (matchesMicWhitelist(app, whitelist)) continue;
    // Evita duplicati se WASAPI ha già risolto lo stesso eseguibile.
    final bare = _bareAppToken(app);
    if (!found.any((x) => _bareAppToken(x) == bare)) {
      found.add(app);
    }
  }
  return found.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// Verifica su Windows se un'altra applicazione (escluso DrinPhone e la
/// [whitelist]) sta usando il microfono adesso.
bool isExternalMicInUseWindows({Iterable<String> whitelist = const []}) {
  if (!Platform.isWindows) return false;
  return activeExternalMicAppsWindows(whitelist: whitelist).isNotEmpty;
}

const _clsidMMDeviceEnumeratorStr = '{bcde0395-e52f-467c-8e3d-c4579291692e}';

String _processNameForPid(int pid) {
  HANDLE? handle;
  Pointer<Utf16>? buf;
  Pointer<Uint32>? sizePtr;
  try {
    final res = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
    handle = res.value;
    if (handle.isNull) return 'pid:$pid';
    const cap = 512;
    final b = wsalloc(cap);
    buf = b;
    final sz = calloc<Uint32>()..value = cap;
    sizePtr = sz;
    final ok = QueryFullProcessImageName(
      handle,
      PROCESS_NAME_WIN32,
      PWSTR(b.cast()),
      sz,
    );
    if (!ok.value || sz.value == 0) return 'pid:$pid';
    final full = b.toDartString(length: sz.value);
    final base = normalizeMicAppName(full);
    return base.isEmpty ? 'pid:$pid' : base;
  } catch (_) {
    return 'pid:$pid';
  } finally {
    if (buf != null) free(buf);
    if (sizePtr != null) free(sizePtr);
    if (handle != null && !handle.isNull) CloseHandle(handle);
  }
}

List<String> _wasapiActiveCaptureApps() {
  final comHr = CoInitializeEx(COINIT_APARTMENTTHREADED);
  final shouldUninit = comHr == S_OK || comHr == S_FALSE;
  // RPC_E_CHANGED_MODE significa COM già inizializzato su questo thread: OK.
  if (comHr.isError && comHr != RPC_E_CHANGED_MODE) return const [];

  final selfPid = GetCurrentProcessId();
  final apps = <String>{};
  IMMDeviceEnumerator? enumerator;
  IMMDeviceCollection? collection;
  Pointer<GUID>? pClsid;
  try {
    pClsid = GUID(_clsidMMDeviceEnumeratorStr).toNative();
    enumerator = CoCreateInstance<IMMDeviceEnumerator>(
      pClsid,
      null,
      CLSCTX_ALL,
    );

    collection = enumerator.enumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE);
    if (collection == null) return const [];
    final devCount = collection.getCount();
    for (var i = 0; i < devCount; i++) {
      final device = collection.item(i);
      if (device == null) continue;
      IAudioSessionManager2? mgr;
      IAudioSessionEnumerator? sessions;
      try {
        mgr = device.activate<IAudioSessionManager2>(CLSCTX_ALL, null);
        sessions = mgr.getSessionEnumerator();
        if (sessions == null) continue;
        final sCount = sessions.getCount();
        for (var j = 0; j < sCount; j++) {
          final ctrl = sessions.getSession(j);
          if (ctrl == null) continue;
          IAudioSessionControl2? ctrl2;
          try {
            if (ctrl.getState() != AudioSessionStateActive) continue;
            ctrl2 = IAudioSessionControl2.from(ctrl);
            if (ctrl2.isSystemSoundsSession() == S_OK) continue;
            final pid = ctrl2.getProcessId();
            if (pid != 0 && pid != selfPid) {
              apps.add(_processNameForPid(pid));
            }
          } catch (_) {
            // Singola sessione non accessibile/scaduta: continua sulle altre.
          } finally {
            ctrl2?.release();
            ctrl.release();
          }
        }
      } catch (_) {
        // Endpoint disconnesso o senza session manager: passa al successivo.
      } finally {
        sessions?.release();
        mgr?.release();
        device.release();
      }
    }
    return apps.toList();
  } catch (_) {
    return apps.toList();
  } finally {
    if (pClsid != null) free(pClsid);
    collection?.release();
    enumerator?.release();
    if (shouldUninit) CoUninitialize();
  }
}

List<String> _consentStoreActiveMicApps() {
  const rootPath =
      r'SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone';
  RegistryKey? root;
  final apps = <String>[];
  try {
    final r = CURRENT_USER.open(rootPath);
    root = r;
    for (final name in r.keys) {
      final lower = name.toLowerCase();
      if (lower.contains('drinphone')) continue;
      if (name == 'NonPackaged') {
        apps.addAll(_activeConsentEntries(r, subPath: 'NonPackaged'));
      } else {
        final start = r.getInt('LastUsedTimeStart', path: name);
        final stop = r.getInt('LastUsedTimeStop', path: name);
        if (start != null && start > 0 && (stop == null || stop == 0)) {
          apps.add(normalizeMicAppName(name));
        }
      }
    }
    return apps;
  } catch (_) {
    return apps;
  } finally {
    root?.close();
  }
}

List<String> _activeConsentEntries(
  RegistryKey parent, {
  required String subPath,
}) {
  RegistryKey? sub;
  final apps = <String>[];
  try {
    final s = parent.open(subPath);
    sub = s;
    for (final name in s.keys) {
      if (name.toLowerCase().contains('drinphone')) continue;
      final start = s.getInt('LastUsedTimeStart', path: name);
      final stop = s.getInt('LastUsedTimeStop', path: name);
      if (start != null && start > 0 && (stop == null || stop == 0)) {
        apps.add(normalizeMicAppName(name));
      }
    }
    return apps;
  } catch (_) {
    return apps;
  } finally {
    sub?.close();
  }
}
