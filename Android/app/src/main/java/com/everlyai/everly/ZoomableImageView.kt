package com.everlyai.everly

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Matrix
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.widget.ImageView

internal class ZoomableImageView(context: Context) : ImageView(context) {
    private val transform = Matrix()
    private var fit = 1f
    private var zoom = 1f
    private var offsetX = 0f
    private var offsetY = 0f

    private val pinch = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector: ScaleGestureDetector): Boolean {
            setZoom(zoom * detector.scaleFactor, detector.focusX, detector.focusY)
            return true
        }
    }).apply { isQuickScaleEnabled = false }

    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(event: MotionEvent): Boolean = true

        override fun onSingleTapConfirmed(event: MotionEvent): Boolean = performClick()

        override fun onDoubleTap(event: MotionEvent): Boolean {
            setZoom(if (zoom > MIN_ZOOM) MIN_ZOOM else 2.5f, event.x, event.y)
            return true
        }

        override fun onScroll(start: MotionEvent?, current: MotionEvent, distanceX: Float, distanceY: Float): Boolean {
            if (pinch.isInProgress || current.pointerCount != 1 || zoom <= MIN_ZOOM) return false
            offsetX -= distanceX
            offsetY -= distanceY
            applyTransform()
            return true
        }
    })

    init {
        scaleType = ScaleType.MATRIX
        isClickable = true
    }

    fun show(bitmap: Bitmap) {
        setImageBitmap(bitmap)
        fitImage()
    }

    fun changeZoom(multiplier: Float) = setZoom(zoom * multiplier, width / 2f, height / 2f)

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        fitImage()
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (drawable == null) return false
        pinch.onTouchEvent(event)
        gestures.onTouchEvent(event)
        return true
    }

    override fun performClick(): Boolean = super.performClick()

    private fun fitImage() {
        val image = drawable ?: return
        if (width == 0 || height == 0 || image.intrinsicWidth <= 0 || image.intrinsicHeight <= 0) return
        fit = minOf(width.toFloat() / image.intrinsicWidth, height.toFloat() / image.intrinsicHeight)
        zoom = MIN_ZOOM
        offsetX = 0f
        offsetY = 0f
        applyTransform()
    }

    private fun setZoom(requested: Float, pivotX: Float, pivotY: Float) {
        if (drawable == null || !requested.isFinite()) return
        val next = requested.coerceIn(MIN_ZOOM, MAX_ZOOM)
        val ratio = next / zoom
        offsetX = pivotX - (pivotX - offsetX) * ratio
        offsetY = pivotY - (pivotY - offsetY) * ratio
        zoom = next
        applyTransform()
    }

    private fun applyTransform() {
        val image = drawable ?: return
        val scale = fit * zoom
        offsetX = constrainedOffset(offsetX, width - image.intrinsicWidth * scale)
        offsetY = constrainedOffset(offsetY, height - image.intrinsicHeight * scale)
        transform.setScale(scale, scale)
        transform.postTranslate(offsetX, offsetY)
        imageMatrix = transform
    }

    private fun constrainedOffset(position: Float, remaining: Float): Float =
        if (remaining >= 0f) remaining / 2f else position.coerceIn(remaining, 0f)

    private companion object {
        const val MIN_ZOOM = 1f
        const val MAX_ZOOM = 5f
    }
}
