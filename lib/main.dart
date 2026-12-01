import 'dart:async' show unawaited;
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'app/l10n.dart';
import 'app/phone_controller.dart';
import 'app/theme.dart';
import 'app/zoom.dart';
import 'core/app_paths.dart';
import 'core/call_history.dart';
import 'core/install_id.dart';
import 'core/recall_reminders.dart';
import 'core/contacts/personal_contacts.dart';
import 'core/pbx/pbx_cache.dart';
import 'core/video/openh264.dart';
import 'core/platform/android_audio_backend.dart';
import 'core/platform/audio_player.dart';
import 'core/platform/autostart.dart';
import 'core/platform/call_links.dart';
import 'core/platform/peer_discovery.dart';
import 'core/platform/screen_pop.dart';
import 'core/platform/window_attention.dart';
import 'core/security/api_credential_store.dart';
import 'core/security/cdr_db_store.dart';
import 'core/security/settings_store.dart';
import 'core/sip/linphone_android_engine.dart';
import 'core/sip/platform_sip_engine.dart';
import 'core/update/updater.dart';
import 'app/brand.dart';
import 'features/shell/desktop_shell.dart';
import 'features/shell/home_screen.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Font inclusi nell'app (OFL): licenze nella pagina delle licenze.
  LicenseRegistry.addLicense(() async* {
    for (final (pkg, file) in const [
      ('Bricolage Grotesque', 'Bricolage-OFL.txt'),
      ('Onest', 'Onest-OFL.txt'),
      ('Red Hat Mono', 'RedHatMono-OFL.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([
        pkg,
      ], await rootBundle.loadString('assets/fonts/$file'));
    }
  });
  final paths = await AppPaths.resolve();
  final installId = loadInstallId(paths.installIdFile);
  _logErrors(paths.logs, installId);
  // Windows usa DPAPI per file; Android e gli altri OS usano AES-256-GCM con
  // chiave master in FlutterSecureStorage (Android Keystore / Keychain).
  final boxKey = Platform.isWindows ? null : await SecureBoxKey.loadOrCreate();
  if (Platform.isAndroid) {
    registerMobileSipEngine(LinphoneAndroidEngine.new);
    InAppAudioPlayer.registerPlatformBackend(AndroidAudioBackend.new);
    MicEchoTester.registerPlatformBackend(AndroidEchoRecorderBackend.new);
    registerScreenPopOpener(openAndroidScreenPopUrl);
  }
  SecureBox boxFor(String path) => defaultSecureBox(path, masterKey: boxKey);
  final phone = PhoneController(
    createPlatformSipEngine(),
    SettingsStore(paths.settingsFile),
    engineDataDir: paths.engineData,
    logDir: paths.logs,
    installId: installId,
    historyStoreFor: (id) => CallHistoryStore(paths.historyFileFor(id)),
    personalStoreFor: (id) => PersonalContactsStore(paths.contactsFileFor(id)),
    reminderStore: RecallReminderStore(paths.remindersFile),
    onIncomingCall: WindowAttention.instance.request,
    peerDiscovery: PeerDiscovery(),
    apiStoreFor: (id) {
      final path = paths.apiCredentialsFileFor(id);
      return ApiCredentialStore(path, box: boxFor(path));
    },
    openH264: Platform.isWindows ? OpenH264(paths.codecs) : null,
    updater: Platform.isWindows
        ? (Updater(
            current: buildVersion,
            downloadDir: paths.updates,
            notesSeenFile: paths.notesSeenFile,
          )..startPeriodic())
        : null,
    recordingsDir: paths.recordings,
    cacheFor: (id) {
      final path = paths.pbxCacheFileFor(id);
      return PbxCache(path, box: boxFor(path));
    },
    cdrStoreFor: (id) {
      final path = paths.cdrDbFileFor(id);
      return CdrDbStore(path, box: boxFor(path));
    },
  );
  await phone.init();
  runApp(DrinPhoneApp(phone: phone));
  // Barra di sistema e notifiche (Windows); avviato con Windows: nascosto.
  if (Platform.isWindows) {
    await DesktopShell.start(phone);
    listenForCallLinks(args);
    if (args.contains(Autostart.flag) && phone.settings.closeToTray) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => WindowAttention.instance.hide(),
      );
    }
  } else if (Platform.isAndroid) {
    unawaited(listenForAndroidCallLinks());
  }
}

