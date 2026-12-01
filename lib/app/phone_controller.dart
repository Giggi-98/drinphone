import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;

import '../core/call_history.dart';
import '../core/contacts/personal_contacts.dart';
import '../core/platform/audio_player.dart';
import '../core/platform/global_hotkeys.dart';
import '../core/platform/mic_busy_monitor.dart';
import '../core/platform/peer_discovery.dart';
import '../core/platform/screen_pop.dart';
import '../core/recall_reminders.dart';
import '../core/sip/peer_presence.dart';
import 'l10n.dart';
import 'theme.dart' show DrinScale, appThemeMode, appZoom;
import '../core/pbx/pbx_cache.dart';
import '../core/pbx/pbx_cdr.dart';
import '../core/platform/video_surface.dart';
import '../core/update/updater.dart';
import '../core/video/openh264.dart';
import '../core/pbx/pbx_connection.dart';
import '../core/pbx/pbx_sync.dart';
import '../core/pbx/yeastar_api.dart';
import '../core/security/api_credential_store.dart';
import '../core/security/cdr_db_store.dart';
import '../core/security/profile_bundle.dart';
import '../core/security/settings_store.dart';
import '../core/sip/sip_engine.dart';

/// Stato dell'app verso la UI: registrazione, chiamata corrente, impostazioni.
/// Una sola chiamata alla volta (F2); hold/transfer arrivano in F3.
class PhoneController extends ChangeNotifier {
  PhoneController(
    this._engine,
    this._store, {
    required this.engineDataDir,
    required this.logDir,
    this.installId = '',
    this.apiStoreFor,
    this.historyStoreFor,
    this.personalStoreFor,
    this.cacheFor,
    this.cdrStoreFor,
    this.cdrOpener,
    this.openH264,
    this.updater,
    this.recordingsDir = '',
    this.onIncomingCall,
    this.reminderStore,
    this.screenPopOpener,
    this.externalMicBusyProbe,
    this.peerDiscovery,
    DateTime Function()? clock,
    YeastarApi Function(ApiCredentials)? apiFactory,
    AudioBackend? audioBackend,
    EchoRecorderBackend? echoBackend,
  }) : _apiFactory = apiFactory ?? YeastarApi.new,
       _clock = clock ?? DateTime.now,
       mediaPlayer = InAppAudioPlayer(backend: audioBackend) {
    echoTester = MicEchoTester(
      mediaPlayer,
      backend: echoBackend,
      tempDir: engineDataDir.isNotEmpty ? engineDataDir : null,
    );
  }

  /// Promemoria locali di richiamata.
  final RecallReminderStore? reminderStore;

  /// Opener iniettabile nei test per verificare lo Screen Pop HTTP/HTTPS.
  final bool Function(Uri)? screenPopOpener;

  /// Probe iniettabile nei test per simulare microfono occupato su Windows.
  final bool Function()? externalMicBusyProbe;

  /// Discovery opzionale in LAN/VPN per rilevare istanze DrinPhone gemelle.
  final PeerDiscovery? peerDiscovery;

  final DateTime Function() _clock;

  /// Lettore audio condiviso per messaggi vocali e registrazioni CDR.
  final InAppAudioPlayer mediaPlayer;

  /// Prova microfono/cuffia in Preferenze > Audio ("Echo Test" 5 s).
  late final MicEchoTester echoTester;

  /// Registro chiamate per profilo (DECISIONS "Profili").
  final CallHistoryStore Function(String profileId)? historyStoreFor;
  CallHistoryStore? get historyStore =>
      historyStoreFor?.call(settings.profileId);

  /// Codec H264 di Cisco, scaricato a richiesta (DECISIONS "Videochiamate").
  final OpenH264? openH264;

  /// Aggiornamenti dalle GitHub Releases (solo installazioni Windows).
  final Updater? updater;

  /// Cartella delle registrazioni locali ('' = registrazione locale non disponibile).
  final String recordingsDir;

  /// OpenH264 installato e con impronta verificata all'avvio.
  bool h264Installed = false;

  /// Installato dopo l'avvio: il core lo carica al prossimo avvio dell'app.
  bool h264NeedsRestart = false;

  /// Cache cifrata dei dati di ogni connessione PBX (DECISIONS "Cache dati PBX").
  final PbxCache Function(String connectionId)? cacheFor;

  /// Credenziali Database Grant (CDR) di ogni connessione PBX.
  final CdrDbStore Function(String connectionId)? cdrStoreFor;

  /// Apertura del database CDR; nei test una finta.
  final CdrSourceOpener? cdrOpener;

  /// Contatti personali per profilo (DECISIONS "Profili").
  final PersonalContactsStore Function(String profileId)? personalStoreFor;
  List<PersonalContact> personal = [];

  /// Nome della rubrica dei contatti personali nel menu delle rubriche.
  static const personalBook = '*personal';

  /// Chiamata entrante: richiamo di attenzione della piattaforma (finestra davanti).
  final void Function()? onIncomingCall;

  /// Cronologia, più recenti per prime.
  List<CallRecord> history = [];

  /// Mini-scheda wrap-up subito dopo la fine di una chiamata (null = chiusa).
  CallRecord? lastEndedWrapUp;
  bool wrapUpPinned = false;
  Timer? _wrapUpTimer;

  // Contatori SIP MWI (per PBX che inviano message-summary abbinabile).
  int _mwiNew = 0;
  int _mwiOld = 0;

  /// Messaggi in casella letti via API dal PBX dell'account; null = non disponibili.
  List<PbxVoicemail>? get voicemailMessages => primaryConnection?.voicemail;

  /// Casella vocale: dall'API se disponibile, altrimenti da SIP MWI.
  int get voicemailNew =>
      voicemailMessages?.where((m) => !m.read).length ?? _mwiNew;
  int get voicemailOld =>
      voicemailMessages?.where((m) => m.read).length ?? _mwiOld;

  // Salvataggi della cronologia in coda: mai due scritture del file insieme.
  Future<void> _historySaving = Future.value();

  /// Completa quando l'ultima scrittura della cronologia è finita.
  Future<void> get historySaved => _historySaving;

  // Inizio, connessione e risposta di ogni chiamata viva, per il registro.
  final _meta = <int, ({DateTime start, DateTime? connected, bool answered})>{};

  // Trasferimento assistito in corso: chiamata messa in attesa -> consultazione.
  int? _consultFrom;
  int? _consultTo;

  final SipEngine _engine;
  final SettingsStore _store;
  final String engineDataDir;
  final String logDir;

  /// Codice di questa installazione (`core/install_id.dart`).
  final String installId;
  final _subs = <StreamSubscription<Object>>[];

  /// Deposito credenziali per connessione (null = piattaforma senza DPAPI).
  final ApiCredentialStore Function(String connectionId)? apiStoreFor;
  final YeastarApi Function(ApiCredentials) _apiFactory;

  /// Connessioni API, una per PBX, indipendenti tra loro.
  final connections = <PbxConnection>[];

  /// Gruppo selezionato: null = tutti; `conn` = tutto un PBX; `conn:org` = reparto.
  String? selectedGroup;

  /// Limite delle subscription BLF contemporanee (docs/sip-e-blf.md: provare 1/10/50).
  static const maxBlf = 100;

  /// Id della connessione creata prima del multi-PBX (file `yeastar-api.dpapi`).
  static const legacyConnectionId = 'default';

  Settings settings = const Settings();
  String engineVersion = '';
  String? engineError;

  /// Stato di registrazione per account.
  final registrations = <String, RegistrationEvent>{};

  /// Registrazione dell'account principale (chip in alto).
  RegistrationEvent get registration =>
      registrations[settings.account?.id] ??
      const RegistrationEvent(RegistrationStatus.none);

  /// Chiamate in corso per id, in ordine di inizio.
  final calls = <int, CallEvent>{};

  /// Chiamata in primo piano: attiva, poi in uscita, poi in arrivo, poi in attesa.
  CallEvent? get call {
    for (final phase in [
      CallPhase.active,
      CallPhase.outgoing,
      CallPhase.incoming,
      CallPhase.paused,
    ]) {
      final c = calls.values.where((c) => c.phase == phase).lastOrNull;
      if (c != null) return c;
    }
    return null;
  }

  /// Le altre chiamate (in attesa o in arrivo durante una conversazione).
  List<CallEvent> get otherCalls => [
    for (final c in calls.values)
      if (c.id != call?.id) c,
  ];

  DateTime? get callConnectedAt => _meta[call?.id]?.connected;
  bool muted = false;
  bool speakerOn = false;
  String? notice;

  bool get speakerAvailable => _engine.speakerAvailable;

  List<PeerClientInfo> _sipPeers = const [];
  List<PeerClientInfo> _lanPeers = const [];

  /// Istanze `DrinPhone Desktop` rilevate sullo stesso interno e server SIP.
  List<PeerClientInfo> get activeDesktopPeers {
    final okIds = {
      for (final a in settings.accounts)
        if (registrations[a.id]?.status == RegistrationStatus.ok) a.id,
    };
    if (okIds.isEmpty) return const [];
    final byKey = <String, PeerClientInfo>{};
    for (final peer in [..._sipPeers, ..._lanPeers]) {
      if (peer.role != PeerRole.desktop || !okIds.contains(peer.accountId)) {
        continue;
      }
      final key = peer.peerId.isNotEmpty
          ? '${peer.accountId}|${peer.peerId}'
          : '${peer.accountId}|${peer.source.name}';
      final prev = byKey[key];
      if (prev == null || peer.source == PeerSource.sipReginfo) {
        byKey[key] = peer;
      }
    }
    return List.unmodifiable(byKey.values);
  }

  /// True se risulta registrato almeno un `DrinPhone Desktop` sullo stesso
  /// interno e server SIP (via RFC 3680 o discovery su rete locale).
  bool get desktopPeerOnline => activeDesktopPeers.isNotEmpty;

  String get desktopPeerStatusText {
    final peers = activeDesktopPeers;
    if (peers.isEmpty) return '';
    final hasSip = peers.any((p) => p.source == PeerSource.sipReginfo);
    final hasLan = peers.any((p) => p.source == PeerSource.lanPeer);
    final src = switch ((hasSip, hasLan)) {
      (true, true) => 'SIP · ${tr('rete locale')}',
      (true, false) => 'SIP',
      _ => tr('rete locale'),
    };
    return tr('DrinPhone Desktop collegato su questo interno ({s})', {
      's': src,
    });
  }

  /// Stato BLF per numero interno; assente = sconosciuto.
  final blf = <String, BlfEvent>{};
  final _blfUpdatedAt = <String, DateTime>{};

  /// Ultimi stati BLF di ogni profilo (in memoria): dopo il cambio profilo si
  /// mostrano attenuati, "da confermare", finché il PBX non risponde.
  final _blfByProfile = <String, Map<String, BlfStatus>>{};
  Map<String, BlfStatus> _staleBlf = const {};

