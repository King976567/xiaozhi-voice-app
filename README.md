# 小智语音助手 App

[![GitHub](https://img.shields.io/badge/GitHub-xiaozhi--voice--app-blue?logo=github)](https://github.com/King976567/xiaozhi-voice-app)
[![Flutter](https://img.shields.io/badge/Flutter-3.x-blue?logo=flutter)](https://flutter.dev)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

小智语音助手的 Flutter Android 客户端，支持语音对话、文字输入、语音回复开关等功能。

## 特性

- ✅ **语音对话**：连续对话模式 / 按住说话模式
- ✅ **文字输入**：支持文字消息发送（⌨️ 按钮）
- ✅ **语音开关**：可关闭语音回复，只显示文字（🔊 按钮）
- ✅ **VAD 参数**：可调节静音判定时间、能量阈值
- ✅ **连接管理**：支持小智 Server 连接（OTA 流程）
- ✅ **设备管理**：自动生成 Device ID，支持设备绑定

## 架构

```
App (Android) → 小智 Server (NAS, ASR/TTS)
                      ↓
              OpenClaw Adapter (协议转换)
                      ↓
              OpenClaw Gateway (LLM)
```

## 快速开始

### 环境要求

- Flutter 3.x
- Android Studio
- Android 5.0+ (API 21+)

### 安装依赖

```bash
flutter pub get
```

### 编译 APK

```bash
# Debug APK
flutter build apk --debug

# Release APK
flutter build apk --release

# 输出位置
# build/app/outputs/flutter-apk/app-release.apk
```

### 运行

```bash
# Android 模拟器
flutter run

# 真机
flutter run -d <device-id>
```

## 配置

在 App 设置页配置：

- **服务器 IP**：小智 Server 的 IP（如 `192.168.100.2`）
- **OTA 端口**：默认 `8002`
- **WebSocket 端口**：默认 `8000`

高级设置（通常无需修改）：
- **对话模式**：连续对话 / 按住说话
- **VAD 参数**：静音判定时间、能量阈值

## 项目结构

```
lib/
├── main.dart                    # 入口
├── pages/
│   ├── home_page.dart          # 主页（对话界面）
│   └── settings_page.dart      # 设置页
└── services/
    ├── xiaozhi_protocol.dart   # 小智协议实现
    ├── audio_service.dart      # 音频录制/播放
    ├── pcm_player.dart         # PCM 播放器
    └── ota_service.dart        # OTA 设备注册
```

## 功能说明

### 语音对话

**连续对话模式**：
- 自动检测说话（VAD）
- 免按键，像小爱同学一样
- 可调节灵敏度

**按住说话模式**：
- 按住按钮录音
- 松开发送
- 更精确控制

### 文字输入

点击 ⌨️ 按钮切换文字输入框，支持：
- 文字消息发送
- 回车发送
- 历史记录

### 语音开关

点击 🔊 按钮控制语音回复：
- 开启：播放 TTS 音频
- 关闭：只显示文字回复

## 相关项目

- [xiaozhi-esp32](https://github.com/78/xiaozhi-esp32) - 小智 ESP32 固件
- [xiaozhi-esp32-server](https://github.com/xinnan-tech/xiaozhi-esp32-server) - 小智后端
- [xiaozhi-openclaw-adapter](https://github.com/King976567/xiaozhi-openclaw-adapter) - OpenClaw 适配器

## 许可证

MIT License

## 更新日志

### [1.0.0] - 2026-03-13

- 初始版本
- 支持语音对话（连续/按住模式）
- 支持文字输入
- 支持语音回复开关
- 支持 VAD 参数调节
- 支持小智 Server 连接
