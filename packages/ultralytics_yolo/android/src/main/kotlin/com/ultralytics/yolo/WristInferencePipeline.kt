package com.ultralytics.yolo

import android.content.Context
import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/** Classifier create/run/close are serialized; the analyzer copies up to two ROIs per candidate. */
internal class WristInferencePipeline(
    private val context: Context,
    private val emit: (Map<String, Any>) -> Unit,
) {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val gate = WristFrameGate()
    private var classifier: WristClassifier? = null // worker-owned
    @Volatile private var closed = false
    @Volatile private var token = 0L

    private class Candidate(val detectionIndex: Int) {
        val rois = arrayOfNulls<Bitmap>(2)
        val reasons = arrayOfNulls<String>(2)
    }

    fun configure(enabled: Boolean, sessionToken: Long, modelPath: String) {
        if (closed) return
        token = sessionToken
        val session = gate.configure(enabled, sessionToken) // synchronous invalidation, before asynchronous close
        execute {
            classifier?.close()
            classifier = null
            if (!enabled || !gate.isCurrent(session)) return@execute
            try {
                classifier = WristClassifier.open(context, modelPath)
                gate.markReady(session)
                status(session, "ready")
            } catch (error: Throwable) {
                Log.w("WristInference", "Wrist classifier unavailable", error)
                status(session, "unavailable")
            }
        }
    }

    fun invalidate() = configure(false, token, WristClassifier.ASSET)
    fun snapshot(): WristFrameGate.Session? = gate.snapshot()

    fun offer(
        expected: WristFrameGate.Session,
        bitmap: Bitmap,
        rotation: Int,
        result: YOLOResult,
        captureNs: Long,
        frameIndex: Long,
        receivedNs: Long,
    ) {
        val session = gate.claim(captureNs, expected) ?: return
        val captures = ArrayList<Candidate>(MAX_CANDIDATES)
        fun release() {
            captures.forEach { candidate -> candidate.rois.forEach { it?.recycle() } }
            gate.finish()
        }
        try {
            for (detectionIndex in candidates(result)) {
                val candidate = Candidate(detectionIndex)
                captures.add(candidate)
                val keypoints = result.keypointsList[detectionIndex]
                val points = keypoints.xy.indices.map { i ->
                    WristCropper.Point(keypoints.xy[i].first.toDouble(), keypoints.xy[i].second.toDouble(), keypoints.conf[i].toDouble())
                }
                for (side in 0..1) {
                    val crop = WristCropper.box(points, side == 0, result.origShape.width, result.origShape.height)
                    candidate.reasons[side] = crop.reason
                    crop.box?.let { candidate.rois[side] = WristPixels.copyRoi(bitmap, rotation, it) }
                }
            }
            if (captures.isEmpty()) {
                release()
                return
            }
            // Captures own only independent ROI buffers, never Bitmap-from-analyzer or ImageProxy.
            val submitted = execute {
                try {
                    val model = classifier ?: return@execute
                    for (candidate in captures) {
                        if (!gate.isCurrent(session) || !WristFrameGate.fresh(receivedNs, System.nanoTime())) break
                        val event = hashMapOf<String, Any>(
                            "type" to "wristInference", "sessionToken" to session.token,
                            "captureTimestampNs" to captureNs, "analysisInputFrameIndex" to frameIndex,
                            "detectionIndex" to candidate.detectionIndex, "modelId" to WristClassifier.MODEL_ID,
                        )
                        for (side in 0..1) {
                            val name = if (side == 0) "left" else "right"
                            val roi = candidate.rois[side]
                            if (roi != null) event[name] = model.classify(roi)
                            else candidate.reasons[side]?.let { event["${name}Reason"] = it }
                        }
                        event["processingMs"] = (System.nanoTime() - receivedNs) / 1_000_000.0
                        main.post {
                            // A queued EventChannel delivery can expire on a busy main Looper.
                            if (gate.isCurrent(session) && WristFrameGate.fresh(receivedNs, System.nanoTime())) emit(event)
                        }
                    }
                } catch (error: Throwable) {
                    Log.w("WristInference", "Wrist inference unavailable", error)
                    status(session, "unavailable")
                    gate.markUnavailable(session)
                    classifier?.close()
                    classifier = null
                } finally {
                    release()
                }
            }
            if (!submitted) release()
        } catch (error: Throwable) {
            release()
            // ROI failure must never take down the pose callback.
            Log.w("WristInference", "Wrist crop failed", error)
        }
    }

    /** Rank by area only to bound work; Flutter uses the original index to select the locked trainee. */
    private fun candidates(result: YOLOResult): List<Int> = result.keypointsList.mapIndexedNotNull { index, keypoints ->
        if (keypoints.xy.size != 17 || keypoints.conf.size != 17 ||
            keypoints.xy.any { !it.first.isFinite() || !it.second.isFinite() } ||
            keypoints.conf.any { !it.isFinite() || it !in 0f..1f }
        ) return@mapIndexedNotNull null

        val (width, height) = if (result.boxes.isEmpty()) {
            val visible = keypoints.xy.filter { it.first > 0 && it.second > 0 }
            if (visible.isEmpty()) return@mapIndexedNotNull null
            (visible.maxOf { it.first }.toDouble() - visible.minOf { it.first }) to
                (visible.maxOf { it.second }.toDouble() - visible.minOf { it.second })
        } else {
            val box = result.boxes.getOrNull(index) ?: return@mapIndexedNotNull null
            val bounds = box.xywh
            if (box.index != 0 || !box.conf.isFinite() || box.conf !in 0f..1f ||
                !listOf(bounds.left, bounds.top, bounds.right, bounds.bottom).all { it.isFinite() }
            ) return@mapIndexedNotNull null
            (bounds.right.toDouble() - bounds.left) to (bounds.bottom.toDouble() - bounds.top)
        }
        if (width > 0 && height > 0) index to (width * height) else null
    }.sortedByDescending { it.second }.take(MAX_CANDIDATES).map { it.first }

    private companion object {
        const val MAX_CANDIDATES = 3
    }

    private fun status(session: WristFrameGate.Session, status: String) {
        main.post {
            if (gate.isCurrent(session)) emit(mapOf(
                "type" to "wristInferenceStatus", "sessionToken" to session.token, "status" to status,
                "modelId" to WristClassifier.MODEL_ID,
            ))
        }
    }

    private fun execute(block: () -> Unit): Boolean = try {
        worker.execute(block)
        true
    } catch (_: RejectedExecutionException) { false }

    fun close() {
        if (closed) return
        invalidate()
        closed = true
        worker.shutdown() // queued close runs after any inference; no await on UI/camera thread
    }
}
