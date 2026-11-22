package com.everlyai.everly.cloud

import com.everlyai.everly.account.LoginController
import com.everlyai.everly.account.LoginMode
import com.everlyai.everly.account.LoginNotice
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import okhttp3.Request
import okio.Buffer
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class AuthFlowTest {
    @Test
    fun otpMethodsMatchTheirEndpointAndPurpose() = runTest {
        val requests = mutableListOf<Request>()
        val auth = SupabaseAuth(CloudHttp(CloudTransport { request ->
            requests += request
            CloudResponse(200, session.encode().toString())
        }))
        auth.sendCode(" USER@Example.Com ", EmailCodePurpose.LOGIN)
        auth.sendCode(" USER@Example.Com ", EmailCodePurpose.SIGNUP)
        auth.sendCode(" USER@Example.Com ", EmailCodePurpose.RECOVERY)
        EmailCodePurpose.entries.forEach { auth.verifyCode(" USER@Example.Com ", "123456", it) }

        assertEquals(listOf("/auth/v1/otp", "/auth/v1/resend", "/auth/v1/recover"),
            requests.take(3).map { it.url.encodedPath })
        assertFalse(requests.first().payload().getBoolean("create_user"))
        assertEquals("signup", requests[1].payload().getString("type"))
        assertEquals(listOf("email", "signup", "recovery"), requests.drop(3).map { it.payload().getString("type") })
        assertTrue(requests.all { it.payload().getString("email") == "user@example.com" })
    }

    @Test
    fun signupDistinguishesPendingAutoConfirmedAndMalformedResponses() = runTest {
        var body = json("id" to session.userId.toString()).toString()
        val auth = SupabaseAuth(CloudHttp(CloudTransport { CloudResponse(200, body) }), now = { 0 })
        assertEquals(SignupResult.NeedsVerification, auth.signup("user@example.com", "abcdef"))
        body = session.encode().toString()
        assertEquals(SignupResult.Authenticated(session), auth.signup("user@example.com", "abcdef"))
        body = "{}"
        val issue = try {
            auth.signup("user@example.com", "abcdef")
            null
        } catch (failure: CloudFailure) {
            failure.issue
        }
        assertEquals(CloudIssue.RESPONSE, issue)
    }

    @Test
    fun loginPublishesBeforeEitherAccountRequestReturns() = runTest {
        val read = CompletableDeferred<AccountSnapshot>()
        val auth = FakeAuth()
        val store = MemoryCredentials()
        val reader = object : AccountReader {
            override suspend fun state(session: AuthSession) = read.await()
            override suspend fun profile(session: AuthSession): CloudProfile? = throw CloudFailure(CloudIssue.NETWORK)
        }
        val controller = SessionController(auth, store, reader, backgroundScope, StandardTestDispatcher(testScheduler)) { 10 }
        controller.authenticate(session)
        runCurrent()

        assertEquals(session, controller.entry.value.session)
        assertTrue(controller.account.value.syncing)
        assertEquals(CloudIssue.NETWORK, controller.account.value.issue)
        assertEquals(session, store.value)

        read.complete(snapshot)
        runCurrent()
        assertEquals(snapshot, controller.account.value.state)
        assertFalse(controller.account.value.syncing)
        assertEquals(session, controller.entry.value.session)
    }

    @Test
    fun logoutDiscardsLateAccountResults() = runTest {
        val read = CompletableDeferred<AccountSnapshot>()
        val reader = object : AccountReader {
            override suspend fun state(session: AuthSession) = withContext(NonCancellable) { read.await() }
            override suspend fun profile(session: AuthSession): CloudProfile? = null
        }
        val store = MemoryCredentials()
        val controller = SessionController(FakeAuth(), store, reader, backgroundScope, StandardTestDispatcher(testScheduler)) { 0 }
        controller.authenticate(session)
        runCurrent()
        controller.signOut()
        read.complete(snapshot)
        runCurrent()
        assertEquals(EntryNotice.SIGNED_OUT, controller.entry.value.notice)
        assertNull(controller.entry.value.session)
        assertNull(store.value)
        assertEquals(AccountData(), controller.account.value)
    }

    @Test
    fun restoreRetainsCredentialsAfterNetworkFailureAndPersistsRotatedRefresh() = runTest {
        val initial = session.copy(expiresAt = 10)
        val rotated = session.copy(refreshToken = "rotated")
        val store = MemoryCredentials(initial)
        val auth = FakeAuth()
        auth.refreshHandler = { throw CloudFailure(CloudIssue.NETWORK) }
        val controller = SessionController(auth, store, reader, backgroundScope, StandardTestDispatcher(testScheduler)) { 20 }
        controller.restore()
        runCurrent()
        assertEquals(EntryNotice.RESTORE_UNAVAILABLE, controller.entry.value.notice)
        assertEquals(initial, store.value)
        auth.refreshHandler = { rotated }
        controller.restore()
        runCurrent()
        assertEquals(rotated, store.value)
        assertEquals(rotated, controller.entry.value.session)
    }

    @Test
    fun concurrentCallsShareRefreshRotation() = runTest {
        var now = 10L
        val auth = FakeAuth()
        val refresh = CompletableDeferred<AuthSession>()
        var refreshes = 0
        auth.refreshHandler = { refreshes++; refresh.await() }
        val store = MemoryCredentials()
        val controller = SessionController(auth, store, reader, backgroundScope, StandardTestDispatcher(testScheduler)) { now }
        controller.authenticate(session)
        runCurrent()
        now = session.expiresAt - 10
        val first = async { controller.activeSession() }
        val second = async { controller.activeSession() }
        runCurrent()
        assertEquals(1, refreshes)
        val rotated = session.copy(refreshToken = "rotated", expiresAt = now + 3600)
        refresh.complete(rotated)
        assertEquals(rotated, first.await())
        assertEquals(rotated, second.await())
        assertEquals(rotated, store.value)
    }

    @Test
    fun accountEndpointsRejectingCachedTokenShareOneRefresh() = runTest {
        val rotated = session.copy(accessToken = "fresh", refreshToken = "rotated")
        val auth = FakeAuth()
        var refreshes = 0
        auth.refreshHandler = { refreshes++; rotated }
        val accountReader = object : AccountReader {
            override suspend fun state(session: AuthSession): AccountSnapshot {
                if (session.accessToken != "fresh") throw CloudFailure(CloudIssue.AUTH_REQUIRED)
                return snapshot
            }

            override suspend fun profile(session: AuthSession): CloudProfile {
                if (session.accessToken != "fresh") throw CloudFailure(CloudIssue.AUTH_REQUIRED)
                return CloudProfile(session.userId, "Everly")
            }
        }
        val store = MemoryCredentials(session)
        val controller = SessionController(auth, store, accountReader, backgroundScope, StandardTestDispatcher(testScheduler)) { 0 }
        controller.restore()
        runCurrent()
        assertEquals(1, refreshes)
        assertEquals(rotated, controller.entry.value.session)
        assertEquals(snapshot, controller.account.value.state)
        assertEquals(CloudProfile(session.userId, "Everly"), controller.account.value.profile)
    }

    @Test
    fun duplicateTapsAndModeChangesDoNotLeakLateResults() = runTest {
        val auth = FakeAuth()
        val finish = CompletableDeferred<AuthSession>()
        var authenticationCount = 0
        var requests = 0
        auth.loginHandler = { requests++; withContext(NonCancellable) { finish.await() } }
        val login = LoginController(auth, { authenticationCount++ }, backgroundScope) { testScheduler.currentTime }
        login.email("user@example.com")
        login.password("abcdef")
        login.submit()
        login.submit()
        runCurrent()
        assertEquals(1, requests)
        login.mode(LoginMode.REGISTER)
        finish.complete(session)
        runCurrent()
        assertEquals(0, authenticationCount)
        assertEquals(LoginMode.REGISTER, login.state.value.mode)
        assertFalse(login.state.value.busy)
    }

    @Test
    fun signupKeepsCodeBoundToItsRecipientAndCooldownAcrossModes() = runTest {
        val auth = FakeAuth()
        var verifiedEmail: String? = null
        auth.verifyHandler = { email, _, purpose ->
            assertEquals(EmailCodePurpose.SIGNUP, purpose)
            verifiedEmail = email
            session
        }
        val login = LoginController(auth, {}, backgroundScope) { testScheduler.currentTime }
        login.mode(LoginMode.REGISTER)
        login.email(" User@Example.Com ")
        login.password("abcdef")
        login.confirmation("abcdef")
        login.submit()
        runCurrent()
        assertEquals(LoginNotice.SIGNUP_CODE_SENT, login.state.value.notice)
        assertEquals(60, login.state.value.resendSeconds)
        login.email("other@example.com")
        login.code("1a23 4567")
        login.submit()
        runCurrent()
        assertEquals("user@example.com", verifiedEmail)
        login.mode(LoginMode.CODE)
        login.mode(LoginMode.REGISTER)
        assertEquals(60, login.state.value.resendSeconds)
        advanceTimeBy(60_000)
        runCurrent()
        assertEquals(0, login.state.value.resendSeconds)
    }

    @Test
    fun passwordUpdateRetryDoesNotConsumeTheRecoveryCodeTwice() = runTest {
        val auth = FakeAuth()
        var updates = 0
        var verifications = 0
        var savedSession: AuthSession? = null
        auth.verifyHandler = { _, _, purpose ->
            assertEquals(EmailCodePurpose.RECOVERY, purpose)
            verifications++
            session
        }
        auth.updateHandler = { _, _ ->
            if (++updates == 1) throw CloudFailure(CloudIssue.NETWORK)
        }
        val login = LoginController(auth, { savedSession = it }, backgroundScope) { testScheduler.currentTime }
        login.mode(LoginMode.RESET)
        login.email("user@example.com")
        login.submit()
        runCurrent()
        login.code("123456")
        login.password("newpass")
        login.submit()
        runCurrent()
        assertEquals(CloudIssue.NETWORK, login.state.value.issue)
        assertNull(savedSession)
        login.submit()
        runCurrent()
        assertEquals(1, verifications)
        assertEquals(2, updates)
        assertEquals(session, savedSession)
    }

    private fun Request.payload() = JSONObject(Buffer().also { body?.writeTo(it) }.readUtf8())

    private class MemoryCredentials(var value: AuthSession? = null) : CredentialStore {
        override fun read() = value
        override fun write(session: AuthSession) { value = session }
        override fun clear() { value = null }
    }

    private class FakeAuth : AuthService {
        var loginHandler: suspend () -> AuthSession = { session }
        var refreshHandler: suspend () -> AuthSession = { session }
        var verifyHandler: suspend (String, String, EmailCodePurpose) -> AuthSession = { _, _, _ -> session }
        var updateHandler: suspend (AuthSession, String) -> Unit = { _, _ -> }
        override suspend fun passwordLogin(email: String, password: String) = loginHandler()
        override suspend fun sendCode(email: String, purpose: EmailCodePurpose) = Unit
        override suspend fun verifyCode(email: String, code: String, purpose: EmailCodePurpose) = verifyHandler(email, code, purpose)
        override suspend fun signup(email: String, password: String) = SignupResult.NeedsVerification
        override suspend fun updatePassword(session: AuthSession, password: String) = updateHandler(session, password)
        override suspend fun refresh(refreshToken: String) = refreshHandler()
        override suspend fun logout(accessToken: String) = Unit
    }

    private companion object {
        val session = AuthSession(UUID.fromString("9004d113-3a0c-4a48-988c-145007c80c55"), "user@example.com",
            "access", "refresh", 1000)
        val snapshot = AccountSnapshot("free", "subscription", 10, 0,
            AccountSnapshot.Subscription("none", "free", null, false, null),
            AccountSnapshot.Limits(null, null, false, null), emptyMap(), null, null)
        val reader = object : AccountReader {
            override suspend fun state(session: AuthSession) = snapshot
            override suspend fun profile(session: AuthSession): CloudProfile? = null
        }
    }
}
