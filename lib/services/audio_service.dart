import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:record/record.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:opus_flutter/opus_flutter.dart' as opus_flutter;

/// Handles audio recording (PCM → Opus encoding) and playback (Opus decoding → PCM).
class AudioService {
  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription? _recordSub;
  bool _isRecording = false;
  bool _opusInitialized = false;

  SimpleOpusEncoder? _encoder;
  SimpleOpusDecoder? _decoder;

  // Recording params (fixed: client always sends 16kHz mono 60ms)
  static const int recordSampleRate = 16000;
  static const int recordChannels = 1;
  static const int frameDurationMs = 60;
  static const int samplesPerFrame = recordSampleRate * frameDurationMs ~/ 1000; // 960

  // Playback params (dynamic: set from server hello response)
  int _playSampleRate = 24000;
  int _playChannels = 1;
  int _actualRecordSampleRate = recordSampleRate; // May differ if device doesn't support 16kHz

  int get playSampleRate => _playSampleRate;
  int get playChannels => _playChannels;

  // PCM buffer for accumulating recording data into exact frame sizes
  final List<int> _pcmBuffer = [];

  /// Callback for encoded Opus frames ready to send.
  void Function(Uint8List opusFrame)? onEncodedFrame;

  /// Callback for raw PCM energy (RMS) — used for VAD and energy bar.
  void Function(double energy)? onRawEnergy;

  /// Callback for raw PCM chunk before encoding — used for VAD pre-buffering.
  void Function(Uint8List rawPcm)? onRawPcmChunk;

  // Decoded PCM output stream for playback
  final _pcmPlaybackController = StreamController<Int16List>.broadcast();
  Stream<Int16List> get pcmPlaybackStream => _pcmPlaybackController.stream;

  bool get isRecording => _isRecording;

  /// Initialize Opus codec. Must be called before any encode/decode.
  Future<void> initOpusCodec() async {
    if (_opusInitialized) return;
    initOpus(await opus_flutter.load());
    _opusInitialized = true;
  }

  /// Configure playback params from server hello audio_params.
  void configurePlayback({required int sampleRate, required int channels}) {
    if (sampleRate != _playSampleRate || channels != _playChannels) {
      _playSampleRate = sampleRate;
      _playChannels = channels;
      _decoder?.destroy();
      _decoder = null;
    }
  }

  /// Start recording PCM audio and encoding to Opus frames.
  /// Requests 16kHz recording; if the device doesn't support it,
  /// the record plugin will use the closest available rate.
  Future<void> startRecording() async {
    if (_isRecording) return;
    await initOpusCodec();

    final hasPermission = await _recorder.hasPermission();
    if (!hasPermission) throw Exception('需要麦克风权限');

    _encoder?.destroy();
    _encoder = SimpleOpusEncoder(
      sampleRate: recordSampleRate,
      channels: recordChannels,
      application: Application.voip,
    );
    _pcmBuffer.clear();

    // Try preferred 16kHz first; fall back to 48kHz if device doesn't support it
    Stream<List<int>> stream;
    int actualSampleRate = recordSampleRate;
    try {
      stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: recordSampleRate,
          numChannels: recordChannels,
          bitRate: 256000,
        ),
      );
    } catch (_) {
      // Some devices only support 44100/48000 — fall back and resample
      actualSampleRate = 48000;
      stream = await _recorder.startStream(
        RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: actualSampleRate,
          numChannels: recordChannels,
          bitRate: 256000,
        ),
      );
    }
    _actualRecordSampleRate = actualSampleRate;

    _isRecording = true;

    _recordSub = stream.listen((chunk) {
      if (!_isRecording || _encoder == null || _encoder!.destroyed) return;
      final bytes = Uint8List.fromList(chunk);

      // Calculate and report energy
      final energy = _calcRMS(bytes);
      onRawEnergy?.call(energy);

      // Report raw PCM
      onRawPcmChunk?.call(bytes);

      _processPcmChunk(bytes);
    });
  }

  void _processPcmChunk(Uint8List pcmBytes) {
    // Convert bytes to samples using direct Int16List view
    var samples = Int16List.view(pcmBytes.buffer, pcmBytes.offsetInBytes, pcmBytes.lengthInBytes ~/ 2);

    // Downsample if device records at a higher rate than 16kHz
    if (_actualRecordSampleRate != recordSampleRate) {
      samples = _downsample(samples, _actualRecordSampleRate, recordSampleRate);
    }

    _pcmBuffer.addAll(samples);

    while (_pcmBuffer.length >= samplesPerFrame) {
      final frame = Int16List.fromList(_pcmBuffer.sublist(0, samplesPerFrame));
      _pcmBuffer.removeRange(0, samplesPerFrame);
      try {
        final encoded = _encoder!.encode(input: frame);
        onEncodedFrame?.call(encoded);
      } catch (_) {}
    }
  }

  /// Simple linear interpolation downsampler.
  Int16List _downsample(Int16List input, int fromRate, int toRate) {
    final ratio = fromRate / toRate;
    final outLen = (input.length / ratio).floor();
    final output = Int16List(outLen);
    for (int i = 0; i < outLen; i++) {
      final srcPos = i * ratio;
      final idx = srcPos.floor();
      final frac = srcPos - idx;
      if (idx + 1 < input.length) {
        output[i] = (input[idx] * (1 - frac) + input[idx + 1] * frac).round();
      } else {
        output[i] = input[idx];
      }
    }
    return output;
  }

  double _calcRMS(Uint8List pcmBytes) {
    if (pcmBytes.length < 2) return 0;
    final samples = Int16List.view(pcmBytes.buffer, pcmBytes.offsetInBytes, pcmBytes.lengthInBytes ~/ 2);
    double sum = 0;
    for (final s in samples) {
      sum += s * s;
    }
    return sqrt(sum / samples.length);
  }

  Future<void> stopRecording() async {
    _isRecording = false;
    await _recordSub?.cancel();
    _recordSub = null;
    await _recorder.stop();
    _pcmBuffer.clear();
    _encoder?.destroy();
    _encoder = null;
  }

  /// Decode an Opus packet from the server to PCM using server-specified sample rate.
  /// If decoding fails, uses Opus PLC (Packet Loss Concealment) to generate smooth audio.
  void decodeOpusPacket(Uint8List opusData) {
    if (!_opusInitialized) return;
    if (_decoder == null || _decoder!.destroyed) {
      _decoder = SimpleOpusDecoder(
        sampleRate: _playSampleRate,
        channels: _playChannels,
      );
    }
    try {
      final pcm = _decoder!.decode(input: opusData);
      _pcmPlaybackController.add(pcm);
    } catch (e) {
      // Packet loss detected — use Opus PLC to generate concealment frame
      try {
        // Decode with null input triggers PLC (generates audio based on previous frames)
        final plcFrame = _decoder!.decode(input: Uint8List(0));
        _pcmPlaybackController.add(plcFrame);
      } catch (_) {
        // PLC also failed — decoder might be corrupted, reset it
        resetDecoder();
      }
    }
  }

  void resetDecoder() {
    _decoder?.destroy();
    _decoder = null;
  }

  void dispose() {
    _isRecording = false;
    _recordSub?.cancel();
    _recorder.dispose();
    _encoder?.destroy();
    _decoder?.destroy();
    _pcmPlaybackController.close();
  }
}