  /// Ridisegno raggruppato per gli aggiornamenti a raffica (BLF, eventi PBX).
  Timer? _notifyTimer;
  Timer? _zoomSave;
  void _notifySoon() {
    _notifyTimer ??= Timer(const Duration(milliseconds: 100), () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  Future<void> init() async {
    settings = await _store.load();
    appLang.value = AppLang.fromCode(settings.lang);
    appThemeMode.value =
        ThemeMode.values.asNameMap()[settings.theme] ?? ThemeMode.system;
    appZoom.value = DrinScale.clampZoom(settings.zoom);
    await _splitProfiles();
    _subs.add(_engine.registrations.listen(_onRegistration));
    _subs.add(_engine.calls.listen(_onCall));
    _subs.add(_engine.dialogs.listen(_onDialog));
    _subs.add(
      _engine.transfers.listen((ok) {
        notice = ok
            ? tr('Chiamata trasferita')
            : tr('Trasferimento non riuscito');
        notifyListeners();
      }),
    );
    _subs.add(
      _engine.voicemail.listen((v) {
        debugPrint(
          '[drinphone] casella vocale ${v.newMessages}/${v.oldMessages}',
        );
        _mwiNew = v.newMessages;
        _mwiOld = v.oldMessages;
        notifyListeners();
      }),
    );
    _subs.add(
      _engine.audioDevicesChanged.listen((_) {
        unawaited(syncAudioDevicesAfterChange());
      }),
    );
    _subs.add(
      _engine.peerClients.listen((list) {
        _sipPeers = list;
        notifyListeners();
      }),
    );
    final peerRole = Platform.isAndroid ? 'mobile' : 'desktop';
    final peerId = peerFingerprint(installId);
    if (peerDiscovery != null) {
      _subs.add(
        peerDiscovery!.peers.listen((list) {
          _lanPeers = list;
          notifyListeners();
        }),
      );
      unawaited(peerDiscovery!.start(role: peerRole, peerId: peerId));
    }
    await _engine.setPeerIdentity(role: peerRole, peerId: peerId);
    h264Installed = await openH264?.verified() ?? false;
    try {
      engineVersion = await _engine.start(
        dataDir: engineDataDir,
        logDir: logDir,
        debug: settings.debugLog,
        codecDir: h264Installed ? openH264!.dir : null,
      );
      debugPrint('[drinphone] motore liblinphone $engineVersion avviato');
      await _engine.setCallOptions(settings.callOptions);
      if (settings.audioCodecs.isNotEmpty) {
        await _engine.setAudioCodecs(settings.audioCodecs);
      }
      await _engine.setVideo(settings.video);
      _engine.setRecordingDir(recordingsDir);
      // Dispositivi audio scelti in Preferenze > Audio ('' = predefinito).
      final (cap, play, ring) = settings.audio;
      await _engine.setAudioDevices(capture: cap, playback: play, ringer: ring);
      await _engine.setAudioGains(
        micDb: settings.micGainDb,
        playbackDb: settings.playbackGainDb,
      );
      await _engine.setRingtone(settings.ringtone);
    } catch (e) {
      engineError = '$e';
      debugPrint('[drinphone] avvio motore fallito: $e');
    }
    if (settings.globalHotkeys) {
      hotkeyStatus = await GlobalHotkeys.instance.apply(true);
    }
    if (reminderStore != null) {
      _allReminders = await reminderStore!.load();
    }
    _startReminderTimer();
    _syncAutoDndTimer();
    // Un solo account, o un predefinito: si entra subito; altrimenti si sceglie.
    // Primo avvio: si entra nel profilo vuoto per la procedura guidata.
    final auto = needsSetup ? settings.profileId : autoLoginId;
    if (auto != null) {
      await login(auto);
    } else {
      notifyListeners();
    }
  }

  /// Account in cui entrare all'avvio: l'unico configurato o il predefinito.
  String? get autoLoginId {
    final ready = [
      for (final x in settings.profiles)
        if (x.accounts.isNotEmpty) x.id,
    ];
    if (ready.length == 1) return ready.single;
    return ready.contains(settings.defaultProfile)
        ? settings.defaultProfile
        : null;
  }

  /// Profili con più registrazioni (versioni con più account vivi insieme):
  /// un account per registrazione, con la sua connessione API e una copia dei
  /// contatti personali (DECISIONS "Un account vivo alla volta").
  Future<void> _splitProfiles() async {
    final before = settings.profiles;
    if (!before.any((x) => x.accounts.length > 1 || x.pbx.length > 1)) return;
    final hosts = <String, String>{};
    for (final x in before) {
      for (final c in x.pbx) {
        final creds = await apiStoreFor?.call(c.id).load();
        final h = creds == null ? null : Uri.tryParse(creds.baseUrl)?.host;
        if (h != null) hosts[c.id] = h;
      }
    }
    final all = [
      for (final x in before) ...splitProfile(x, newId: _newId, hosts: hosts),
    ];
    for (final x in all) {
      if (before.any((o) => o.id == x.id)) continue;
      final from = before.firstWhere(
        (o) => o.accounts.any((a) => a.id == x.accounts.single.id),
      );
      final contacts = await personalStoreFor?.call(from.id).load();
      if (contacts != null && contacts.isNotEmpty) {
        await personalStoreFor!(x.id).save(contacts);
      }
    }
    settings = settings.withProfiles(all);
    debugPrint('[drinphone] profili divisi: ${all.length} account');
    await _store.save(settings);
  }

  String _newId() => List.generate(
    8,
    (_) => Random.secure().nextInt(16).toRadixString(16),
  ).join();

  // ---------------------------------------------------------------- PBX API

  bool get apiAvailable => apiStoreFor != null;

  Future<void> _startConnections() async {
    final storeFor = apiStoreFor;
    if (storeFor == null) return;
    var infos = settings.pbx;
    // Migrazione dalla versione a connessione singola.
    if (infos.isEmpty &&
        settings.profileId == Settings.defaultProfileId &&
        storeFor(legacyConnectionId).isSet) {
      infos = const [PbxConnectionInfo(legacyConnectionId, 'PBX')];
      settings = settings.copyWith(pbx: infos);
      await _store.save(settings);
    }
    for (final i in infos) {
      connections.add(
        _newConnection(i.id, i.label)
          ..realtime = i.realtime
          ..syncSettings = Map.of(i.sync),
      );
    }
    _assignVoicemail();
    // Sincronizzazione in sottofondo: le sezioni partono dalla cache.
    _starting = Future.wait([for (final c in connections) c.start()]);
  }

  Future<void> _starting = Future.value();

  /// Completa quando la prima sincronizzazione delle connessioni è finita.
  @visibleForTesting
  Future<void> get connectionsStarted => _starting;

  PbxConnection _newConnection(String id, String label) => PbxConnection(
    id: id,
    label: label,
    store: apiStoreFor!(id),
    apiFactory: _apiFactory,
    onUpdate: _onConnectionUpdate,
    cache: cacheFor?.call(id),
    cdrStore: cdrStoreFor?.call(id),
    cdrOpener: cdrOpener,
  );

  /// Solo il PBX dell'account SIP legge la casella, quella del proprio interno.
  void _assignVoicemail() {
    final primary = primaryConnection;
    for (final c in connections) {
      c.voicemailOf = c == primary ? settings.account?.username : null;
    }
  }

  void _onConnectionUpdate(PbxConnection c, bool directoryChanged) {
    // Il PBX principale si riconosce dall'host, noto solo dopo aver letto le
    // credenziali: si riassegna qui (arriva a inizio sync, prima delle letture).
    _assignVoicemail();
    final busyChanged = _checkBusyWatches();
    if (autoDndActive && !_autoDndPbxApplied && ownDetail != null) {
      unawaited(evaluateAutoDnd());
    }
    if (!c.syncing && (!c.ok || c.optionalErrors.isNotEmpty)) {
      debugPrint(
        '[drinphone] pbx ${c.id}: ${c.status} ${c.optionalErrors.join('; ')}',
      );
    }
    if (directoryChanged) {
      debugPrint(
        '[drinphone] pbx ${c.id}: ${c.directory.length} interni, '
        '${c.orgs.length} reparti, ${c.contacts.length} contatti, '
        '${c.voicemail?.length ?? '-'} messaggi in casella',
      );
      final g = selectedGroup;
      if (g != null && !_groupExists(g)) selectedGroup = null;
      _syncDialogs();
      notifyListeners();
    } else if (busyChanged) {
      notifyListeners();
    } else {
      // Eventi in tempo reale a raffica (stato chiamata, presenza): raggruppati.
      _notifySoon();
    }
  }

  bool _groupExists(String g) {
    if (g == favoritesGroup) return true;
    final parts = g.split(':');
    final c = connections.where((c) => c.id == parts[0]).firstOrNull;
    if (c == null) return false;
    return parts.length == 1 || c.orgs.any((o) => '${o.id}' == parts[1]);
  }

  /// Nuova connessione PBX; le credenziali si possono solo sovrascrivere.
  Future<PbxConnection> addConnection(
    String label,
    ApiCredentials creds,
  ) async {
    final id = List.generate(
      8,
      (_) => Random.secure().nextInt(16).toRadixString(16),
    ).join();
    final c = _newConnection(id, label);
    await c.store.save(creds);
    connections.add(c);
    _assignVoicemail();
    await _saveConnectionList();
    // Prima lettura in sottofondo: lo stato si vede nel pannello del PBX.
    unawaited(c.start());
    return c;
  }

  Future<void> updateConnection(
    PbxConnection c, {
    String? label,
    ApiCredentials? creds,
  }) async {
    if (label != null) c.label = label;
    await _saveConnectionList();
    // Forse un altro PBX: niente dati né cache di quello di prima.
    if (creds != null) await c.replaceCredentials(creds);
    notifyListeners();
  }

  /// Interruttore "Eventi in tempo reale" di una connessione (salvato).
  Future<void> setRealtime(PbxConnection c, bool on) async {
    c.setRealtime(on);
    await _saveConnectionList();
    notifyListeners();
  }

  /// Frequenza di una voce di sincronizzazione (salvata; [Duration.zero] =
  /// spenta). Si applica dal prossimo giro, subito se la voce era spenta.
  Future<void> setSyncEvery(PbxConnection c, PbxSync s, Duration every) async {
    c.setSyncEvery(s, every);
    await _saveConnectionList();
    notifyListeners();
  }

  Future<void> removeConnection(PbxConnection c) async {
    await c.forget();
    connections.remove(c);
    if (selectedGroup?.split(':').first == c.id) selectedGroup = null;
    await _saveConnectionList();
    await _syncDialogs();
    notifyListeners();
  }

  Future<void> _saveConnectionList() async {
    settings = settings.copyWith(
      pbx: [
        for (final c in connections)
          PbxConnectionInfo(
            c.id,
            c.label,
            realtime: c.realtime,
            sync: c.syncSettings,
          ),
      ],
    );
    await _store.save(settings);
  }

  /// Forza la rilettura, rubrica compresa (tasto "Sincronizza ora"); senza
  /// [force] le connessioni saltano se hanno letto da meno di 10 s (rientro
  /// nella finestra, re-REGISTER) e la rubrica segue la sua cadenza.
  Future<void> resync({PbxConnection? only, bool force = true}) async {
    for (final c in [if (only != null) only else ...connections]) {
      await c.sync(force: force, full: force);
    }
  }

  /// Connessione del PBX su cui è registrato l'account SIP: i suoi interni si
  /// possono chiamare e osservare in BLF. Se il nome host non coincide (API via
  /// IP, SIP via FQDN) e c'è una sola connessione, si assume quella.
  PbxConnection? get primaryConnection {
    final a = settings.account;
    return a == null ? null : connectionOf(a);
  }

  /// PBX di un account: quello scelto nelle impostazioni, altrimenti quello con
  /// lo stesso host, altrimenti (solo per il principale) l'unica connessione.
  PbxConnection? connectionOf(SipAccount a) =>
      connections.where((c) => c.id == a.pbxId).firstOrNull ??
      connections.where((c) => c.host == a.host).firstOrNull ??
      (a == settings.account && connections.length == 1
          ? connections.first
          : null);

  /// Account SIP con cui chiamare gli interni di una connessione PBX.
  SipAccount? accountForConnection(String connectionId) {
    for (final a in settings.accounts) {
      if (connectionOf(a)?.id == connectionId) return a;
    }
    return null;
  }

  /// Account per un interno: manuali sul principale, gli altri sul loro PBX.
  SipAccount? accountFor(Extension e) =>
      e.source.isEmpty ? settings.account : accountForConnection(e.source);

  bool _isRegistered(SipAccount? a) =>
      a != null && registrations[a.id]?.status == RegistrationStatus.ok;

  /// Chiave BLF di un interno: `numero@host` dell'account che lo osserva.
  String? _blfKey(Extension e) {
    final a = accountFor(e);
    return a == null ? null : '${e.number}@${a.host}';
  }

  /// Stato linea: BLF SIP, altrimenti stato chiamata dagli eventi API (30008).
  BlfStatus? blfOf(Extension e) => _blfFresh(e) ?? _staleOf(e);

  /// Stato non ancora confermato dal PBX dopo il cambio profilo.
  bool blfStale(Extension e) => _blfFresh(e) == null && _staleOf(e) != null;

  BlfStatus? _staleOf(Extension e) {
    final k = _blfKey(e);
    return k == null ? null : _staleBlf[k];
  }

  BlfStatus? _blfFresh(Extension e) {
    final k = _blfKey(e);
    final sip = k == null ? null : blf[k]?.status;
    final c = e.source.isEmpty
        ? primaryConnection
        : connections.where((x) => x.id == e.source).firstOrNull;
    if (sip != null && sip != BlfStatus.unknown) {
      // Se un NOTIFY `terminated` è andato perso ma il snapshot API `call/query`
      // successivo conferma che l'interno non squilla più, riconcilia a libero.
      if (sip == BlfStatus.ringing &&
          c != null &&
          c.eventsConnected &&
          c.lastCallsSnapshotAt != null &&
          !c.extensionCalls.containsKey(e.number)) {
        final at = k == null ? null : _blfUpdatedAt[k];
        if (at != null &&
            at.isBefore(
              c.lastCallsSnapshotAt!.subtract(const Duration(seconds: 2)),
            )) {
          return BlfStatus.idle;
        }
      }
      return sip;
    }
    final api = c?.callStatus[e.number];
    if (api != null) return api;
    // "Sconosciuto" esplicito resta tale se non c'è uno stato precedente.
    return sip == BlfStatus.unknown && _staleOf(e) == null ? sip : null;
  }

  String get apiSummary {
    if (connections.isEmpty) return '';
    if (connections.length == 1) return connections.first.status;
    final ok = connections.where((c) => c.ok).length;
    return tr('{ok}/{n} PBX sincronizzati', {
      'ok': ok,
      'n': connections.length,
    });
  }

  /// Solo i membri diretti del reparto, senza i sotto-reparti (stile Linkus).
  bool directMembersOnly = false;

  void setDirectMembersOnly(bool v) {
    directMembersOnly = v;
    notifyListeners();
  }

  void selectGroup(String? key) {
    selectedGroup = key;
    notifyListeners();
  }

  PbxConnection? _connectionOf(Extension e) => e.source.isEmpty
      ? primaryConnection
      : connections.where((c) => c.id == e.source).firstOrNull;

  /// Presenza Yeastar dell'interno (`available`, `away`, …); vuota se ignota.
  String presenceOf(Extension e) {
    final c = _connectionOf(e);
    if (c == null) return '';
    for (final x in c.directory) {
      if (x.number == e.number) return x.presence;
    }
    return '';
  }

  /// Chiamabile solo se è sul PBX dell'account SIP (o inserito a mano).
  bool isCallable(Extension e) => accountFor(e) != null;

  /// Codice pickup del PBX per l'interno [e], se disponibile.
  String? pickupCodeFor(Extension e) {
    final code = _connectionOf(e)?.extPickupCode;
    if (code == null || code.isEmpty) return null;
    return code;
  }

  /// Vero se l'interno sta squillando e possiamo rispondere per lui (pickup BLF).
  bool canPickupExtension(Extension e, {ExtensionLive? live}) {
    if (!canDial || !isCallable(e) || e.number.isEmpty) return false;
    if (pickupCodeFor(e) == null) return false;
    return blfOf(e) == BlfStatus.ringing || live?.state == LiveState.ringing;
  }

  /// Risponde alla chiamata che squilla sull'interno [e] tramite codice pickup.
  Future<void> pickupExtension(Extension e) async {
    final code = pickupCodeFor(e);
    if (code == null || !canDial || !isCallable(e) || e.number.isEmpty) {
      return;
    }
    await dial('$code${e.number}', via: e);
  }

  final Map<String, BusyCallbackWatch> _busyWatches = {};

  String _busyWatchKey(Extension e) =>
      '${e.source.isEmpty ? (primaryConnection?.id ?? '') : e.source}:${e.number}';

  List<BusyCallbackWatch> get activeBusyWatches =>
      _busyWatches.values.where((w) => !w.ready).toList();

  List<BusyCallbackWatch> get readyBusyCallbacks =>
      _busyWatches.values.where((w) => w.ready).toList();

  bool isWatchingBusy(Extension e) =>
      _busyWatches.containsKey(_busyWatchKey(e));

  bool _isExtensionBusyNow(Extension e) {
    if (blfOf(e) == BlfStatus.busy) return true;
    final live = _connectionOf(e)?.extensionCalls[e.number];
    return live != null && live.state != LiveState.ringing;
  }

  bool _isExtensionIdleNow(Extension e) {
    final live = _connectionOf(e)?.extensionCalls[e.number];
    if (live != null) return false;
    return blfOf(e) == BlfStatus.idle;
  }

  /// Attiva o disattiva "Avvisami appena si libera" sull'interno occupato [e].
  void toggleBusyWatch(Extension e) {
    final k = _busyWatchKey(e);
    if (_busyWatches.containsKey(k)) {
      _busyWatches.remove(k);
      notifyListeners();
      return;
    }
    if (!isCallable(e) || e.number.isEmpty || !_isExtensionBusyNow(e)) return;
    _busyWatches[k] = BusyCallbackWatch(
      key: k,
      extension: e,
      createdAt: _clock(),
    );
    notifyListeners();
  }

  bool _checkBusyWatches() {
    if (_busyWatches.isEmpty) return false;
    var changed = false;
    final now = _clock();
    for (final entry in _busyWatches.entries.toList()) {
      final w = entry.value;
      if (w.ready) continue;
      if (_isExtensionIdleNow(w.extension)) {
        _busyWatches[entry.key] = w.markReady(now);
        changed = true;
      }
    }
    return changed;
  }

  void dismissBusyCallback(String key) {
    if (_busyWatches.remove(key) != null) {
      notifyListeners();
    }
  }

  Future<void> callBusyCallback(String key) async {
    final w = _busyWatches[key];
    if (w == null || !canDial) return;
    _busyWatches.remove(key);
    notifyListeners();
    await dial(w.extension.number, via: w.extension);
  }

  /// Risultati per il popup di ricerca: interni, poi contatti della rubrica.
  /// Prima le corrispondenze a inizio parola o numero.
  List<SearchHit> search(String text, {int limit = 8}) {
    final q = text.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final digits = _digits(q);
    int rank(String name, String number) {
      final n = name.toLowerCase();
      if (number.startsWith(q) || n.startsWith(q)) return 0;
      if (n.split(RegExp(r'\s+')).any((w) => w.startsWith(q))) return 1;
      if (n.contains(q) ||
          (digits.isNotEmpty && _digits(number).contains(digits))) {
        return 2;
      }
      return -1;
    }

    final hits = <(int, SearchHit)>[];
    for (final e in allExtensions) {
      final r = rank(e.name, e.number);
      if (r >= 0) hits.add((r, SearchHit(e.name, e.number, extension: e)));
    }
    for (final x in personal) {
      for (final (label, number) in x.numbers) {
        final r = rank('${x.name} ${x.company}', number);
        if (r >= 0) {
          hits.add((r + 3, SearchHit(x.name, number, label: label)));
          break;
        }
      }
    }
    for (final c in connections) {
      for (final x in c.contacts) {
        for (final (label, number) in x.numbers) {
          final r = rank('${x.name} ${x.company}', number);
          if (r >= 0) {
            hits.add((r + 3, SearchHit(x.name, number, label: label)));
            break;
          }
        }
        if (hits.length > 200) break;
      }
    }
    hits.sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final h in hits.take(limit)) h.$2];
  }

