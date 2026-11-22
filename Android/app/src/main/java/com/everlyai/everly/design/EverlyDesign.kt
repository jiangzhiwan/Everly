package com.everlyai.everly.design

import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import com.everlyai.everly.R
import com.everlyai.everly.cloud.CloudIssue
import kotlin.math.roundToInt

internal class EverlyDesign(val context: Context) {
    private val dark = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
        Configuration.UI_MODE_NIGHT_YES
    val ink = color(0x3D3B4F, 0xF0EDF7)
    val muted = color(0x807A94, 0xB3ADC4)
    val cream = color(0xFFFAF5, 0x131217)
    val pink = color(0xFFE0EB, 0x6B334A)
    val rose = color(0xFA9EC2, 0xFF99C2)
    val surface = color(0xFFEDF2, 0x211F2E)
    val surfaceStrong = color(0xFFDEEB, 0x2E293D)
    val border = color(0xBDDBFF, 0x665785)
    val destructive = color(0xC93B3D, 0xFF6E70)

    fun dp(points: Int) = (points * context.resources.displayMetrics.density).roundToInt()

    fun background() = GradientDrawable(
        GradientDrawable.Orientation.TL_BR,
        intArrayOf(
            color(0xFFE6F0, 0x291721), color(0xFFFBF9, 0x211A1F),
            color(0xFFE8BA, 0x332617), color(0xFFF0F5, 0x1C141C),
        )
    )

    fun rounded(fill: Int, outline: Int? = null, radius: Int = 8) = GradientDrawable().apply {
        setColor(fill)
        cornerRadius = dp(radius).toFloat()
        outline?.let { setStroke(dp(1), it) }
    }

    fun label(text: CharSequence, size: Float = 16f, bold: Boolean = false, tint: Int = ink) =
        TextView(context).apply {
            this.text = text
            textSize = size
            setTextColor(tint)
            if (bold) setTypeface(typeface, Typeface.BOLD)
        }

    fun button(title: Int, prominent: Boolean = false, action: () -> Unit) =
        button(context.getText(title), prominent, action)

    fun button(title: CharSequence, prominent: Boolean = false, action: () -> Unit) =
        Button(context).apply {
            setText(title)
            isAllCaps = false
            textSize = 15f
            gravity = Gravity.CENTER
            minHeight = dp(48)
            minimumHeight = dp(48)
            setPadding(dp(12), dp(6), dp(12), dp(6))
            val tint = if (prominent) color(0x3D3B4F, 0x331E2B) else ink
            setTextColor(ColorStateList(
                arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
                intArrayOf(if (prominent) tint else muted, tint),
            ))
            background = RippleDrawable(
                ColorStateList.valueOf(alpha(rose, if (prominent) 110 else 56)),
                if (prominent) rounded(rose) else rounded(Color.TRANSPARENT),
                rounded(Color.WHITE),
            )
            setOnClickListener { action() }
        }

    fun brand(size: Int, column: LinearLayout, center: Boolean = false) {
        val mark = label("♥", size * 0.52f, bold = true, tint = rose).apply {
            gravity = Gravity.CENTER
            background = rounded(pink, alpha(rose, 46))
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        column.addView(mark, LinearLayout.LayoutParams(dp(size), dp(size)).apply {
            if (center) gravity = Gravity.CENTER_HORIZONTAL
        })
    }

    fun column() = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }

    fun add(column: LinearLayout, view: View, top: Int = 0, width: Int = -1, height: Int = -2) {
        column.addView(view, LinearLayout.LayoutParams(width, height).apply { topMargin = dp(top) })
    }

    fun alpha(color: Int, alpha: Int) = (color and 0x00FFFFFF) or (alpha shl 24)

    private fun color(light: Int, darkValue: Int) = (if (dark) darkValue else light) or 0xFF000000.toInt()
}

internal fun CloudIssue.messageId() = when (this) {
    CloudIssue.NETWORK -> R.string.network_error
    CloudIssue.RESPONSE -> R.string.unexpected_response
    CloudIssue.AUTH_REQUIRED, CloudIssue.INVALID_SESSION -> R.string.session_expired
    CloudIssue.INVALID_CREDENTIALS -> R.string.bad_credentials
    CloudIssue.EMAIL_UNCONFIRMED -> R.string.email_unconfirmed
    CloudIssue.ACCOUNT_EXISTS -> R.string.account_exists
    CloudIssue.RATE_LIMIT -> R.string.rate_limit
    CloudIssue.WEAK_PASSWORD -> R.string.weak_password
    CloudIssue.INVALID_CODE -> R.string.invalid_code
    CloudIssue.INSUFFICIENT_CREDITS -> R.string.cloud_credits_insufficient
    CloudIssue.UNAVAILABLE -> R.string.cloud_unavailable
    CloudIssue.REQUEST_TOO_LARGE -> R.string.chat_images_request_too_large
}
