package com.everlyai.everly.cloud

import java.util.Base64
import java.util.Locale
import java.util.UUID
import org.json.JSONException
import org.json.JSONObject

internal fun normalizeEmail(email: String): String = email.trim().lowercase(Locale.ROOT)

internal fun isEmailValid(email: String): Boolean {
    val pieces = email.split('@')
    return pieces.size == 2 && pieces.all { it.isNotBlank() } && email.none { it.isWhitespace() }
}

internal data class AuthSession(
    val userId: UUID,
    val email: String?,
    val accessToken: String,
    val refreshToken: String,
    val expiresAt: Long,
) {
    fun encode(): JSONObject = json(
        "user" to json("id" to userId.toString(), "email" to email),
        "access_token" to accessToken,
        "refresh_token" to refreshToken,
        "expires_at" to expiresAt,
    )

    companion object {
        fun decode(value: JSONObject, now: Long): AuthSession {
            val access = value.stringOrNull("access_token") ?: throw CloudFailure(CloudIssue.RESPONSE)
            val refresh = value.stringOrNull("refresh_token") ?: throw CloudFailure(CloudIssue.RESPONSE)
            val user = value.optJSONObject("user") ?: throw CloudFailure(CloudIssue.RESPONSE)
            val id = userId(user) ?: throw CloudFailure(CloudIssue.RESPONSE)
            val expiry = jwtExpiration(access)
                ?: value.optLong("expires_at").takeIf { it > 0 }
                ?: now + value.optLong("expires_in", 3600).coerceAtLeast(0)
            return AuthSession(id, user.stringOrNull("email"), access, refresh, expiry)
        }

        fun userId(value: JSONObject): UUID? = try {
            value.stringOrNull("id")?.let(UUID::fromString)
        } catch (_: IllegalArgumentException) {
            null
        }

        private fun jwtExpiration(token: String): Long? {
            val payload = token.split('.').getOrNull(1) ?: return null
            return try {
                val bytes = Base64.getUrlDecoder().decode(payload)
                JSONObject(bytes.toString(Charsets.UTF_8)).optLong("exp").takeIf { it > 0 }
            } catch (_: IllegalArgumentException) {
                null
            } catch (_: JSONException) {
                null
            }
        }
    }
}

internal enum class EmailCodePurpose(val apiType: String) {
    LOGIN("email"), SIGNUP("signup"), RECOVERY("recovery")
}

internal sealed interface SignupResult {
    data class Authenticated(val session: AuthSession) : SignupResult
    data object NeedsVerification : SignupResult
}

internal interface AuthService {
    suspend fun passwordLogin(email: String, password: String): AuthSession
    suspend fun sendCode(email: String, purpose: EmailCodePurpose)
    suspend fun verifyCode(email: String, code: String, purpose: EmailCodePurpose): AuthSession
    suspend fun signup(email: String, password: String): SignupResult
    suspend fun updatePassword(session: AuthSession, password: String)
    suspend fun refresh(refreshToken: String): AuthSession
    suspend fun logout(accessToken: String)
}

internal class SupabaseAuth(
    private val http: CloudHttp,
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
) : AuthService {
    override suspend fun passwordLogin(email: String, password: String): AuthSession =
        token("password", json("email" to normalizeEmail(email), "password" to password))

    override suspend fun sendCode(email: String, purpose: EmailCodePurpose) {
        val normalized = normalizeEmail(email)
        when (purpose) {
            EmailCodePurpose.LOGIN ->
                post("otp", json("email" to normalized, "create_user" to false))
            EmailCodePurpose.SIGNUP ->
                post("resend", json("type" to purpose.apiType, "email" to normalized))
            EmailCodePurpose.RECOVERY ->
                post("recover", json("email" to normalized))
        }
    }

    override suspend fun verifyCode(email: String, code: String, purpose: EmailCodePurpose): AuthSession {
        val response = post("verify", json("type" to purpose.apiType, "email" to normalizeEmail(email), "token" to code))
        return AuthSession.decode(response.objectValue(), now())
    }

    override suspend fun signup(email: String, password: String): SignupResult {
        val response = post("signup", json("email" to normalizeEmail(email), "password" to password)).objectValue()
        if (!response.isNull("access_token") || !response.isNull("refresh_token")) {
            return SignupResult.Authenticated(AuthSession.decode(response, now()))
        }
        if (AuthSession.userId(response.optJSONObject("user") ?: response) != null) {
            return SignupResult.NeedsVerification
        }
        throw CloudFailure(CloudIssue.RESPONSE)
    }

    override suspend fun updatePassword(session: AuthSession, password: String) {
        http.request("PUT", "auth/v1/user", token = session.accessToken, body = json("password" to password))
    }

    override suspend fun refresh(refreshToken: String): AuthSession =
        token("refresh_token", json("refresh_token" to refreshToken))

    override suspend fun logout(accessToken: String) {
        http.request("POST", "auth/v1/logout", query = mapOf("scope" to "local"), token = accessToken)
    }

    private suspend fun token(grant: String, body: JSONObject): AuthSession {
        val response = http.request("POST", "auth/v1/token", query = mapOf("grant_type" to grant), body = body)
        return AuthSession.decode(response.objectValue(), now())
    }

    private suspend fun post(path: String, body: JSONObject): CloudResponse =
        http.request("POST", "auth/v1/$path", body = body)
}
