// VAD logic extracted for clarity
import 'dart:typed_data';

class VadState {
  bool vadActive = false;
  DateTime? speechStart;
  DateTime? silenceStart;
  bool utteranceStarted = false;
  final List<Uint8List> preBuffer = [];
  static const int preBufferMaxFrames = 5;

  void reset() {
    vadActive = false;
    speechStart = null;
    silenceStart = null;
    utteranceStarted = false;
    preBuffer.clear();
  }

  void addToPreBuffer(Uint8List frame) {
    preBuffer.add(frame);
    if (preBuffer.length > preBufferMaxFrames) {
      preBuffer.removeAt(0);
    }
  }

  List<Uint8List> flushPreBuffer() {
    final result = List<Uint8List>.from(preBuffer);
    preBuffer.clear();
    return result;
  }
}
