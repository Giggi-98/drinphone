import 'dart:io';

import 'package:drinphone/core/platform/audio_player.dart';
import 'package:drinphone/core/platform/screen_pop.dart';
import 'package:drinphone/core/sip/linphone_ffi_engine.dart';
import 'package:drinphone/core/sip/platform_sip_engine.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBackend implements AudioBackend {
  String? opened;

  @override
  Future<int> open(String path) async {
    opened = path;
    return 1000;
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> seek(int ms) async {}

  @override
  Future<int> positionMs() async => 0;

  @override
  Future<String> mode() async => 'playing';

  @override
  Future<void> close() async {}
}

class _FakeEchoRecorder implements EchoRecorderBackend {
  bool cancelled = false;

  @override
  Future<void> startRecording() async {}

  @override
  Future<void> stopAndSave(String outputPath) async {}

  @override
  Future<void> cancel() async => cancelled = true;
}

void main() {
  test('createPlatformSipEngine su desktop restituisce LinphoneFfiEngine', () async {
    final engine = createPlatformSipEngine();
    if (!Platform.isAndroid && !Platform.isIOS) {
      expect(engine, isA<LinphoneFfiEngine>());
    }
    await engine.stop();
  });

  test('registerScreenPopOpener intercetta openScreenPopUrl senza override locale', () async {
    Uri? opened;
    registerScreenPopOpener((u) async {
      opened = u;
      return true;
    });
    addTearDown(() => registerScreenPopOpener(null));

    final uri = buildScreenPopUri('https://crm.example.com?tel={number}', number: '305');
    expect(uri, isNotNull);
    expect(await openScreenPopUrl(uri!), isTrue);
    expect(opened, uri);
  });

  test('InAppAudioPlayer e MicEchoTester usano i backend registrati', () async {
    final fakeAudio = _FakeBackend();
    final fakeEcho = _FakeEchoRecorder();
    InAppAudioPlayer.registerPlatformBackend(() => fakeAudio);
    MicEchoTester.registerPlatformBackend(() => fakeEcho);
    addTearDown(() {
      InAppAudioPlayer.registerPlatformBackend(null);
      MicEchoTester.registerPlatformBackend(null);
    });

    expect(InAppAudioPlayer.isSupported, isTrue);
    expect(MicEchoTester.isSupported, isTrue);

    final player = InAppAudioPlayer();
    final echo = MicEchoTester(player);
    await echo.stop();
    expect(fakeEcho.cancelled, isTrue);
    echo.dispose();
    player.dispose();
  });
}
