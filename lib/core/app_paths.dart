import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Cartelle private dell'app.
///
/// Windows: `%APPDATA%\Econnet\DrinPhone` e `Documenti\DrinPhone\Registrazioni`.
/// Android / altre piattaforme: directory privata applicativa via `path_provider`.
class AppPaths {
  AppPaths._(this.root, {String? recordings}) : _recordingsDir = recordings;

  /// Costruttore esplicito (utile per test o percorsi fissi).
  factory AppPaths.forRoot(String root, {String? recordingsDir}) =>
      AppPaths._(root, recordings: recordingsDir);

  /// Risoluzione sincrona storica su desktop.
  factory AppPaths.forPlatform() {
    final env = Platform.environment;
    final base = Platform.isWindows
        ? '${env['APPDATA']}\\Econnet\\DrinPhone'
        : '${env['XDG_DATA_HOME'] ?? '${env['HOME']}/.local/share'}/drinphone';
    return AppPaths._(base);
  }

  /// Risoluzione asincrona portabile (Windows conserva `%APPDATA%`, Android e
  /// altri OS usano `path_provider`).
  static Future<AppPaths> resolve() async {
    if (Platform.isWindows) return AppPaths.forPlatform();
    final support = await getApplicationSupportDirectory();
    final s = Platform.pathSeparator;
    String recordingsDir;
    if (Platform.isAndroid || Platform.isIOS) {
      recordingsDir = '${support.path}${s}recordings';
    } else {
      final docs = await getApplicationDocumentsDirectory();
      recordingsDir = '${docs.path}${s}DrinPhone${s}Registrazioni';
    }
    return AppPaths._(support.path, recordings: recordingsDir);
  }

  final String root;
  final String? _recordingsDir;

  String get _s => Platform.pathSeparator;
  String get engineData => '$root${_s}linphone';
  String get logs => '$root${_s}logs';
  String get settingsFile => '$root${_s}settings.json';
  String get installIdFile => '$root${_s}install-id';

  /// Versione di cui si sono già mostrate le novità.
  String get notesSeenFile => '$root${_s}notes-seen';

  /// Promemoria di richiamata locali.
  String get remindersFile => '$root${_s}recall-reminders.json';

  /// Registro chiamate del profilo; `default` = file della versione senza profili.
  String historyFileFor(String profileId) => profileId == 'default'
      ? '$root${_s}history.json'
      : '$root${_s}history-$profileId.json';

  /// Registrazioni locali delle chiamate.
  String get recordings {
    if (_recordingsDir != null) return _recordingsDir;
    final home =
        Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        root;
    return '$home${_s}Documents${_s}DrinPhone${_s}Registrazioni';
  }

  /// Codec scaricati (OpenH264 di Cisco).
  String get codecs => '$root${_s}codecs';

  /// Installer scaricati dagli aggiornamenti.
  String get updates => '$root${_s}updates';

  /// Cache cifrata dei dati letti da una connessione PBX.
  String pbxCacheFileFor(String id) => '$root${_s}pbx-cache-$id.dpapi';

  /// Credenziali Database Grant (CDR) di una connessione PBX cifrate.
  String cdrDbFileFor(String id) => '$root${_s}pbx-db-$id.dpapi';

  /// Contatti personali del profilo; `default` come per il registro.
  String contactsFileFor(String profileId) => profileId == 'default'
      ? '$root${_s}contacts.json'
      : '$root${_s}contacts-$profileId.json';

  /// Un contenitore cifrato per connessione PBX (`default` = versione singola).
  String apiCredentialsFileFor(String connectionId) => connectionId == 'default'
      ? '$root${_s}yeastar-api.dpapi'
      : '$root${_s}yeastar-api-$connectionId.dpapi';
}
