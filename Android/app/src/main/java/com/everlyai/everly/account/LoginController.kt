package com.everlyai.everly.account

import com.everlyai.everly.cloud.AuthService
import com.everlyai.everly.cloud.AuthSession
import com.everlyai.everly.cloud.CloudFailure
import com.everlyai.everly.cloud.CloudIssue
import com.everlyai.everly.cloud.EmailCodePurpose
import com.everlyai.everly.cloud.SignupResult
import com.everlyai.everly.cloud.isEmailValid
import com.everlyai.everly.cloud.normalizeEmail
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

internal enum class LoginMode(val purpose: EmailCodePurpose?) {
    PASSWORD(null), CODE(EmailCodePurpose.LOGIN), REGISTER(EmailCodePurpose.SIGNUP),
    RESET(EmailCodePurpose.RECOVERY),
}

internal enum class LoginNotice { CODE_SENT, SIGNUP_CODE_SENT, RESET_CODE_SENT, CODE_RESENT }

internal data class LoginState(
    val mode: LoginMode = LoginMode.PASSWORD,
    val email: String = "",
    val password: String = "",
    val confirmPassword: String = "",
    val code: String = "",
    val challengeEmail: String? = null,
    val resendSeconds: Int = 0,
    val busy: Boolean = false,
    val savingSession: Boolean = false,
    val issue: CloudIssue? = null,
    val notice: LoginNotice? = null,
) {
    val awaitingCode get() = challengeEmail != null
    private val validCode get() = code.length == 6
    private val validEmail get() = isEmailValid(normalizeEmail(email))
    val canSubmit: Boolean
        get() = !busy && validEmail && when (mode) {
            LoginMode.PASSWORD -> password.isNotEmpty()
            LoginMode.CODE -> if (awaitingCode) validCode else resendSeconds == 0
            LoginMode.REGISTER -> if (awaitingCode) validCode else password.length >= 6 && password == confirmPassword
            LoginMode.RESET -> if (awaitingCode) validCode && password.length >= 6 else resendSeconds == 0
        }
}