/// Errori non gestiti in `logs/flutter-errors.log`: in release un errore di
/// costruzione lascia solo un riquadro grigio (es. scheda Audio su un PC
/// esterno) e senza questo file non c'è modo di sapere perché. Token e
/// password eventualmente presenti negli URL sono oscurati.
void _logErrors(String logDir, String installId) {
  final secret = RegExp(
    r'((?:access_|refresh_)?token|password|secret)=[^&\s]+',
    caseSensitive: false,
  );
  void write(Object error, StackTrace? stack) {
    try {
      Directory(logDir).createSync(recursive: true);
      final text =
          '${DateTime.now().toIso8601String()} $buildVersion $installId\n'
          '$error\n$stack\n\n';
      File('$logDir${Platform.pathSeparator}flutter-errors.log')
          .writeAsStringSync(
            text.replaceAllMapped(secret, (m) => '${m[1]}=***'),
            mode: FileMode.append,
            flush: true,
          );
    } catch (_) {}
  }

  FlutterError.onError = (d) {
    FlutterError.presentError(d);
    write(d.exception, d.stack);
  };
  PlatformDispatcher.instance.onError = (e, s) {
    write(e, s);
    return true;
  };
  // Al posto del riquadro grigio: un messaggio con il nome dell'errore.
  ErrorWidget.builder = (d) => Material(
    color: Colors.transparent,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Text(
        'Errore in questa sezione: ${d.exceptionAsString().split('\n').first}\n'
        'Dettagli in $logDir${Platform.pathSeparator}flutter-errors.log',
        style: const TextStyle(color: Colors.redAccent, fontSize: 13),
      ),
    ),
  );
}

class DrinPhoneApp extends StatelessWidget {
  const DrinPhoneApp({super.key, required this.phone});
  final PhoneController phone;

  @override
  Widget build(BuildContext context) {
    // Cambio lingua o tema dal menu dell'account: l'interfaccia si aggiorna
    // dov'è (stessa sezione, stesso dialogo aperto), senza ripartire.
    return ListenableBuilder(
      listenable: Listenable.merge([appLang, appThemeMode, appZoom]),
      builder: (_, _) => MaterialApp(
        title: 'DrinPhone',
        debugShowCheckedModeBanner: false,
        locale: Locale(appLang.value.name),
        themeMode: appThemeMode.value,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        // Desktop: interfaccia in scala con la finestra (DrinScale) e con lo
        // zoom scelto dall'utente (Ctrl +/−/0).
        builder: (_, child) =>
            Platform.isWindows || Platform.isLinux || Platform.isMacOS
            ? ZoomKeys(
                onZoom: phone.setZoom,
                child: DrinScaled(child: _Relocalize(child: child!)),
              )
            : _Relocalize(child: child!),
        home: HomeScreen(phone: phone),
      ),
    );
  }
}

/// Testi tradotti al volo: `tr()` si legge nei build, quindi al cambio di
/// lingua si ricostruisce ogni elemento senza ricrearlo (lo stato resta).
class _Relocalize extends StatefulWidget {
  const _Relocalize({required this.child});
  final Widget child;

  @override
  State<_Relocalize> createState() => _RelocalizeState();
}

class _RelocalizeState extends State<_Relocalize> {
  @override
  void initState() {
    super.initState();
    appLang.addListener(_onLang);
  }

  @override
  void dispose() {
    appLang.removeListener(_onLang);
    super.dispose();
  }

  void _onLang() {
    void rebuild(Element e) {
      e.markNeedsBuild();
      e.visitChildren(rebuild);
    }

    (context as Element).visitChildren(rebuild);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
