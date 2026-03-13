package com.example.xiaozhi_voice

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.example.xiaozhi_voice/audio"
    private var audioTrack: AudioTrack? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "init" -> {
                    val sampleRate = call.argument<Int>("sampleRate") ?: 24000
                    val channels = call.argument<Int>("channels") ?: 1
                    initAudioTrack(sampleRate, channels)
                    result.success(null)
                }
                "write" -> {
                    val bytes = call.arguments as ByteArray
                    writeAudio(bytes)
                    result.success(null)
                }
                "play" -> {
                    audioTrack?.play()
                    result.success(null)
                }
                "stop" -> {
                    audioTrack?.apply {
                        pause()
                        flush()
                    }
                    result.success(null)
                }
                "release" -> {
                    audioTrack?.release()
                    audioTrack = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun initAudioTrack(sampleRate: Int, channels: Int) {
        audioTrack?.release()

        val channelConfig = if (channels == 1)
            AudioFormat.CHANNEL_OUT_MONO
        else
            AudioFormat.CHANNEL_OUT_STEREO

        val bufferSize = AudioTrack.getMinBufferSize(
            sampleRate,
            channelConfig,
            AudioFormat.ENCODING_PCM_16BIT
        ) * 2 // Double buffer for smooth playback

        audioTrack = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(sampleRate)
                    .setChannelMask(channelConfig)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build()
            )
            .setBufferSizeInBytes(bufferSize)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
    }

    private fun writeAudio(bytes: ByteArray) {
        audioTrack?.write(bytes, 0, bytes.size)
    }
}
