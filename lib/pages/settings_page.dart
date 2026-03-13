import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum VoiceMode { continuous, pushToTalk }

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _hostController = TextEditingController();
  final _otaPortController = TextEditingController();
  final _wsPortController = TextEditingController();
  VoiceMode _mode = VoiceMode.continuous;
  int _silenceMs = 800;
  double _energyThreshold = 300.0;
  String _deviceId = '';
  bool _showAdvanced = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _hostController.text = prefs.getString('server_host') ?? '192.168.100.2';
      _otaPortController.text = (prefs.getInt('ota_port') ?? 8002).toString();
      _wsPortController.text = (prefs.getInt('ws_port') ?? 8000).toString();
      final modeStr = prefs.getString('voice_mode') ?? 'continuous';
      _mode = modeStr == 'pushToTalk' ? VoiceMode.pushToTalk : VoiceMode.continuous;
      _silenceMs = prefs.getInt('silence_ms') ?? 800;
      _energyThreshold = prefs.getDouble('energy_threshold') ?? 300.0;
      _deviceId = prefs.getString('device_id') ?? '未生成';
    });
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_host', _hostController.text.trim());
    await prefs.setInt('ota_port', int.tryParse(_otaPortController.text.trim()) ?? 8002);
    await prefs.setInt('ws_port', int.tryParse(_wsPortController.text.trim()) ?? 8000);
    await prefs.setString('voice_mode', _mode == VoiceMode.continuous ? 'continuous' : 'pushToTalk');
    await prefs.setInt('silence_ms', _silenceMs);
    await prefs.setDouble('energy_threshold', _energyThreshold);

    // Migrate: remove old server_url key
    await prefs.remove('server_url');

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已保存，返回后生效')),
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text('服务器地址', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: _hostController,
            decoration: const InputDecoration(
              hintText: '192.168.100.2',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.dns),
              labelText: '服务器 IP',
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '小智服务器的 IP 地址或域名',
            style: TextStyle(color: Colors.grey, fontSize: 12),
          ),

          const SizedBox(height: 12),
          GestureDetector(
            onTap: () => setState(() => _showAdvanced = !_showAdvanced),
            child: Row(
              children: [
                Icon(
                  _showAdvanced ? Icons.expand_less : Icons.expand_more,
                  color: Colors.grey, size: 20,
                ),
                const SizedBox(width: 4),
                const Text('高级端口设置', style: TextStyle(color: Colors.grey, fontSize: 13)),
              ],
            ),
          ),

          if (_showAdvanced) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _otaPortController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'OTA 端口',
                      hintText: '8002',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _wsPortController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'WebSocket 端口',
                      hintText: '8000',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              '默认 OTA: 8002, WebSocket: 8000（通常无需修改）',
              style: TextStyle(color: Colors.grey, fontSize: 11),
            ),
          ],

          const SizedBox(height: 32),
          const Divider(),
          const SizedBox(height: 16),

          const Text('对话模式', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),

          RadioListTile<VoiceMode>(
            title: const Text('🔄 连续对话模式'),
            subtitle: const Text('自动检测说话，免按键（类似小爱同学）'),
            value: VoiceMode.continuous,
            groupValue: _mode,
            onChanged: (v) => setState(() => _mode = v!),
          ),

          RadioListTile<VoiceMode>(
            title: const Text('🎙️ 按住说话模式'),
            subtitle: const Text('按住按钮录音，松开发送（安全模式）'),
            value: VoiceMode.pushToTalk,
            groupValue: _mode,
            onChanged: (v) => setState(() => _mode = v!),
          ),

          if (_mode == VoiceMode.continuous) ...[
            const SizedBox(height: 24),
            const Divider(),
            const SizedBox(height: 16),
            const Text('VAD 参数（连续模式）', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),

            Text('静音判定时间：${_silenceMs}ms', style: const TextStyle(fontSize: 14)),
            Slider(
              value: _silenceMs.toDouble(),
              min: 500,
              max: 1500,
              divisions: 10,
              label: '${_silenceMs}ms',
              onChanged: (v) => setState(() => _silenceMs = v.toInt()),
            ),
            const Text(
              '停止说话后多久自动发送（推荐 800ms）',
              style: TextStyle(color: Colors.grey, fontSize: 11),
            ),

            const SizedBox(height: 16),

            Text('能量阈值：${_energyThreshold.toInt()}', style: const TextStyle(fontSize: 14)),
            Slider(
              value: _energyThreshold,
              min: 100,
              max: 800,
              divisions: 14,
              label: _energyThreshold.toInt().toString(),
              onChanged: (v) => setState(() => _energyThreshold = v),
            ),
            const Text(
              '声音检测灵敏度（低灵敏 100 / 中 300 / 高 600）',
              style: TextStyle(color: Colors.grey, fontSize: 11),
            ),
          ],

          const SizedBox(height: 32),
          const Divider(),
          const SizedBox(height: 16),

          const Text('设备信息', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          ListTile(
            leading: const Icon(Icons.perm_device_info),
            title: const Text('Device ID'),
            subtitle: Text(_deviceId, style: const TextStyle(fontSize: 12)),
          ),

          const SizedBox(height: 32),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _save,
              child: const Text('保存'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _hostController.dispose();
    _otaPortController.dispose();
    _wsPortController.dispose();
    super.dispose();
  }
}
