import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:web_socket_channel/io.dart';

enum XiaozhiConnectionState { disconnected, connecting, connected, listening, speaking, error }

class ChatMessage {
  final String role;
  final String text;
  final DateTime time;
  ChatMessage({required this.role, required this.text, required this.time});
}

class ServerAudioParams {
  final String format;
  final int sampleRate;
  final int channels;
  final int frameDuration;
  ServerAudioParams({
    this.format = 'opus',
    this.sampleRate = 24000,
    this.channels = 1,
    this.frameDuration = 60,
  });
}

abstract class XiaozhiProtocolListener {
  void onConnectionStateChanged(XiaozhiConnectionState state);
  void onHandshakeComplete(String sessionId, ServerAudioParams audioParams);
  void onSttText(String text);
  void onTtsStateChanged(String state, {String? text});
  void onLlmEmotion(String emotion, String text);
  void onAudioData(Uint8List data);
  void onServerMessage(String text);
}

class XiaozhiProtocol {
  XiaozhiProtocolListener? listener;

  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  String? _sessionId;
  XiaozhiConnectionState _state = XiaozhiConnectionState.disconnected;
  ServerAudioParams? _serverAudioParams;

  int _reconnectAttempts = 0;
  static const int _maxReconnectAttempts = 10;
  Timer? _reconnectTimer;
  bool _disposed = false;
  bool _intentionalDisconnect = false;

  String? _wsUrl;
  String? _token;
  String? _deviceId;
  String? _clientId;

  /// Called before reconnect to refresh OTA token.
  Future<void> Function()? onReconnectNeeded;

  XiaozhiProtocol();

  String? get sessionId => _sessionId;
  String? get deviceId => _deviceId;
  XiaozhiConnectionState get state => _state;
  ServerAudioParams? get serverAudioParams => _serverAudioParams;
  bool get isConnected =>
      _state == XiaozhiConnectionState.connected ||
      _state == XiaozhiConnectionState.listening ||
      _state == XiaozhiConnectionState.speaking;

  void _setState(XiaozhiConnectionState s) {
    if (_state == s) return;
    _state = s;
    listener?.onConnectionStateChanged(s);
  }

  void configure({
    required String wsUrl,
    required String token,
    required String deviceId,
    required String clientId,
  }) {
    _wsUrl = wsUrl;
    _token = token;
    _deviceId = deviceId;
    _clientId = clientId;
  }

  Future<void> connect() async {
    if (_state == XiaozhiConnectionState.connecting || isConnected) return;
    if (_wsUrl == null || _token == null) {
      throw Exception('未配置连接参数，请先调用 OTA 接口');
    }
    _intentionalDisconnect = false;
    _setState(XiaozhiConnectionState.connecting);

    try {
      final uri = Uri.parse(_wsUrl!);
      _channel = IOWebSocketChannel.connect(
        uri,
        headers: {
          'Authorization': 'Bearer $_token',
          'Protocol-Version': '1',
          'Device-Id': _deviceId!,
          'Client-Id': _clientId!,
        },
      );
      await _channel!.ready;

      _subscription = _channel!.stream.listen(
        _onMessage,
        onError: (e) {
          _setState(XiaozhiConnectionState.error);
          _scheduleReconnect();
        },
        onDone: () {
          if (!_disposed && !_intentionalDisconnect) {
            _setState(XiaozhiConnectionState.disconnected);
            _scheduleReconnect();
          }
        },
      );

      _sendJson({
        'type': 'hello',
        'version': 1,
        'features': {},
        'transport': 'websocket',
        'audio_params': {
          'format': 'opus',
          'sample_rate': 16000,
          'channels': 1,
          'frame_duration': 60,
        },
      });
    } catch (e) {
      _setState(XiaozhiConnectionState.error);
      _scheduleReconnect();
    }
  }

  void _onMessage(dynamic data) {
    if (_disposed) return;
    if (data is String) {
      try {
        final msg = jsonDecode(data) as Map<String, dynamic>;
        _handleJsonMessage(msg);
      } catch (_) {}
    } else if (data is List<int>) {
      listener?.onAudioData(Uint8List.fromList(data));
    }
  }

