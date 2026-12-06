package io.github.ashiqiqbal1.tempo

import kotlin.math.log10
import kotlin.math.sqrt

/**
 * What the video call microphone decides without touching Android: whether a
 * start can go ahead, what the recognizer's error codes are called to Dart,
 * and how loud the captured audio is. No android.* class is used here, so it
 * is tested on the JVM (CallMicLogicTest).
 *
 * Keep the answers and error names in step with `call_mic.dart`.
 */
object CallMicLogic {
    /** The audio handed to the recognizer: 16 kHz, mono, 16-bit PCM. */
    const val SAMPLE_RATE = 16_000

    /** Android 13, the first where a recognizer can be given audio. */
    const val MIN_API = 33

    /**
     * Why the video call microphone cannot start, in the words Dart reads, or
     * null when it can. Checked in this order, so the first reason found is
     * the one logged.
     */
    fun refusal(sdk: Int, micAllowed: Boolean, recognitionAvailable: Boolean): String? = when {
        sdk < MIN_API -> "below_api_33"
        !micAllowed -> "mic_unavailable"
        !recognitionAvailable -> "no_service"
        else -> null
    }

    /**
     * What SpeechRecognizer's error [code] is called to Dart: the plugin's own
     * names, so Dart treats a quiet error the same in either mode. An
     * ERROR_NO_MATCH heard over audio that never rose above [QUIET_LEVEL] was
     * silence, and is reported as a speech timeout, as the plugin does.
     */
    fun errorName(code: Int, peakLevel: Float): String = when (code) {
        1 -> "error_network_timeout"
        2 -> "error_network"
        3 -> "error_audio_error"
        4 -> "error_server"
        5 -> "error_client"
        6 -> "error_speech_timeout"
        7 -> if (peakLevel < QUIET_LEVEL) "error_speech_timeout" else "error_no_match"
        8 -> "error_busy"
        9 -> "error_permission"
        10 -> "error_too_many_requests"
        11 -> "error_server_disconnected"
        12 -> "error_language_not_supported"
        13 -> "error_language_unavailable"
        else -> "error_unknown ($code)"
    }

    /** Below this level (the recognizer's decibels) the microphone heard silence. */
    const val QUIET_LEVEL = 2f

    /** The lowest and highest level, as the recognizer reports sound. */
    const val LEVEL_FLOOR = -2f
    const val LEVEL_CEILING = 10f

    /** Quietest sound that counts, in dB below full scale. */
    private const val SILENCE_DBFS = -60.0

    /**
     * How loud the first [count] little-endian 16-bit samples in [pcm] are, on
     * the scale the recognizer reports sound on (about -2 to 10), which is what
     * Dart's level meter expects: -60 dB below full scale and quieter is the
     * floor, full scale is the ceiling.
     */
    fun level(pcm: ByteArray, count: Int): Float {
        val samples = minOf(count, pcm.size) / 2
        if (samples <= 0) return LEVEL_FLOOR
        var sum = 0.0
        for (i in 0 until samples) {
            val lo = pcm[2 * i].toInt() and 0xff
            val hi = pcm[2 * i + 1].toInt()
            val v = ((hi shl 8) or lo).toShort().toInt().toDouble()
            sum += v * v
        }
        val rms = sqrt(sum / samples)
        if (rms < 1.0) return LEVEL_FLOOR
        val dbfs = 20.0 * log10(rms / 32768.0)
        val unit = ((dbfs - SILENCE_DBFS) / -SILENCE_DBFS).coerceIn(0.0, 1.0)
        return (LEVEL_FLOOR + unit * (LEVEL_CEILING - LEVEL_FLOOR)).toFloat()
    }
}
