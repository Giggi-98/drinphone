import 'package:flutter/services.dart';

import 'audio_player.dart';

const androidAudioChannelName = 'drinphone/audio';

/// Backend [AudioBackend] per Android basato su `MediaPlayer` nativo via
/// Platform Channel (`drinphone/audio`).
class AndroidAudioBackend implements AudioBackend {
  AndroidAudioBackend({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(androidAudioChannelName);

  final MethodChannel _channel;

  @override
  Future<int> open(String path) async {
    if (path.contains('"') || path.contains('\n') || path.contains('\r')) {
      throw ArgumentError('Percorso audio non valido');
    }
    return (await _channel.invokeMethod<int>('open', {'path': path})) ?? 0;
  }

  @override
  Future<void> play() => _channel.invokeMethod<void>('play');

  @override
  Future<void> pause() => _channel.invokeMethod<void>('pause');

  @override
  Future<void> resume() => _channel.invokeMethod<void>('resume');

  @override
  Future<void> seek(int ms) =>
      _channel.invokeMethod<void>('seek', {'ms': ms < 0 ? 0 : ms});

  @override
  Future<int> positionMs() async =>
      (await _channel.invokeMethod<int>('positionMs')) ?? 0;

  @override
  Future<String> mode() async =>
      (await _channel.invokeMethod<String>('mode')) ?? 'stopped';

  @override
  Future<void> close() async {
    try {
      await _channel.invokeMethod<void>('close');
    } catch (_) {}
  }
}

/// Backend [EchoRecorderBackend] per Android basato su `AudioRecord` PCM 16-bit
/// 16 kHz mono -> `.wav` via Platform Channel (`drinphone/audio`).
class AndroidEchoRecorderBackend implements EchoRecorderBackend {
  AndroidEchoRecorderBackend({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(androidAudioChannelName);

  final MethodChannel _channel;

  @override
  Future<void> startRecording() => _channel.invokeMethod<void>('echoStart');

  @override
  Future<void> stopAndSave(String outputPath) async {
    if (outputPath.contains('"') ||
        outputPath.contains('\n') ||
        outputPath.contains('\r')) {
      await cancel();
      throw ArgumentError('Percorso file audio non valido');
    }
    await _channel.invokeMethod<void>('echoStopAndSave', {
      'outputPath': outputPath,
    });
  }

  @override
  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('echoCancel');
    } catch (_) {}
  }
}
