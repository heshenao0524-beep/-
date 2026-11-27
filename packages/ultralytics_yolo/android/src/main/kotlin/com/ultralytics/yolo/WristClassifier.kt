package com.ultralytics.yolo

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorBuffer
import com.google.ai.edge.litert.TensorType
import java.io.File
import java.security.MessageDigest

/** Dedicated CPU path: never use YOLO layout guesses or YOLO classification postprocessing. */
internal class WristClassifier private constructor(
    private val model: CompiledModel,
    private val inputs: List<TensorBuffer>,
    private val outputs: List<TensorBuffer>,
    private val modelFile: File,
) : AutoCloseable {
    private val resized = Bitmap.createBitmap(224, 224, Bitmap.Config.ARGB_8888)
    private val canvas = Canvas(resized)
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val pixels = IntArray(224 * 224)
    private val input = FloatArray(224 * 224 * 3)

    fun classify(roi: Bitmap): List<Double> {
        // Crops are square by contract. Keep explicit black letterboxing for preprocessing parity.
        canvas.drawColor(Color.BLACK)
        val gain = minOf(224.0 / roi.width, 224.0 / roi.height)
        val width = kotlin.math.round(roi.width * gain).toInt()
        val height = kotlin.math.round(roi.height * gain).toInt()
        val x = (224 - width) / 2
        val y = (224 - height) / 2
        canvas.drawBitmap(roi, null, Rect(x, y, x + width, y + height), paint)
        resized.getPixels(pixels, 0, 224, 0, 0, 224, 224)
        for (i in pixels.indices) {
            val p = pixels[i]
            input[i * 3] = ((p ushr 16) and 255) / 255f
            input[i * 3 + 1] = ((p ushr 8) and 255) / 255f
            input[i * 3 + 2] = (p and 255) / 255f
        }
        inputs.single().writeFloat(input)
        model.run(inputs, outputs)
        val scores = outputs.single().readFloat()
        require(scores.size == 3 && scores.all { it.isFinite() && it >= 0f && it <= 1f } &&
            kotlin.math.abs(scores.sum() - 1f) <= .01f) { "Invalid wrist softmax scores" }
        return scores.map { it.toDouble() } // already softmax: normal / dorsiflexion / unclear
    }

    override fun close() {
        inputs.forEach { runCatching { it.close() } }
        outputs.forEach { runCatching { it.close() } }
        runCatching { model.close() }
        resized.recycle()
        modelFile.delete()
    }

    companion object {
        const val MODEL_ID = "p1p2_bn_frozen_seed123_75_fp32"
        const val ASSET = "assets/models/wrist/seed123-75.tflite"
        const val SHA256 = "18a0fd561a7ea2a5cb6637286bde22afc6f12a655ebb74d8c93ddd616fc37c0e"

        private fun TensorType.matchesBatchOne(vararg featureDims: Int): Boolean {
            val dims = layout?.dimensions ?: return false
            return elementType == TensorType.ElementType.FLOAT &&
                dims.size == featureDims.size + 1 && (dims[0] == 1 || dims[0] == -1) &&
                featureDims.indices.all { dims[it + 1] == featureDims[it] }
        }

        fun open(context: Context, asset: String): WristClassifier {
            require(asset == ASSET) { "Unsupported wrist model asset" }
            val bytes = context.assets.open("flutter_assets/$asset").use { it.readBytes() }
            val digest = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
            require(digest == SHA256) { "Wrist model hash mismatch" }
            val file = File.createTempFile("wrist-${SHA256.take(12)}-", ".tflite", context.cacheDir)
            // Each view owns its file until close; never overwrite another compiled model's mmap.
            val options = CompiledModel.Options(Accelerator.CPU).apply {
                cpuOptions = CompiledModel.CpuOptions(numThreads = 1)
            }
            val compiled = try {
                file.outputStream().use { it.write(bytes) }
                CompiledModel.create(file.absolutePath, options)
            } catch (error: Throwable) {
                file.delete()
                throw error
            }
            var inputs = emptyList<TensorBuffer>()
            var outputs = emptyList<TensorBuffer>()
            try {
                // Names are from this export's serving_default signature, not inferred from buffer size.
                val input = compiled.getInputTensorType(inputName = "images")
                val output = compiled.getOutputTensorType(outputName = "output_0")
                require(input.matchesBatchOne(224, 224, 3)) {
                    "Wrist input must be FLOAT NHWC [1,224,224,3]; got ${input.elementType} ${input.layout?.dimensions}"
                }
                require(output.matchesBatchOne(3)) {
                    "Wrist output must be FLOAT [1,3]; got ${output.elementType} ${output.layout?.dimensions}"
                }
                // The SHA-pinned export stores a concrete batch of 1, but LiteRT exposes
                // the dynamic batch from the signature. Require actual CPU buffer sizes for batch 1.
                val inputBytes = compiled.getInputBufferRequirements(inputName = "images").bufferSize
                val outputBytes = compiled.getOutputBufferRequirements(outputName = "output_0").bufferSize
                require(inputBytes == 224 * 224 * 3 * Float.SIZE_BYTES && outputBytes == 3 * Float.SIZE_BYTES) {
                    "Wrist batch-1 buffers mismatch: input=$inputBytes bytes, output=$outputBytes bytes"
                }
                inputs = compiled.createInputBuffers()
                outputs = compiled.createOutputBuffers()
                require(inputs.size == 1 && outputs.size == 1) { "Wrist model must have one input/output" }
                return WristClassifier(compiled, inputs, outputs, file)
            } catch (error: Throwable) {
                inputs.forEach { runCatching { it.close() } }
                outputs.forEach { runCatching { it.close() } }
                runCatching { compiled.close() }
                file.delete()
                throw error
            }
        }
    }
}

