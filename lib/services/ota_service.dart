import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// OTA response data.
class OtaResult {
  final String? websocketUrl;
  final String? token;
  final String? activationCode;
  final String? activationMessage;
  final Map<String, dynamic> raw;

  OtaResult({
    this.websocketUrl,
    this.token,
    this.activationCode,
    this.activationMessage,
    required this.raw,
  });

  bool get hasActivation => activationCode != null && activationCode!.isNotEmpty;
  bool get hasWebSocket => websocketUrl != null && token != null;

  factory OtaResult.fromJson(Map<String, dynamic> json) {
    final ws = json['websocket'] as Map<String, dynamic>?;
    final activation = json['activation'] as Map<String, dynamic>?;
    return OtaResult(
      websocketUrl: ws?['url'] as String?,
      token: ws?['token'] as String?,
      activationCode: activation?['code'] as String?,
      activationMessage: activation?['message'] as String?,
      raw: json,
    );
  }
}

/// Handles OTA HTTP requests to get WebSocket URL and auth token.
class OtaService {
  String? _deviceId;
  String? _clientId;

  String? get deviceId => _deviceId;
  String? get clientId => _clientId;

  /// Generate a random MAC address (locally administered, unicast).
  static String _generateMac() {
    final rng = Random.secure();
    final bytes = List.generate(6, (_) => rng.nextInt(256));
    // Set locally administered bit, clear multicast bit
    bytes[0] = (bytes[0] | 0x02) & 0xFE;
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':');
  }

  Future<void> _ensureIds() async {
    if (_deviceId != null && _clientId != null) return;
    final prefs = await SharedPreferences.getInstance();
    _deviceId = prefs.getString('device_id');
    if (_deviceId == null || !_deviceId!.contains(':')) {
      // Generate MAC-format device ID (server requires this format)
      _deviceId = _generateMac();
      await prefs.setString('device_id', _deviceId!);
    }
    _clientId = prefs.getString('client_id');
    if (_clientId == null || !_clientId!.contains(':')) {
      _clientId = _generateMac();
      await prefs.setString('client_id', _clientId!);
    }
  }

  /// Call OTA endpoint to get WebSocket URL and token.
  /// [serverHost] - server IP/hostname (e.g. "192.168.100.2")
  /// [managerPort] - OTA manager port (default 8002)
  Future<OtaResult> requestOta({
    required String serverHost,
    int managerPort = 8002,
  }) async {
    await _ensureIds();

    final url = Uri.parse('http://$serverHost:$managerPort/xiaozhi/ota/');
    final response = await http.post(
      url,
      headers: {
        'Device-Id': _deviceId!,
        'Client-Id': _clientId!,
        'Content-Type': 'application/json',
        'User-Agent': 'xiaozhi-voice-app/1.0.0 (${Platform.operatingSystem}; ${Platform.operatingSystemVersion})',
      },
      body: jsonEncode({
        'board': {
          'type': 'flutter-app',
          'platform': Platform.operatingSystem,
        },
        'application': {'version': '1.0.0'},
      }),
    ).timeout(const Duration(seconds: 10));

    if (response.statusCode != 200) {
      throw Exception('OTA 请求失败: HTTP ${response.statusCode}');
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return OtaResult.fromJson(json);
  }
}
