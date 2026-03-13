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

    final stream = await _recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: recordSampleRate,
        numChannels: recordChannels,
        bitRate: 256000,
      ),
    );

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
    final byteData = ByteData.sublistView(pcmBytes);
    for (int i = 0; i < pcmBytes.length - 1; i += 2) {
      _pcmBuffer.add(byteData.getInt16(i, Endian.little));
    }

    while (_pcmBuffer.length >= samplesPerFrame) {
      final frame = Int16List.fromList(_pcmBuffer.sublist(0, samplesPerFrame));
      _pcmBuffer.removeRange(0, samplesPerFrame);
      try {
        final encoded = _encoder!.encode(input: frame);
        onEncodedFrame?.call(encoded);
      } catch (_) {}
    }
  }

  double _calcRMS(Uint8List pcmBytes) {
    if (pcmBytes.length < 2) return 0;
    double sum = 0;
    final count = pcmBytes.length ~/ 2;
    final byteData = ByteData.sublistView(pcmBytes);
    for (int i = 0; i < pcmBytes.length - 1; i += 2) {
      final sample = byteData.getInt16(i, Endian.little);
      sum += sample * sample;
    }
    return sqrt(sum / count);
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
    } catch (_) {}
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
