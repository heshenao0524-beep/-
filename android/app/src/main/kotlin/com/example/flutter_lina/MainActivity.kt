package com.example.flutter_lina

import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.Ringtone
import android.media.RingtoneManager
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        routeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "lina/audio_route"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val voiceComm = call.argument<Boolean>("voiceCommunication") ?: true
                        result.success(startAutoRoute(voiceComm))
                    }
                    "stop" -> {
                        stopAutoRoute()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "lina/system_settings"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                // Capability query only; does not create or start a recorder.
                "minVoiceInputBytes" -> result.success(AudioRecord.getMinBufferSize(
                    16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
                ))
                "openStorageSettings" -> {
                    if (openStorageSettings()) {
                        result.success(null)
                    } else {
                        result.error("UNAVAILABLE", "无法打开系统存储设置", null)
                    }
                }
                "startRingtone" -> result.success(startRingtone())
                "stopRingtone" -> {
                    stopRingtone()
                    result.success(null)
                }
                "playHangUp" -> result.success(playHangUp())
                "setSpeakerphone" -> {
                    val on = call.argument<Boolean>("on") ?: true
                    result.success(setSpeakerphone(on))
                }
                "startRingback" -> result.success(startRingback())
                "stopRingback" -> {
                    stopRingback()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private var ringtone: Ringtone? = null

    /**
     * 应用内来电响铃：用手机当前的来电铃声，按铃声音量播放，循环到被停止。
     * 静音或振动模式下系统不会出声，这和真电话一致。
     */
    private fun startRingtone(): Boolean {
        stopRingtone()
        return try {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            val r = RingtoneManager.getRingtone(this, uri) ?: return false
            r.audioAttributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) r.isLooping = true
            r.play()
            ringtone = r
            true
        } catch (ignored: Exception) {
            false
        }
    }

    private fun stopRingtone() {
        try {
            ringtone?.stop()
        } catch (ignored: Exception) {
        }
        ringtone = null
    }

    /** 挂断音：“嘟、嘟、嘟”忙音约 1.2 秒，按通话音量。 */
    private fun playHangUp(): Boolean {
        return try {
            val t = ToneGenerator(AudioManager.STREAM_VOICE_CALL, 80)
            t.startTone(ToneGenerator.TONE_SUP_BUSY, 1200)
            // 放完再释放；不能马上释放，否则声音会被掐断。
            android.os.Handler(mainLooper).postDelayed({ t.release() }, 1500)
            true
        } catch (ignored: Exception) {
            false
        }
    }

    /**
     * 通话中切换外放和听筒。通话模式下默认走听筒，外放要显式打开。
     * 安卓 12 起用 setCommunicationDevice，老版本用 isSpeakerphoneOn。
     */
    @Suppress("DEPRECATION")
    private fun setSpeakerphone(on: Boolean): Boolean {
        return try {
            val am = getSystemService(AUDIO_SERVICE) as AudioManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (on) {
                    val speaker = am.availableCommunicationDevices.firstOrNull {
                        it.type == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                    } ?: return false
                    am.setCommunicationDevice(speaker)
                } else {
                    val earpiece = am.availableCommunicationDevices.firstOrNull {
                        it.type == android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
                    }
                    if (earpiece != null) am.setCommunicationDevice(earpiece)
                    else am.clearCommunicationDevice()
                    true
                }
            } else {
                am.isSpeakerphoneOn = on
                true
            }
        } catch (ignored: Exception) {
            false
        }
    }

    private var ringback: ToneGenerator? = null

    /** 主动打电话、接通之前的“嘟——嘟——”回铃音，按通话音量播放。 */
    private fun startRingback(): Boolean {
        stopRingback()
        return try {
            val t = ToneGenerator(AudioManager.STREAM_VOICE_CALL, 80)
            t.startTone(ToneGenerator.TONE_SUP_RINGTONE)
            ringback = t
            true
        } catch (ignored: Exception) {
            false
        }
    }

    private fun stopRingback() {
        try {
            ringback?.stopTone()
            ringback?.release()
        } catch (ignored: Exception) {
        }
        ringback = null
    }

    override fun onDestroy() {
        stopAutoRoute()
        stopRingback()
        stopRingtone()
        super.onDestroy()
    }

    // ── 训练 / 通话的声音路由 ─────────────────────────────────
    //
    // 健身房戴耳机：声音和收音都走耳机（耳机麦克风离嘴近，嘈杂也听得清）。
    // 在家不戴耳机：走扬声器外放，不能缩回听筒。中途插拔耳机自动跟随，并告诉 Dart。

    private var routeChannel: MethodChannel? = null
    private var routeCallback: AudioDeviceCallback? = null
    private var lastRoute: String? = null
    private var routeVoiceCommunication: Boolean = true

    private val headsetTypes: Set<Int> by lazy {
        val types = mutableSetOf(
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_USB_HEADSET,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            types.add(AudioDeviceInfo.TYPE_BLE_HEADSET)
        }
        types
    }

    private val mediaHeadsetTypes: Set<Int> by lazy {
        val types = mutableSetOf(
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_USB_HEADSET,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            types.add(AudioDeviceInfo.TYPE_BLE_HEADSET)
            types.add(AudioDeviceInfo.TYPE_BLE_BROADCAST)
        }
        types
    }

    private fun startAutoRoute(voiceCommunication: Boolean): String {
        val am = getSystemService(AUDIO_SERVICE) as AudioManager
        routeVoiceCommunication = voiceCommunication
        volumeControlStream = if (voiceCommunication) {
            AudioManager.STREAM_VOICE_CALL
        } else {
            AudioManager.STREAM_MUSIC
        }
        if (routeCallback == null) {
            val callback = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                    reapplyRoute()
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
                    reapplyRoute()
                }
            }
            try {
                am.registerAudioDeviceCallback(callback, Handler(mainLooper))
                routeCallback = callback
            } catch (ignored: Exception) {
            }
        }
        val route = applyAutoRoute()
        lastRoute = route
        return route
    }

    private fun reapplyRoute() {
        if (routeCallback == null) return
        val route = applyAutoRoute()
        if (route != lastRoute) {
            lastRoute = route
            routeChannel?.invokeMethod("changed", route)
        }
    }

    /** 有耳机走耳机，没有耳机走扬声器。返回 headset / speaker / unknown。 */
    @Suppress("DEPRECATION")
    private fun applyAutoRoute(): String {
        return try {
            val am = getSystemService(AUDIO_SERVICE) as AudioManager
            if (!routeVoiceCommunication) {
                // 训练带练走系统普通媒体外放（MODE_NORMAL + STREAM_MUSIC）：不进系统通话模式，保证远距离外放大音量。
                if (am.mode == AudioManager.MODE_IN_COMMUNICATION) {
                    am.mode = AudioManager.MODE_NORMAL
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    if (am.communicationDevice != null) am.clearCommunicationDevice()
                } else if (am.isSpeakerphoneOn) {
                    am.isSpeakerphoneOn = false
                }
                val outputs = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                val hasHeadset = outputs.any { it.type in mediaHeadsetTypes }
                return if (hasHeadset) "headset" else "speaker"
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val devices = am.availableCommunicationDevices
                val headset = devices.firstOrNull { it.type in headsetTypes }
                if (headset != null) {
                    if (am.communicationDevice?.id == headset.id || am.setCommunicationDevice(headset)) "headset" else "unknown"
                } else {
                    val speaker = devices.firstOrNull {
                        it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                    }
                    if (speaker != null && (am.communicationDevice?.id == speaker.id || am.setCommunicationDevice(speaker))) "speaker" else "unknown"
                }
            } else {
                // 老系统：蓝牙耳机的通话链路由录音插件自己拉起（manageBluetooth），这里只管别强开外放。
                val outputs = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                val headset = outputs.any {
                    it.type in headsetTypes || it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP
                }
                if (am.isSpeakerphoneOn == headset) am.isSpeakerphoneOn = !headset
                if (headset) "headset" else "speaker"
            }
        } catch (ignored: Exception) {
            "unknown"
        }
    }

    @Suppress("DEPRECATION")
    private fun stopAutoRoute() {
        val am = getSystemService(AUDIO_SERVICE) as AudioManager
        routeCallback?.let {
            try {
                am.unregisterAudioDeviceCallback(it)
            } catch (ignored: Exception) {
            }
        }
        val wasVoiceComm = routeVoiceCommunication
        if (routeCallback == null && lastRoute == null) return
        routeCallback = null
        lastRoute = null
        routeVoiceCommunication = true
        volumeControlStream = AudioManager.STREAM_MUSIC
        try {
            if (wasVoiceComm) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    am.clearCommunicationDevice()
                } else {
                    am.isSpeakerphoneOn = false
                }
                if (am.mode == AudioManager.MODE_IN_COMMUNICATION) {
                    am.mode = AudioManager.MODE_NORMAL
                }
            }
        } catch (ignored: Exception) {
        }
    }

    /**
     * 打开系统的内部存储设置页；不同 ROM 可能没有该页面，逐级回退到系统设置首页。
     */
    private fun openStorageSettings(): Boolean {
        val intents = listOf(
            Intent(Settings.ACTION_INTERNAL_STORAGE_SETTINGS),
            Intent(Settings.ACTION_SETTINGS)
        )
        for (intent in intents) {
            try {
                startActivity(intent)
                return true
            } catch (ignored: Exception) {
                // 当前 ROM 不支持这个入口，尝试下一个
            }
        }
        return false
    }
}
