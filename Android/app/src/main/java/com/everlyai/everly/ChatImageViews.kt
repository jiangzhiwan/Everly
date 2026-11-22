package com.everlyai.everly

import android.app.AlertDialog
import android.app.Dialog
import android.graphics.Bitmap
import android.graphics.Color
import android.util.LruCache
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import androidx.core.view.WindowCompat
import com.everlyai.everly.data.ChatImage
import com.everlyai.everly.data.PendingChatImage
import com.everlyai.everly.data.decodeImage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal class ChatImageViews(private val home: HomeScreen, private val scope: CoroutineScope) {
    private val context = home.context
    private val design = home.design
    private val cache = object : LruCache<String, Bitmap>(8 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount
    }

    fun messageImages(images: List<ChatImage>, owner: CoroutineScope, onOpen: (ChatImage) -> Unit = ::open): View = strip {
        images.forEachIndexed { index, image ->
            val thumbnail = tile(context.getString(R.string.view_chat_image, index + 1)) { onOpen(image) }
            addView(thumbnail, tileSize())
            populate(thumbnail, image.id, owner) { home.repository.imageThumbnail(image.id) }
        }
    }

    fun pendingImages(images: List<PendingChatImage>, owner: CoroutineScope, remove: (PendingChatImage) -> Unit): View = strip {
        images.forEachIndexed { index, image ->
            val tile = tile(context.getString(R.string.remove_chat_image, index + 1)) {
                AlertDialog.Builder(context).setMessage(R.string.remove_chat_image_confirmation)
                    .setNegativeButton(R.string.cancel, null)
                    .setPositiveButton(R.string.delete) { _, _ -> remove(image) }.show()
            }
            addView(tile, tileSize())
            populate(tile, image.image.id, owner) { image.thumbnail }
        }
    }

    private fun strip(build: LinearLayout.() -> Unit) = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = false
        addView(LinearLayout(context).apply(build))
    }

    private fun tile(accessibilityLabel: String, action: () -> Unit) = ImageView(context).apply {
        scaleType = ImageView.ScaleType.CENTER_CROP
        background = design.rounded(design.surfaceStrong, design.border)
        clipToOutline = true
        contentDescription = accessibilityLabel
        isFocusable = true
        setOnClickListener { action() }
    }

    private fun tileSize() = LinearLayout.LayoutParams(design.dp(88), design.dp(88)).apply { marginEnd = design.dp(6) }

    private fun populate(view: ImageView, key: String, owner: CoroutineScope, load: suspend () -> ByteArray?) {
        cache.get(key)?.let { view.setImageBitmap(it); return }
        owner.launch {
            try {
                val bytes = load() ?: return@launch
                val bitmap = withContext(Dispatchers.Default) { decodeImage(bytes, 224) }
                cache.put(key, bitmap)
                view.setImageBitmap(bitmap)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                view.contentDescription = context.getText(R.string.chat_image_unavailable)
            }
        }
    }

    fun open(image: ChatImage) {
        val dialog = Dialog(context, android.R.style.Theme_Material_NoActionBar)
        val progress = ProgressBar(context)
        val full = ZoomableImageView(context).apply {
            contentDescription = context.getText(R.string.chat_photo)
        }
        val error = design.column().apply { visibility = View.GONE }
        val close = viewerButton(R.string.close_image_viewer, "×") { dialog.dismiss() }
        val zoom = LinearLayout(context).apply {
            visibility = View.GONE
            addView(viewerButton(R.string.image_zoom_out, "−") { full.changeZoom(1 / 1.5f) })
            addView(viewerButton(R.string.image_zoom_in, "+") { full.changeZoom(1.5f) })
        }
        var load: Job? = null
        fun loadImage() {
            load?.cancel()
            error.visibility = View.GONE
            progress.visibility = View.VISIBLE
            load = scope.launch {
                try {
                    val bytes = home.repository.imageBytes(image)
                    val bitmap = withContext(Dispatchers.Default) { decodeImage(bytes, 2_560) }
                    full.show(bitmap)
                    zoom.visibility = View.VISIBLE
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    error.visibility = View.VISIBLE
                } finally {
                    progress.visibility = View.GONE
                }
            }
        }
        design.add(error, design.label(context.getText(R.string.chat_image_unavailable), tint = Color.WHITE))
        design.add(error, design.button(R.string.retry, prominent = true, action = ::loadImage), top = 12)
        dialog.setContentView(FrameLayout(context).apply {
            setBackgroundColor(Color.BLACK)
            addView(full, FrameLayout.LayoutParams(-1, -1))
            addView(progress, FrameLayout.LayoutParams(design.dp(44), design.dp(44), Gravity.CENTER))
            addView(error, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER))
            addView(close, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.END).apply {
                topMargin = design.dp(8)
                marginEnd = design.dp(12)
            })
            addView(zoom, FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply {
                bottomMargin = design.dp(12)
            })
        })
        dialog.window?.setBackgroundDrawableResource(android.R.color.black)
        dialog.show()
        dialog.window?.let { window ->
            window.setLayout(-1, -1)
            WindowCompat.getInsetsController(window, window.decorView).apply {
                isAppearanceLightStatusBars = false
                isAppearanceLightNavigationBars = false
            }
        }
        val lifetime = scope.launch {
            try {
                awaitCancellation()
            } finally {
                if (dialog.isShowing) dialog.dismiss()
            }
        }
        dialog.setOnDismissListener {
            load?.cancel()
            lifetime.cancel()
        }
        loadImage()
    }

    private fun viewerButton(label: Int, icon: String, action: () -> Unit) = design.button(label, action = action).apply {
        text = icon
        textSize = 26f
        contentDescription = context.getText(label)
        setTextColor(Color.WHITE)
        background = design.rounded(0x99000000.toInt(), 0x88FFFFFF.toInt(), radius = 20)
    }
}
