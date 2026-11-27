package com.ultralytics.yolo

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** Matches crop_wrists.py body_reference_square_v2; COCO sides are anatomical, never mirrored. */
internal object WristCropper {
    data class Point(val x: Double, val y: Double, val confidence: Double) {
        fun finite() = x.isFinite() && y.isFinite() && confidence.isFinite()
        fun inside(width: Int, height: Int) = x >= 0 && x < width && y >= 0 && y < height
    }
    data class Box(val x: Int, val y: Int, val size: Int)
    data class Result(val box: Box? = null, val reason: String? = null)

    fun box(points: List<Point>, left: Boolean, width: Int, height: Int): Result {
        fun reject(reason: String) = Result(reason = reason)
        if (points.size != 17 || width <= 0 || height <= 0) return reject("invalid_keypoints")
        val elbowIndex = if (left) 7 else 8
        val elbow = points[elbowIndex]
        val wrist = points[if (left) 9 else 10]
        if (!elbow.finite() || !wrist.finite()) return reject("invalid_keypoints")
        if (wrist.confidence < .35) return reject("low_wrist_confidence")
        if (elbow.confidence < .35) return reject("low_elbow_confidence")
        if (!wrist.inside(width, height)) return reject("wrist_outside_image")
        val length = hypot(wrist.x - elbow.x, wrist.y - elbow.y)
        val maxLength = max(width, height) * .5
        if (length > maxLength) return reject("implausible_forearm_length")
        var reference = length
        for ((start, end, ratio) in listOf(Triple(if (left) 5 else 6, elbowIndex, .85), Triple(5, 6, .65))) {
            val a = points[start]
            val b = points[end]
            if (!a.finite() || !b.finite() || a.confidence < .35 || b.confidence < .35 ||
                !a.inside(width, height) || !b.inside(width, height)) continue
            val distance = hypot(b.x - a.x, b.y - a.y)
            if (distance >= 24 && distance <= maxLength) reference = max(reference, ratio * distance)
        }
        if (reference < 24) return reject("forearm_too_small_or_foreshortened")
        val size = ceil(max(64.0, 2.2 * reference)).toInt()
        if (size > min(width, height)) return reject("hand_region_cut_by_image_edge")
        val x = floor(wrist.x - size / 2.0).toInt().coerceIn(0, width - size)
        val y = floor(wrist.y - size / 2.0).toInt().coerceIn(0, height - size)
        if (minOf(wrist.x - x, x + size - wrist.x, wrist.y - y, y + size - wrist.y) < .2 * size) {
            return reject("wrist_too_close_to_crop_edge")
        }
        return Result(Box(x, y, size))
    }
}
