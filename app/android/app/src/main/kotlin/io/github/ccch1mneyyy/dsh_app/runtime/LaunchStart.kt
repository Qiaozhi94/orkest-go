package io.github.ccch1mneyyy.dsh_app.runtime

object LaunchStart {
    /** The remote client never starts an engine while the launch screen is showing. */
    val decided: Boolean? = false

    fun shouldStart(autoStart: Boolean, phase: String?, safeState: String?, autoSafe: Boolean, strikes: Int): Boolean =
        autoStart && phase == RuntimeController.Phase.INSTALLED.wire &&
            !(safeState == SafeState.OFF.wire && !autoSafe && strikes >= 2)
}
