import 'dart:io';

import 'package:drinphone/core/platform/android_audio_backend.dart';
import 'package:drinphone/core/platform/audio_player.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(androidAudioChannelName);
  late List<MethodCall> calls;
  late String currentMode;
  late int currentPos;

  setUp(() {
    calls = <MethodCall>[];
    currentMode = 'stopped';
    currentPos = 0;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'open':
              currentMode = 'paused';
              currentPos = 0;
              return 4500;
            case 'play':
              currentMode = 'playing';
              currentPos = 250;
              return null;
            case 'pause':
              currentMode = 'paused';
              return null;
            case 'resume':
              currentMode = 'playing';
              return null;
            case 'seek':
              currentPos = (call.arguments as Map)['ms'] as int;
              return null;
            case 'positionMs':
              return currentPos;
            case 'mode':
              return currentMode;
            case 'close':
              currentMode = 'stopped';
              currentPos = 0;
              return null;
            case 'echoStopAndSave':
              final path = (call.arguments as Map)['outputPath'] as String;
              await File(path).writeAsBytes(List<int>.filled(44, 0));
              return null;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('AndroidAudioBackend delega a MethodChannel e si integra con InAppAudioPlayer', () async {
    final tmp = await Directory.systemTemp.createTemp('drin_audio_test');
    addTearDown(() => tmp.delete(recursive: true));
    final sample = File('${tmp.path}${Platform.pathSeparator}vm.wav')
      ..writeAsBytesSync(const [1, 2, 3, 4]);

    final player = InAppAudioPlayer(backend: AndroidAudioBackend());
    await player.togglePlay('vm-1', () async => sample);
    expect(player.isPlaying, isTrue);
    expect(player.durationMs, 4500);

    await player.seek(1200);
    expect(player.positionMs, 1200);

    await player.togglePlay('vm-1', () async => sample);
    expect(player.isPaused, isTrue);

    await player.togglePlay('vm-1', () async => sample);
    expect(player.isPlaying, isTrue);

    await player.stop();
    expect(player.state, PlaybackState.idle);
    expect(
      calls.map((c) => c.method),
      containsAll(['open', 'play', 'seek', 'pause', 'resume', 'close']),
    );
    player.dispose();
  });

  test('AndroidAudioBackend rifiuta percorsi con virgolette o newline', () async {
    final backend = AndroidAudioBackend();
    await expectLater(
      backend.open('bad"path.wav'),
      throwsArgumentError,
    );
  });

  test('AndroidEchoRecorderBackend registra e avvia playback in MicEchoTester', () async {
    final tmp = await Directory.systemTemp.createTemp('drin_echo_test');
    addTearDown(() => tmp.delete(recursive: true));

    final player = InAppAudioPlayer(backend: AndroidAudioBackend());
    final echo = MicEchoTester(
      player,
      backend: AndroidEchoRecorderBackend(),
      tempDir: tmp.path,
    );

    await echo.start();
    expect(echo.phase, EchoTestPhase.recording);

    await echo.finishRecordingAndPlay();
    expect(echo.phase, EchoTestPhase.playing);
    expect(player.isPlaying, isTrue);

    await echo.stop();
    expect(echo.phase, EchoTestPhase.idle);
    expect(
      calls.map((c) => c.method),
      containsAll(['echoStart', 'echoStopAndSave', 'open', 'play', 'echoCancel']),
    );
    echo.dispose();
    player.dispose();
  });
}
