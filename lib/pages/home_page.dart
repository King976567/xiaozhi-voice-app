import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/xiaozhi_protocol.dart';
import '../services/audio_service.dart';
import '../services/pcm_player.dart';
import '../services/ota_service.dart';

enum VoiceMode { continuous, pushToTalk }

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with TickerProviderStateMixin
    implements XiaozhiProtocolListener {
  XiaozhiProtocol? _protocol;
  final AudioService _audio = AudioService();
  final PcmPlayer _pcmPlayer = PcmPlayer();
  final OtaService _otaService = OtaService();

  XiaozhiConnectionState _connState = XiaozhiConnectionState.disconnected;
  VoiceMode _mode = VoiceMode.continuous;
  final List<ChatMessage> _messages = [];
  String _sttPreview = '';

  String _serverHost = '192.168.100.2';
  int _otaPort = 8002;
  int _wsPort = 8000;

  String? _activationCode;

  bool _isRecording = false;
  bool _isTtsSpeaking = false;
  bool _ttsEnabled = true;
  bool _showTextInput = false;
  bool _isMuted = false;
  bool _isButtonPressed = false;
  double _energy = 0;
  DateTime? _lastEnergyUpdate;

  // Continuous mode VAD
  bool _utteranceStarted = false;
  final List<Uint8List> _preBuffer = [];
  static const int _preBufferMaxFrames = 5;
  int _silenceMs = 800;
  double _energyThreshold = 300.0;
  DateTime? _speechStart;
  DateTime? _silenceStart;

  final TextEditingController _textController = TextEditingController();
  late AnimationController _pulseController;
  final ScrollController _scrollController = ScrollController();
  StreamSubscription? _pcmSub;
  Timer? _idleTimer;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 700),
    )..repeat(reverse: true);
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    String host = prefs.getString('server_host') ?? '';
    int otaPort = prefs.getInt('ota_port') ?? 8002;
    int wsPort = prefs.getInt('ws_port') ?? 8000;

    // Migrate from old format
    if (host.isEmpty) {
      final oldUrl = prefs.getString('server_url') ?? 'ws://192.168.100.2:8000';
      final uri = Uri.tryParse(oldUrl);
      host = uri?.host.isNotEmpty == true ? uri!.host : '192.168.100.2';
      if (uri != null && uri.port != 0) wsPort = uri.port;
      await prefs.setString('server_host', host);
      await prefs.setInt('ota_port', otaPort);
      await prefs.setInt('ws_port', wsPort);
    }

    final modeStr = prefs.getString('voice_mode') ?? 'continuous';
    setState(() {
      _serverHost = host;
      _otaPort = otaPort;
      _wsPort = wsPort;
      _mode = modeStr == 'pushToTalk' ? VoiceMode.pushToTalk : VoiceMode.continuous;
      _silenceMs = prefs.getInt('silence_ms') ?? 800;
      _energyThreshold = prefs.getDouble('energy_threshold') ?? 300.0;
    });
    _initProtocol();
  }

  void _initProtocol() {
    _protocol?.dispose();
    _protocol = XiaozhiProtocol();
    _protocol!.listener = this;
    _protocol!.onReconnectNeeded = _refreshOtaToken;

    _pcmSub?.cancel();
    _pcmSub = _audio.pcmPlaybackStream.listen((pcm) {
      if (_ttsEnabled) _pcmPlayer.writePcm(pcm);
    });

    if (_mode == VoiceMode.continuous) _connectWithOta();
  }

  Future<void> _connectWithOta() async {
    setState(() => _activationCode = null);
    try {
      await _audio.initOpusCodec();
      final ota = await _otaService.requestOta(
        serverHost: _serverHost, managerPort: _otaPort,
      );
      if (ota.hasActivation) {
        setState(() => _activationCode = ota.activationCode);
        _addMessage('system', '设备未绑定，请在智控台输入验证码: ${ota.activationCode}');
      }
      if (ota.hasWebSocket) {
        _protocol!.configure(
          wsUrl: ota.websocketUrl!,
          token: ota.token!,
          deviceId: _otaService.deviceId!,
          clientId: _otaService.clientId!,
        );
        await _protocol!.connect();
      } else {
        _showSnack('OTA 响应缺少 WebSocket 信息');
      }
    } catch (e) {
      _showSnack('连接失败：$e');
    }
  }

  Future<void> _refreshOtaToken() async {
    try {
      final ota = await _otaService.requestOta(
        serverHost: _serverHost, managerPort: _otaPort,
      );
      if (ota.hasWebSocket) {
        _protocol?.configure(
          wsUrl: ota.websocketUrl!,
          token: ota.token!,
          deviceId: _otaService.deviceId!,
          clientId: _otaService.clientId!,
        );
      }
      if (ota.hasActivation && mounted) {
        setState(() => _activationCode = ota.activationCode);
      }
    } catch (_) {}
  }

  // ── Protocol Listener ──

  @override
  void onConnectionStateChanged(XiaozhiConnectionState state) {
    if (!mounted) return;
    setState(() => _connState = state);
    if (state == XiaozhiConnectionState.connected &&
        _mode == VoiceMode.continuous && !_isMuted) {
      _startContinuousListening();
    }
  }

  @override
  void onHandshakeComplete(String sessionId, ServerAudioParams audioParams) {
    _audio.configurePlayback(
      sampleRate: audioParams.sampleRate, channels: audioParams.channels,
    );
    _pcmPlayer.init(
      sampleRate: audioParams.sampleRate, channels: audioParams.channels,
    );
  }

  @override
  void onSttText(String text) {
    if (!mounted) return;
    setState(() => _sttPreview = text);
    _addMessage('user', text);
  }

  @override
  void onTtsStateChanged(String state, {String? text}) {
    if (!mounted) return;
    switch (state) {
      case 'start':
        setState(() => _isTtsSpeaking = true);
        if (_ttsEnabled) _pcmPlayer.play();
      case 'stop':
        setState(() => _isTtsSpeaking = false);
        _audio.resetDecoder();
        if (_ttsEnabled) _pcmPlayer.stop();
        if (_mode == VoiceMode.continuous && !_isMuted &&
            _protocol?.isConnected == true) {
          _startContinuousListening();
        }
      case 'sentence_start':
        if (text != null && text.isNotEmpty) _addMessage('assistant', text);
    }
  }

  @override
  void onLlmEmotion(String emotion, String text) {
    // Skip: message will be added via onTtsStateChanged(sentence_start)
  }

  @override
  void onAudioData(Uint8List data) => _audio.decodeOpusPacket(data);

  @override
  void onServerMessage(String text) {
    if (!mounted) return;
    _addMessage('system', text);
  }

  void _addMessage(String role, String text) {
    setState(() {
      _messages.insert(0, ChatMessage(role: role, text: text, time: DateTime.now()));
      if (role == 'user') _sttPreview = '';
    });
  }

  // ── Continuous Mode ──

  Future<void> _startContinuousListening() async {
    if (_isRecording || _isMuted) return;
    try {
      _audio.onEncodedFrame = _onContinuousEncodedFrame;
      _audio.onRawEnergy = (e) {
        final now = DateTime.now();
        if (_lastEnergyUpdate == null || now.difference(_lastEnergyUpdate!).inMilliseconds > 100) {
          _lastEnergyUpdate = now;
          if (mounted) setState(() => _energy = e);
        }
        _handleVadEnergy(e);
      };
      _utteranceStarted = false;
      _speechStart = null;
      _silenceStart = null;
      _preBuffer.clear();
      await _audio.startRecording();
      setState(() => _isRecording = true);
    } catch (e) {
      _showSnack('录音失败：$e');
    }
  }

  void _handleVadEnergy(double energy) {
    final now = DateTime.now();
    if (energy > _energyThreshold) {
      _silenceStart = null;
      _speechStart ??= now;
      if (!_utteranceStarted &&
          now.difference(_speechStart!).inMilliseconds > 200) {
        _utteranceStarted = true;
        if (_isTtsSpeaking) _abort();
        _protocol?.sendListenStart(mode: 'auto');
        for (final frame in _preBuffer) {
          _protocol?.sendAudioData(frame);
        }
        _preBuffer.clear();
        _resetIdleTimer();
      }
    } else if (_utteranceStarted) {
      _silenceStart ??= now;
      if (now.difference(_silenceStart!).inMilliseconds > _silenceMs) {
        _utteranceStarted = false;
        _speechStart = null;
        _silenceStart = null;
        _protocol?.sendListenStop();
        _resetIdleTimer();
      }
    }
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(seconds: 30), () {
      if (_isRecording && !_utteranceStarted && _mode == VoiceMode.continuous) {
        _stopContinuousListening();
      }
    });
  }

  Future<void> _stopContinuousListening() async {
    if (!_isRecording) return;
    _idleTimer?.cancel();
    if (_utteranceStarted) {
      _utteranceStarted = false;
      _protocol?.sendListenStop();
    }
    await _audio.stopRecording();
    _preBuffer.clear();
    setState(() => _isRecording = false);
  }

  void _onContinuousEncodedFrame(Uint8List opusFrame) {
    if (_utteranceStarted && !_isMuted) {
      _protocol?.sendAudioData(opusFrame);
    } else {
      if (_preBuffer.length >= _preBufferMaxFrames) _preBuffer.removeAt(0);
      _preBuffer.add(opusFrame);
    }
  }

  // ── Push-to-Talk ──

  Future<void> _onButtonDown() async {
    if (_isButtonPressed) return;
    setState(() { _isButtonPressed = true; _sttPreview = ''; });
    try {
      if (!(_protocol?.isConnected ?? false)) {
        await _connectWithOta();
        await Future.delayed(const Duration(milliseconds: 500));
        if (!(_protocol?.isConnected ?? false)) {
          setState(() => _isButtonPressed = false);
          _showSnack('未连接到服务器');
          return;
        }
      }
      if (_isTtsSpeaking) _abort();
      _audio.onEncodedFrame = (frame) => _protocol?.sendAudioData(frame);
      _audio.onRawEnergy = (e) { if (mounted) setState(() => _energy = e); };
      _protocol?.sendListenStart(mode: 'manual');
      await _audio.startRecording();
      setState(() => _isRecording = true);
    } catch (e) {
      setState(() => _isButtonPressed = false);
      _showSnack('录音失败：$e');
    }
  }

  Future<void> _onButtonUp() async {
    if (!_isButtonPressed) return;
    setState(() => _isButtonPressed = false);
    if (_isRecording) {
      await _audio.stopRecording();
      _protocol?.sendListenStop();
      setState(() => _isRecording = false);
    }
  }

  // ── Common ──

  void _abort() {
    _protocol?.sendAbort();
    _pcmPlayer.stop();
    _audio.resetDecoder();
    setState(() => _isTtsSpeaking = false);
  }

  void _toggleMute() {
    setState(() => _isMuted = !_isMuted);
    if (_isMuted) {
      _stopContinuousListening();
    } else if (_mode == VoiceMode.continuous && _protocol?.isConnected == true) {
      _startContinuousListening();
    }
  }

  Future<void> _sendTextMessage() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    _textController.clear();
    if (!(_protocol?.isConnected ?? false)) {
      _showSnack('未连接到服务器');
      return;
    }
    _protocol?.sendTextMessage(text);
    _addMessage('user', text);
  }

  void _toggleTts() {
    setState(() => _ttsEnabled = !_ttsEnabled);
    if (!_ttsEnabled) _pcmPlayer.stop();
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red[700]),
    );
  }

  // ── UI ──

  bool get _isWsConnected =>
      _connState == XiaozhiConnectionState.connected ||
      _connState == XiaozhiConnectionState.listening ||
      _connState == XiaozhiConnectionState.speaking;

  String _stateLabel() {
    if (_activationCode != null) return '验证码: $_activationCode';
    if (_mode == VoiceMode.pushToTalk) {
      if (_isButtonPressed) return '松开发送';
      if (_isTtsSpeaking) return '播放中...';
      switch (_connState) {
        case XiaozhiConnectionState.disconnected: return '按住说话';
        case XiaozhiConnectionState.connecting:   return '连接中...';
        case XiaozhiConnectionState.connected:    return '按住说话';
        case XiaozhiConnectionState.listening:    return '录音中...';
        case XiaozhiConnectionState.speaking:     return '播放中...';
        case XiaozhiConnectionState.error:        return '出错了，点击重试';
      }
    } else {
      if (_isMuted) return '已静音';
      if (_isTtsSpeaking) return '播放中（说话可打断）';
      switch (_connState) {
        case XiaozhiConnectionState.disconnected: return '连接中...';
        case XiaozhiConnectionState.connecting:   return '连接中...';
        case XiaozhiConnectionState.connected:    return '聆听中...';
        case XiaozhiConnectionState.listening:    return '聆听中...';
        case XiaozhiConnectionState.speaking:     return '播放中（说话可打断）';
        case XiaozhiConnectionState.error:        return '出错了，点击重连';
      }
    }
  }

  Color _stateColor() {
    if (_isMuted) return Colors.grey;
    if (_isRecording && _mode == VoiceMode.pushToTalk) return Colors.red[600]!;
    if (_isTtsSpeaking) return Colors.green[600]!;
    switch (_connState) {
      case XiaozhiConnectionState.connected:
      case XiaozhiConnectionState.listening:
        return const Color(0xFF4A90E2);
      case XiaozhiConnectionState.speaking:
        return Colors.green[600]!;
      case XiaozhiConnectionState.error:
        return Colors.red[900]!;
      default:
        return const Color(0xFF4A90E2);
    }
  }

  IconData _stateIcon() {
    if (_isMuted) return Icons.mic_off;
    if (_isRecording) return Icons.mic;
    if (_isTtsSpeaking) return Icons.volume_up;
    switch (_connState) {
      case XiaozhiConnectionState.listening: return Icons.hearing;
      default: return Icons.mic_none;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1A1A2E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF16213E),
        title: Row(children: [
          const Text('小智', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(8)),
            child: Text(_mode == VoiceMode.continuous ? '连续' : '按键',
              style: const TextStyle(color: Colors.white54, fontSize: 11)),
          ),
        ]),
        actions: [
          IconButton(
            icon: Icon(_ttsEnabled ? Icons.volume_up : Icons.volume_off,
              color: _ttsEnabled ? Colors.white70 : Colors.grey),
            onPressed: _toggleTts,
            tooltip: _ttsEnabled ? '关闭语音回复' : '开启语音回复',
          ),
          IconButton(
            icon: Icon(Icons.keyboard, color: _showTextInput ? Colors.white : Colors.white38),
            onPressed: () => setState(() => _showTextInput = !_showTextInput),
            tooltip: '文字输入',
          ),
          IconButton(
            icon: Icon(_isWsConnected ? Icons.wifi : Icons.wifi_off,
              color: _isWsConnected ? Colors.greenAccent : Colors.grey),
            onPressed: () async {
              if (_isWsConnected) {
                if (_isRecording) await _audio.stopRecording();
                _protocol?.disconnect();
                setState(() => _isRecording = false);
              } else {
                _connectWithOta();
              }
            },
            tooltip: _isWsConnected ? '断开连接' : '重新连接',
          ),
          IconButton(
            icon: const Icon(Icons.settings, color: Colors.white70),
            onPressed: () async {
              if (_isRecording) {
                await _audio.stopRecording();
                setState(() => _isRecording = false);
              }
              await Navigator.pushNamed(context, '/settings');
              _loadSettings();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          // Activation banner
          if (_activationCode != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              color: Colors.orange[800],
              child: Row(children: [
                const Icon(Icons.warning_amber, color: Colors.white, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text(
                  '设备未绑定 — 请在智控台输入验证码: $_activationCode',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                )),
              ]),
            ),

          // Messages
          Expanded(
            child: _messages.isEmpty
                ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(_stateIcon(), size: 64, color: Colors.white24),
                    const SizedBox(height: 16),
                    Text(_mode == VoiceMode.continuous ? '开始说话吧' : '按住下方按钮开始对话',
                      style: const TextStyle(color: Colors.white38, fontSize: 16)),
                  ]))
                : ListView.builder(
                    controller: _scrollController,
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    itemCount: _messages.length,
                    itemBuilder: (ctx, i) => _Bubble(message: _messages[i]),
                  ),
          ),

          // STT preview
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            height: _sttPreview.isNotEmpty ? 44 : 0,
            color: Colors.black38,
            child: _sttPreview.isNotEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Row(children: [
                      const Icon(Icons.hearing, size: 14, color: Colors.white38),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_sttPreview,
                        style: const TextStyle(color: Colors.white60, fontSize: 13),
                        overflow: TextOverflow.ellipsis)),
                    ]),
                  )
                : null,
          ),

          // Energy bar
          if (_mode == VoiceMode.continuous && !_isMuted)
            Container(
              height: 4, margin: const EdgeInsets.symmetric(horizontal: 40),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: (_energy / 3000).clamp(0.0, 1.0),
                  backgroundColor: Colors.white10,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    _energy > _energyThreshold ? Colors.greenAccent : Colors.white24),
                ),
              ),
            ),

          // Status
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Text(_stateLabel(),
              style: TextStyle(
                color: _activationCode != null ? Colors.orange : Colors.white38,
                fontSize: _activationCode != null ? 18 : 13,
                fontWeight: _activationCode != null ? FontWeight.bold : FontWeight.normal,
              )),
          ),

          // Text input
          if (_showTextInput)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              color: const Color(0xFF16213E),
              child: Row(children: [
                Expanded(child: TextField(
                  controller: _textController,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  decoration: const InputDecoration(
                    hintText: '输入文字消息...',
                    hintStyle: TextStyle(color: Colors.white38),
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  onSubmitted: (_) => _sendTextMessage(),
                )),
                IconButton(
                  icon: const Icon(Icons.send, color: Color(0xFF4A90E2)),
                  onPressed: _sendTextMessage,
                ),
              ]),
            ),

          // Bottom button
          Padding(
            padding: const EdgeInsets.only(bottom: 40),
            child: _mode == VoiceMode.continuous
                ? _buildContinuousButton()
                : _buildPushToTalkButton(),
          ),
        ],
      ),
    );
  }

  Widget _buildContinuousButton() {
    final color = _stateColor();
    final shouldAnimate = (_isRecording && !_isMuted && _utteranceStarted) || _isTtsSpeaking;
    return GestureDetector(
      onTap: () {
        if (_isTtsSpeaking) { _abort(); }
        else { _toggleMute(); }
      },
      child: shouldAnimate
          ? AnimatedBuilder(
              animation: _pulseController,
              builder: (ctx, _) {
                final scale = 1.0 + _pulseController.value * 0.08;
                return Transform.scale(
                  scale: scale,
                  child: _buildButtonContainer(color),
                );
              },
            )
          : _buildButtonContainer(color),
    );
  }

  Widget _buildButtonContainer(Color color) {
    return Container(
      width: 96, height: 96,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: _isMuted ? Colors.grey[800] : color,
        boxShadow: [BoxShadow(
          color: (_isMuted ? Colors.grey : color).withOpacity(0.35),
          blurRadius: 24, spreadRadius: 4,
        )],
      ),
      child: Icon(
        _isTtsSpeaking ? Icons.stop : (_isMuted ? Icons.mic_off : _stateIcon()),
        color: Colors.white, size: 40),
    );
  }

  Widget _buildPushToTalkButton() {
    final isActive = _isButtonPressed || _isRecording;
    final color = isActive ? Colors.red[600]! : _stateColor();
    final shouldAnimate = isActive || _isTtsSpeaking;
    return GestureDetector(
      onTapDown: _isTtsSpeaking ? null : (_) => _onButtonDown(),
      onTapUp: (_) => _onButtonUp(),
      onTapCancel: () => _onButtonUp(),
      onTap: _isTtsSpeaking ? _abort : null,
      child: shouldAnimate
          ? AnimatedBuilder(
              animation: _pulseController,
              builder: (ctx, _) {
                final scale = 1.0 + _pulseController.value * 0.08;
                return Transform.scale(
                  scale: scale,
                  child: _buildPttContainer(color, isActive),
                );
              },
            )
          : _buildPttContainer(color, isActive),
    );
  }

  Widget _buildPttContainer(Color color, bool isActive) {
    return Container(
      width: 96, height: 96,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: _isTtsSpeaking ? Colors.green[600] : color,
        boxShadow: [BoxShadow(
          color: (_isTtsSpeaking ? Colors.green[600]! : color).withOpacity(0.45),
          blurRadius: 24, spreadRadius: 4,
        )],
      ),
      child: Icon(
        _isTtsSpeaking ? Icons.stop : (isActive ? Icons.mic : Icons.mic_none),
        color: Colors.white, size: 40),
    );
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _scrollController.dispose();
    _textController.dispose();
    _pcmSub?.cancel();
    _idleTimer?.cancel();
    _audio.dispose();
    _pcmPlayer.dispose();
    _protocol?.dispose();
    super.dispose();
  }
}

class _Bubble extends StatelessWidget {
  final ChatMessage message;
  const _Bubble({required this.message});

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    final isSystem = message.role == 'system';
    if (isSystem) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.orange.withOpacity(0.15),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.orange.withOpacity(0.3)),
        ),
        child: Text(message.text,
          style: const TextStyle(color: Colors.orange, fontSize: 13, height: 1.4),
          textAlign: TextAlign.center),
      );
    }
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        decoration: BoxDecoration(
          color: isUser ? const Color(0xFF4A90E2) : const Color(0xFF2D2D44),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(18), topRight: const Radius.circular(18),
            bottomLeft: Radius.circular(isUser ? 18 : 4),
            bottomRight: Radius.circular(isUser ? 4 : 18),
          ),
        ),
        child: Text(message.text,
          style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4)),
      ),
    );
  }
}
