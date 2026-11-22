package com.everlyai.everly.account

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.text.InputFilter
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import com.everlyai.everly.R
import com.everlyai.everly.cloud.EntryNotice
import com.everlyai.everly.design.EverlyDesign
import com.everlyai.everly.design.messageId

internal class LoginScreen(
    private val design: EverlyDesign,
    private val controller: LoginController,
    private val retryRestore: () -> Unit,
    private val onDebugSkip: (() -> Unit)?,
) {
    private val context = design.context
    private val column = design.column().apply {
        isFocusableInTouchMode = true
        gravity = Gravity.CENTER_HORIZONTAL
        setPadding(design.dp(20), design.dp(40), design.dp(20), design.dp(24))
    }
    val view = ScrollView(context).apply {
        isFillViewport = true
        isVerticalScrollBarEnabled = false
        addView(column, FrameLayout.LayoutParams(-1, -2))
    }
    private var renderedMode: LoginMode? = null
    private var renderedChallenge = false
    private lateinit var primary: Button
    private var resend: Button? = null
    private var retry: Button? = null
    private var debugSkip: Button? = null
    private lateinit var feedback: TextView
    private lateinit var spinner: ProgressBar
    private val fields = mutableListOf<EditText>()
    private val tabs = mutableListOf<Button>()
    private var emailField: EditText? = null
    private var changeEmail: Button? = null

    fun render(state: LoginState, entryNotice: EntryNotice?) {
        if (renderedMode != state.mode || renderedChallenge != state.awaitingCode) {
            val focusCode = renderedMode == state.mode && !renderedChallenge && state.awaitingCode
            rebuild(state, focusCode)
        }
        primary.isEnabled = state.canSubmit
        primary.setText(
            if (state.resendSeconds > 0 && !state.awaitingCode && state.mode in setOf(LoginMode.CODE, LoginMode.RESET)) {
                context.getString(R.string.resend_countdown, state.resendSeconds)
            } else {
                context.getString(state.primaryTitle())
            }
        )
        spinner.visibility = if (state.busy) View.VISIBLE else View.INVISIBLE
        fields.forEach { it.isEnabled = !state.busy }
        emailField?.isEnabled = !state.busy && !state.awaitingCode
        changeEmail?.isEnabled = !state.savingSession
        tabs.forEach { it.isEnabled = !state.savingSession }
        resend?.isEnabled = !state.busy && state.resendSeconds == 0
        resend?.text = if (state.resendSeconds > 0) {
            context.getString(R.string.resend_countdown, state.resendSeconds)
        } else {
            context.getString(R.string.resend_code)
        }
        val message = state.issue?.messageId() ?: state.notice?.messageId() ?: entryNotice?.messageId()
        feedback.visibility = if (message == null) View.GONE else View.VISIBLE
        feedback.setTextColor(if (state.issue != null) design.destructive else design.muted)
        message?.let { feedback.setText(it) }
        retry?.visibility = if (entryNotice == EntryNotice.RESTORE_UNAVAILABLE) View.VISIBLE else View.GONE
        retry?.isEnabled = !state.busy
        debugSkip?.isEnabled = !state.savingSession
    }

    private fun rebuild(state: LoginState, focusCode: Boolean) {
        renderedMode = state.mode
        renderedChallenge = state.awaitingCode
        column.removeAllViews()
        fields.clear()
        tabs.clear()
        resend = null
        changeEmail = null
        design.brand(54, column, center = true)
        design.add(column, design.label(context.getString(state.mode.title()), 23f, bold = true).apply {
            gravity = Gravity.CENTER
            if (android.os.Build.VERSION.SDK_INT >= 28) isAccessibilityHeading = true
        }, top = 10)

        val navigation = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            background = design.rounded(design.surface)
            setPadding(design.dp(4), design.dp(4), design.dp(4), design.dp(4))
        }
        listOf(LoginMode.PASSWORD, LoginMode.CODE).forEach { mode ->
            val button = design.button(mode.title(), prominent = mode == state.mode) { select(mode) }
            button.isSelected = mode == state.mode
            tabs += button
            navigation.addView(button, LinearLayout.LayoutParams(0, -2, 1f))
        }
        design.add(column, wrapped(navigation, 460), top = 26)

        val card = design.column().apply {
            background = design.rounded(design.surfaceStrong, design.alpha(design.rose, 46))
            setPadding(design.dp(18), design.dp(18), design.dp(18), design.dp(18))
        }
        emailField = field(card, if (state.mode == LoginMode.RESET) R.string.registered_email else R.string.email,
            state.email, FieldType.EMAIL, View.AUTOFILL_HINT_EMAIL_ADDRESS, controller::email)
        if (state.awaitingCode) {
            changeEmail = design.button(R.string.change_email) {
                blur()
                controller.changeCodeEmail()
            }.also { design.add(card, it) }
        }
        val isRegistering = state.mode == LoginMode.REGISTER && !state.awaitingCode
        if (state.mode == LoginMode.PASSWORD || isRegistering) {
            field(card, if (isRegistering) R.string.password_min else R.string.password, state.password,
                FieldType.PASSWORD, if (isRegistering) NEW_PASSWORD_HINT else View.AUTOFILL_HINT_PASSWORD,
                controller::password)
        }
        if (isRegistering) {
            field(card, R.string.password_confirm, state.confirmPassword,
                FieldType.PASSWORD, null, controller::confirmation)
        }
        val code = if (state.awaitingCode) {
            field(card, R.string.email_code, state.code, FieldType.CODE, null, controller::code)
        } else null
        if (state.mode == LoginMode.RESET && state.awaitingCode) {
            field(card, R.string.new_password, state.password, FieldType.PASSWORD,
                NEW_PASSWORD_HINT, controller::password)
        }
        fields.filter { it != emailField || !state.awaitingCode }.let { inputs ->
            inputs.forEachIndexed { index, field ->
                val next = inputs.getOrNull(index + 1)
                field.imeOptions = if (next == null) EditorInfo.IME_ACTION_GO else EditorInfo.IME_ACTION_NEXT
                if (next != null) field.nextFocusForwardId = next.id
                field.setOnEditorActionListener { _, actionId, _ ->
                    when (actionId) {
                        EditorInfo.IME_ACTION_NEXT -> next?.requestFocus() == true
                        EditorInfo.IME_ACTION_GO -> { submit(); true }
                        else -> false
                    }
                }
            }
        }
        feedback = design.label("", 14f, tint = design.muted).apply {
            gravity = Gravity.CENTER
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        design.add(card, feedback, top = 14)
        val buttonArea = FrameLayout(context)
        primary = design.button(state.primaryTitle(), prominent = true, action = ::submit)
        buttonArea.addView(primary, FrameLayout.LayoutParams(-1, -2))
        spinner = ProgressBar(context).apply {
            indeterminateTintList = ColorStateList.valueOf(design.ink)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        buttonArea.addView(spinner, FrameLayout.LayoutParams(design.dp(16), design.dp(16), Gravity.END or Gravity.CENTER_VERTICAL)
            .apply { marginEnd = design.dp(9) })
        design.add(card, buttonArea, top = 14)
        if (state.awaitingCode) {
            resend = design.button(R.string.resend_code, action = controller::resend).also { design.add(card, it, top = 4) }
        }
        if (state.mode == LoginMode.PASSWORD) {
            design.add(card, design.button(R.string.forgot_password) { select(LoginMode.RESET) }, top = 4)
        }
        val route = when (state.mode) {
            LoginMode.PASSWORD, LoginMode.CODE -> R.string.register_prompt to LoginMode.REGISTER
            LoginMode.REGISTER -> R.string.already_registered to LoginMode.PASSWORD
            LoginMode.RESET -> R.string.back_to_login to LoginMode.PASSWORD
        }
        design.add(card, design.button(route.first) { select(route.second) }, top = 4)
        retry = design.button(R.string.retry_restore, action = retryRestore).also { design.add(card, it) }
        debugSkip = onDebugSkip?.let { skip ->
            design.button(R.string.debug_skip_login) {
                blur()
                skip()
            }.also { design.add(card, it, top = 8) }
        }
        design.add(column, wrapped(card, 460), top = 18)
        if (focusCode) code?.post {
            if (code.requestFocus()) inputMethod().showSoftInput(code, 0)
        }
    }

    private fun wrapped(child: View, maxWidth: Int) = object : FrameLayout(context) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val size = MeasureSpec.getSize(widthMeasureSpec).coerceAtMost(design.dp(maxWidth))
            super.onMeasure(MeasureSpec.makeMeasureSpec(size, MeasureSpec.EXACTLY), heightMeasureSpec)
        }
    }.apply { addView(child, FrameLayout.LayoutParams(-1, -2)) }

    private fun field(
        card: LinearLayout,
        label: Int,
        value: String,
        kind: FieldType,
        autofill: String?,
        changed: (String) -> Unit,
    ): EditText {
        val input = EditText(context).apply {
            id = View.generateViewId()
            hint = context.getText(label)
            setTextColor(design.ink)
            setHintTextColor(design.muted)
            textSize = 16f
            isSingleLine = true
            inputType = kind.inputType
            if (autofill != null) setAutofillHints(autofill)
            if (kind == FieldType.CODE) filters = arrayOf(
                InputFilter { input, start, end, _, _, _ ->
                    val part = input.subSequence(start, end)
                    part.filter { it in '0'..'9' }.takeIf { it.length != part.length }
                },
                InputFilter.LengthFilter(6),
            )
            setPadding(design.dp(12), design.dp(12), design.dp(12), design.dp(12))
            minimumHeight = design.dp(48)
            background = design.rounded(design.cream, design.alpha(design.rose, 65))
            setText(value)
            addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) { changed(s.toString()) }
                override fun afterTextChanged(s: android.text.Editable?) = Unit
            })
        }
        design.add(card, input, top = if (fields.isEmpty()) 0 else 14)
        fields += input
        return input
    }

    private fun submit() {
        if (!controller.state.value.canSubmit) return
        blur()
        controller.submit()
    }

    private fun select(mode: LoginMode) {
        blur()
        controller.mode(mode)
    }

    private fun blur() {
        inputMethod().hideSoftInputFromWindow(view.windowToken, 0)
        column.requestFocus()
    }

    private fun inputMethod() = context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager

    private enum class FieldType(val inputType: Int) {
        EMAIL(InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS),
        PASSWORD(InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD),
        CODE(InputType.TYPE_CLASS_NUMBER),
    }

    private companion object {
        const val NEW_PASSWORD_HINT = "newPassword"
    }
}

