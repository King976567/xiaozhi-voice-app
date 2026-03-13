# 小智语音助手部署说明

## 架构
```
Flutter App（安卓）
  ↓ WebSocket ws://Mac mini IP:8765/ws
适配器 Docker（NAS 群晖 x86）
  ↓ 火山引擎 ASR
  ↓ OpenClaw Gateway（Mac mini:18789）
  ↓ 火山引擎 TTS
```

## 第一步：配置火山引擎凭证

编辑 `xiaozhi-adapter/config.yaml`：

```yaml
volcengine:
  asr:
    app_id: "你的 ASR AppID"
    token: "你的 ASR Token"
  tts:
    app_id: "你的 TTS AppID"
    token: "你的 TTS Token"
    voice_type: "zh_female_qingxin"  # 可换其他音色

openclaw:
  gateway_url: "http://192.168.100.2:18789"  # Mac mini 的 IP
```

火山引擎控制台：https://console.volcengine.com/speech/app

## 第二步：部署适配器到 NAS

1. 把 `xiaozhi-adapter/` 目录上传到群晖 NAS
2. SSH 到 NAS，进入目录：
   ```bash
   cd /path/to/xiaozhi-adapter
   docker-compose up -d
   ```
3. 验证：`curl http://NAS_IP:8765/health`

## 第三步：编译 Flutter App

在 Mac 或 Windows 上安装 Flutter SDK：
https://flutter.dev/docs/get-started/install

```bash
cd xiaozhi-voice-app
flutter pub get
flutter build apk --release
```

APK 在 `build/app/outputs/flutter-apk/app-release.apk`

## 第四步：App 配置

安装 APK 后，进入 App 设置页面，填入：
```
ws://NAS_IP:8765
```
（NAS 的局域网 IP + 8765 端口）

## 音色列表（TTS voice_type）
- zh_female_qingxin（清新女声，默认）
- zh_male_rap（说唱男声）
- zh_female_meiyan（魅雅女声）
- BV700_V2_streaming（专业女声）

完整列表：https://www.volcengine.com/docs/6561/97465