  Future<void> setLanguage(AppLang lang) async {
    appLang.value = lang;
    settings = settings.copyWith(lang: lang.name);
    await _store.save(settings);
    notifyListeners();
  }

  /// Chiudendo la finestra l'app resta nella barra di sistema.
  Future<void> setCloseToTray(bool on) async {
    settings = settings.copyWith(closeToTray: on);
    await _store.save(settings);
    notifyListeners();
  }

  /// Stato registrazione scorciatoie globali Win32 (`action -> attiva`).
  Map<String, bool> hotkeyStatus = const {};

  /// Attiva o disattiva le scorciatoie globali di sistema (Windows).
  Future<Map<String, bool>> setGlobalHotkeys(bool on) async {
    settings = settings.copyWith(globalHotkeys: on);
    await _store.save(settings);
    hotkeyStatus = await GlobalHotkeys.instance.apply(on);
    notifyListeners();
    return hotkeyStatus;
  }

  /// Tema (Sistema, Chiaro, Scuro), salvato con le impostazioni.
  Future<void> setThemeMode(ThemeMode mode) async {
    appThemeMode.value = mode;
    settings = settings.copyWith(theme: mode.name);
    await _store.save(settings);
    notifyListeners();
  }

  /// Zoom dell'interfaccia (Ctrl +/−/0): si applica subito, si salva una
  /// volta sola quando si smette di premere (niente scritture sovrapposte).
  void setZoom(double zoom) {
    final z = DrinScale.clampZoom(zoom);
    if (z == appZoom.value) return;
    appZoom.value = z;
    settings = settings.copyWith(zoom: z);
    _zoomSave?.cancel();
    _zoomSave = Timer(const Duration(milliseconds: 500), () {
      _store.save(settings);
    });
  }

  /// Preferenza di vista salvata ([fallback] se mai scelta).
  String viewPref(String key, String fallback) =>
      settings.view[key] ?? fallback;
  bool viewFlag(String key) => settings.view[key] == '1';

  /// Salva una preferenza di vista (ordinamento, raggruppamento…).
  Future<void> setViewPref(String key, String value) async {
    if (settings.view[key] == value) return;
    settings = settings.copyWith(view: {...settings.view, key: value});
    notifyListeners();
    await _store.save(settings);
  }

  Future<void> setViewFlag(String key, bool on) =>
      setViewPref(key, on ? '1' : '0');

  Future<void> setVoicemailCode(String code) async {
    settings = settings.copyWith(voicemailCode: code.trim());
    await _store.save(settings);
    notifyListeners();
  }

  // ---------------------------------------------------------------- account

  /// Dentro un account (registrato, con i suoi dati); false = schermata di
  /// scelta dell'account. Un account vivo alla volta (DECISIONS "Un account
  /// vivo alla volta").
  bool loggedIn = false;

  /// Entra nell'account [id] (mai durante una chiamata). Restituisce false se
  /// non è stato possibile.
  Future<bool> login(String id) async {
    if (calls.isNotEmpty) return false;
    if (loggedIn && id == settings.profileId) return true;
    await _loadProfile(settings.switchTo(id));
    return true;
  }

  /// Esce dall'account: un-REGISTER, connessioni PBX ferme, si torna alla
  /// scelta. Il predefinito resta: al prossimo avvio si rientra lì.
  Future<bool> logout() async {
    if (calls.isNotEmpty) return false;
    _unload();
    loggedIn = false;
    history = [];
    personal = [];
    if (engineError == null) await _engine.setAccounts(const []);
    notifyListeners();
    return true;
  }

  /// Account in cui entrare all'avvio ('' = nessuno: si sceglie).
  Future<void> setDefaultAccount(String id) async {
    settings = settings.copyWith(defaultProfile: id);
    await _store.save(settings);
    notifyListeners();
  }

  /// Nuovo account vuoto, subito attivo (procedura guidata).
  Future<bool> createProfile(String name, ProfileKind kind) async {
    if (calls.isNotEmpty) return false;
    await _loadProfile(
      Settings(
        profileId: _newId(),
        profileName: name.trim(),
        profileKind: kind,
        others: [...settings.others, settings.active],
        debugLog: settings.debugLog,
        lang: settings.lang,
        theme: settings.theme,
        zoom: settings.zoom,
        view: settings.view,
        closeToTray: settings.closeToTray,
        audio: settings.audio,
        callOptions: settings.callOptions,
        video: settings.video,
        defaultProfile: settings.defaultProfile,
      ),
    );
    return true;
  }

  /// Primo avvio: nessun account configurato → procedura guidata.
  bool get needsSetup =>
      settings.allAccounts.isEmpty && settings.others.isEmpty;

  /// Nome e (nella procedura guidata) tipo dell'account attivo.
  Future<void> renameProfile(String name, {ProfileKind? kind}) async {
    if (name.trim().isEmpty) return;
    settings = settings.copyWith(profileName: name.trim(), profileKind: kind);
    await _store.save(settings);
    notifyListeners();
  }

  /// Rinomina un account qualsiasi (anche dalla schermata di scelta).
  Future<void> renameAccount(String id, String name) async {
    if (name.trim().isEmpty) return;
    if (id == settings.profileId) return renameProfile(name);
    settings = settings.withProfiles([
      for (final x in settings.profiles)
        x.id == id ? x.renamed(name.trim()) : x,
    ]);
    await _store.save(settings);
    notifyListeners();
  }

  /// Elimina un account (non quello in uso) con le credenziali API, la cache,
  /// il registro e i contatti; la password SIP sparisce al salvataggio.
  Future<void> deleteProfile(String id) async {
    if (loggedIn && id == settings.profileId) return;
    final p = settings.profiles.where((x) => x.id == id).firstOrNull;
    if (p == null) return;
    for (final c in p.pbx) {
      await apiStoreFor?.call(c.id).clear();
      await cacheFor?.call(c.id).clear();
      await cdrStoreFor?.call(c.id).clear();
    }
    _blfByProfile.remove(id);
    await historyStoreFor?.call(id).clear();
    await personalStoreFor?.call(id).clear();
    final rest = [
      for (final x in settings.profiles)
        if (x.id != id) x,
    ];
    // Se era l'attivo (fuori dall'account) diventa attivo un altro, o nessuno.
    settings = rest.isEmpty
        ? Settings(
            debugLog: settings.debugLog,
            lang: settings.lang,
            theme: settings.theme,
            zoom: settings.zoom,
            view: settings.view,
            closeToTray: settings.closeToTray,
            audio: settings.audio,
            callOptions: settings.callOptions,
            video: settings.video,
          )
        : settings.withProfiles(rest);
    if (settings.defaultProfile == id) {
      settings = settings.copyWith(defaultProfile: '');
    }
    await _store.save(settings);
    notifyListeners();
  }

  /// Esporta il profilo attivo cifrato con [passphrase] (formato `.drinprof`).
  Future<String> exportProfileBundle(
    String passphrase, {
    bool includeSipPassword = true,
    bool includePbxSecrets = true,
    bool includeContacts = true,
    int iterations = ProfileBundleCodec.defaultIterations,
  }) async {
    final active = settings.active;
    final pbxList = <ExportedPbxConnection>[];
    for (final c in active.pbx) {
      final api = includePbxSecrets
          ? await apiStoreFor?.call(c.id).load()
          : null;
      final cdr = includePbxSecrets
          ? await cdrStoreFor?.call(c.id).load()
          : null;
      pbxList.add(
        ExportedPbxConnection(
          oldId: c.id,
          label: c.label,
          realtime: c.realtime,
          sync: c.sync,
          apiCreds: api,
          cdrCreds: cdr,
        ),
      );
    }
    final accounts = [
      for (final a in active.accounts)
        includeSipPassword
            ? a
            : SipAccount(
                id: a.id,
                pbxId: a.pbxId,
                username: a.username,
                password: '',
                domain: a.domain,
                transport: a.transport,
                displayName: a.displayName,
                proxy: a.proxy,
                registrar: a.registrar,
                authUser: a.authUser,
                realm: a.realm,
                expires: a.expires,
                registerEnabled: a.registerEnabled,
                hideCallerId: a.hideCallerId,
                voicemailCode: a.voicemailCode,
                stunServer: a.stunServer,
                ice: a.ice,
                turn: a.turn,
                turnUser: a.turnUser,
                recording: a.recording,
                recordCode: a.recordCode,
              ),
    ];
    final bundle = ProfileBundle(
      name: active.name,
      kind: active.kind,
      accounts: accounts,
      extensions: active.extensions,
      pbx: pbxList,
      voicemailCode: active.voicemailCode,
      favorites: active.favorites,
      personalContacts: includeContacts ? personal : const [],
      crmUrlTemplate: settings.crmUrlTemplate,
    );
    return ProfileBundleCodec.seal(bundle, passphrase, iterations: iterations);
  }

