package com.ultralytics.yolo

/** Host-runnable regression checks; no Android runtime or JUnit runner required. */
object WristGeometryHostTest {
    @JvmStatic fun main(args: Array<String>) {
        fun points() = MutableList(17) { WristCropper.Point(0.0, 0.0, 0.0) }.apply {
            this[7] = WristCropper.Point(100.0, 100.0, .9)
            this[9] = WristCropper.Point(140.0, 100.0, .9)
            this[8] = WristCropper.Point(300.0, 100.0, .9)
            this[10] = WristCropper.Point(260.0, 100.0, .9)
        }
        val p = points()
        check(WristCropper.box(p, true, 480, 360).box == WristCropper.Box(96, 56, 88))
        check(WristCropper.box(p, false, 480, 360).box == WristCropper.Box(216, 56, 88))
        p[5] = WristCropper.Point(100.0, 200.0, .9)
        check(WristCropper.box(p, true, 480, 360).box == WristCropper.Box(46, 6, 188))
        p[5] = WristCropper.Point(100.0, 200.0, .1)
        p[9] = WristCropper.Point(5.0, 100.0, .9)
        check(WristCropper.box(p, true, 480, 360).reason == "wrist_too_close_to_crop_edge")
        p[9] = WristCropper.Point(140.0, 100.0, .34)
        check(WristCropper.box(p, true, 480, 360).reason == "low_wrist_confidence")
        p[9] = WristCropper.Point(Double.NaN, 100.0, .9)
        check(WristCropper.box(p, true, 480, 360).reason == "invalid_keypoints")
        p[9] = WristCropper.Point(110.0, 100.0, .9)
        check(WristCropper.box(p, true, 480, 360).reason == "forearm_too_small_or_foreshortened")
        p[9] = WristCropper.Point(140.0, 100.0, .9)
        check(WristCropper.box(p, true, 70, 60).box == null)
        val gate = WristFrameGate()
        val first = gate.configure(true, 42)
        gate.markReady(first)
        check(gate.claim(1_000_000_000) == first)
        check(gate.claim(1_400_000_000) == null) // zero waiting frames, even past throttle
        gate.finish()
        check(gate.claim(1_100_000_000) == null)
        check(gate.claim(1_200_000_000) == first)
        gate.finish()
        check(gate.isCurrent(first))
        val second = gate.configure(true, 43)
        check(!gate.isCurrent(first))
        check(gate.claim(1_500_000_000) == null) // loading
        gate.markReady(second)
        check(gate.claim(1_500_000_000) == second)
        gate.configure(false, 43)
        check(!gate.isCurrent(second))
        check(!WristFrameGate.fresh(1_000_000, 301_000_001))
        check(WristFrameGate.fresh(1_000_000, 301_000_000))
        println("PASS: wrist crop geometry, side identity, confidence, edge rejection, 5Hz, zero queue, token invalidation, monotonic age")
    }
}
