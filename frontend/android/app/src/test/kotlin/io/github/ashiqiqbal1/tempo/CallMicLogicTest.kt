package io.github.ashiqiqbal1.tempo

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CallMicLogicTest {
    @Test
    fun startsOnAndroid13AndLaterWithEverythingInPlace() {
        assertNull(CallMicLogic.refusal(33, micAllowed = true, recognitionAvailable = true))
        assertNull(CallMicLogic.refusal(36, micAllowed = true, recognitionAvailable = true))
    }

    @Test
    fun refusesBelowAndroid13() {
        assertEquals("below_api_33", CallMicLogic.refusal(32, true, true))
        assertEquals("below_api_33", CallMicLogic.refusal(26, true, true))
    }

    @Test
    fun refusesWithoutTheMicrophone() {
        assertEquals("mic_unavailable", CallMicLogic.refusal(34, false, true))
    }

    @Test
    fun refusesWithoutARecognitionService() {
        assertEquals("no_service", CallMicLogic.refusal(34, true, false))
    }

    @Test
    fun saysTheFirstReasonItFinds() {
        assertEquals("below_api_33", CallMicLogic.refusal(30, false, false))
        assertEquals("mic_unavailable", CallMicLogic.refusal(34, false, false))
    }

    @Test
    fun namesErrorsAsThePluginDoes() {
        val names = mapOf(
            1 to "error_network_timeout",
            2 to "error_network",
            3 to "error_audio_error",
            4 to "error_server",
            5 to "error_client",
            6 to "error_speech_timeout",
            8 to "error_busy",
            9 to "error_permission",
            10 to "error_too_many_requests",
            11 to "error_server_disconnected",
            12 to "error_language_not_supported",
            13 to "error_language_unavailable",
        )
        for ((code, name) in names) {
            assertEquals(name, CallMicLogic.errorName(code, 8f))
        }
        assertEquals("error_unknown (99)", CallMicLogic.errorName(99, 8f))
    }

    @Test
    fun noMatchOverSilenceIsATimeout() {
        assertEquals("error_speech_timeout", CallMicLogic.errorName(7, -2f))
        assertEquals("error_speech_timeout", CallMicLogic.errorName(7, 1.9f))
        assertEquals("error_no_match", CallMicLogic.errorName(7, 2f))
        assertEquals("error_no_match", CallMicLogic.errorName(7, 9f))
    }

    private fun pcm(vararg samples: Int): ByteArray {
        val out = ByteArray(samples.size * 2)
        samples.forEachIndexed { i, s ->
            out[2 * i] = (s and 0xff).toByte()
            out[2 * i + 1] = ((s shr 8) and 0xff).toByte()
        }
        return out
    }

    @Test
    fun silenceIsTheFloor() {
        assertEquals(CallMicLogic.LEVEL_FLOOR, CallMicLogic.level(pcm(0, 0, 0, 0), 8), 0f)
        assertEquals(CallMicLogic.LEVEL_FLOOR, CallMicLogic.level(ByteArray(0), 0), 0f)
        assertEquals(CallMicLogic.LEVEL_FLOOR, CallMicLogic.level(pcm(0, 1, 0, -1), 8), 0f)
    }

    @Test
    fun fullScaleIsTheCeiling() {
        val loud = pcm(32767, -32768, 32767, -32768)
        assertEquals(CallMicLogic.LEVEL_CEILING, CallMicLogic.level(loud, 8), 0.01f)
    }

    @Test
    fun louderSoundIsAHigherLevelAndStaysInRange() {
        val quiet = CallMicLogic.level(pcm(100, -100, 100, -100), 8)
        val speech = CallMicLogic.level(pcm(3000, -3000, 3000, -3000), 8)
        val shout = CallMicLogic.level(pcm(20000, -20000, 20000, -20000), 8)
        assertTrue(quiet < speech)
        assertTrue(speech < shout)
        for (l in listOf(quiet, speech, shout)) {
            assertTrue(l >= CallMicLogic.LEVEL_FLOOR && l <= CallMicLogic.LEVEL_CEILING)
        }
        // Ordinary speech reads above the quiet line that decides a timeout.
        assertTrue(speech > CallMicLogic.QUIET_LEVEL)
    }

    @Test
    fun readsOnlyTheSamplesCounted() {
        val data = pcm(0, 0, 30000, -30000)
        assertEquals(CallMicLogic.LEVEL_FLOOR, CallMicLogic.level(data, 4), 0f)
        assertTrue(CallMicLogic.level(data, 8) > 5f)
        // A count past the end, or an odd one, reads what is there.
        assertTrue(CallMicLogic.level(data, 100) > 5f)
        assertEquals(CallMicLogic.LEVEL_FLOOR, CallMicLogic.level(data, 5), 0f)
    }
}
