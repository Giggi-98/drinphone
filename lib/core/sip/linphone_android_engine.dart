import 'dart:async';

import 'package:flutter/services.dart';

import 'dialog_info.dart';
import 'peer_presence.dart';
import 'sip_engine.dart';

/// Adattatore [SipEngine] per Android basato su `linphone-sdk-android` (AAR)
/// tramite Platform Channels (`drinphone/sip` e `drinphone/sip_events`).
class LinphoneAndroidEngine implements SipEngine {
  LinphoneAndroidEngine({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _method = methodChannel ?? const MethodChannel(defaultMethodChannel),
       _events = eventChannel ?? const EventChannel(defaultEventChannel);

  static const defaultMethodChannel = 'drinphone/sip';
  static const defaultEventChannel = 'drinphone/sip_events';

  final MethodChannel _method;
  final EventChannel _events;

  final _registrations = StreamController<RegistrationEvent>.broadcast();
  final _voicemail = StreamController<VoicemailEvent>.broadcast();
  final _transfers = StreamController<bool>.broadcast();
  final _calls = StreamController<CallEvent>.broadcast();
  final _dialogs = StreamController<BlfEvent>.broadcast();
  final _audioDevicesChanged = StreamController<bool>.broadcast();
  final _peerClients = StreamController<List<PeerClientInfo>>.broadcast();
  String _peerRole = 'mobile';
  String _peerId = '';
  final _regPeers = <String, List<PeerClientInfo>>{};

  StreamSubscription<dynamic>? _eventSub;
  bool _started = false;
  String _recordingDir = '';

  // Cache sincrone per i getter non-Future di SipEngine.
  List<SoundDevice> _soundDevices = const [];
  (String, String, String) _audioDevices = ('', '', '');
  List<AudioCodecInfo> _audioCodecs = const [];
  List<String> _videoDevices = const [];
  List<String> _videoCodecs = const [];
  final _qualities = <int, double>{};

  // BLF: stato locale per target (parser XML condiviso con LinphoneFfiEngine)
  // e coda a blocchi da 10 ogni 200 ms per non saturare il PBX.
  final _subTrackers = <String, DialogInfoTracker>{};
  final _watchedTargets = <String>{};
  final _subQueue = <String>[];
  Timer? _subTimer;
  static const _subBatch = 10;
  static const _subGap = Duration(milliseconds: 200);

  @override
  Stream<RegistrationEvent> get registrations => _registrations.stream;
  @override
  Stream<VoicemailEvent> get voicemail => _voicemail.stream;
  @override
  Stream<bool> get transfers => _transfers.stream;
  @override
  Stream<CallEvent> get calls => _calls.stream;
  @override
  Stream<BlfEvent> get dialogs => _dialogs.stream;
  @override
  Stream<bool> get audioDevicesChanged => _audioDevicesChanged.stream;
  @override
  Stream<List<PeerClientInfo>> get peerClients => _peerClients.stream;

  @override
  Future<void> setPeerIdentity({
    required String role,
    required String peerId,
  }) async {
    _peerRole = role;
    _peerId = peerId;
    if (_started) {
      await _method.invokeMethod<void>('setPeerIdentity', {
        'role': role,
        'peerId': peerId,
      });
    }
  }

  @override
  Future<String> start({
    required String dataDir,
    required String logDir,
    required bool debug,
    String? codecDir,
  }) async {
    _eventSub ??= _events.receiveBroadcastStream().listen(_onPlatformEvent);
    final version = await _method.invokeMethod<String>('start', {
      'dataDir': dataDir,
      'logDir': logDir,
      'debug': debug,
    });
    _started = true;
    await _method.invokeMethod<void>('setPeerIdentity', {
      'role': _peerRole,
      'peerId': _peerId,
    });
    if (_recordingDir.isNotEmpty) {
      await _method.invokeMethod<void>('setRecordingDir', {
        'dir': _recordingDir,
      });
    }
    await _refreshSnapshot(reload: true);
    return version ?? 'linphone-android';
  }

  void _onPlatformEvent(dynamic raw) {
    if (raw is! Map) return;
    final map = Map<String, dynamic>.from(raw);
    switch (map['type']) {
      case 'registration':
        final status = switch (map['status']) {
          'progress' => RegistrationStatus.progress,
          'ok' => RegistrationStatus.ok,
          'cleared' => RegistrationStatus.cleared,
          'failed' => RegistrationStatus.failed,
          _ => RegistrationStatus.none,
        };
        _registrations.add(
          RegistrationEvent(
            status,
            (map['message'] as String?) ?? '',
            (map['accountId'] as String?) ?? 'main',
          ),
        );
      case 'call':
        final id = (map['id'] as num?)?.toInt() ?? 0;
        final phase = switch (map['phase']) {
          'incoming' => CallPhase.incoming,
          'outgoing' => CallPhase.outgoing,
          'paused' => CallPhase.paused,
          'ended' => CallPhase.ended,
          'error' => CallPhase.error,
          _ => CallPhase.active,
        };
        final direction = map['direction'] == 'incoming'
            ? CallDirection.incoming
            : CallDirection.outgoing;
        final q = (map['quality'] as num?)?.toDouble();
        if (q != null && id != 0) _qualities[id] = q;
        if (phase == CallPhase.ended || phase == CallPhase.error) {
          _qualities.remove(id);
        }
        _calls.add(
          CallEvent(
            id: id,
            phase: phase,
            direction: direction,
            remoteNumber: (map['remoteNumber'] as String?) ?? '',
            remoteName: (map['remoteName'] as String?) ?? '',
            message: (map['message'] as String?) ?? '',
            video: (map['video'] as bool?) ?? false,
            remoteVideo: (map['remoteVideo'] as bool?) ?? false,
            earlyMedia: (map['earlyMedia'] as bool?) ?? false,
            accountId: (map['accountId'] as String?) ?? '',
            inConference: (map['inConference'] as bool?) ?? false,
          ),
        );
      case 'transfer':
        _transfers.add((map['ok'] as bool?) ?? false);
      case 'voicemail':
        _voicemail.add(
          VoicemailEvent(
            (map['newMessages'] as num?)?.toInt() ?? 0,
            (map['oldMessages'] as num?)?.toInt() ?? 0,
          ),
        );
      case 'audioDevicesChanged':
        _audioDevicesChanged.add(true);
        unawaited(_refreshSnapshot(reload: false));
      case 'subStarted':
        final target = map['target'] as String?;
        if (target != null && _watchedTargets.contains(target)) {
          _subTrackers.putIfAbsent(target, DialogInfoTracker.new);
          _dialogs.add(BlfEvent(target, BlfStatus.unknown));
        }
      case 'notifyDialog':
        final target = map['target'] as String?;
        if (target == null || !_watchedTargets.contains(target)) return;
        final tracker = _subTrackers.putIfAbsent(target, DialogInfoTracker.new);
        final xml = (map['xml'] as String?) ?? '';
        _dialogs.add(BlfEvent(target, tracker.apply(xml)));
      case 'notifyReg':
        final accountId = (map['accountId'] as String?) ?? 'main';
        final xml = (map['xml'] as String?) ?? '';
        _regPeers[accountId] = parseReginfoXml(
          xml,
          accountId: accountId,
          selfPeerId: _peerId,
        );
        _emitPeers();
      case 'regSubEnded':
        final accountId = (map['accountId'] as String?) ?? 'main';
        if (_regPeers.remove(accountId) != null) _emitPeers();
      case 'subEnded':
        final target = map['target'] as String?;
        if (target == null) return;
        _subTrackers.remove(target);
        _dialogs.add(
          BlfEvent(
            target,
            BlfStatus.unknown,
            (map['reason'] as String?) ?? '',
          ),
        );
    }
  }

  Future<void> _refreshSnapshot({required bool reload}) async {
    if (!_started) return;
    final raw = await _method.invokeMethod<dynamic>('getSnapshot', {
      'reload': reload,
    });
    _applySnapshot(raw);
  }

  void _applySnapshot(dynamic raw) {
    if (raw is! Map) return;
    final map = Map<String, dynamic>.from(raw);
    final rawDevices = map['soundDevices'];
    if (rawDevices is List) {
      _soundDevices = [
        for (final item in rawDevices.whereType<Map>())
          SoundDevice(
            (item['id'] as String?) ?? '',
            capture: (item['capture'] as bool?) ?? false,
            playback: (item['playback'] as bool?) ?? false,
          ),
      ];
    }
    _audioDevices = (
      (map['capture'] as String?) ?? '',
      (map['playback'] as String?) ?? '',
      (map['ringer'] as String?) ?? '',
    );
    final rawCodecs = map['audioCodecs'];
    if (rawCodecs is List) {
      _audioCodecs = [
        for (final item in rawCodecs.whereType<Map>())
          AudioCodecInfo(
            id: (item['id'] as String?) ?? '',
            mime: (item['mime'] as String?) ?? '',
            clockRate: (item['clockRate'] as num?)?.toInt() ?? 0,
            channels: (item['channels'] as num?)?.toInt() ?? 1,
            enabled: (item['enabled'] as bool?) ?? false,
          ),
      ];
    }
    final rawVidDevs = map['videoDevices'];
    if (rawVidDevs is List) {
      _videoDevices = rawVidDevs.whereType<String>().toList();
    }
    final rawVidCodecs = map['videoCodecs'];
    if (rawVidCodecs is List) {
      _videoCodecs = rawVidCodecs.whereType<String>().toList();
    }
  }

  @override
  Future<void> setAccounts(List<SipAccount> accounts) async {
    _dropLocalSubscriptions();
    await _method.invokeMethod<void>('setAccounts', {
      'accounts': [
        for (final a in accounts)
          {
            'id': a.id,
            'username': a.username,
            'password': a.password,
            'domain': a.domain,
            'transport': a.transport.index,
            'displayName': a.displayName,
            'proxy': a.proxy,
            'registrar': a.registrar,
            'authUser': a.authUser,
            'realm': a.realm,
            'expires': a.expires,
            'registerEnabled': a.registerEnabled,
            'hideCallerId': a.hideCallerId,
            'stunServer': a.stunServer,
            'ice': a.ice,
            'turn': a.turn,
            'turnUser': a.turnUser,
            'turnPassword': a.turnPassword,
          },
      ],
    });
  }

  @override
  Future<int?> dial(
    String number, {
    String? accountId,
    bool video = false,
  }) => _method.invokeMethod<int?>('dial', {
    'number': number,
    'accountId': accountId,
    'video': video,
  });

  @override
  Future<void> answer(int id, {bool video = false}) =>
      _method.invokeMethod<void>('answer', {'id': id, 'video': video});

  @override
  Future<bool> acceptEarlyMedia(int id, {bool video = true}) async =>
      (await _method.invokeMethod<bool>('acceptEarlyMedia', {
        'id': id,
        'video': video,
      })) ??
      false;

  @override
  Future<void> hangup(int id) =>
      _method.invokeMethod<void>('hangup', {'id': id});

  @override
  Future<void> setMicMuted(bool muted) =>
      _method.invokeMethod<void>('setMicMuted', {'muted': muted});

  @override
  Future<void> sendDtmf(int id, String digit) =>
      _method.invokeMethod<void>('sendDtmf', {'id': id, 'digit': digit});

  @override
  Future<double?> inboundAudioKbps(int id) =>
      _method.invokeMethod<double?>('inboundAudioKbps', {'id': id});

  @override
  Future<CallAudioMetrics?> callAudioMetrics(int id) async {
    final raw = await _method.invokeMethod<dynamic>('callAudioMetrics', {
      'id': id,
    });
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final q = (map['quality'] as num?)?.toDouble() ?? -1.0;
    _qualities[id] = q;
    return CallAudioMetrics(
      quality: q,
      downloadKbps: (map['downloadKbps'] as num?)?.toDouble(),
      uploadKbps: (map['uploadKbps'] as num?)?.toDouble(),
      lossPct: (map['lossPct'] as num?)?.toDouble(),
      jitterMs: (map['jitterMs'] as num?)?.toDouble(),
      rttMs: (map['rttMs'] as num?)?.toDouble(),
      codec: (map['codec'] as String?) ?? '',
    );
  }

  @override
  List<SoundDevice> soundDevices({bool reload = true}) {
    if (reload && _started) {
      unawaited(_refreshSnapshot(reload: true));
    }
    return _soundDevices;
  }

  @override
  (String, String, String) audioDevices() => _audioDevices;

  @override
  Future<void> setAudioDevices({
    String? capture,
    String? playback,
    String? ringer,
  }) async {
    final snap = await _method.invokeMethod<dynamic>('setAudioDevices', {
      'capture': capture,
      'playback': playback,
      'ringer': ringer,
    });
    _applySnapshot(snap);
  }

  @override
  bool get speakerAvailable => true;

  @override
  Future<bool> setSpeaker(bool enabled) async {
    final ok = await _method.invokeMethod<bool>('setSpeaker', {
      'enabled': enabled,
    });
    if (ok == true) await _refreshSnapshot(reload: false);
    return ok ?? false;
  }

  @override
  Future<void> setAudioGains({double micDb = 0, double playbackDb = 0}) =>
      _method.invokeMethod<void>('setAudioGains', {
        'micDb': micDb,
        'playbackDb': playbackDb,
      });

  @override
  Future<void> setRingtone(String path) =>
      _method.invokeMethod<void>('setRingtone', {'path': path});

  @override
  Future<void> playLocalSound(String path) =>
      _method.invokeMethod<void>('playLocalSound', {'path': path});

  @override
  Future<void> stopRinging() => _method.invokeMethod<void>('stopRinging');

  @override
  List<(String, String)> builtInRingtones() => const [];

  @override
  String? callWaitingTonePath() => null;

  @override
  List<AudioCodecInfo> audioCodecs() => _audioCodecs;

  @override
  Future<void> setAudioCodecs(List<AudioCodecPref> codecs) async {
    final snap = await _method.invokeMethod<dynamic>('setAudioCodecs', {
      'codecs': [
        for (final c in codecs) {'id': c.id, 'enabled': c.enabled},
      ],
    });
    _applySnapshot(snap);
  }

  @override
  Future<void> setCallOptions(CallOptions options) =>
      _method.invokeMethod<void>('setCallOptions', {
        'encryption': options.encryption.index,
        'encryptionMandatory': options.encryptionMandatory,
        'keepAlive': options.keepAlive,
        'dtmfInfo': options.dtmfInfo,
      });

  @override
  Future<void> setVideo(VideoOptions options) async {
    final snap = await _method.invokeMethod<dynamic>('setVideo', {
      'enabled': options.enabled,
      'camera': options.camera,
      'quality': options.quality.name,
    });
    _applySnapshot(snap);
  }

  @override
  List<String> videoDevices() => _videoDevices;

  @override
  List<String> videoCodecs() => _videoCodecs;

  @override
  Future<void> setVideoWindows({
    required int remote,
    required int preview,
  }) async {
    // Video Android richiede Texture/SurfaceView dedicata (Fase 4).
  }

  @override
  Future<void> setCameraPreview(bool on) =>
      _method.invokeMethod<void>('setCameraPreview', {'on': on});

  @override
  Future<void> setCallVideo(int id, bool on) =>
      _method.invokeMethod<void>('setCallVideo', {'id': id, 'on': on});

  @override
  void setRecordingDir(String dir) {
    _recordingDir = dir;
    if (_started) {
      unawaited(_method.invokeMethod<void>('setRecordingDir', {'dir': dir}));
    }
  }

  @override
  Future<void> startRecording(int id) =>
      _method.invokeMethod<void>('startRecording', {'id': id});

  @override
  Future<void> stopRecording(int id) =>
      _method.invokeMethod<void>('stopRecording', {'id': id});

  @override
  double callQuality(int id) => _qualities[id] ?? -1;

  @override
  Future<void> conferenceAll() => _method.invokeMethod<void>('conferenceAll');

  @override
  Future<void> hold(int id) => _method.invokeMethod<void>('hold', {'id': id});

  @override
  Future<void> resume(int id) =>
      _method.invokeMethod<void>('resume', {'id': id});

  @override
  Future<void> transfer(int id, String number) =>
      _method.invokeMethod<void>('transfer', {'id': id, 'number': number});

  @override
  Future<void> transferAttended(int id, int toId) =>
      _method.invokeMethod<void>('transferAttended', {'id': id, 'toId': toId});

  @override
  Future<void> watchDialogs(Set<String> targets) async {
    _watchedTargets
      ..clear()
      ..addAll(targets);
    for (final k in _subTrackers.keys.where((k) => !targets.contains(k)).toList()) {
      _subTrackers.remove(k);
    }
    _subQueue.removeWhere((k) => !targets.contains(k));
    final active = <String>{..._subTrackers.keys};
    for (final t in targets) {
      if (!active.contains(t) && !_subQueue.contains(t)) {
        _subQueue.add(t);
      }
    }
    // Invia subito le eventuali rimozioni e il primo batch.
    await _flushBatch();
    if (_subQueue.isNotEmpty && _subTimer == null) {
      _subTimer = Timer.periodic(_subGap, (_) {
        unawaited(_flushBatch());
      });
    }
  }

  Future<void> _flushBatch() async {
    for (var i = 0; i < _subBatch && _subQueue.isNotEmpty; i++) {
      final next = _subQueue.removeAt(0);
      _subTrackers.putIfAbsent(next, DialogInfoTracker.new);
    }
    if (_subQueue.isEmpty) {
      _subTimer?.cancel();
      _subTimer = null;
    }
    final activeTargets = _subTrackers.keys
        .where(_watchedTargets.contains)
        .toList();
    if (_started) {
      await _method.invokeMethod<void>('watchDialogs', {
        'targets': activeTargets,
      });
    }
  }

  void _emitPeers() {
    if (_peerClients.isClosed) return;
    _peerClients.add([
      for (final list in _regPeers.values) ...list,
    ]);
  }

  void _dropLocalSubscriptions() {
    _subQueue.clear();
    _subTimer?.cancel();
    _subTimer = null;
    _watchedTargets.clear();
    _subTrackers.clear();
    if (_regPeers.isNotEmpty) {
      _regPeers.clear();
      _emitPeers();
    }
  }

  @override
  Future<void> stop() async {
    _dropLocalSubscriptions();
    _started = false;
    await _eventSub?.cancel();
    _eventSub = null;
    try {
      await _method.invokeMethod<void>('stop');
    } catch (_) {}
    await _registrations.close();
    await _voicemail.close();
    await _transfers.close();
    await _calls.close();
    await _dialogs.close();
    await _peerClients.close();
    await _audioDevicesChanged.close();
  }
}