  void _handleJsonMessage(Map<String, dynamic> msg) {
    final type = msg['type'] as String?;
    switch (type) {
      case 'hello':
        _sessionId = msg['session_id'] as String?;
        _reconnectAttempts = 0;
        final ap = msg['audio_params'] as Map<String, dynamic>?;
        _serverAudioParams = ServerAudioParams(
          format: ap?['format'] as String? ?? 'opus',
          sampleRate: ap?['sample_rate'] as int? ?? 24000,
          channels: ap?['channels'] as int? ?? 1,
          frameDuration: ap?['frame_duration'] as int? ?? 60,
        );
        _setState(XiaozhiConnectionState.connected);
        if (_sessionId != null) {
          listener?.onHandshakeComplete(_sessionId!, _serverAudioParams!);
        }
      case 'stt':
        final text = msg['text'] as String? ?? '';
        if (text.isNotEmpty) listener?.onSttText(text);
      case 'llm':
        final emotion = msg['emotion'] as String? ?? '';
        final text = msg['text'] as String? ?? '';
        listener?.onLlmEmotion(emotion, text);
      case 'tts':
        final ttsState = msg['state'] as String? ?? '';
        final text = msg['text'] as String?;
        if (ttsState == 'start') _setState(XiaozhiConnectionState.speaking);
        else if (ttsState == 'stop') _setState(XiaozhiConnectionState.connected);
        listener?.onTtsStateChanged(ttsState, text: text);
      case 'system':
        final command = msg['command'] as String? ?? '';
        listener?.onServerMessage('[系统] $command');
      case 'custom':
        final payload = msg['payload'] as Map<String, dynamic>?;
        final message = payload?['message'] as String? ?? jsonEncode(payload ?? {});
        listener?.onServerMessage(message);
      default:
        final text = msg['text'] as String?;
        final message = msg['message'] as String?;
        final display = text ?? message ?? jsonEncode(msg);
        if (display.isNotEmpty) listener?.onServerMessage(display);
    }
  }

  void sendListenStart({String mode = 'manual'}) {
    if (_sessionId == null) return;
    _sendJson({'session_id': _sessionId, 'type': 'listen', 'state': 'start', 'mode': mode});
    _setState(XiaozhiConnectionState.listening);
  }

  void sendListenStop() {
    if (_sessionId == null) return;
    _sendJson({'session_id': _sessionId, 'type': 'listen', 'state': 'stop'});
    _setState(XiaozhiConnectionState.connected);
  }

  void sendAbort() {
    if (_sessionId == null) return;
    _sendJson({'session_id': _sessionId, 'type': 'abort', 'reason': 'wake_word_detected'});
    _setState(XiaozhiConnectionState.connected);
  }

  /// Send text message via listen detect (server processes as speech text).
  void sendTextMessage(String text) {
    if (_sessionId == null) return;
    _sendJson({"session_id": _sessionId, "type": "listen", "state": "detect", "text": text});
  }

  void sendAudioData(Uint8List data) {
    try { _channel?.sink.add(data); } catch (_) {}
  }

  void _sendJson(Map<String, dynamic> data) {
    try { _channel?.sink.add(jsonEncode(data)); } catch (_) {}
  }

  void _scheduleReconnect() {
    if (_disposed || _intentionalDisconnect) return;
    if (_reconnectAttempts >= _maxReconnectAttempts) return;
    _reconnectAttempts++;
    final delay = Duration(seconds: min(pow(2, _reconnectAttempts).toInt(), 30));
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () async {
      if (_disposed || _intentionalDisconnect) return;
      // Refresh OTA token before reconnecting
      try {
        await onReconnectNeeded?.call();
      } catch (_) {}
      connect();
    });
  }

  void disconnect() {
    _intentionalDisconnect = true;
    _reconnectTimer?.cancel();
    _subscription?.cancel();
    _subscription = null;
    _channel?.sink.close();
    _channel = null;
    _sessionId = null;
    _serverAudioParams = null;
    _setState(XiaozhiConnectionState.disconnected);
  }

  void dispose() {
    _disposed = true;
    disconnect();
  }
}