private fun LoginMode.title() = when (this) {
    LoginMode.PASSWORD -> R.string.login_title
    LoginMode.CODE -> R.string.code_title
    LoginMode.REGISTER -> R.string.register_title
    LoginMode.RESET -> R.string.reset_title
}

private fun LoginState.primaryTitle() = when (mode) {
    LoginMode.PASSWORD -> R.string.login
    LoginMode.CODE -> if (awaitingCode) R.string.login else R.string.send_code
    LoginMode.REGISTER -> if (awaitingCode) R.string.verify_and_login else R.string.register
    LoginMode.RESET -> if (awaitingCode) R.string.reset_and_login else R.string.send_reset_code
}

private fun LoginNotice.messageId() = when (this) {
    LoginNotice.CODE_SENT -> R.string.code_sent
    LoginNotice.SIGNUP_CODE_SENT -> R.string.signup_code_sent
    LoginNotice.RESET_CODE_SENT -> R.string.reset_code_sent
    LoginNotice.CODE_RESENT -> R.string.code_resent
}

private fun EntryNotice.messageId() = when (this) {
    EntryNotice.RESTORE_UNAVAILABLE -> R.string.restore_unavailable
    EntryNotice.SESSION_EXPIRED -> R.string.session_expired
    EntryNotice.CREDENTIAL_STORAGE -> R.string.session_storage
    EntryNotice.SIGNED_OUT -> R.string.signed_out
}