  /// Importa un profilo `.drinprof` cifrato generando nuovi ID locali e,
  /// se [activate] è vero e non ci sono chiamate, effettua subito l'accesso.
  Future<Profile> importProfileBundle(
    String raw,
    String passphrase, {
    bool activate = true,
  }) async {
    final bundle = await ProfileBundleCodec.open(raw, passphrase);
    final connIdMap = <String, String>{};
    final newPbx = <PbxConnectionInfo>[];
    for (final c in bundle.pbx) {
      final newCid = _newId();
      if (c.oldId.isNotEmpty) connIdMap[c.oldId] = newCid;
      newPbx.add(
        PbxConnectionInfo(
          newCid,
          c.label,
          realtime: c.realtime,
          sync: c.sync,
        ),
      );
      if (c.apiCreds != null) {
        await apiStoreFor?.call(newCid).save(c.apiCreds!);
      }
      if (c.cdrCreds != null) {
        await cdrStoreFor?.call(newCid).save(c.cdrCreds!);
      }
    }
    var accSeq = settings.allAccounts.isEmpty ? 0 : 1;
    final newAccounts = <SipAccount>[];
    for (final a in bundle.accounts) {
      final aid = accSeq++ == 0 ? 'main' : _newId();
      final mappedPbx = connIdMap[a.pbxId] ??
          (a.pbxId.isEmpty && newPbx.length == 1 ? newPbx.first.id : a.pbxId);
      newAccounts.add(
        SipAccount(
          id: aid,
          pbxId: mappedPbx,
          username: a.username,
          password: a.password,
          domain: a.domain,
          transport: a.transport,
          displayName: a.displayName,
          proxy: a.proxy,
          registrar: a.registrar,
          authUser: a.authUser,
          realm: a.realm,
          expires: a.expires,
          registerEnabled: a.registerEnabled,
          hideCallerId: a.hideCallerId,
          voicemailCode: a.voicemailCode,
          stunServer: a.stunServer,
          ice: a.ice,
          turn: a.turn,
          turnUser: a.turnUser,
          turnPassword: a.turnPassword,
          recording: a.recording,
          recordCode: a.recordCode,
        ),
      );
    }
    final newFavorites = <String>[
      for (final f in bundle.favorites)
        () {
          final sep = f.indexOf(':');
          if (sep <= 0) return f;
          final oldCid = f.substring(0, sep);
          final mapped = connIdMap[oldCid];
          return mapped == null ? f : '$mapped${f.substring(sep)}';
        }(),
    ];
    final profileId = _newId();
    if (bundle.personalContacts.isNotEmpty) {
      await personalStoreFor?.call(profileId).save(bundle.personalContacts);
    }
    final placeholder =
        settings.allAccounts.isEmpty &&
        settings.pbx.isEmpty &&
        settings.others.isEmpty &&
        settings.profileName.isEmpty;
    final fallbackName = newAccounts.firstOrNull?.domain.isNotEmpty == true
        ? newAccounts.first.domain
        : 'Profilo importato';
    final profile = Profile(
      id: profileId,
      name: bundle.name.trim().isNotEmpty ? bundle.name.trim() : fallbackName,
      kind: bundle.kind,
      accounts: newAccounts,
      extensions: bundle.extensions,
      pbx: newPbx,
      voicemailCode: bundle.voicemailCode,
      favorites: newFavorites,
    );
    final baseProfiles = placeholder
        ? const <Profile>[]
        : settings.profiles;
    var next = settings.withProfiles([...baseProfiles, profile]);
    if (next.crmUrlTemplate.isEmpty && bundle.crmUrlTemplate.isNotEmpty) {
      next = next.copyWith(crmUrlTemplate: bundle.crmUrlTemplate);
    }
    settings = next;
    await _store.save(settings);
    if (activate && calls.isEmpty) {
      await _loadProfile(next.switchTo(profile.id));
    } else {
      notifyListeners();
    }
    return profile;
  }

  /// Ferma l'account attivo: connessioni PBX (la revoca del token prosegue in
  /// sottofondo), registrazioni e BLF, ricordati per il rientro.
  void _unload() {
    unawaited(mediaPlayer.stop());
    for (final c in connections) {
      unawaited(c.stop());
    }
    connections.clear();
    selectedGroup = null;
    registrations.clear();
    _sipPeers = const [];
    _lanPeers = const [];
    _syncPeerDiscovery();
    if (loggedIn) {
      _blfByProfile[settings.profileId] = {
        ..._staleBlf,
        for (final e in blf.entries)
          if (e.value.status != BlfStatus.unknown) e.key: e.value.status,
      };
    }
    blf.clear();
    _blfUpdatedAt.clear();
    _busyWatches.clear();
    _mwiNew = 0;
    _mwiOld = 0;
  }

  /// Ferma l'account attivo e avvia [next]: registrazione, connessioni PBX,
  /// registro e contatti. Non aspetta la sincronizzazione: la cache riempie
  /// subito le sezioni, i dati freschi arrivano dopo.
  Future<void> _loadProfile(Settings next) async {
    _unload();
    _staleBlf = _blfByProfile[next.profileId] ?? const {};
    settings = next;
    loggedIn = true;
    history = await historyStore?.load() ?? [];
    personal = await personalStoreFor?.call(settings.profileId).load() ?? [];
    if (engineError == null) await _engine.setAccounts(settings.accounts);
    await _startConnections();
    notifyListeners();
    await _store.save(settings);
    await _syncDialogs();
  }

  /// Profilo Yeastar integrato (altrimenti SIP generico: niente API PBX).
  bool get isYeastar => settings.profileKind == ProfileKind.yeastar;

  /// Live Calls solo nei profili Yeastar con eventi in tempo reale attivi.
  bool get hasLiveCalls => isYeastar && connections.any((c) => c.realtime);

  // ------------------------------------------------------------------ video

  bool get videoEnabled => settings.video.enabled && engineError == null;

  List<String> videoDevices() =>
      engineError == null ? _engine.videoDevices() : const [];

  List<String> videoCodecs() =>
      engineError == null ? _engine.videoCodecs() : const [];

  Future<void> setVideoOptions(VideoOptions o) async {
    settings = settings.copyWith(video: o);
    await _store.save(settings);
    if (engineError == null) await _engine.setVideo(o);
    notifyListeners();
  }

  /// Finestre video permanenti (video remoto e anteprima), create una volta
  /// all'avvio e consegnate al core: il pannello e "Prova webcam" le mostrano,
  /// spostano e nascondono (core/platform/video_surface.dart).
  VideoSurface? remoteSurface, previewSurface;

  /// Chiamato dalla schermata principale quando la finestra dell'app esiste.
  Future<void> attachVideoSurfaces() async {
    if (engineError != null || remoteSurface != null) return;
    final remote = await VideoSurface.create();
    final preview = await VideoSurface.create(preview: true);
    if (remote == null || preview == null) return;
    remoteSurface = remote;
    previewSurface = preview;
    if (!remote.isAndroidView) {
      await _engine.setVideoWindows(
        remote: remote.handle,
        preview: preview.handle,
      );
    }
    notifyListeners();
  }

  // ------------------------------------------- finestra di chiamata

  final _notes = <int, String>{};
  final _recording = <int>{};

  String noteOf(int id) => _notes[id] ?? '';

  /// Nota della chiamata: finisce nel registro alla chiusura.
  void setNote(int id, String text) {
    text.trim().isEmpty ? _notes.remove(id) : _notes[id] = text.trim();
    notifyListeners();
  }

  SipAccount? _accountOfCall(CallEvent c) =>
      settings.accounts.where((a) => a.id == c.accountId).firstOrNull ??
      settings.account;

  /// Codice di registrazione del PBX per la chiamata: dalle API (Yeastar) in
  /// automatico o impostato nell'account; null = nessun codice.
  String? recordCodeFor(CallEvent c) {
    final a = _accountOfCall(c);
    if (a == null) return null;
    return switch (a.recording) {
      RecordingMode.auto => connectionOf(a)?.recordCode,
      RecordingMode.pbxCode => a.recordCode.isEmpty ? null : a.recordCode,
      _ => null,
    };
  }

  bool _recordsLocally(CallEvent c) =>
      _accountOfCall(c)?.recording == RecordingMode.local &&
      recordingsDir.isNotEmpty;

  /// Pulsante Registra disponibile per la chiamata.
  bool canRecord(CallEvent c) =>
      engineError == null && (_recordsLocally(c) || recordCodeFor(c) != null);

  /// Registrazione chiesta (locale o con codice PBX). Col codice il PBX non
  /// conferma lo stato: è quello chiesto da DrinPhone.
  bool isRecording(int id) => _recording.contains(id);

  /// Registra / ferma: file locale o codice funzione inviato in DTMF.
  Future<void> toggleRecording() async {
    final c = call;
    if (c == null || c.phase != CallPhase.active || !canRecord(c)) return;
    final on = !_recording.contains(c.id);
    if (_recordsLocally(c)) {
      on
          ? await _engine.startRecording(c.id)
          : await _engine.stopRecording(c.id);
    } else {
      for (final d in recordCodeFor(c)!.split('')) {
        await _engine.sendDtmf(c.id, d);
      }
    }
    on ? _recording.add(c.id) : _recording.remove(c.id);
    notifyListeners();
  }

  final _audioMetrics = <int, CallAudioMetrics>{};
  final _audioHistory = <int, List<CallAudioMetrics>>{};

  /// Qualità della chiamata da 0 a 5 (-1 = non nota), per le tacche del segnale.
  double callQuality(int id) =>
      engineError == null ? _engine.callQuality(id) : -1;

  /// Metriche QoS dettagliate (banda RX/TX, perdita, jitter, RTT, codec).
  CallAudioMetrics? callAudioMetrics(int id) => _audioMetrics[id];

  /// Ultimi campioni QoS della chiamata (max 20) per diagnostica live.
  List<CallAudioMetrics> callAudioHistory(int id) =>
      _audioHistory[id] ?? const [];

