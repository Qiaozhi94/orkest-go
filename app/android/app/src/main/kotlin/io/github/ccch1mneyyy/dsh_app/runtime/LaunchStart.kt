package io.github.ccch1mneyyy.dsh_app.runtime

// ATELIER PATCH 7 / T071: remote-only client never starts a local engine during launch.
object LaunchStart {
    /** The remote client never starts an engine while the launch screen is showing. */
    val decided: Boolean? = false

    fun awaitDecision(timeoutMs: Long): Boolean? = false

    internal fun cancelPending() {}

    fun shouldStart(autoStart: Boolean, phase: String?, safeState: String?, autoSafe: Boolean, strikes: Int): Boolean =
        autoStart && phase == RuntimeController.Phase.INSTALLED.wire &&
            !(safeState == SafeState.OFF.wire && !autoSafe && strikes >= 2)
}
