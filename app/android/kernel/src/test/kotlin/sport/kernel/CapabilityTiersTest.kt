package sport.kernel

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class CapabilityTiersTest {
    private val good = NormalModeFacts(minFrameMs = 16.667, autoRunPass = true, manualRunPass = true, manualExposureError = 0.01)
    private val facts = CameraFacts(fixed60Listed = true, manualSensor = true, exposureMinMs = 0.02, p1080 = good, p720 = good)

    @Test
    fun cameraTiers() {
        assertEquals(CameraTier.A, CapabilityTiers.camera(facts).tier)
        assertTrue(CapabilityTiers.camera(facts).reasons.isEmpty())
        // 1080p 只到 30 fps，720p 齐全。
        val only720 = facts.copy(p1080 = good.copy(minFrameMs = 33.333))
        assertEquals(CameraTier.B, CapabilityTiers.camera(only720).tier)
        // 1080p 能到 60，但手动曝光只在 720p 生效：仍按 720p 全功能。
        val manual720 = facts.copy(p1080 = good.copy(manualExposureError = 0.5))
        assertEquals(CameraTier.B, CapabilityTiers.camera(manual720).tier)
        // 不能手动曝光。
        assertEquals(CameraTier.C, CapabilityTiers.camera(facts.copy(manualSensor = false)).tier)
        assertEquals(CameraTier.C, CapabilityTiers.camera(facts.copy(exposureMinMs = 1.5)).tier)
        assertEquals(CameraTier.C, CapabilityTiers.camera(facts.copy(exposureMinMs = null)).tier)
        val noReport = good.copy(manualExposureError = null)
        assertEquals(CameraTier.C, CapabilityTiers.camera(facts.copy(p1080 = noReport, p720 = noReport)).tier)
        val manualFails = good.copy(manualRunPass = false)
        assertEquals(CameraTier.C, CapabilityTiers.camera(facts.copy(p1080 = manualFails, p720 = manualFails)).tier)
        // 到不了 60 fps。
        val slow = good.copy(minFrameMs = 33.333)
        assertEquals(CameraTier.D, CapabilityTiers.camera(facts.copy(p1080 = slow, p720 = slow)).tier)
        assertEquals(CameraTier.D, CapabilityTiers.camera(facts.copy(fixed60Listed = false)).tier)
        val runFails = good.copy(autoRunPass = false)
        assertEquals(CameraTier.D, CapabilityTiers.camera(facts.copy(p1080 = runFails, p720 = runFails)).tier)
        val missing = good.copy(minFrameMs = null)
        val d = CapabilityTiers.camera(facts.copy(p1080 = missing, p720 = missing))
        assertEquals(CameraTier.D, d.tier)
        assertTrue(d.reasons.isNotEmpty())
        // 边界：最小帧周期恰好 16.7 ms 算达到，曝光下限恰好 1 ms 算达到，偏差恰好 10% 算生效。
        val edge = good.copy(minFrameMs = 16.7, manualExposureError = 0.10)
        assertEquals(CameraTier.A, CapabilityTiers.camera(facts.copy(exposureMinMs = 1.0, p1080 = edge)).tier)
        assertEquals(CameraTier.B, CapabilityTiers.camera(facts.copy(p1080 = good.copy(minFrameMs = 16.71))).tier)
    }

    @Test
    fun highSpeedTiers() {
        val f = HighSpeedFacts(listed240 = true, medianIntervalMs240 = 4.167, listed120 = true, medianIntervalMs120 = 8.333)
        assertEquals(HighSpeedTier.H240, CapabilityTiers.highSpeed(f).tier)
        // 列出了 240，但实际给的是 120 的间隔。
        assertEquals(HighSpeedTier.H120, CapabilityTiers.highSpeed(f.copy(medianIntervalMs240 = 8.333)).tier)
        assertEquals(HighSpeedTier.H120, CapabilityTiers.highSpeed(f.copy(listed240 = false)).tier)
        assertEquals(HighSpeedTier.H120, CapabilityTiers.highSpeed(f.copy(medianIntervalMs240 = null)).tier)
        assertEquals(HighSpeedTier.H0, CapabilityTiers.highSpeed(f.copy(listed240 = false, listed120 = false)).tier)
        assertEquals(HighSpeedTier.H0, CapabilityTiers.highSpeed(f.copy(medianIntervalMs240 = null, medianIntervalMs120 = null)).tier)
        // ±2% 的边界。
        assertEquals(HighSpeedTier.H240, CapabilityTiers.highSpeed(f.copy(medianIntervalMs240 = 4.1667 * 1.019)).tier)
        assertEquals(HighSpeedTier.H120, CapabilityTiers.highSpeed(f.copy(medianIntervalMs240 = 4.1667 * 1.021)).tier)
    }

    @Test
    fun audioTiers() {
        assertEquals(AudioTier.LL, CapabilityTiers.audio(AudioFacts(true, true)).tier)
        assertEquals(AudioTier.STD, CapabilityTiers.audio(AudioFacts(true, false)).tier)
        assertEquals(AudioTier.STD, CapabilityTiers.audio(AudioFacts(false, true)).tier)
        assertEquals(2, CapabilityTiers.audio(AudioFacts(false, false)).reasons.size)
    }
}
