import 'dart:async';

import 'package:drinphone/core/sip/linphone_android_engine.dart';
import 'package:drinphone/core/sip/sip_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodName = LinphoneAndroidEngine.defaultMethodChannel;
  const eventName = LinphoneAndroidEngine.defaultEventChannel;

  late List<MethodCall> calls;
  late LinphoneAndroidEngine engine;

  Future<void> emitPlatformEvent(Map<String, Object?> payload) async {
    final encoded = const StandardMethodCodec().encodeSuccessEnvelope(payload);
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(eventName, encoded, (_) {});
  }

  setUp(() {
    calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(const MethodChannel(methodName), (
      call,
    ) async {
      calls.add(call);
      switch (call.method) {
        case 'start':
          return '5.5.39-android';
        case 'getSnapshot':
          return {
            'soundDevices': [
              {
                'id': 'AAudio: Android [Earpiece]',
                'capture': false,
                'playback': true,
              },
              {
                'id': 'AAudio: Android [Microphone]',
                'capture': true,
                'playback': false,
              },
            ],
            'capture': 'AAudio: Android [Microphone]',
            'playback': 'AAudio: Android [Earpiece]',
            'ringer': 'AAudio: Android [Earpiece]',
            'audioCodecs': [
              {
                'id': 'opus/48000/2',
                'mime': 'opus',
                'clockRate': 48000,
                'channels': 2,
                'enabled': true,
              },
              {
                'id': 'PCMA/8000/1',
                'mime': 'PCMA',
                'clockRate': 8000,
                'channels': 1,
                'enabled': true,
              },
            ],
            'videoDevices': ['Front camera', 'Back camera'],
            'videoCodecs': ['VP8'],
          };
        case 'dial':
          return 9001;
        case 'acceptEarlyMedia':
          return true;
        case 'inboundAudioKbps':
          return 48.5;
        case 'callAudioMetrics':
          return {
            'quality': 4.4,
            'downloadKbps': 48.5,
            'uploadKbps': 46.0,
            'lossPct': 0.2,
            'jitterMs': 11.5,
            'rttMs': 32.0,
            'codec': 'opus/48kHz',
          };
        case 'setAudioDevices':
          return {
            'capture': 'AAudio: Android [Microphone]',
            'playback': 'AAudio: BT [Bluetooth]',
            'ringer': 'AAudio: Android [Earpiece]',
          };
      }
      return null;
    });

    messenger.setMockMethodCallHandler(const MethodChannel(eventName), (
      call,
    ) async {
      return null;
    });

    engine = LinphoneAndroidEngine();
  });

  tearDown(() async {
    await engine.stop();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel(methodName), null);
    messenger.setMockMethodCallHandler(const MethodChannel(eventName), null);
  });

  test('start carica snapshot dispositivi e codec', () async {
    engine.setRecordingDir('/tmp/rec');
    final version = await engine.start(
      dataDir: '/tmp/data',
      logDir: '/tmp/logs',
      debug: true,
    );

    expect(version, '5.5.39-android');
    expect(calls.map((c) => c.method), containsAll(['start', 'setRecordingDir', 'getSnapshot']));
    expect(engine.soundDevices(reload: false), hasLength(2));
    expect(engine.soundDevices(reload: false).first.name, 'Android [Earpiece]');
    expect(engine.audioDevices(), (
      'AAudio: Android [Microphone]',
      'AAudio: Android [Earpiece]',
      'AAudio: Android [Earpiece]',
    ));
    expect(engine.audioCodecs().map((c) => c.id), ['opus/48000/2', 'PCMA/8000/1']);
    expect(engine.videoDevices(), ['Front camera', 'Back camera']);
    expect(engine.videoCodecs(), ['VP8']);
  });

  test('setAccounts, dial, answer, hangup e metrics passano su MethodChannel', () async {
    await engine.start(dataDir: '/d', logDir: '/l', debug: false);
    await engine.setAccounts([
      const SipAccount(
        id: 'main',
        username: '305',
        password: 'secret',
        domain: 'pbx.example.it',
        transport: SipTransport.tls,
        proxy: 'sbc.example.it:5061',
        stunServer: 'stun.example.it',
        ice: true,
      ),
    ]);

    final setAccCall = calls.lastWhere((c) => c.method == 'setAccounts');
    final accounts = (setAccCall.arguments as Map)['accounts'] as List;
    expect(accounts, hasLength(1));
    expect((accounts.first as Map)['transport'], SipTransport.tls.index);
    expect((accounts.first as Map)['ice'], isTrue);

    final id = await engine.dial('201', video: true);
    expect(id, 9001);
    expect(await engine.acceptEarlyMedia(9001, video: true), isTrue);
    await engine.answer(9001, video: false);
    await engine.hold(9001);
    await engine.resume(9001);
    await engine.sendDtmf(9001, '5');
    await engine.transfer(9001, '202');
    await engine.transferAttended(9001, 9002);
    await engine.hangup(9001);

    expect(await engine.inboundAudioKbps(9001), 48.5);
    final metrics = await engine.callAudioMetrics(9001);
    expect(metrics, isNotNull);
    expect(metrics!.codec, 'opus/48kHz');
    expect(metrics.jitterMs, 11.5);
    expect(engine.callQuality(9001), 4.4);

    await engine.setAudioDevices(playback: 'AAudio: BT [Bluetooth]');
    expect(engine.audioDevices().$2, 'AAudio: BT [Bluetooth]');
  });

  test('eventi piattaforma e BLF XML vengono instradati agli stream Dart', () async {
    await engine.start(dataDir: '/d', logDir: '/l', debug: false);

    final regs = <RegistrationEvent>[];
    final callEvents = <CallEvent>[];
    final blfEvents = <BlfEvent>[];
    final vmEvents = <VoicemailEvent>[];
    final transfers = <bool>[];
    final subs = <StreamSubscription<dynamic>>[
      engine.registrations.listen(regs.add),
      engine.calls.listen(callEvents.add),
      engine.dialogs.listen(blfEvents.add),
      engine.voicemail.listen(vmEvents.add),
      engine.transfers.listen(transfers.add),
    ];

    await engine.watchDialogs({'201@pbx.example.it'});
    await emitPlatformEvent({
      'type': 'registration',
      'accountId': 'main',
      'status': 'ok',
      'message': 'Registered',
    });
    await emitPlatformEvent({
      'type': 'call',
      'id': 77,
      'phase': 'incoming',
      'direction': 'incoming',
      'remoteNumber': '201',
      'remoteName': 'Mario',
      'remoteVideo': true,
      'earlyMedia': true,
      'quality': 4.1,
    });
    await emitPlatformEvent({
      'type': 'notifyDialog',
      'target': '201@pbx.example.it',
      'xml':
          '<dialog-info xmlns="urn:ietf:params:xml:ns:dialog-info" state="full">'
          '<dialog id="d1" direction="recipient"><state>early</state></dialog>'
          '</dialog-info>',
    });
    await emitPlatformEvent({
      'type': 'voicemail',
      'newMessages': 2,
      'oldMessages': 5,
    });
    await emitPlatformEvent({'type': 'transfer', 'ok': true});
    await pumpEventQueue();

    expect(regs.single.status, RegistrationStatus.ok);
    expect(callEvents.single.phase, CallPhase.incoming);
    expect(callEvents.single.earlyMedia, isTrue);
    expect(engine.callQuality(77), 4.1);
    expect(blfEvents.last.status, BlfStatus.ringing);
    expect(vmEvents.single.newMessages, 2);
    expect(transfers.single, isTrue);

    for (final s in subs) {
      await s.cancel();
    }
  });
}
