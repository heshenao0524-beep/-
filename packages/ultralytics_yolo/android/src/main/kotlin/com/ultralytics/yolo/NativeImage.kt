// Ultralytics 🚀 AGPL-3.0 License - https://ultralytics.com/license

package com.ultralytics.yolo

import android.graphics.Bitmap
import androidx.camera.core.ImageProxy
import java.nio.ByteBuffer

/**
 * YUV_420_888 → ARGB_8888 的 JNI 转换。
 *
 * CameraX 的 `OUTPUT_IMAGE_FORMAT_RGBA_8888` 会在 analyzer 之外用 CPU 做一次
 * YUV→RGBA（中端机上 30~50ms/帧），这部分时间不计入 `pre`，却实实在在压低了帧率。
 * 这里直接把三个 plane 交给 native 转换（640x480 约 3~6ms），把这段隐藏开销去掉。
 */
internal object NativeImage {
    @JvmStatic
    private external fun yuv420ToArgb(
        y: ByteBuffer,
        u: ByteBuffer,
        v: ByteBuffer,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int,
        width: Int,
        height: Int,
        bitmap: Bitmap,
    ): Int

    private val available: Boolean by lazy {
        try {
            System.loadLibrary("ultralytics")
            true
        } catch (t: Throwable) {
            false
        }
    }

    /** 返回 null 表示原生库不可用或参数不支持，调用方应回退旧路径。 */
    fun toBitmap(imageProxy: ImageProxy): Bitmap? {
        if (!available) return null
        val planes = imageProxy.planes
        if (planes.size < 3) return null
        val w = imageProxy.width
        val h = imageProxy.height
        if (w <= 0 || h <= 0) return null

        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val rc = yuv420ToArgb(
            planes[0].buffer,
            planes[1].buffer,
            planes[2].buffer,
            planes[0].rowStride,
            planes[1].rowStride,
            planes[1].pixelStride,
            w,
            h,
            bitmap,
        )
        if (rc != 0) {
            bitmap.recycle()
            return null
        }
        return bitmap
    }
}
