package com.ultralytics.yolo

import android.content.ContextWrapper
import android.content.res.AssetManager
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.RectF
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Uses the installed Flutter APK asset, with the instrumentation app's own writable cache. */
@RunWith(AndroidJUnit4::class)
class WristClassifierInstrumentedTest {
    @Test fun samplesUpToThreeLargestPeopleWithTheirOriginalFrameIndices() {
        val context = wristAssetContext()
        val ready = CountDownLatch(1)
        val events = LinkedBlockingQueue<Map<String, Any>>()
        val pipeline = WristInferencePipeline(context) { event ->
            if (event["status"] == "ready") ready.countDown()
            if (event["type"] == "wristInference") events.add(event)
        }
        val source = Bitmap.createBitmap(480, 360, Bitmap.Config.ARGB_8888)
        try {
            pipeline.configure(true, 42, WristClassifier.ASSET)
            assertTrue("Wrist model must be ready", ready.await(10, TimeUnit.SECONDS))
            val points = MutableList(17) { 0f to 0f }.apply {
                this[7] = 160f to 100f
                this[9] = 200f to 100f
            }
            val pose = Keypoints(points, points, List(17) { if (it == 7 || it == 9) .9f else 0f })
            val widths = listOf(60f, 180f, 40f, 120f, 100f)
            val result = YOLOResult(
                origShape = Size(480, 360),
                boxes = widths.mapIndexed { index, width ->
                    Box(if (index == 2) 1 else 0, "detection", .9f,
                        RectF(120f, 60f, 120f + width, 240f), RectF())
                },
                keypointsList = List(widths.size) { pose },
                speed = 0.0,
                names = listOf("person"),
            )
            pipeline.offer(pipeline.snapshot()!!, source, 0, result, 1_000_000_000L, 17L, System.nanoTime())
            for (index in listOf(1, 3, 4)) {
                val event = requireNotNull(events.poll(2, TimeUnit.SECONDS)) { "Missing candidate $index" }
                assertEquals(index, event["detectionIndex"])
                assertEquals(42L, event["sessionToken"])
                assertEquals(17L, event["analysisInputFrameIndex"])
                assertEquals(1_000_000_000L, event["captureTimestampNs"])
                assertEquals(3, (event["left"] as List<*>).size)
            }
            assertEquals(null, events.poll(350, TimeUnit.MILLISECONDS))
        } finally {
            pipeline.close()
            source.recycle()
        }
    }

    @Test fun roiUsesUprightPixelsAtEveryCameraRotationWithoutMirroring() {
        val source = Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888)
        for (y in 0..3) for (x in 0..3) source.setPixel(x, y,
            if (y < 2) { if (x < 2) Color.RED else Color.GREEN }
            else { if (x < 2) Color.BLUE else Color.WHITE })
        try {
            for ((rotation, expected) in listOf(0 to Color.RED, 90 to Color.BLUE, 180 to Color.WHITE, 270 to Color.GREEN)) {
                val roi = WristPixels.copyRoi(source, rotation, WristCropper.Box(0, 0, 2))
                try { for (y in 0..1) for (x in 0..1) assertEquals("rotation=$rotation", expected, roi.getPixel(x, y)) }
                finally { roi.recycle() }
            }
            val shifted = WristPixels.copyRoi(source, 0, WristCropper.Box(2, 0, 2))
            try { assertEquals(Color.GREEN, shifted.getPixel(0, 0)) } finally { shifted.recycle() }
        } finally { source.recycle() }
    }

    @Test fun apkModelMatchesDesktopFloatRgbSignatureAndScores() {
        val context = wristAssetContext()
        val model = WristClassifier.open(context, WristClassifier.ASSET)
        val roi = Bitmap.createBitmap(224, 224, Bitmap.Config.ARGB_8888)
        for (y in 0 until 224) for (x in 0 until 224) roi.setPixel(x, y, if (x < 112) Color.RED else Color.GREEN)
        try {
            val scores = model.classify(roi)
            // TensorFlow Lite CPU, SHA256 18a0fd...7c0e; left-half red / right-half green, RGB /255.
            val gold = listOf(0.2561403214931488, 0.1020539253950119, 0.6418057680130005)
            for (i in gold.indices) assertEquals("class=$i", gold[i], scores[i], 1e-3)
        } finally { roi.recycle(); model.close() }
        assertTrue(runCatching { WristClassifier.open(context, "assets/wrong.tflite") }.exceptionOrNull() is IllegalArgumentException)
    }

    private fun wristAssetContext(): ContextWrapper {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val assetPackage = InstrumentationRegistry.getArguments().getString("wristAssetPackage")
            ?: "com.example.flutter_lina"
        val installedApp = instrumentation.context.createPackageContext(assetPackage, 0)
        return object : ContextWrapper(instrumentation.context) {
            override fun getAssets(): AssetManager = installedApp.assets
        }
    }
}


