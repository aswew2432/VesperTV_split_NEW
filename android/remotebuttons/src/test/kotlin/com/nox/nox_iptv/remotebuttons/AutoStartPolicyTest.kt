package com.nox.nox_iptv.remotebuttons

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** VesperTV's Open by itself, the add-on's decisions (AutoStartWatch). */
class AutoStartPolicyTest {
    private val home = "com.google.android.apps.tv.launcherx"

    @Test
    fun unknownChoicesAreOff() {
        assertEquals("off", AutoStartPolicy.normalize(null))
        assertEquals("off", AutoStartPolicy.normalize("sometimes"))
        assertEquals("wake", AutoStartPolicy.normalize("wake"))
    }

    @Test
    fun wakingUpOpensVesperTvOverTheHomeScreen() {
        assertTrue(AutoStartPolicy.openOnWake("wake", false, home, home))
        // Nothing known yet: open.
        assertTrue(AutoStartPolicy.openOnWake("wake", false, null, home))
        // Home screen unknown: open.
        assertTrue(AutoStartPolicy.openOnWake("wake", false, "com.netflix.ninja", null))
    }

    @Test
    fun wakingUpLeavesAnotherAppAlone() {
        // A Netflix / YouTube button woke the box and opened its app.
        assertFalse(AutoStartPolicy.openOnWake("wake", false, "com.netflix.ninja", home))
        assertFalse(
            AutoStartPolicy.openOnWake("wake", false, "com.google.android.youtube.tv", home)
        )
    }

    @Test
    fun wakingUpDoesNothingWhenNotAskedOrAlreadyThere() {
        assertFalse(AutoStartPolicy.openOnWake("boot", false, home, home))
        assertFalse(AutoStartPolicy.openOnWake("off", false, home, home))
        assertFalse(AutoStartPolicy.openOnWake("wake", true, home, home))
    }

    @Test
    fun aRestartOpensItForBothChoicesOnlyRightAfterTheStart() {
        val justStarted = 40_000L
        assertTrue(AutoStartPolicy.openAfterConnect("boot", justStarted, false, null, home))
        assertTrue(AutoStartPolicy.openAfterConnect("wake", justStarted, false, home, home))
        assertFalse(AutoStartPolicy.openAfterConnect("off", justStarted, false, null, home))
        // Turned on in Accessibility long after the start: not a restart.
        assertFalse(
            AutoStartPolicy.openAfterConnect(
                "boot", AutoStartPolicy.BOOT_WINDOW_MS + 1, false, null, home
            )
        )
        assertFalse(AutoStartPolicy.openAfterConnect("boot", justStarted, true, null, home))
    }

    @Test
    fun theSystemAndTheScreensaverDontCountAsTheAppInFront() {
        assertTrue(AutoStartPolicy.ignoresWindow("com.android.systemui", null))
        assertTrue(AutoStartPolicy.ignoresWindow("com.google.android.backdrop", null))
        assertTrue(
            AutoStartPolicy.ignoresWindow(
                "com.example.clock", "android.service.dreams.DreamActivity"
            )
        )
        assertTrue(AutoStartPolicy.ignoresWindow("com.android.dreams.basic", null))
        assertFalse(AutoStartPolicy.ignoresWindow("com.netflix.ninja", "com.netflix.Main"))
        assertFalse(AutoStartPolicy.ignoresWindow(home, null))
    }
}
