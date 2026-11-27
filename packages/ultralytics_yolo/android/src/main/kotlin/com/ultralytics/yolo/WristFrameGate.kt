package com.ultralytics.yolo

/** One frame in flight, no waiting frames; sensor time throttles, monotonic time expires. */
internal class WristFrameGate {
    data class Session(val generation: Long, val token: Long)
    private var session = Session(0, 0)
    private var enabled = false
    private var ready = false
    private var busy = false
    private var lastCaptureNs: Long? = null

    @Synchronized fun configure(enabled: Boolean, token: Long): Session {
        session = Session(session.generation + 1, token)
        this.enabled = enabled
        ready = false
        lastCaptureNs = null
        // Do not reset busy: the old frame still owns its worker slot until finally.
        return session
    }
    @Synchronized fun markReady(session: Session) {
        if (isCurrent(session)) ready = true
    }
    @Synchronized fun snapshot(): Session? = if (enabled) session else null
    @Synchronized fun markUnavailable(session: Session) {
        if (isCurrent(session)) ready = false
    }
    @Synchronized fun claim(captureNs: Long, expected: Session? = null): Session? {
        if (expected != null && expected != session) return null
        if (!enabled || !ready || busy || captureNs < 0) return null
        val previous = lastCaptureNs
        if (previous != null && (captureNs <= previous || captureNs - previous < 200_000_000L)) return null
        lastCaptureNs = captureNs
        busy = true
        return session
    }
    @Synchronized fun finish() { busy = false }
    @Synchronized fun isCurrent(session: Session): Boolean = enabled && session == this.session
    companion object {
        fun fresh(receivedNs: Long, nowNs: Long): Boolean = nowNs >= receivedNs && nowNs - receivedNs <= 300_000_000L
    }
}

