package com.nox.nox_iptv.remotebuttons

import android.accessibilityservice.AccessibilityService
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityEvent

/** The decisions of [AutoStartWatch], without Android (AutoStartPolicyTest). */
object AutoStartPolicy {
    const val OFF = "off"
    const val BOOT = "boot"
    const val WAKE = "wake"
    const val VESPER = "com.nox.nox_iptv"
    private const val ADDON = "com.nox.nox_iptv.remotebuttons"

    /** The service connecting this soon after the box started = a restart. */
    const val BOOT_WINDOW_MS = 3 * 60_000L

    fun normalize(mode: String?): String = when (mode) {
        BOOT, WAKE -> mode
        else -> OFF
    }

    /**
     * Whether VesperTV may come up over what is in front: nothing known yet, the home screen,
     * or VesperTV itself. Another app came up with the box (a Netflix or YouTube button wakes
     * it and opens that app): leave it alone.
     */
    fun frontAllows(front: String?, home: String?): Boolean =
        front == null || front == VESPER || home == null || front == home

    /** The service connected (as Android starts it after a restart): open VesperTV? */
    fun openAfterConnect(
        mode: String?, sinceBootMs: Long, vesperOnScreen: Boolean, front: String?, home: String?
    ): Boolean = normalize(mode) != OFF && sinceBootMs < BOOT_WINDOW_MS && !vesperOnScreen &&
        frontAllows(front, home)

    /** The screen came back on: open VesperTV? */
    fun openOnWake(mode: String?, vesperOnScreen: Boolean, front: String?, home: String?): Boolean =
        normalize(mode) == WAKE && !vesperOnScreen && frontAllows(front, home)

    /**
     * Windows that say nothing about the app in front: the system's own (volume, notices), this
     * add-on, and the screensaver (Android runs dreams in a DreamActivity; Google TV's ambient
     * mode is com.google.android.backdrop).
     */
    fun ignoresWindow(pkg: String, className: String?): Boolean =
        pkg == "android" || pkg == "com.android.systemui" || pkg == ADDON ||
            pkg == "com.google.android.backdrop" || pkg.contains("dream", ignoreCase = true) ||
            className?.endsWith("DreamActivity") == true
}

/** The viewer's choice, as VesperTV last told it (it outlives VesperTV and restarts). */
object AutoStartStore {
    private const val PREFS = "auto_start"
    private const val KEY = "mode"

    fun get(context: Context): String = AutoStartPolicy.normalize(
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null)
    )

    /** True when it changed. */
    fun set(context: Context, mode: String?): Boolean {
        val value = AutoStartPolicy.normalize(mode)
        if (value == get(context)) return false
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, value)
            .apply()
        return true
    }
}

/**
 * VesperTV's Settings > Startup > Open by itself, the add-on's part (2026-11-27, version 2):
 * opens VesperTV when the box wakes from sleep ("When the box starts or wakes up") and after a
 * restart (both choices). Android doesn't tell a stopped app that the screen came on, and since
 * Android 14 it freezes it; this accessibility service runs all the time, may open apps, and
 * hears SCREEN_ON. VesperTV's own boot receiver opens it after a restart too, when it may.
 *
 * While "wakes up" is chosen the service hears every app's window changes (packageNames null;
 * otherwise only VesperTV's, as in version 1), to know what came up with the box: it never comes
 * over another app (see [AutoStartPolicy.frontAllows]).
 */
class AutoStartWatch(private val service: AccessibilityService) {
    companion object {
        private const val TAG = "VesperAutoStart"

        /** After the screen comes on: what wakes with the box shows its window first. */
        private const val WAKE_DELAY_MS = 2500L

        /** After a restart: the launcher settles first. */
        private const val BOOT_DELAY_MS = 4000L
    }

    private val main = Handler(Looper.getMainLooper())
    private var registered = false

    /** The last app window in front ([AutoStartPolicy.ignoresWindow] ones left out). */
    @Volatile
    private var front: String? = null

    private val screenOn = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != Intent.ACTION_SCREEN_ON) return
            if (AutoStartStore.get(service) != AutoStartPolicy.WAKE) return
            main.removeCallbacks(wakeCheck)
            main.postDelayed(wakeCheck, WAKE_DELAY_MS)
        }
    }

    private val wakeCheck = Runnable {
        if (AutoStartPolicy.openOnWake(AutoStartStore.get(service), Link.onScreen, front, home())) {
            open("wake")
        } else {
            Log.i(TAG, "woke up: not opening (front $front)")
        }
    }

    private val bootCheck = Runnable {
        if (AutoStartPolicy.openAfterConnect(
                AutoStartStore.get(service), SystemClock.elapsedRealtime(), Link.onScreen, front,
                home()
            )
        ) {
            open("boot")
        }
    }

    /** RemoteKeyService.onServiceConnected. */
    fun start() {
        if (!registered) {
            try {
                service.registerReceiver(screenOn, IntentFilter(Intent.ACTION_SCREEN_ON))
                registered = true
            } catch (e: Exception) {
                Log.w(TAG, "no screen-on events: $e")
            }
        }
        applyScope()
        if (AutoStartStore.get(service) != AutoStartPolicy.OFF &&
            SystemClock.elapsedRealtime() < AutoStartPolicy.BOOT_WINDOW_MS
        ) {
            main.postDelayed(bootCheck, BOOT_DELAY_MS)
        }
    }

    /** RemoteKeyService.onUnbind / onDestroy. */
    fun stop() {
        main.removeCallbacks(wakeCheck)
        main.removeCallbacks(bootCheck)
        if (registered) {
            try {
                service.unregisterReceiver(screenOn)
            } catch (_: Exception) {
            }
            registered = false
        }
    }

    /** VesperTV changed the choice (LinkService): widen or narrow the window events. */
    fun applyScope() {
        val info = service.serviceInfo ?: return
        val wake = AutoStartStore.get(service) == AutoStartPolicy.WAKE
        val wanted: Array<String>? = if (wake) null else arrayOf(AutoStartPolicy.VESPER)
        if (info.packageNames?.toList() == wanted?.toList()) return
        info.packageNames = wanted
        try {
            service.serviceInfo = info
        } catch (e: Exception) {
            Log.w(TAG, "could not change the window events: $e")
        }
        if (!wake) front = null
    }

    fun onEvent(event: AccessibilityEvent?) {
        if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val pkg = event.packageName?.toString() ?: return
        if (AutoStartPolicy.ignoresWindow(pkg, event.className?.toString())) return
        front = pkg
    }

    /** The default home screen's package (Projectivy when that is the launcher). */
    private fun home(): String? = try {
        service.packageManager.resolveActivity(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME),
            PackageManager.MATCH_DEFAULT_ONLY
        )?.activityInfo?.packageName?.takeIf { it != "android" }
    } catch (_: Exception) {
        null
    }

    /** VesperTV's launcher intent: a running VesperTV just comes to the front. */
    private fun open(reason: String) {
        val pm = service.packageManager
        val intent = (pm.getLeanbackLaunchIntentForPackage(AutoStartPolicy.VESPER)
            ?: pm.getLaunchIntentForPackage(AutoStartPolicy.VESPER))
        if (intent == null) {
            Log.w(TAG, "VesperTV isn't installed")
            return
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
            .putExtra("vesper_auto_start", reason)
        try {
            service.startActivity(intent)
            Log.i(TAG, "opened VesperTV ($reason)")
        } catch (e: Exception) {
            Log.w(TAG, "could not open VesperTV: $e")
        }
    }
}