  /// Elenco file di registrazione locale salvati in [recordingsDir] (più recenti primi).
  Future<List<File>> listLocalRecordings() async {
    if (recordingsDir.isEmpty) return const [];
    final dir = Directory(recordingsDir);
    if (!await dir.exists()) return const [];
    final files = <File>[];
    await for (final e in dir.list(followLinks: false)) {
      if (e is! File) continue;
      final lower = e.path.toLowerCase();
      if (lower.endsWith('.mkv') ||
          lower.endsWith('.wav') ||
          lower.endsWith('.mp3')) {
        files.add(e);
      }
    }
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// Nuova chiamata durante una conversazione: quella attuale va in attesa.
  Future<void> newCall(String number) => consult(number);

  /// Conferenza: due o più chiamate stabilite da unire.
  bool get canMergeConference =>
      calls.values
          .where(
            (c) =>
                (c.phase == CallPhase.active || c.phase == CallPhase.paused) &&
                !c.inConference,
          )
          .length >=
      2;

  /// Unisce tutte le chiamate in una conferenza locale (mixata da DrinPhone).
  Future<void> mergeConference() async {
    if (!canMergeConference || engineError != null) return;
    _consultFrom = null;
    _consultTo = null;
    await _engine.conferenceAll();
    notifyListeners();
  }

  /// "Prova webcam" in Preferenze: anteprima della webcam fuori dalle chiamate.
  Future<void> setCameraTest(bool on) async {
    if (engineError == null) await _engine.setCameraPreview(on);
  }

  /// Webcam accesa/spenta nella chiamata corrente.
  Future<void> toggleCallVideo() async {
    final c = call;
    if (c == null || !videoEnabled) return;
    await _engine.setCallVideo(c.id, !c.video);
  }

  /// Download con consenso (la UI lo chiede prima) e verifica dell'impronta.
  Future<void> installH264() async {
    final o = openH264;
    if (o == null) return;
    await o.install();
    h264NeedsRestart = !h264Installed;
    notifyListeners();
  }

  Future<void> removeH264() async {
    await openH264?.remove();
    h264NeedsRestart = h264Installed;
    notifyListeners();
  }

  // ------------------------------------------------------------------ badge

  /// Chiamate perse arrivate dopo l'ultima visita al registro.
  int get missedUnseen {
    final since = DateTime.tryParse(settings.seenMissedAt);
    return history
        .where((r) => r.missed && (since == null || r.start.isAfter(since)))
        .length;
  }

  /// Messaggi nuovi non ancora visti nella sezione Casella vocale.
  int get voicemailUnseen {
    final seen = settings.seenVoicemail.toSet();
    final msgs = voicemailMessages;
    if (msgs != null) {
      return msgs.where((m) => !m.read && !seen.contains(m.id)).length;
    }
    final was =
        int.tryParse(
          seen.where((s) => s.startsWith('mwi:')).firstOrNull?.substring(4) ??
              '',
        ) ??
        0;
    return _mwiNew > was ? _mwiNew - was : 0;
  }

  Future<void> markHistorySeen() async {
    if (missedUnseen == 0) return;
    settings = settings.copyWith(
      seenMissedAt: DateTime.now().toIso8601String(),
    );
    await _store.save(settings);
    notifyListeners();
  }

  Future<void> markVoicemailSeen() async {
    if (voicemailUnseen == 0) return;
    settings = settings.copyWith(
      seenVoicemail: [
        for (final m in voicemailMessages ?? const <PbxVoicemail>[])
          if (!m.read) m.id,
        'mwi:$_mwiNew',
      ],
    );
    await _store.save(settings);
    notifyListeners();
  }

  /// Dettaglio del proprio interno sul PBX dell'account (presenze, inoltri).
  PbxExtensionDetail? get ownDetail => primaryConnection?.ownDetail;

  /// Presenza del proprio interno; '' se il PBX non è collegato.
  String get ownPresence {
    final own = settings.account?.username;
    return primaryConnection?.directory
            .where((x) => x.number == own)
            .firstOrNull
            ?.presence ??
        '';
  }

  Future<void> refreshOwnDetail() async => primaryConnection?.refreshDetail();

  /// Modifiche al proprio interno sul PBX (Preferenze > Presenza / Casella).
  Future<void> updateOwnExtension(PbxExtensionDetail edited) async {
    final c = primaryConnection;
    if (c == null) throw StateError('nessun PBX collegato');
    await c.updateOwnExtension(edited);
    notifyListeners();
  }

  /// Ascolto messaggi: codice dell'account in uso, altrimenti del profilo.
  Future<void> callVoicemail() {
    final own = settings.account?.voicemailCode ?? '';
    return dial(own.isNotEmpty ? own : settings.voicemailCode);
  }

  Directory get _audioCacheDir =>
      Directory('$engineDataDir${Platform.pathSeparator}audio_cache');

  /// Scarica il file audio di un messaggio in casella vocale (`vm/download`).
  Future<(String fileName, File file)> downloadVoicemailAudio(
    PbxVoicemail msg, {
    File? targetFile,
  }) {
    final c = primaryConnection;
    if (c == null) throw StateError('nessun PBX collegato');
    return c.downloadVoicemailAudio(msg, _audioCacheDir, targetFile: targetFile);
  }

  /// Scarica la registrazione di una chiamata CDR dal PBX (`recording/list`
  /// + `recording/download`).
  Future<(String fileName, File file)> downloadRecordingAudio(
    PbxConnection conn,
    CdrRecord rec, {
    File? targetFile,
  }) => conn.downloadRecordingAudio(rec, _audioCacheDir, targetFile: targetFile);

  /// Opzioni globali delle chiamate (Preferenze > Avanzate).
  Future<void> setCallOptions(CallOptions o) async {
    settings = settings.copyWith(callOptions: o);
    await _store.save(settings);
    if (engineError == null) await _engine.setCallOptions(o);
    notifyListeners();
  }

  /// Chiave di gruppo per la vista Preferiti.
  static const favoritesGroup = '*favorites';

  String _favKey(Extension e) {
    final primary = primaryConnection?.id;
    final src = e.source.isEmpty || e.source == primary ? '' : e.source;
    return '$src:${e.number}';
  }

  bool isFavorite(Extension e) => settings.favorites.contains(_favKey(e));

  List<Extension> get favorites => allExtensions.where(isFavorite).toList();

  Future<void> toggleFavorite(Extension e) async {
    final key = _favKey(e);
    final favs = [...settings.favorites];
    favs.contains(key) ? favs.remove(key) : favs.add(key);
    settings = settings.copyWith(favorites: favs);
    await _store.save(settings);
    notifyListeners();
  }

  /// Interni della griglia secondo il gruppo selezionato.
  List<Extension> get visibleExtensions {
    final g = selectedGroup;
    if (g == null) return allExtensions;
    if (g == favoritesGroup) return favorites;
    final parts = g.split(':');
    final c = connections.where((c) => c.id == parts[0]).firstOrNull;
    if (c == null) return allExtensions;
    final org = parts.length > 1
        ? c.orgs.where((o) => '${o.id}' == parts[1]).firstOrNull
        : null;
    // extIds di un reparto include i sotto-reparti: per i diretti si tolgono.
    final ids = {...?org?.extIds};
    if (org != null && directMembersOnly) {
      for (final o in c.orgs) {
        if (o.parentId == org.id) ids.removeAll(o.extIds);
      }
    }
    final numbers = {
      for (final x in c.directory)
        if (org == null || ids.contains(x.id)) x.number,
    };
    final primary = c.id == primaryConnection?.id;
    return [
      for (final e in allExtensions)
        if (numbers.contains(e.number) &&
            (e.source == c.id || (primary && e.source.isEmpty)))
          e,
    ];
  }

  /// Interni mostrati: manuali, poi quelli di ogni PBX; senza il proprio.
  /// Un interno manuale e uno del PBX principale con lo stesso numero sono lo stesso.
  List<Extension> get allExtensions {
    final primaryId = primaryConnection?.id;
    // Il proprio interno su ciascun PBX non compare nella griglia.
    bool isOwn(Extension e) {
      final a = accountFor(e);
      return a != null && a.username == e.number;
    }

    final seen = <String>{};
    String key(Extension e) =>
        '${e.source.isEmpty || e.source == primaryId ? '' : e.source}:${e.number}';
    return [
      for (final e in [
        ...settings.extensions,
        for (final c in connections)
          for (final x in c.directory)
            Extension(
              x.name.isEmpty ? x.number : x.name,
              x.number,
              source: c.id,
            ),
      ])
        if (!isOwn(e) && seen.add(key(e))) e,
    ];
  }

  bool isManual(Extension e) => settings.extensions.contains(e);

  /// Rubrica aziendale di tutti i PBX filtrata da [filter] (nome, azienda, cifre).
  /// Righe della rubrica: prima i contatti personali (connessione null,
  /// rubrica [personalBook]), poi quelli dei PBX.
  List<(PbxConnection?, PbxContact, PersonalContact?)> contactsMatching(
    String filter,
  ) {
    final q = filter.trim().toLowerCase();
    bool hit(String name, String company, List<(String, String)> numbers) =>
        q.isEmpty ||
        name.toLowerCase().contains(q) ||
        company.toLowerCase().contains(q) ||
        numbers.any((n) => _digits(n.$2).contains(q));
    final own = [...personal]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return [
      for (final x in own)
        if (hit(x.name, x.company, x.numbers))
          (
            null,
            PbxContact(
              id: 0,
              name: x.name,
              company: x.company,
              email: x.email,
              numbers: x.numbers,
              phonebooks: const [personalBook],
            ),
            x,
          ),
      for (final c in connections)
        for (final x in c.contacts)
          if (hit(x.name, x.company, x.numbers)) (c, x, null),
    ];
  }

  /// Aggiunge o sostituisce (stesso id) un contatto personale.
  Future<void> savePersonal(PersonalContact contact) async {
    final list = [...personal];
    final i = list.indexWhere((x) => x.id == contact.id);
    i >= 0 ? list[i] = contact : list.add(contact);
    await _setPersonal(list);
  }

  Future<void> deletePersonal(String id) =>
      _setPersonal(personal.where((x) => x.id != id).toList());

  /// Già in rubrica personale: almeno un numero uguale ([sameNumber]).
  bool isPersonalDuplicate(PersonalContact c) => personal.any(
    (x) => x.numbers.any((a) => c.numbers.any((b) => sameNumber(a.$2, b.$2))),
  );

  /// Importa [list]; con [skipDuplicates] salta chi ha un numero già presente.
  /// Restituisce quanti contatti sono stati aggiunti.
  Future<int> importPersonal(
    List<PersonalContact> list, {
    bool skipDuplicates = true,
  }) async {
    final add = [
      for (final c in list)
        if (!skipDuplicates || !isPersonalDuplicate(c)) c,
    ];
    await _setPersonal([...personal, ...add]);
    return add.length;
  }

  Future<void> _setPersonal(List<PersonalContact> list) async {
    personal = list;
    await personalStoreFor?.call(settings.profileId).save(list);
    notifyListeners();
  }

  static String _digits(String n) => n.replaceAll(RegExp(r'[^0-9]'), '');

  /// Stesso numero a meno di spazi/simboli e prefissi (+39, 0039): uguali, o
  /// stesse cifre finali se entrambi lunghi almeno 7 (mai per gli interni brevi).
  static bool sameNumber(String a, String b) {
    final x = _digits(a), y = _digits(b);
    if (x.isEmpty || y.isEmpty) return false;
    if (x == y) return true;
    if (x.length < 7 || y.length < 7) return false;
    return x.endsWith(y) || y.endsWith(x);
  }

  /// Modifica o aggiunge una nota su una chiamata già salvata nel registro.
  Future<void> updateHistoryNote(CallRecord target, String note) async {
    final trimmed = note.trim();
    final idx = history.indexWhere(
      (r) =>
          identical(r, target) ||
          (r.start == target.start &&
              r.number == target.number &&
              r.direction == target.direction),
    );
    if (idx < 0) return;
    final prev = history[idx];
    if (prev.note == trimmed) return;
    history = [
      for (var i = 0; i < history.length; i++)
        if (i == idx)
          CallRecord(
            number: prev.number,
            name: prev.name,
            direction: prev.direction,
            start: prev.start,
            seconds: prev.seconds,
            answered: prev.answered,
            note: trimmed,
          )
        else
          history[i],
    ];
    final store = historyStore;
    final snapshot = history;
    if (store != null) {
      _historySaving = _historySaving.then((_) => store.save(snapshot));
      await _historySaving;
    }
    notifyListeners();
  }

  /// Mantiene aperta la scheda wrap-up finché l'utente non la salva o chiude.
  void pinWrapUp() {
    _wrapUpTimer?.cancel();
    _wrapUpTimer = null;
    if (!wrapUpPinned && lastEndedWrapUp != null) {
      wrapUpPinned = true;
      notifyListeners();
    }
  }

  /// Chiude la scheda wrap-up post-chiamata.
  void dismissWrapUp() {
    _wrapUpTimer?.cancel();
    _wrapUpTimer = null;
    wrapUpPinned = false;
    if (lastEndedWrapUp == null) return;
    lastEndedWrapUp = null;
    notifyListeners();
  }

  /// Salva la nota dalla scheda wrap-up e chiude la scheda.
  Future<void> saveWrapUpNote(String note) async {
    final target = lastEndedWrapUp;
    _wrapUpTimer?.cancel();
    _wrapUpTimer = null;
    wrapUpPinned = false;
    lastEndedWrapUp = null;
    if (target != null) {
      await updateHistoryNote(target, note);
    } else {
      notifyListeners();
    }
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Vero se [r] è una chiamata persa cui non è seguita nessuna chiamata
  /// risposta (entrante o uscente) o richiamata verso lo stesso numero.
  static bool isUnreturnedMissed(CallRecord r, List<CallRecord> all) {
    if (!r.missed || r.number.isEmpty) return false;
    return !all.any(
      (other) =>
          other.start.isAfter(r.start) &&
          sameNumber(other.number, r.number) &&
          (other.answered || other.direction == CallDirection.outgoing),
    );
  }

  /// Numero di interlocutori distinti con chiamate perse ancora da richiamare.
  int get unreturnedMissedCount {
    final seen = <String>[];
    for (final r in history) {
      if (!isUnreturnedMissed(r, history)) continue;
      if (!seen.any((n) => sameNumber(n, r.number))) {
        seen.add(r.number);
      }
    }
    return seen.length;
  }

  /// Contesto storico del chiamante per la finestra di chiamata.
  CallerContext callerContext(String number) {
    if (number.trim().isEmpty) {
      return const CallerContext(
        lastCall: null,
        todayCalls: 0,
        lastNote: '',
        activeReminder: null,
      );
    }
    final now = _clock();
    CallRecord? lastCall;
    var todayCalls = 0;
    var lastNote = '';
    for (final r in history) {
      if (!sameNumber(r.number, number)) continue;
      lastCall ??= r;
      if (_sameDay(r.start, now)) todayCalls++;
      if (lastNote.isEmpty && r.note.isNotEmpty) lastNote = r.note;
    }
    RecallReminder? activeReminder;
    for (final rem in reminders) {
      if (sameNumber(rem.number, number)) {
        activeReminder = rem;
        break;
      }
    }
    return CallerContext(
      lastCall: lastCall,
      todayCalls: todayCalls,
      lastNote: lastNote,
      activeReminder: activeReminder,
    );
  }

  // --------------------------------------------------- promemoria e CRM

  List<RecallReminder> _allReminders = [];
  Timer? _reminderTimer;
  String _lastDueKey = '';

  List<RecallReminder> get reminders {
    final list = [
      for (final r in _allReminders)
        if (r.profileId == settings.profileId) r,
    ]..sort((a, b) => a.dueAt.compareTo(b.dueAt));
    return list;
  }

  List<RecallReminder> get dueReminders {
    final now = _clock();
    return [
      for (final r in reminders)
        if (!r.dueAt.isAfter(now)) r,
    ];
  }

  void _startReminderTimer() {
    _reminderTimer?.cancel();
    _reminderTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => checkReminders(),
    );
  }

  void checkReminders() {
    final key = dueReminders.map((r) => '${r.id}@${r.dueAt.toIso8601String()}').join(',');
    if (key != _lastDueKey) {
      _lastDueKey = key;
      notifyListeners();
    }
  }

  Future<void> scheduleReminder({
    required String number,
    String name = '',
    String note = '',
    Duration? delay,
    DateTime? dueAt,
  }) async {
    final n = number.trim();
    if (n.isEmpty) return;
    final now = _clock();
    final targetDue = dueAt ?? now.add(delay ?? const Duration(minutes: 15));
    final resolvedName = name.trim().isNotEmpty ? name.trim() : nameFor(n);
    _allReminders = [
      for (final r in _allReminders)
        if (!(r.profileId == settings.profileId && sameNumber(r.number, n))) r,
      RecallReminder(
        id: _newId(),
        profileId: settings.profileId,
        number: n,
        name: resolvedName,
        note: note.trim(),
        dueAt: targetDue,
        createdAt: now,
      ),
    ];
    await reminderStore?.save(_allReminders);
    _lastDueKey = '';
    notifyListeners();
  }

  Future<void> postponeReminder(String id, Duration delay) async {
    final now = _clock();
    _allReminders = [
      for (final r in _allReminders)
        if (r.id == id) r.postpone(delay, now: now) else r,
    ];
    await reminderStore?.save(_allReminders);
    _lastDueKey = '';
    notifyListeners();
  }

  Future<void> dismissReminder(String id) async {
    _allReminders = [
      for (final r in _allReminders)
        if (r.id != id) r,
    ];
    await reminderStore?.save(_allReminders);
    _lastDueKey = '';
    notifyListeners();
  }

  Future<void> setCrmPreferences({
    required String urlTemplate,
    required bool autoOpen,
  }) async {
    settings = settings.copyWith(
      crmUrlTemplate: urlTemplate.trim(),
      crmAutoOpen: autoOpen,
    );
    await _store.save(settings);
    notifyListeners();
  }

  Uri? screenPopUriFor(String number, {String? name}) => buildScreenPopUri(
    settings.crmUrlTemplate,
    number: number,
    name: (name != null && name.trim().isNotEmpty) ? name : nameFor(number),
  );

  Future<bool> openScreenPop(String number, {String? name}) async {
    final uri = screenPopUriFor(number, name: name);
    if (uri == null) return false;
    return openScreenPopUrl(uri, opener: screenPopOpener);
  }

  /// Auto-DND attivo in questo momento (microfono esterno o fascia oraria).
  bool autoDndActive = false;

  /// Motivo corrente dell'Auto-DND (`mic`, `schedule` oppure ``).
  String autoDndReason = '';

  /// Incrementato ogni volta che Auto-DND passa a attivo per notificare UI/OS.
  int autoDndAlertId = 0;

  /// Messaggio descrittivo dell'ultimo Auto-DND attivato.
  String autoDndAlertMessage = '';

  String _autoDndSavedPresence = '';
  String _autoDndAppliedPresence = '';
  bool _autoDndPbxApplied = false;
  Timer? _autoDndTimer;
  DateTime? _micBusySince;
  bool _autoDndBusy = false;

  /// Stato PBX attualmente bersagliato dall'Auto-DND (es. `do_not_disturb`).
  String get autoDndTargetPresence =>
      _autoDndAppliedPresence.isNotEmpty
          ? _autoDndAppliedPresence
          : settings.autoDndMicPresence;

  /// Elenco app esterne (escluse whitelist e DrinPhone) che usano il microfono ora.
  List<String> activeExternalMicApps({bool includeWhitelisted = false}) =>
      activeExternalMicAppsWindows(
        whitelist: includeWhitelisted ? const [] : settings.autoDndMicWhitelist,
      );

  static String _autoDndPresenceLabel(String status) => switch (status) {
    'do_not_disturb' => tr('Non disturbare'),
    'away' => tr('Assente'),
    'business_trip' => tr('In trasferta'),
    'lunch' => tr('Pausa pranzo'),
    'off_work' => tr('Fuori ufficio'),
    'available' => tr('Disponibile'),
    _ => tr('Non disturbare'),
  };

  Future<void> setAutoDndPreferences({
    bool? onExternalMic,
    bool? scheduleEnabled,
    int? fromMinute,
    int? toMinute,
    String? micPresence,
    String? schedulePresence,
    List<String>? micWhitelist,
    int? micHoldSeconds,
  }) async {
    settings = settings.copyWith(
      autoDndOnExternalMic: onExternalMic,
      autoDndScheduleEnabled: scheduleEnabled,
      autoDndFromMinute: fromMinute,
      autoDndToMinute: toMinute,
      autoDndMicPresence: micPresence,
      autoDndSchedulePresence: schedulePresence,
      autoDndMicWhitelist: micWhitelist,
      autoDndMicHoldSeconds: micHoldSeconds,
    );
    if (onExternalMic == false) _micBusySince = null;
    await _store.save(settings);
    _syncAutoDndTimer();
    await evaluateAutoDnd();
    notifyListeners();
  }

  void _syncAutoDndTimer() {
    _autoDndTimer?.cancel();
    _autoDndTimer = null;
    if (settings.autoDndOnExternalMic || settings.autoDndScheduleEnabled) {
      _autoDndTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => unawaited(evaluateAutoDnd()),
      );
      Future.microtask(evaluateAutoDnd);
    }
  }