internal class LoginController(
    private val auth: AuthService,
    private val saveSession: suspend (AuthSession) -> Unit,
    private val scope: CoroutineScope,
    private val elapsedMillis: () -> Long,
) {
    private val mutableState = MutableStateFlow(LoginState())
    val state = mutableState.asStateFlow()
    private val cooldowns = mutableMapOf<CodeRecipient, Long>()
    private var actionJob: Job? = null
    private var timerJob: Job? = null
    private var revision = 0L
    private var recovery: Pair<String, AuthSession>? = null

    fun mode(mode: LoginMode) {
        val current = state.value
        if (current.mode == mode || current.savingSession) return
        cancelAction()
        setState(LoginState(mode = mode, email = current.email))
    }

    fun email(email: String) {
        val current = state.value
        if (current.busy || current.awaitingCode) return
        setState(current.copy(email = email, issue = null, notice = null))
    }

    fun changeCodeEmail() {
        val current = state.value
        if (!current.awaitingCode || current.savingSession) return
        cancelAction()
        setState(LoginState(mode = current.mode, email = current.email))
    }

    fun password(text: String) = edit { it.copy(password = text) }
    fun confirmation(text: String) = edit { it.copy(confirmPassword = text) }
    fun code(text: String) = edit { it.copy(code = text.filter { char -> char in '0'..'9' }.take(6)) }

    fun submit() {
        val current = state.value
        if (!current.canSubmit) return
        val email = current.challengeEmail ?: normalizeEmail(current.email)
        runAction {
            when (current.mode) {
                LoginMode.PASSWORD -> finish(auth.passwordLogin(email, current.password))
                LoginMode.CODE -> if (current.awaitingCode) {
                    finish(auth.verifyCode(email, current.code, EmailCodePurpose.LOGIN))
                } else {
                    send(email, EmailCodePurpose.LOGIN, LoginNotice.CODE_SENT)
                }
                LoginMode.REGISTER -> if (current.awaitingCode) {
                    finish(auth.verifyCode(email, current.code, EmailCodePurpose.SIGNUP))
                } else {
                    when (val result = auth.signup(email, current.password)) {
                        is SignupResult.Authenticated -> finish(result.session)
                        SignupResult.NeedsVerification -> {
                            startCooldown(email, EmailCodePurpose.SIGNUP)
                            challenge(email, LoginNotice.SIGNUP_CODE_SENT)
                        }
                    }
                }
                LoginMode.RESET -> if (current.awaitingCode) {
                    val retry = recovery?.takeIf { it.first == current.code }?.second
                    val verified = retry ?: auth.verifyCode(email, current.code, EmailCodePurpose.RECOVERY)
                    currentCoroutineContext().ensureActive()
                    recovery = current.code to verified
                    try {
                        auth.updatePassword(verified, current.password)
                    } catch (failure: CloudFailure) {
                        if (failure.issue == CloudIssue.INVALID_SESSION || failure.issue == CloudIssue.AUTH_REQUIRED) {
                            recovery = null
                        }
                        throw failure
                    }
                    finish(verified)
                } else {
                    send(email, EmailCodePurpose.RECOVERY, LoginNotice.RESET_CODE_SENT)
                }
            }
        }
    }

    fun resend() {
        val current = state.value
        val email = current.challengeEmail ?: return
        val purpose = current.mode.purpose ?: return
        if (current.busy || current.resendSeconds > 0) return
        runAction { send(email, purpose, LoginNotice.CODE_RESENT) }
    }

    fun clear() {
        cancelAction()
        timerJob?.cancel()
        mutableState.value = LoginState()
    }

    private fun edit(transform: (LoginState) -> LoginState) {
        if (state.value.busy) return
        mutableState.update { transform(it).copy(issue = null) }
    }

    private fun runAction(action: suspend () -> Unit) {
        if (state.value.busy) return
        val revision = ++this.revision
        mutableState.update { it.copy(busy = true, issue = null, notice = null) }
        actionJob = scope.launch {
            try {
                action()
            } catch (failure: CloudFailure) {
                if (revision == this@LoginController.revision) {
                    mutableState.update { it.copy(issue = failure.issue) }
                }
            } finally {
                if (revision == this@LoginController.revision) {
                    mutableState.update { it.copy(busy = false, savingSession = false) }
                }
            }
        }
    }

    private suspend fun send(email: String, purpose: EmailCodePurpose, notice: LoginNotice) {
        startCooldown(email, purpose)
        auth.sendCode(email, purpose)
        challenge(email, notice)
    }

    private suspend fun challenge(email: String, notice: LoginNotice) {
        currentCoroutineContext().ensureActive()
        recovery = null
        setState(state.value.copy(
            email = email, challengeEmail = email, password = "", confirmPassword = "", code = "",
            notice = notice,
        ))
    }

    private suspend fun finish(session: AuthSession) {
        currentCoroutineContext().ensureActive()
        mutableState.update { it.copy(savingSession = true, password = "", confirmPassword = "", code = "") }
        recovery = null
        saveSession(session)
    }

    private fun cancelAction() {
        revision += 1
        recovery = null
        actionJob?.cancel()
    }

    private fun startCooldown(email: String, purpose: EmailCodePurpose) {
        val now = elapsedMillis()
        cooldowns.entries.removeAll { it.value <= now }
        cooldowns[CodeRecipient(email, purpose)] = now + COOLDOWN_MILLIS
        setState(state.value)
    }

    private fun setState(state: LoginState) {
        val recipient = state.mode.purpose?.let { CodeRecipient(state.challengeEmail ?: normalizeEmail(state.email), it) }
        val until = cooldowns[recipient] ?: 0
        timerJob?.cancel()
        val seconds = remaining(until)
        mutableState.value = state.copy(resendSeconds = seconds)
        if (seconds > 0) {
            timerJob = scope.launch {
                var left = seconds
                while (left > 0) {
                    val millis = until - elapsedMillis()
                    if (millis > 0) delay((millis - 1) % 1000 + 1)
                    left = remaining(until)
                    mutableState.update { it.copy(resendSeconds = left) }
                }
            }
        }
    }

    private fun remaining(until: Long): Int = ((until - elapsedMillis() + 999) / 1000).toInt().coerceAtLeast(0)

    private data class CodeRecipient(val email: String, val purpose: EmailCodePurpose)

    private companion object {
        const val COOLDOWN_MILLIS = 60_000L
    }
}
