package com.ultralytics.yolo

import android.graphics.Bitmap
import android.graphics.Canvas

internal object WristPixels {
    /** Copy only the actual ROI. Canvas rotation matches ImageUtils.prepareBitmapForModel, without preview mirroring. */
    fun copyRoi(source: Bitmap, rotation: Int, box: WristCropper.Box): Bitmap {
        require(rotation in listOf(0, 90, 180, 270))
        val rotated = rotation % 180 != 0
        val width = if (rotated) source.height else source.width
        val height = if (rotated) source.width else source.height
        return Bitmap.createBitmap(box.size, box.size, Bitmap.Config.ARGB_8888).also { roi ->
            Canvas(roi).apply {
                translate(-box.x.toFloat(), -box.y.toFloat())
                translate(width / 2f, height / 2f)
                rotate(rotation.toFloat())
                drawBitmap(source, -source.width / 2f, -source.height / 2f, null)
            }
        }
    }
}
