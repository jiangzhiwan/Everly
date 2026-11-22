package com.everlyai.everly.cloud

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.UUID

internal interface CredentialStore {
    fun read(): AuthSession?
    fun write(session: AuthSession)
    fun clear()
}

internal interface AccountReader {
    suspend fun state(session: AuthSession): AccountSnapshot
    suspend fun profile(session: AuthSession): CloudProfile?
}

internal data class EntryState(
    val restoring: Boolean = true,
    val session: AuthSession? = null,
    val notice: EntryNotice? = null,
)

internal enum class EntryNotice { RESTORE_UNAVAILABLE, SESSION_EXPIRED, CREDENTIAL_STORAGE, SIGNED_OUT }

internal data class AccountData(
    val state: AccountSnapshot? = null,
    val profile: CloudProfile? = null,
    val syncing: Boolean = false,
    val issue: CloudIssue? = null,
)

/** All entry points are called from the owning scope's main dispatcher. */
internal class SessionController(
    private val auth: AuthService,
    private val credentials: CredentialStore,
    private val accountReader: AccountReader,
    private val scope: CoroutineScope,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
) {
    private val mutableEntry = MutableStateFlow(EntryState())
    val entry = mutableEntry.asStateFlow()
    private val mutableAccount = MutableStateFlow(AccountData())
    val account = mutableAccount.asStateFlow()

    private var restoreJob: Job? = null
    private var accountJob: Job? = null
    private var refreshJob: Deferred<AuthSession>? = null
    private var credentialCleanup: Job? = null
    private val storageLock = Mutex()
    @Volatile private var generation = 0L
    private var profileRevision = 0L
    private var accountRevision = 0L

    fun restore() {
        if (restoreJob?.isActive == true || entry.value.session != null) return
        val generation = this.generation
        mutableEntry.value = EntryState()
        restoreJob = scope.launch {
            try {
                credentialCleanup?.join()
                val cached = storage(generation) { read() }
                if (cached == null) {
                    if (generation == this@SessionController.generation) mutableEntry.value = EntryState(restoring = false)
                    return@launch
                }
                if (cached.expiresAt > now()) {
                    publish(cached, generation, notice = null)
                } else {
                    val restored = auth.refresh(cached.refreshToken)
                    checkSameAccount(cached, restored)
                    publish(restored, generation, persist(restored, generation))
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: CloudFailure) {
                if (generation != this@SessionController.generation) return@launch
                if (failure.issue.endsSession()) {
                    endSession(EntryNotice.SESSION_EXPIRED)
                } else {
                    mutableEntry.value = EntryState(restoring = false, notice = EntryNotice.RESTORE_UNAVAILABLE)
                }
            } catch (_: Exception) {
                if (generation == this@SessionController.generation) {
                    mutableEntry.value = EntryState(restoring = false, notice = EntryNotice.CREDENTIAL_STORAGE)
                }
            }
        }
    }

    suspend fun authenticate(session: AuthSession) {
        val generation = beginSessionChange()
        val notice = persist(session, generation)
        publish(session, generation, notice)
    }

    fun signOut() {
        val previous = entry.value.session
        endSession(EntryNotice.SIGNED_OUT)
        if (previous != null) scope.launch { revoke(previous.accessToken) }
    }

    fun accountDeleted(userId: UUID) {
        if (entry.value.session?.userId == userId) endSession(null)
    }

    fun profileSaved(profile: CloudProfile) {
        if (entry.value.session?.userId != profile.id) return
        profileRevision++
        mutableAccount.value = account.value.copy(profile = profile)
    }

    fun accountChanged(userId: UUID, state: AccountSnapshot) {
        if (entry.value.session?.userId != userId) return
        accountRevision++
        mutableAccount.value = account.value.copy(state = state, issue = null)
    }

    suspend fun activeSession(): AuthSession {
        val current = entry.value.session ?: throw CloudFailure(CloudIssue.AUTH_REQUIRED)
        if (current.expiresAt - now() > REFRESH_LEAD_SECONDS) return current
        return refreshSession(current)
    }

    private suspend fun refreshSession(current: AuthSession): AuthSession {
        val generation = this.generation
        val refresh = refreshJob?.takeIf { it.isActive } ?: scope.async {
            try {
                val updated = auth.refresh(current.refreshToken)
                checkSameAccount(current, updated)
                val notice = persist(updated, generation)
                if (generation != this@SessionController.generation) throw CancellationException()
                mutableEntry.value = EntryState(restoring = false, session = updated, notice = notice)
                updated
            } catch (failure: CloudFailure) {
                if (generation == this@SessionController.generation && failure.issue.endsSession()) {
                    endSession(EntryNotice.SESSION_EXPIRED)
                }
                throw failure
            }
        }.also { refreshJob = it }
        return refresh.await()
    }

    fun refreshAccount() {
        if (entry.value.session == null || accountJob?.isActive == true) return
        val generation = this.generation
        val requestedProfileRevision = profileRevision
        val requestedAccountRevision = accountRevision
        mutableAccount.value = account.value.copy(syncing = true, issue = null)
        accountJob = scope.launch {
            try {
                val session = activeSession()
                supervisorScope {
                    val state = launch {
                        syncAccountPart(generation, session, accountReader::state) { data, result ->
                            if (requestedAccountRevision == accountRevision) data.copy(state = result) else data
                        }
                    }
                    val profile = launch {
                        syncAccountPart(generation, session, accountReader::profile) { data, result ->
                            if (requestedProfileRevision == profileRevision) data.copy(profile = result) else data
                        }
                    }
                    state.join()
                    profile.join()
                }
            } catch (failure: CloudFailure) {
                if (generation == this@SessionController.generation) {
                    mutableAccount.value = account.value.copy(issue = failure.issue)
                }
            } finally {
                if (generation == this@SessionController.generation) {
                    mutableAccount.value = account.value.copy(syncing = false)
                }
            }
        }
    }

    private suspend fun <T> syncAccountPart(
        generation: Long,
        session: AuthSession,
        fetch: suspend (AuthSession) -> T,
        update: (AccountData, T) -> AccountData,
    ) {
        try {
            val result = try {
                fetch(session)
            } catch (failure: CloudFailure) {
                if (!failure.issue.endsSession()) throw failure
                if (generation != this.generation) throw CancellationException()
                val current = entry.value.session ?: throw CancellationException()
                val fresh = if (current.accessToken == session.accessToken) refreshSession(current) else current
                fetch(fresh)
            }
            if (generation == this.generation) mutableAccount.value = update(account.value, result)
        } catch (failure: CloudFailure) {
            if (generation == this.generation) {
                mutableAccount.value = account.value.copy(issue = failure.issue)
            }
        }
    }

    private fun checkSameAccount(cached: AuthSession, updated: AuthSession) {
        if (cached.userId != updated.userId) throw CloudFailure(CloudIssue.INVALID_SESSION)
    }

    private fun publish(session: AuthSession, generation: Long, notice: EntryNotice?) {
        if (generation != this.generation) return
        mutableEntry.value = EntryState(restoring = false, session = session, notice = notice)
        refreshAccount()
    }

    private fun beginSessionChange(): Long {
        generation += 1
        restoreJob?.cancel()
        accountJob?.cancel()
        refreshJob?.cancel()
        restoreJob = null
        accountJob = null
        refreshJob = null
        mutableAccount.value = AccountData()
        return generation
    }

    private fun endSession(notice: EntryNotice?) {
        val generation = beginSessionChange()
        mutableEntry.value = EntryState(restoring = false, notice = notice)
        credentialCleanup = scope.launch {
            try {
                storage(generation) { clear() }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                if (generation == this@SessionController.generation) {
                    mutableEntry.value = entry.value.copy(notice = EntryNotice.CREDENTIAL_STORAGE)
                }
            }
        }
    }

    private suspend fun persist(session: AuthSession, generation: Long): EntryNotice? = try {
        storage(generation) {
            try {
                write(session)
            } catch (failure: Exception) {
                try {
                    clear()
                } catch (cleanupFailure: Exception) {
                    failure.addSuppressed(cleanupFailure)
                }
                throw failure
            }
        }
        null
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        EntryNotice.CREDENTIAL_STORAGE
    }

    private suspend fun <T> storage(generation: Long, action: CredentialStore.() -> T): T =
        withContext(io) {
            storageLock.withLock {
                if (generation != this@SessionController.generation) throw CancellationException()
                credentials.action()
            }
        }

    private suspend fun revoke(accessToken: String) {
        try {
            auth.logout(accessToken)
        } catch (_: CloudFailure) {
            // Local sign-out already completed. A remote revoke failure must not restore the session.
        }
    }

    private fun CloudIssue.endsSession() = this == CloudIssue.INVALID_SESSION || this == CloudIssue.AUTH_REQUIRED

    private companion object {
        const val REFRESH_LEAD_SECONDS = 120
    }
}