  Future<void> evaluateAutoDnd() async {
    if (_autoDndBusy) return;
    _autoDndBusy = true;
    try {
      final scheduleOn =
          settings.autoDndScheduleEnabled &&
          isWithinDndSchedule(
            _clock(),
            settings.autoDndFromMinute,
            settings.autoDndToMinute,
          );
      final rawMicBusy =
          settings.autoDndOnExternalMic &&
          calls.isEmpty &&
          (externalMicBusyProbe?.call() ??
              isExternalMicInUseWindows(
                whitelist: settings.autoDndMicWhitelist,
              ));
      var micOn = false;
      if (rawMicBusy) {
        final now = _clock();
        _micBusySince ??= now;
        final hold = Duration(seconds: settings.autoDndMicHoldSeconds.clamp(0, 60));
        micOn = now.difference(_micBusySince!) >= hold;
      } else {
        _micBusySince = null;
      }
      final wantDnd = scheduleOn || micOn;
      final targetPresence = micOn
          ? (settings.autoDndMicPresence.isNotEmpty
                ? settings.autoDndMicPresence
                : 'do_not_disturb')
          : (settings.autoDndSchedulePresence.isNotEmpty
                ? settings.autoDndSchedulePresence
                : 'do_not_disturb');
      final presenceLabel = _autoDndPresenceLabel(targetPresence);

      if (wantDnd && !autoDndActive) {
        final cur = ownPresence;
        _autoDndSavedPresence = cur;
        _autoDndAppliedPresence = targetPresence;
        _autoDndPbxApplied = false;
        autoDndActive = true;
        autoDndReason = micOn ? 'mic' : 'schedule';
        autoDndAlertId++;
        autoDndAlertMessage = micOn
            ? (targetPresence == 'do_not_disturb'
                  ? tr('Microfono in uso da un’altra app: Non disturbare attivo.')
                  : tr('Microfono in uso da un’altra app: {p} attivo.', {
                      'p': presenceLabel,
                    }))
            : (targetPresence == 'do_not_disturb'
                  ? tr('Fascia oraria attiva: Non disturbare attivo.')
                  : tr('Fascia oraria attiva: {p} attivo.', {
                      'p': presenceLabel,
                    }));
        final d = ownDetail;
        if (d != null) {
          if (cur == targetPresence) {
            _autoDndPbxApplied = true;
          } else {
            try {
              await updateOwnExtension(d.withPresence(targetPresence));
              _autoDndPbxApplied = true;
            } catch (_) {}
          }
        }
        notifyListeners();
      } else if (wantDnd &&
          autoDndActive &&
          (!_autoDndPbxApplied || _autoDndAppliedPresence != targetPresence)) {
        _autoDndAppliedPresence = targetPresence;
        final d = ownDetail;
        if (d != null) {
          final cur = ownPresence;
          if (_autoDndSavedPresence.isEmpty) _autoDndSavedPresence = cur;
          if (cur == targetPresence) {
            _autoDndPbxApplied = true;
          } else {
            try {
              await updateOwnExtension(d.withPresence(targetPresence));
              _autoDndPbxApplied = true;
              notifyListeners();
            } catch (_) {}
          }
        }
      } else if (!wantDnd && autoDndActive) {
        autoDndActive = false;
        autoDndReason = '';
        autoDndAlertMessage = '';
        final wasApplied = _autoDndPbxApplied;
        final appliedPresence = _autoDndAppliedPresence;
        _autoDndPbxApplied = false;
        _autoDndAppliedPresence = '';
        final restore = _autoDndSavedPresence;
        _autoDndSavedPresence = '';
        final d = ownDetail;
        if (wasApplied &&
            d != null &&
            ownPresence == appliedPresence &&
            restore.isNotEmpty &&
            restore != appliedPresence) {
          try {
            await updateOwnExtension(d.withPresence(restore));
          } catch (_) {}
        }
        notifyListeners();
      }
    } finally {
      _autoDndBusy = false;
    }
  }

  /// Interni preferiti (risolti dall'elenco completo, nell'ordine trovato).
  List<Extension> get favoriteExtensions => [
    for (final e in allExtensions)
      if (isFavorite(e)) e,
  ];

  /// Nome per un numero: interni (anche di altri PBX), contatti personali,
  /// poi rubrica aziendale.
  String nameFor(String number) {
    if (number.isEmpty) return '';
    for (final e in allExtensions) {
      if (e.number == number && e.name != e.number) return e.name;
    }
    for (final x in personal) {
      if (x.numbers.any((n) => sameNumber(n.$2, number))) return x.name;
    }
    for (final c in connections) {
      for (final x in c.contacts) {
        if (x.numbers.any((n) => sameNumber(n.$2, number))) return x.name;
      }
    }
    return '';
  }

  // ---------------------------------------------------------------- account

  /// Imposta la registrazione SIP dell'account (una sola) e riregistra.
  Future<void> saveAccount(SipAccount account) => _applyAccounts([account]);

  /// Dispositivi audio del sistema (rilettura a ogni apertura di Preferenze > Audio).
  List<SoundDevice> soundDevices() =>
      engineError == null ? _engine.soundDevices() : const [];

  /// Dispositivi in uso nel motore: (microfono, altoparlante, suoneria).
  (String, String, String) get audioDevices =>
      engineError == null ? _engine.audioDevices() : ('', '', '');

  Future<void> setAudio({
    String? capture,
    String? playback,
    String? ringer,
  }) async {
    final (c, p, r) = settings.audio;
    settings = settings.copyWith(
      audio: (capture ?? c, playback ?? p, ringer ?? r),
    );
    await _store.save(settings);
    await _engine.setAudioDevices(
      capture: capture,
      playback: playback,
      ringer: ringer,
    );
    notifyListeners();
  }

  /// Suonerie incluse nell'installazione (`(path, label)`).
  List<(String, String)> builtInRingtones() =>
      engineError == null ? _engine.builtInRingtones() : const [];

  /// Imposta il file suoneria `.wav` ('' = predefinita).
  Future<void> setRingtone(String path) async {
    settings = settings.copyWith(ringtone: path);
    await _store.save(settings);
    if (engineError == null) await _engine.setRingtone(path);
    notifyListeners();
  }

  /// Riproduce in anteprima la suoneria configurata.
  Future<void> previewRingtone() async {
    if (engineError != null) return;
    final target = settings.ringtone.isNotEmpty
        ? settings.ringtone
        : (_engine.builtInRingtones().firstOrNull?.$1 ?? '');
    if (target.isEmpty) return;
    await _engine.playLocalSound(target);
  }

  /// Interrompe l'anteprima della suoneria.
  Future<void> stopRingtonePreview() async {
    if (engineError != null) return;
    await _engine.stopRinging();
  }

  /// Regola guadagno microfono / ascolto (in dB, da -10 a +15).
  Future<void> setAudioGains({double? micDb, double? playbackDb}) async {
    final nextMic = (micDb ?? settings.micGainDb).clamp(-10.0, 15.0);
    final nextPlay = (playbackDb ?? settings.playbackGainDb).clamp(-10.0, 15.0);
    settings = settings.copyWith(micGainDb: nextMic, playbackGainDb: nextPlay);
    await _store.save(settings);
    if (engineError == null) {
      await _engine.setAudioGains(micDb: nextMic, playbackDb: nextPlay);
    }
    notifyListeners();
  }

  /// Attiva/disattiva il tono discreto in cuffia su seconda chiamata entrante.
  Future<void> setCallWaitingTone(bool on) async {
    settings = settings.copyWith(callWaitingTone: on);
    await _store.save(settings);
    notifyListeners();
  }

  /// Incrementato solo quando cambia l'elenco dei dispositivi audio di sistema.
  int audioDeviceRevision = 0;
  bool _syncingAudio = false;

  /// Rilegge i dispositivi audio dopo una variazione hardware (USB/Bluetooth)
  /// e ripristina quelli salvati nelle impostazioni se sono tornati disponibili.
  Future<void> syncAudioDevicesAfterChange() async {
    if (engineError != null || _syncingAudio) return;
    _syncingAudio = true;
    try {
      final devs = _engine.soundDevices(reload: false);
      audioDeviceRevision++;
      final (wantCap, wantPlay, wantRing) = settings.audio;
      final (curCap, curPlay, curRing) = _engine.audioDevices();
      final restoreCap =
          wantCap.isNotEmpty &&
              wantCap != curCap &&
              devs.any((d) => d.capture && d.id == wantCap)
          ? wantCap
          : null;
      final restorePlay =
          wantPlay.isNotEmpty &&
              wantPlay != curPlay &&
              devs.any((d) => d.playback && d.id == wantPlay)
          ? wantPlay
          : null;
      final restoreRing =
          wantRing.isNotEmpty &&
              wantRing != curRing &&
              devs.any((d) => d.playback && d.id == wantRing)
          ? wantRing
          : null;
      if (restoreCap != null || restorePlay != null || restoreRing != null) {
        await _engine.setAudioDevices(
          capture: restoreCap,
          playback: restorePlay,
          ringer: restoreRing,
        );
      }
      notifyListeners();
    } finally {
      _syncingAudio = false;
    }
  }

  /// Codec audio esposti dal motore, in ordine di priorità.
  List<AudioCodecInfo> audioCodecs() =>
      engineError == null ? _engine.audioCodecs() : const [];

  /// Salva e applica abilitazione/priorità dei codec audio (vuoto = default).
  Future<void> setAudioCodecs(List<AudioCodecPref> codecs) async {
    settings = settings.copyWith(audioCodecs: codecs);
    await _store.save(settings);
    if (engineError == null && codecs.isNotEmpty) {
      await _engine.setAudioCodecs(codecs);
    }
    notifyListeners();
  }

  Future<void> setDebugLog(bool on) async {
    settings = settings.copyWith(debugLog: on);
    await _store.save(settings);
    notifyListeners();
  }

  /// Nuovo id per un account aggiunto (il primo resta `main`).
  String newAccountId() => settings.allAccounts.isEmpty ? 'main' : _newId();

  Future<void> _applyAccounts(List<SipAccount> list) async {
    settings = settings.copyWith(accounts: list);
    await _store.save(settings);
    registrations.removeWhere((id, _) => !list.any((a) => a.id == id));
    blf.clear();
    _assignVoicemail();
    if (engineError == null) await _engine.setAccounts(list);
    notifyListeners();
  }

  Future<void> addExtension(Extension e) =>
      _saveExtensions([...settings.extensions, e]);

  Future<void> removeExtension(Extension e) =>
      _saveExtensions(settings.extensions.where((x) => x != e).toList());

  Future<void> _saveExtensions(List<Extension> list) async {
    settings = settings.copyWith(extensions: list);
    await _store.save(settings);
    await _syncDialogs();
    notifyListeners();
  }

  String? _blfKeyForTarget(String target) {
    final t = target.trim();
    if (t.isEmpty) return null;
    if (t.contains('@')) return t;
    final acc = settings.account;
    return acc == null ? null : '$t@${acc.host}';
  }

  bool _isKnownTrunkName(String target) {
    final t = target.trim().toLowerCase();
    if (t.isEmpty) return false;
    return knownTrunkNames.any((x) => x.toLowerCase() == t);
  }

  /// Vero se [target] si comporta come interno chiamabile/trasferibile (non
  /// codice `*8XX`/`*9XX` né nome logico di trunk).
  bool _isExtensionBlfTarget(String target) {
    final t = target.trim();
    if (t.isEmpty || t.startsWith('*') || t.contains('@')) return false;
    if (allExtensions.any((e) => e.number == t)) return true;
    if (_isKnownTrunkName(t)) return false;
    return RegExp(r'^[0-9+]+$').hasMatch(t);
  }

  /// Interni e risorse in BLF: prima i tasti funzione BLF configurati
  /// dall'utente (interni, `*8XX`/`*9XX`, trunk/linee), poi la griglia interni.
  Set<String> get _watched {
    final out = <String>{};
    final mainAcc = settings.account;
    if (_isRegistered(mainAcc)) {
      for (final k in settings.functionKeys) {
        if (out.length >= maxBlf) break;
        if (k.kind != FunctionKeyKind.blf) continue;
        final t = k.target.trim();
        if (t.isEmpty || t == mainAcc!.username) continue;
        final key = _blfKeyForTarget(t);
        if (key != null) out.add(key);
      }
    }
    for (final e in allExtensions.where((e) => _isRegistered(accountFor(e)))) {
      if (out.length >= maxBlf) break;
      final key = _blfKey(e);
      if (key != null) out.add(key);
    }
    return out;
  }

