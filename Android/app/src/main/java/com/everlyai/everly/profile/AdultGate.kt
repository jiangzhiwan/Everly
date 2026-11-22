package com.everlyai.everly.profile

import android.app.DatePickerDialog
import android.content.Context
import android.view.Gravity
import android.view.View
import android.widget.CheckBox
import android.widget.FrameLayout
import android.widget.ScrollView
import com.everlyai.everly.R
import com.everlyai.everly.design.EverlyDesign
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal object AdultEligibility {
    fun meetsMinimumAge(birth: LocalDate, today: LocalDate): Boolean {
        val years = today.year - birth.year
        if (birth.year <= 0 || birth.isAfter(today)) return false
        if (years != 18) return years > 18
        return (today.monthValue * 100 + today.dayOfMonth) >= (birth.monthValue * 100 + birth.dayOfMonth)
    }
}

internal class AdultConfirmation(context: Context) {
    private val prefs = context.getSharedPreferences("adult_confirmation", Context.MODE_PRIVATE)

    fun isConfirmed(now: Long = System.currentTimeMillis()): Boolean =
        prefs.getInt("version", 0) == 1 && prefs.getLong("confirmed_at", 0) in 1..now

    fun confirm(): Boolean = prefs.edit()
        .putInt("version", 1)
        .putLong("confirmed_at", System.currentTimeMillis())
        .commit()
}

internal class AdultGate(
    private val design: EverlyDesign,
    private val storage: AdultConfirmation,
    private val scope: CoroutineScope,
    private val confirmed: () -> Unit,
) {
    private val context = design.context
    private var birthday = LocalDate.now()
    private val formatter = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
    private val issue = design.label("", 14f, tint = design.destructive).apply {
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val declaration = CheckBox(context).apply {
        setText(R.string.adult_declaration)
        setTextColor(design.ink)
        minHeight = design.dp(48)
    }
    private val date = design.button(R.string.birth_date, action = ::chooseDate)
    private val submitButton = design.button(R.string.adult_continue, prominent = true, action = ::submit)

    val view = ScrollView(context).apply {
        val content = design.column().apply {
            setPadding(design.dp(16), design.dp(16), design.dp(16), design.dp(24))
        }
        design.brand(64, content)
        design.add(content, design.label(context.getText(R.string.adult_confirmation), 32f, bold = true), top = 20)
        design.add(content, design.label(context.getText(R.string.adult_description), tint = design.muted), top = 20)
        val controls = design.column().apply {
            background = design.rounded(design.surfaceStrong, design.alpha(design.rose, 46))
            setPadding(design.dp(16), design.dp(16), design.dp(16), design.dp(16))
        }
        design.add(controls, design.label(context.getText(R.string.birth_date), bold = true))
        date.gravity = Gravity.START or Gravity.CENTER_VERTICAL
        date.text = birthday.format(formatter)
        design.add(controls, date)
        design.add(controls, declaration, top = 16)
        design.add(content, controls, top = 20)
        design.add(content, issue, top = 20)
        design.add(content, submitButton, top = 20)
        addView(content, FrameLayout.LayoutParams(-1, -2))
    }

    private fun chooseDate() {
        DatePickerDialog(context, { _, year, month, day ->
            birthday = LocalDate.of(year, month + 1, day)
            date.text = birthday.format(formatter)
            issue.visibility = View.GONE
        }, birthday.year, birthday.monthValue - 1, birthday.dayOfMonth).apply {
            datePicker.maxDate = LocalDate.now().atTime(LocalTime.NOON).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
        }.show()
    }

    private fun submit() {
        when {
            !declaration.isChecked -> showIssue(R.string.adult_declaration_error)
            !AdultEligibility.meetsMinimumAge(birthday, LocalDate.now()) -> showIssue(R.string.adult_age_error)
            else -> {
                submitButton.isEnabled = false
                scope.launch {
                    val saved = withContext(Dispatchers.IO) {
                        try {
                            storage.confirm()
                        } catch (_: RuntimeException) {
                            false
                        }
                    }
                    if (saved) confirmed() else {
                        submitButton.isEnabled = true
                        showIssue(R.string.adult_storage_error)
                    }
                }
            }
        }
    }

    private fun showIssue(message: Int) {
        issue.setText(message)
        issue.visibility = View.VISIBLE
    }
}
