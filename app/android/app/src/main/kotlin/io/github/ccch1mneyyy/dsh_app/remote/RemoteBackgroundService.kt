package io.github.ccch1mneyyy.dsh_app.remote

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import io.github.ccch1mneyyy.dsh_app.runtime.ApproximateBackgroundLocation
import io.github.ccch1mneyyy.dsh_app.runtime.DemandWakeLock
import io.github.ccch1mneyyy.dsh_app.runtime.SilentBackgroundAudio
import io.github.qiaozhi.ateliergo.background.OrkestOngoing // ATELIER PATCH 19

/** Keeps the existing remote transport active in the background, independently of the local engine. */
internal class RemoteBackgroundService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private val wakeLockGate = DemandWakeLock(
        idleGraceMs = IDLE_WAKELOCK_GRACE_MS,
        acquire = ::acquireWakeLock,
        release = ::releaseWakeLock,
        schedule = { delay, task -> main.postDelayed(task, delay) },
        cancel = { task -> main.removeCallbacks(task) },
    )
    private val audio = SilentBackgroundAudio()
    private val location = ApproximateBackgroundLocation(this, ::setLocationForeground, ::refreshLocation)

    private val backgroundActive get() = running === this && remoteActive && visibleHosts == 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val requested = startPending
        startPending = false
        if (intent == null) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        // Even if the caller disconnected while the start was pending, Android expects promotion.
        try {
            foreground(notification())
            OrkestOngoing.hold(OrkestOngoing.HOLDER_REMOTE) // ATELIER PATCH 19
        } catch (e: RuntimeException) {
            Log.w(TAG, "Could not promote remote service to foreground", e)
            stopSelf(startId)
            return START_NOT_STICKY
        }
        running = this
        if (!requested || !remoteActive) stop()
        else if (visibleHosts == 0) enterBackground()
        return START_NOT_STICKY
    }

    private fun foreground(notification: Notification, location: Boolean = false) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            startForeground(OrkestOngoing.ID, notification) // ATELIER PATCH 19
            return
        }
        val baseType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        } else ServiceInfo.FOREGROUND_SERVICE_TYPE_NONE
        val locationType = if (location) ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0
        startForeground(OrkestOngoing.ID, notification, baseType or locationType) // ATELIER PATCH 19
    }

    private fun setLocationForeground(enabled: Boolean): Boolean = try {
        foreground(notification(), location = enabled)
        true
    } catch (e: RuntimeException) {
        Log.w(TAG, "Could not change remote location foreground type", e)
        false
    }

    private fun enterBackground() {
        refreshWakeLock()
        refreshAudio()
        refreshLocation()
    }

    private fun refreshWakeLock() {
        val needed = remoteBackgroundNeedsWakeLock(
            backgroundActive = backgroundActive,
            remoteWorkActive = remoteWorkActive,
            audioEnabled = audioEnabled,
            locationEnabled = locationEnabled,
        )
        wakeLockGate.update(needed)
    }

    private fun refreshAudio() {
        if (backgroundActive && audioEnabled) {
            if (!audio.start()) Log.w(TAG, "Remote background audio unavailable")
        } else audio.stop()
    }

    private fun refreshLocation() {
        try {
            if (backgroundActive && locationEnabled && location.hasBackgroundLocation() && location.enabledInSystem) {
                if (!location.start()) Log.w(TAG, "Remote background location unavailable")
            } else location.stop()
        } catch (e: RuntimeException) {
            location.stop()
            Log.w(TAG, "Could not refresh remote background location", e)
        }
    }

    private fun releaseResources(resetLocationType: Boolean) {
        wakeLockGate.releaseNow()
        releaseWakeLock()
        audio.stop()
        location.stop(resetForegroundType = resetLocationType)
    }

    private fun acquireWakeLock(): Boolean {
        if (wakeLock?.isHeld == true) return true
        return try {
            val power = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:remote-background").apply {
                setReferenceCounted(false)
                acquire()
            }
            wakeLock?.isHeld == true
        } catch (e: SecurityException) {
            Log.w(TAG, "Could not acquire remote wake lock", e)
            stop()
            false
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
    }

    private fun stop() {
        releaseResources(resetLocationType = false)
        if (running === this) running = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        OrkestOngoing.release(this, OrkestOngoing.HOLDER_REMOTE) // ATELIER PATCH 19
        stopSelf()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (running === this) stop()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        releaseResources(resetLocationType = false)
        if (running === this) running = null
        OrkestOngoing.release(this, OrkestOngoing.HOLDER_REMOTE) // ATELIER PATCH 19
        super.onDestroy()
    }

    // ATELIER PATCH 19：与 Atelier 的守候服务共用一条常驻通知「Orkest Go · 正在运行中」。
    private fun notification(): Notification = OrkestOngoing.build(this)

    companion object {
        private const val TAG = "DshRemoteBackground"
        private const val IDLE_WAKELOCK_GRACE_MS = 8_000L

        // Activity, MethodChannel and Service callbacks all run on the main thread.
        private var remoteActive = false
        private var remoteWorkActive = false
        private var audioEnabled = false
        private var locationEnabled = false
        private var visibleHosts = 0
        private var startPending = false
        private var running: RemoteBackgroundService? = null

        fun setRemoteActive(context: Context, active: Boolean) {
            if (remoteActive == active) return
            remoteActive = active
            if (active) startIfVisible(context)
            else {
                remoteWorkActive = false
                running?.stop()
            }
        }

        fun setRemoteWorkActive(active: Boolean) {
            if (remoteWorkActive == active) return
            remoteWorkActive = active
            running?.refreshWakeLock()
        }

        fun setRemoteAudio(enabled: Boolean) {
            if (audioEnabled == enabled) return
            audioEnabled = enabled
            running?.refreshAudio()
            running?.refreshWakeLock()
        }

        fun setRemoteLocation(enabled: Boolean) {
            if (locationEnabled == enabled) return
            locationEnabled = enabled
            running?.refreshLocation()
            running?.refreshWakeLock()
        }

        fun onHostStarted(context: Context) {
            if (++visibleHosts != 1) return
            running?.releaseResources(resetLocationType = true)
            startIfVisible(context)
        }

        fun onHostStopped() {
            if (--visibleHosts != 0 || !remoteActive) return
            running?.enterBackground()
        }

        private fun startIfVisible(context: Context) {
            if (visibleHosts == 0 || !remoteActive || startPending || running != null) return
            try {
                startPending = context.startForegroundService(Intent(context, RemoteBackgroundService::class.java)) != null
            } catch (e: RuntimeException) {
                // A denied start is best-effort; don't try again from the background.
                Log.w(TAG, "Could not start remote foreground service", e)
            }
        }
    }
}

internal fun remoteBackgroundNeedsWakeLock(
    backgroundActive: Boolean,
    remoteWorkActive: Boolean,
    audioEnabled: Boolean,
    locationEnabled: Boolean,
): Boolean = backgroundActive && (remoteWorkActive || audioEnabled || locationEnabled)