  /// Chiamate live su un trunk Yeastar riconosciute dal nome logico (`m.trunk`).
  List<LiveCall> trunkLiveCalls(String trunkName) {
    final t = trunkName.trim().toLowerCase();
    if (t.isEmpty) return const [];
    return [
      for (final c in connections)
        for (final call in c.liveCalls.values)
          if (call.members.any((m) => m.trunk.trim().toLowerCase() == t)) call,
    ];
  }

  /// Nomi logici dei trunk osservati nelle chiamate live dei PBX collegati.
  List<String> get knownTrunkNames {
    final names = <String>{};
    for (final c in connections) {
      for (final call in c.liveCalls.values) {
        for (final m in call.members) {
          final t = m.trunk.trim();
          if (t.isNotEmpty) names.add(t);
        }
      }
    }
    return names.toList()..sort();
  }

  /// Stato BLF di un interno, codice `*8XX`/`*9XX` o nome logico trunk.
  BlfStatus? blfOfNumber(String number) {
    final n = number.trim();
    if (n.isEmpty) return null;
    final ext = allExtensions.where((e) => e.number == n).firstOrNull;
    if (ext != null) return blfOf(ext);
    final key = _blfKeyForTarget(n);
    final sip = key == null ? null : blf[key]?.status;
    if (sip != null && sip != BlfStatus.unknown) return sip;
    final api = primaryConnection?.callStatus[n];
    if (api != null) return api;
    final live = trunkLiveCalls(n);
    if (live.isNotEmpty) {
      if (live.any((c) => c.talking || c.onHold)) return BlfStatus.busy;
      if (live.any((c) => c.ringing)) return BlfStatus.ringing;
      return BlfStatus.busy;
    }
    return sip;
  }

  /// Eventuale motivo dell'ultima subscription BLF terminata/rifiutata.
  String blfReasonOfNumber(String number) {
    final key = _blfKeyForTarget(number);
    return key == null ? '' : (blf[key]?.reason ?? '');
  }

  /// Chiamata live corrente su [number] (eventi 30011).
  ExtensionLive? liveOfNumber(String number) =>
      primaryConnection?.extensionCalls[number.trim()];

  /// Vero se lo slot di parcheggio [slot] ha una chiamata in attesa.
  bool isParkSlotBusy(String slot) {
    final s = slot.trim();
    if (s.isEmpty) return false;
    return primaryConnection?.parkedCalls.any((c) => c.slot == s) ?? false;
  }

  Future<void> saveFunctionKey(FunctionKey key) async {
    final nextId = key.id.trim().isEmpty ? _newId() : key.id;
    final clean = FunctionKey(
      id: nextId,
      kind: key.kind,
      label: key.label.trim(),
      target: key.target.trim(),
      dialCode: key.dialCode.trim(),
    );
    final list = [...settings.functionKeys];
    final i = list.indexWhere((x) => x.id == nextId);
    i >= 0 ? list[i] = clean : list.add(clean);
    settings = settings.copyWith(functionKeys: list);
    await _store.save(settings);
    await _syncDialogs();
    notifyListeners();
  }

  Future<void> deleteFunctionKey(String id) async {
    settings = settings.copyWith(
      functionKeys: [
        for (final k in settings.functionKeys)
          if (k.id != id) k,
      ],
    );
    await _store.save(settings);
    await _syncDialogs();
    notifyListeners();
  }

  Future<void> moveFunctionKey(String id, int delta) async {
    final list = [...settings.functionKeys];
    final i = list.indexWhere((x) => x.id == id);
    final target = i + delta;
    if (i < 0 || target < 0 || target >= list.length) return;
    final item = list.removeAt(i);
    list.insert(target, item);
    settings = settings.copyWith(functionKeys: list);
    await _store.save(settings);
    notifyListeners();
  }

  /// Crea tasti BLF per i preferiti che non ne hanno ancora uno.
  Future<int> importFavoritesAsFunctionKeys() async {
    final existing = {
      for (final k in settings.functionKeys)
        if (k.kind == FunctionKeyKind.blf) k.target.trim(),
    };
    final added = <FunctionKey>[
      for (final ext in favorites)
        if (!existing.contains(ext.number))
          FunctionKey(
            id: _newId(),
            kind: FunctionKeyKind.blf,
            label: ext.name,
            target: ext.number,
          ),
    ];
    if (added.isEmpty) return 0;
    settings = settings.copyWith(
      functionKeys: [...settings.functionKeys, ...added],
    );
    await _store.save(settings);
    await _syncDialogs();
    notifyListeners();
    return added.length;
  }

  /// Apre automaticamente il tastierino DTMF nella finestra chiamata quando
  /// questa chiamata nasce dall'impegno di una linea o codice funzione sul PBX.
  bool openKeypadOnCall = false;

  /// Impegna una linea / trunk sul PBX: usa l'eventuale `dialCode` accessorio
  /// (con o senza [number]), oppure impegna direttamente [FunctionKey.target]
  /// se non è stato configurato alcun prefisso.
  Future<void> seizeTrunk(FunctionKey key, {String number = ''}) async {
    if (!canDial) return;
    final prefix = key.dialCode.trim();
    final n = number.trim();
    final target = key.target.trim();
    final toDial = prefix.isNotEmpty
        ? '$prefix$n'
        : (n.isNotEmpty ? n : target);
    if (toDial.isEmpty) return;
    openKeypadOnCall = n.isEmpty;
    await dial(toDial);
  }

  /// Vero se il tasto BLF punta a una linea/trunk (nome logico, SLA o con
  /// prefisso accessorio) anziché a un interno numerico o codice `*8XX`.
  bool isTrunkLikeKey(FunctionKey key) {
    if (key.kind != FunctionKeyKind.blf) return false;
    final t = key.target.trim();
    if (t.isEmpty || t.startsWith('*')) return false;
    return key.dialCode.trim().isNotEmpty || !_isExtensionBlfTarget(t);
  }

  /// Esegue l'azione di un tasto funzione / BLF.
  Future<void> triggerFunctionKey(
    FunctionKey key, {
    bool consultFirst = false,
    String trunkDialNumber = '',
  }) async {
    final target = key.target.trim();
    switch (key.kind) {
      case FunctionKeyKind.blf:
        if (target.isEmpty) return;
        // Codici funzione BLF Yeastar (*8XX, *9XX…): invia sempre il codice.
        if (target.startsWith('*')) {
          if (canDial) {
            openKeypadOnCall = true;
            await dial(target);
          }
          return;
        }
        // Linea / trunk: al clic impegna il prefisso accessorio se presente,
        // altrimenti impegna direttamente il valore BLF sul PBX.
        if (!_isExtensionBlfTarget(target)) {
          await seizeTrunk(key, number: trunkDialNumber);
          return;
        }
        final ext = allExtensions.where((e) => e.number == target).firstOrNull;
        final extOrSynthetic =
            ext ?? Extension(key.label.isNotEmpty ? key.label : target, target);
        if (canPickupExtension(extOrSynthetic, live: liveOfNumber(target))) {
          await pickupExtension(extOrSynthetic);
          return;
        }
        if (call?.phase == CallPhase.active) {
          await (consultFirst ? consult(target) : transfer(target));
        } else if (canDial) {
          if (key.dialCode.trim().isNotEmpty) {
            await seizeTrunk(key, number: trunkDialNumber);
          } else {
            // Se non corrisponde a un interno noto (es. nome trunk numerico come
            // 051444754), apre il tastierino DTMF per inserire le cifre al prompt.
            openKeypadOnCall = ext == null && target.length > 5;
            await dial(target, via: ext != null && ext.source.isNotEmpty ? ext : null);
          }
        }
      case FunctionKeyKind.speedDial:
        if (target.isEmpty) return;
        if (call?.phase == CallPhase.active) {
          await (consultFirst ? consult(target) : transfer(target));
        } else if (canDial) {
          await dial(target);
        }
      case FunctionKeyKind.dtmf:
        if (target.isEmpty) return;
        if (call != null &&
            (call!.phase == CallPhase.active ||
                call!.phase == CallPhase.paused)) {
          for (final ch in target.split('')) {
            await sendDtmf(ch);
          }
        } else {
          notice = tr('Disponibile durante una chiamata attiva');
          notifyListeners();
        }
      case FunctionKeyKind.park:
        final code = target.isNotEmpty
            ? target
            : (primaryConnection?.parkCode ?? '');
        if (code.isEmpty) return;
        if (call?.phase == CallPhase.active) {
          await transfer(code);
        } else if (canDial) {
          await dial(code);
        }
      case FunctionKeyKind.pickup:
        final pickupCode = primaryConnection?.extPickupCode ?? '';
        final groupCode = primaryConnection?.groupPickupCode ?? '';
        if (target.isEmpty) {
          if (groupCode.isNotEmpty && canDial) await dial(groupCode);
          return;
        }
        final dialTarget = !target.startsWith('*') && pickupCode.isNotEmpty
            ? '$pickupCode$target'
            : target;
        if (canDial) await dial(dialTarget);
      case FunctionKeyKind.dnd:
        final d = ownDetail;
        if (d == null) {
          notice = tr('Funzione disponibile con integrazione PBX attiva');
          notifyListeners();
          return;
        }
        final next = ownPresence == 'do_not_disturb'
            ? 'available'
            : 'do_not_disturb';
        try {
          await updateOwnExtension(d.withPresence(next));
        } catch (e) {
          notice = tr('Salvataggio non riuscito');
          notifyListeners();
        }
      case FunctionKeyKind.queuePause:
        final conn = primaryConnection;
        if (conn == null || conn.ownAgentQueues.isEmpty) {
          notice = tr('Nessuna coda agente associata');
          notifyListeners();
          return;
        }
        final allPaused = conn.ownAgentQueues.every(
          (q) => conn.pausedQueueIds.contains(q.id),
        );
        try {
          await conn.setOwnQueuePause(pause: !allPaused);
          notifyListeners();
        } catch (_) {
          notice = tr('Operazione non riuscita');
          notifyListeners();
        }
    }
  }

  Future<void> _syncDialogs() async {
    final watched = _watched;
    blf.removeWhere((n, _) => !watched.contains(n));
    if (engineError == null) await _engine.watchDialogs(watched);
  }

  // ---------------------------------------------------------------- chiamate

  bool get _registered =>
      engineError == null && settings.accounts.any(_isRegistered);

  /// Nuova chiamata dal campo o dalle schede: solo senza altre chiamate.
  bool get canDial => _registered && calls.isEmpty;

  /// Chiama [number]; con [via] (un interno) usa l'account del suo PBX.
  Future<void> dial(String number, {Extension? via, bool video = false}) async {
    final n = number.trim();
    if (n.isEmpty || !canDial) return;
    final cleared = <String>[
      for (final e in _busyWatches.entries)
        if (e.value.ready && e.value.extension.number == n) e.key,
    ];
    for (final k in cleared) {
      _busyWatches.remove(k);
    }
    if (cleared.isNotEmpty) notifyListeners();
    final a = via == null ? settings.account : accountFor(via);
    await _engine.dial(
      n,
      accountId: a == null || a == settings.account ? null : a.id,
      video: video && videoEnabled,
    );
  }

  /// Risponde alla chiamata in arrivo; un'eventuale conversazione va in attesa.
  Future<void> answer([int? id, bool video = false]) async {
    final target =
        id ??
        calls.values
            .where((c) => c.phase == CallPhase.incoming)
            .firstOrNull
            ?.id;
    if (target == null) return;
    await _holdOthers(target);
    await _engine.answer(target, video: video && videoEnabled);
  }

  Future<void> hangup([int? id]) async {
    final target = id ?? call?.id;
    if (target != null) await _engine.hangup(target);
  }

  Future<void> sendDtmf(String d) async {
    final id = call?.id;
    if (id != null) await _engine.sendDtmf(id, d);
  }

  Future<void> _holdOthers(int keep) async {
    for (final c in calls.values.toList()) {
      if (c.id != keep && c.phase == CallPhase.active) await _engine.hold(c.id);
    }
  }

  /// Chiamata in primo piano messa in attesa da noi o dall'altro capo.
  bool get onHold => call?.phase == CallPhase.paused;

  Future<void> toggleHold() async {
    final c = call;
    if (c == null) return;
    await (c.phase == CallPhase.paused ? resumeCall(c.id) : _engine.hold(c.id));
  }

  /// Riprende [id] mettendo in attesa la conversazione attiva (scambio).
  Future<void> resumeCall(int id) async {
    await _holdOthers(id);
    await _engine.resume(id);
  }

  /// Trasferimento cieco della chiamata in primo piano.
  Future<void> transfer(String number) async {
    final id = call?.id;
    if (id != null) await _engine.transfer(id, number.trim());
  }

  /// Trasferimento assistito, passo 1: la chiamata va in attesa e si chiama
  /// [number] per consultarsi.
  Future<void> consult(String number) async {
    final from = call;
    final n = number.trim();
    if (from == null || n.isEmpty || from.phase != CallPhase.active) return;
    await _engine.hold(from.id);
    final to = await _engine.dial(n);
    if (to == null) return;
    _consultFrom = from.id;
    _consultTo = to;
    notifyListeners();
  }

  /// Consultazione in corso con l'interlocutore che risponde: si può completare.
  bool get canCompleteTransfer =>
      calls.containsKey(_consultFrom) &&
      calls[_consultTo]?.phase == CallPhase.active;

  /// Trasferimento assistito, passo 2: collega le due chiamate e si esce.
  Future<void> completeTransfer() async {
    final from = _consultFrom, to = _consultTo;
    if (from == null || to == null || !canCompleteTransfer) return;
    await _engine.transferAttended(from, to);
  }

  Future<void> toggleMute() async {
    muted = !muted;
    await _engine.setMicMuted(muted);
    notifyListeners();
  }

