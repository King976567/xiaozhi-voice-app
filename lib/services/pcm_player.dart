import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';
import 'package:flutter/services.dart';

/// Plays raw PCM16 audio via platform channel (Android AudioTrack).
/// Includes a jitter buffer to smooth out network-induced audio gaps.
class PcmPlayer {
  static const _channel = MethodChannel('com.example.xiaozhi_voice/audio');
  bool _initialized = false;
  bool _playing = false;

  // Jitter buffer: accumulate frames before draining to AudioTrack
  final Queue<Uint8List> _jitterBuffer = Queue();
  Timer? _drainTimer;

  /// Number of frames to buffer before starting playback drain.
  /// At 60ms per frame, 3 frames = 180ms buffer — enough to absorb jitter
  /// without noticeable latency.
  static const int _bufferThreshold = 3;
  bool _draining = false;

  /// Initialize the native AudioTrack with given sample rate and channels.
  Future<void> init({int sampleRate = 24000, int channels = 1}) async {
    if (_initialized) {
      await _channel.invokeMethod('release');
      _initialized = false;
      _playing = false;
    }
    await _channel.invokeMethod('init', {
      'sampleRate': sampleRate,
      'channels': channels,
    });
    _initialized = true;
  }

  /// Write PCM16 samples into the jitter buffer.
  Future<void> writePcm(Int16List pcmData) async {
    if (!_initialized) return;
    final bytes = Uint8List.view(pcmData.buffer, pcmData.offsetInBytes, pcmData.lengthInBytes);
    _jitterBuffer.add(bytes);

    // Start draining once we have enough buffered frames
    if (!_draining && _jitterBuffer.length >= _bufferThreshold) {
      _startDrain();
    }
  }

  void _startDrain() {
    if (_draining) return;
    _draining = true;
    // Drain at frame intervals matching the audio frame duration
    // Use a tight timer; AudioTrack's internal buffer handles precise timing
    _drainTimer?.cancel();
    _drainTimer = Timer.periodic(const Duration(milliseconds: 20), (_) {
      _drainNext();
    });
    // Also drain immediately to reduce initial latency
    _drainNext();
  }

  void _drainNext() {
    if (_jitterBuffer.isEmpty) {
      // Buffer underrun — stop drain, will restart when buffer refills
      _stopDrain();
      return;
    }
    final bytes = _jitterBuffer.removeFirst();
    // Fire-and-forget write to native AudioTrack (it has its own buffer)
    _channel.invokeMethod('write', bytes);
  }

  void _stopDrain() {
    _draining = false;
    _drainTimer?.cancel();
    _drainTimer = null;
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
    _stopDrain();
    _jitterBuffer.clear();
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
