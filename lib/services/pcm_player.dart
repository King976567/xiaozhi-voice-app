import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/services.dart';

/// Plays raw PCM16 audio via platform channel (Android AudioTrack).
class PcmPlayer {
  static const _channel = MethodChannel('com.example.xiaozhi_voice/audio');
  bool _initialized = false;
  bool _playing = false;

  /// Initialize the native AudioTrack with given sample rate and channels.
  Future<void> init({int sampleRate = 24000, int channels = 1}) async {
    if (_initialized) return;
    await _channel.invokeMethod('init', {
      'sampleRate': sampleRate,
      'channels': channels,
    });
    _initialized = true;
  }

  /// Write PCM16 samples to the audio track for playback.
  Future<void> writePcm(Int16List pcmData) async {
    if (!_initialized) return;
    // Convert Int16List to bytes (little-endian)
    final bytes = Uint8List(pcmData.length * 2);
    final byteData = ByteData.sublistView(bytes);
    for (int i = 0; i < pcmData.length; i++) {
      byteData.setInt16(i * 2, pcmData[i], Endian.little);
    }
    await _channel.invokeMethod('write', bytes);
  }

  /// Start playback.
  Future<void> play() async {
    if (!_initialized || _playing) return;
    await _channel.invokeMethod('play');
    _playing = true;
  }

  /// Stop and flush.
  Future<void> stop() async {
    if (!_initialized) return;
    await _channel.invokeMethod('stop');
    _playing = false;
  }

  bool get isPlaying => _playing;

  Future<void> dispose() async {
    await stop();
    if (_initialized) {
      await _channel.invokeMethod('release');
      _initialized = false;
    }
  }
}