  Future<void> toggleSpeaker() async {
    if (!speakerAvailable) return;
    final next = !speakerOn;
    if (await _engine.setSpeaker(next)) {
      speakerOn = next;
      notifyListeners();
    }
  }

  void clearNotice() {
    notice = null;
    notifyListeners();
  }

  void _onRegistration(RegistrationEvent e) {
    debugPrint(
      '[drinphone] registrazione ${e.accountId} ${e.status.name} ${e.message}',
    );
    final wasOk = registrations[e.accountId]?.status == RegistrationStatus.ok;
    registrations[e.accountId] = e;
    if (e.status == RegistrationStatus.ok) {
      _syncDialogs();
      // Rete tornata dopo una caduta: riallinea anche i dati dal PBX.
      if (!wasOk) resync(force: false);
    } else {
      // Stato linea non più affidabile per gli interni di quell'account.
      final host = settings.accounts
          .where((a) => a.id == e.accountId)
          .firstOrNull
          ?.host;
      blf.removeWhere((k, _) => host != null && k.endsWith('@$host'));
      _blfUpdatedAt.removeWhere((k, _) => host != null && k.endsWith('@$host'));
      _sipPeers = _sipPeers
          .where((p) => p.accountId != e.accountId)
          .toList();
    }
    _syncPeerDiscovery();
    notifyListeners();
  }

  void _syncPeerDiscovery() {
    final pd = peerDiscovery;
    if (pd == null) return;
    pd.updateAccounts([
      for (final a in settings.accounts)
        if (registrations[a.id]?.status == RegistrationStatus.ok)
          RegisteredPeerAccount(
            accountId: a.id,
            accountHash: accountPeerHash(a.username, a.host),
          ),
    ]);
  }

  void _onDialog(BlfEvent e) {
    debugPrint('[drinphone] blf ${e.number} ${e.status.name} ${e.reason}');
    blf[e.number] = e;
    _blfUpdatedAt[e.number] = _clock();
    if (_checkBusyWatches()) {
      notifyListeners();
    } else {
      _notifySoon();
    }
  }

  // ─── PERCHÉ NON BASTA aspettare il BYE del PBX ───
  // Dai log del 10/11/2026: l'altro capo chiude, l'audio in arrivo va a zero
  // ma il PBX non manda il BYE e la chiamata resta aperta qui. Senza audio in
  // arrivo per [noAudioTimeout] (chiamata attiva, non in attesa) la si chiude
  // e lo si dice; il resto (timer di sessione, BYE) resta al PBX.
  /// 20 s nell'app; più corto solo nei test.
  @visibleForTesting
  Duration noAudioTimeout = const Duration(seconds: 20);
  Timer? _watchdog;
  final _silentFor = <int, int>{};

  void _watchAudio() {
    if (_watchdog != null) return;
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) async {
      final active = calls.values
          .where((c) => c.phase == CallPhase.active)
          .toList();
      if (calls.isEmpty) {
        _watchdog?.cancel();
        _watchdog = null;
        _silentFor.clear();
        return;
      }
      _silentFor.removeWhere((id, _) => !active.any((c) => c.id == id));
      _audioMetrics.removeWhere((id, _) => !calls.containsKey(id));
      _audioHistory.removeWhere((id, _) => !calls.containsKey(id));
      for (final c in active) {
        double? kbps;
        try {
          final m = await _engine.callAudioMetrics(c.id);
          if (m != null) {
            _audioMetrics[c.id] = m;
            final hist = _audioHistory.putIfAbsent(c.id, () => []);
            hist.add(m);
            if (hist.length > 20) hist.removeAt(0);
            kbps = m.downloadKbps ?? await _engine.inboundAudioKbps(c.id);
            notifyListeners();
          } else {
            kbps = await _engine.inboundAudioKbps(c.id);
          }
        } on Object {
          kbps = null; // statistiche non leggibili: mai chiudere per questo
        }
        if (kbps == null || kbps >= 0.5) {
          _silentFor.remove(c.id);
          continue;
        }
        final n = (_silentFor[c.id] ?? 0) + 1;
        _silentFor[c.id] = n;
        if (n >= noAudioTimeout.inSeconds) {
          _silentFor.remove(c.id);
          debugPrint('[drinphone] chiamata ${c.id} chiusa: nessun audio');
          await _engine.hangup(c.id);
          notice = tr(
            'Chiamata chiusa: nessun audio dall’altro capo da {s} secondi',
            {'s': noAudioTimeout.inSeconds},
          );
          notifyListeners();
        }
      }
    });
  }

  final Map<int, Timer> _autoAnswerTimers = {};

  void _cancelAutoAnswer([int? id]) {
    if (id != null) {
      _autoAnswerTimers.remove(id)?.cancel();
    } else {
      for (final t in _autoAnswerTimers.values) {
        t.cancel();
      }
      _autoAnswerTimers.clear();
    }
  }

  void _onCall(CallEvent e) {
    debugPrint(
      '[drinphone] chiamata ${e.id} ${e.direction.name} ${e.phase.name} ${e.message}',
    );
    final isNew = !calls.containsKey(e.id);
    if (isNew && e.phase == CallPhase.incoming) {
      onIncomingCall?.call();
      if (settings.callWaitingTone &&
          calls.values.any(
            (c) =>
                c.phase == CallPhase.active ||
                c.phase == CallPhase.paused ||
                c.phase == CallPhase.outgoing,
          )) {
        final tone = _engine.callWaitingTonePath();
        if (tone != null) unawaited(_engine.playLocalSound(tone));
      }
      // Su smartphone l'apertura automatica del browser coprirebbe la schermata di risposta:
      // resta disponibile il pulsante manuale "Apri CRM" nella finestra di chiamata.
      if (!Platform.isAndroid &&
          settings.crmAutoOpen &&
          e.remoteNumber.isNotEmpty) {
        unawaited(openScreenPop(e.remoteNumber, name: e.remoteName));
      }
    }
    if (isNew && e.phase != CallPhase.ended && e.phase != CallPhase.error) {
      _wrapUpTimer?.cancel();
      _wrapUpTimer = null;
      wrapUpPinned = false;
      lastEndedWrapUp = null;
    }
    if (e.phase != CallPhase.incoming) _cancelAutoAnswer(e.id);
    final m =
        _meta[e.id] ??
        (start: DateTime.now(), connected: null, answered: false);
    if (e.phase == CallPhase.ended || e.phase == CallPhase.error) {
      _cancelAutoAnswer(e.id);
      _record(e, calls[e.id], m);
      if (e.phase == CallPhase.error) {
        notice = tr('Chiamata non riuscita: {m}', {'m': e.message});
      }
      calls.remove(e.id);
      _meta.remove(e.id);
      _recording.remove(e.id);
      _audioMetrics.remove(e.id);
      _audioHistory.remove(e.id);
      if (e.id == _consultFrom || e.id == _consultTo) {
        _consultFrom = null;
        _consultTo = null;
      }
      if (calls.isEmpty) {
        openKeypadOnCall = false;
        if (muted) {
          muted = false;
          _engine.setMicMuted(false);
        }
        if (speakerOn) {
          speakerOn = false;
          if (speakerAvailable) unawaited(_engine.setSpeaker(false));
        }
      }
    } else {
      final active = e.phase == CallPhase.active;
      if (active) _watchAudio();
      _meta[e.id] = (
        start: m.start,
        connected: m.connected ?? (active ? DateTime.now() : null),
        answered: m.answered || active,
      );
      // Il nome remoto arriva solo nei primi eventi: non perderlo dopo.
      final prev = calls[e.id];
      calls[e.id] = e.remoteName.isEmpty && prev != null
          ? CallEvent(
              id: e.id,
              phase: e.phase,
              direction: e.direction,
              remoteNumber: e.remoteNumber.isNotEmpty
                  ? e.remoteNumber
                  : prev.remoteNumber,
              remoteName: prev.remoteName,
              message: e.message,
              video: e.video,
              remoteVideo: e.remoteVideo,
              earlyMedia: e.earlyMedia,
              accountId: e.accountId,
              inConference: e.inConference,
            )
          : e;
    }
    notifyListeners();
    if (isNew &&
        e.phase == CallPhase.incoming &&
        autoDndActive &&
        !_autoDndPbxApplied &&
        autoDndTargetPresence == 'do_not_disturb') {
      unawaited(_engine.hangup(e.id));
      return;
    }
    if (isNew &&
        e.phase == CallPhase.incoming &&
        !autoDndActive &&
        e.remoteVideo &&
        videoEnabled &&
        settings.video.autoPreviewIncoming) {
      final hasBusyCall = calls.values.any(
        (c) =>
            c.id != e.id &&
            (c.phase == CallPhase.active || c.phase == CallPhase.outgoing),
      );
      if (!hasBusyCall) {
        unawaited(_engine.acceptEarlyMedia(e.id, video: true));
      }
    }
    if (isNew &&
        e.phase == CallPhase.incoming &&
        settings.callOptions.autoAnswer &&
        !autoDndActive) {
      final hasBusyCall = calls.values.any(
        (c) =>
            c.id != e.id &&
            (c.phase == CallPhase.active || c.phase == CallPhase.outgoing),
      );
      if (!hasBusyCall) {
        _cancelAutoAnswer(e.id);
        final delay = Duration(
          seconds: settings.callOptions.autoAnswerDelaySeconds.clamp(0, 30),
        );
        _autoAnswerTimers[e.id] = Timer(delay, () {
          _autoAnswerTimers.remove(e.id);
          final live = calls[e.id];
          final busyNow = calls.values.any(
            (c) =>
                c.id != e.id &&
                (c.phase == CallPhase.active || c.phase == CallPhase.outgoing),
          );
          if (live != null && live.phase == CallPhase.incoming && !busyNow) {
            unawaited(answer(e.id));
          }
        });
      }
    }
  }

  void _record(
    CallEvent e,
    CallEvent? last,
    ({DateTime start, DateTime? connected, bool answered}) m,
  ) {
    final number = e.remoteNumber.isNotEmpty
        ? e.remoteNumber
        : (last?.remoteNumber ?? '');
    final sipName = e.remoteName.isNotEmpty
        ? e.remoteName
        : (last?.remoteName ?? '');
    final connected = m.connected;
    final rec = CallRecord(
      number: number,
      name: sipName.isNotEmpty ? sipName : nameFor(number),
      direction: e.direction,
      start: m.start,
      seconds: connected == null
          ? 0
          : DateTime.now().difference(connected).inSeconds,
      answered: m.answered,
      note: _notes.remove(e.id) ?? '',
    );
    history = [rec, ...history].take(CallHistoryStore.maxRecords).toList();
    // Mostra la mini-scheda Wrap-up solo quando non ci sono altre chiamate in
    // corso e il numero remoto è noto.
    final othersLive = calls.keys.any((id) => id != e.id);
    if (!othersLive && number.isNotEmpty) {
      _wrapUpTimer?.cancel();
      wrapUpPinned = false;
      lastEndedWrapUp = rec;
      _wrapUpTimer = Timer(const Duration(seconds: 8), dismissWrapUp);
    }
    final store = historyStore;
    final snapshot = history;
    if (store != null) {
      _historySaving = _historySaving.then((_) => store.save(snapshot));
    }
  }

  Future<void> clearHistory() async {
    history = [];
    final store = historyStore;
    if (store != null) {
      _historySaving = _historySaving.then((_) => store.clear());
      await _historySaving;
    }
    notifyListeners();
  }

  /// Chiusura ordinata (uscita dall'app): revoca i token API e ferma il motore,
  /// che invia l'un-REGISTER e scarica il log.
  Future<void> shutdown() async {
    _cancelAutoAnswer();
    _reminderTimer?.cancel();
    _autoDndTimer?.cancel();
    _wrapUpTimer?.cancel();
    if (settings.globalHotkeys) {
      await GlobalHotkeys.instance.apply(false);
    }
    await echoTester.stop();
    await mediaPlayer.stop();
    await peerDiscovery?.dispose();
    for (final c in connections) {
      await c.stop();
    }
    await _engine.stop();
  }

  @override
  void dispose() {
    _cancelAutoAnswer();
    _reminderTimer?.cancel();
    _autoDndTimer?.cancel();
    _wrapUpTimer?.cancel();
    _notifyTimer?.cancel();
    _zoomSave?.cancel();
    _watchdog?.cancel();
    echoTester.dispose();
    mediaPlayer.dispose();
    if (peerDiscovery != null) unawaited(peerDiscovery!.dispose());
    for (final c in connections) {
      c.stop();
    }
    for (final s in _subs) {
      s.cancel();
    }
    _engine.stop();
    super.dispose();
  }
}

/// Una riga del popup di ricerca: un interno o un numero della rubrica.
class SearchHit {
  const SearchHit(this.name, this.number, {this.extension, this.label = ''});
  final String name;
  final String number;

  /// Interno della griglia (per stato e chiamabilità); null = contatto rubrica.
  final Extension? extension;

  /// Etichetta del numero in rubrica (Ufficio, Cellulare…).
  final String label;
}

/// Riepilogo storico immediato per chi sta chiamando o è in chiamata.
class CallerContext {
  const CallerContext({
    required this.lastCall,
    required this.todayCalls,
    required this.lastNote,
    required this.activeReminder,
  });

  final CallRecord? lastCall;
  final int todayCalls;
  final String lastNote;
  final RecallReminder? activeReminder;

  bool get hasInfo =>
      lastCall != null ||
      todayCalls > 0 ||
      lastNote.isNotEmpty ||
      activeReminder != null;
}

/// Monitoraggio di sessione su un interno occupato: avvisa appena torna libero.
class BusyCallbackWatch {
  const BusyCallbackWatch({
    required this.key,
    required this.extension,
    required this.createdAt,
    this.ready = false,
    this.readyAt,
  });

  final String key;
  final Extension extension;
  final DateTime createdAt;
  final bool ready;
  final DateTime? readyAt;

  BusyCallbackWatch markReady(DateTime at) => BusyCallbackWatch(
    key: key,
    extension: extension,
    createdAt: createdAt,
    ready: true,
    readyAt: at,
  );
}
