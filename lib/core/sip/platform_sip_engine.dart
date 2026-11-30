import 'dart:async';
import 'dart:io';

import 'linphone_ffi_engine.dart';
import 'sip_engine.dart';

SipEngine Function()? _mobileEngineFactory;

/// Registra il bridge nativo SIP su piattaforma mobile (Android `AAR` / iOS
/// `XCFramework`), mantenendo `LinphoneFfiEngine` sul desktop.
void registerMobileSipEngine(SipEngine Function()? factory) {
  _mobileEngineFactory = factory;
}

/// Istanzia il motore SIP adatto alla piattaforma corrente.
SipEngine createPlatformSipEngine() {
  if (Platform.isAndroid || Platform.isIOS) {
    return _mobileEngineFactory?.call() ?? _UnsupportedMobileSipEngine();
  }
  return LinphoneFfiEngine();
}

/// Ripiego sicuro su Android/iOS finché non viene agganciato il bridge AAR
/// nella Fase 2, evitando di cercare DLL/SO da cartelle desktop.
class _UnsupportedMobileSipEngine extends SipEngine {
  final _regs = StreamController<RegistrationEvent>.broadcast();
  final _voicemail = StreamController<VoicemailEvent>.broadcast();
  final _transfers = StreamController<bool>.broadcast();
  final _calls = StreamController<CallEvent>.broadcast();
  final _dialogs = StreamController<BlfEvent>.broadcast();

  @override
  Stream<RegistrationEvent> get registrations => _regs.stream;

  @override
  Stream<VoicemailEvent> get voicemail => _voicemail.stream;

  @override
  Stream<bool> get transfers => _transfers.stream;

  @override
  Stream<CallEvent> get calls => _calls.stream;

  @override
  Stream<BlfEvent> get dialogs => _dialogs.stream;

  @override
  Future<String> start({
    required String dataDir,
    required String logDir,
    required bool debug,
    String? codecDir,
  }) async => throw UnsupportedError(
    'Motore SIP nativo per ${Platform.operatingSystem} non ancora agganciato '
    '(Fase 2: spike F0-A Android).',
  );

  @override
  Future<void> setVideo(VideoOptions options) async {}

  @override
  List<String> videoDevices() => const [];

  @override
  List<String> videoCodecs() => const [];

  @override
  Future<void> setVideoWindows({
    required int remote,
    required int preview,
  }) async {}

  @override
  Future<void> setCameraPreview(bool on) async {}

  @override
  Future<void> setCallVideo(int id, bool on) async {}

  @override
  void setRecordingDir(String dir) {}

  @override
  Future<void> startRecording(int id) async {}

  @override
  Future<void> stopRecording(int id) async {}

  @override
  double callQuality(int id) => -1;

  @override
  Future<void> conferenceAll() async {}

  @override
  Future<void> setAccounts(List<SipAccount> accounts) async {}

  @override
  Future<int?> dial(
    String number, {
    String? accountId,
    bool video = false,
  }) async => null;

  @override
  Future<void> answer(int id, {bool video = false}) async {}

  @override
  Future<void> hangup(int id) async {}

  @override
  Future<void> setMicMuted(bool muted) async {}

  @override
  Future<void> sendDtmf(int id, String digit) async {}

  @override
  Future<double?> inboundAudioKbps(int id) async => null;

  @override
  List<SoundDevice> soundDevices({bool reload = true}) => const [];

  @override
  (String, String, String) audioDevices() => ('', '', '');

  @override
  Future<void> setAudioDevices({
    String? capture,
    String? playback,
    String? ringer,
  }) async {}

  @override
  List<AudioCodecInfo> audioCodecs() => const [];

  @override
  Future<void> setAudioCodecs(List<AudioCodecPref> codecs) async {}

  @override
  Future<void> setCallOptions(CallOptions options) async {}

  @override
  Future<void> hold(int id) async {}

  @override
  Future<void> resume(int id) async {}

  @override
  Future<void> transfer(int id, String number) async {}

  @override
  Future<void> transferAttended(int id, int toId) async {}

  @override
  Future<void> watchDialogs(Set<String> targets) async {}

  @override
  Future<void> stop() async {
    await _regs.close();
    await _voicemail.close();
    await _transfers.close();
    await _calls.close();
    await _dialogs.close();
  }
}
