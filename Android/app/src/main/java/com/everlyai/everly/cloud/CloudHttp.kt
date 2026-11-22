package com.everlyai.everly.cloud

import java.io.IOException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONObject
import org.json.JSONTokener

internal enum class CloudIssue {
    NETWORK, RESPONSE, AUTH_REQUIRED, INVALID_CREDENTIALS, EMAIL_UNCONFIRMED,
    ACCOUNT_EXISTS, RATE_LIMIT, WEAK_PASSWORD, INVALID_CODE, INVALID_SESSION, INSUFFICIENT_CREDITS, UNAVAILABLE, REQUEST_TOO_LARGE
}

internal class CloudFailure(val issue: CloudIssue) : Exception()

internal fun json(vararg fields: Pair<String, Any?>): JSONObject = JSONObject().apply {
    fields.forEach { (key, value) -> put(key, value ?: JSONObject.NULL) }
}

internal fun JSONObject.stringOrNull(key: String): String? =
    optString(key).takeIf { !isNull(key) && it.isNotBlank() }

internal data class CloudResponse(val status: Int, val body: String) {
    fun value(): Any? {
        if (body.isBlank()) return null
        return try {
            JSONTokener(body).nextValue()
        } catch (_: org.json.JSONException) {
            throw CloudFailure(CloudIssue.RESPONSE)
        }
    }

    fun objectValue(): JSONObject = value() as? JSONObject ?: throw CloudFailure(CloudIssue.RESPONSE)
}

internal fun interface CloudTransport {
    suspend fun send(request: Request): CloudResponse
}

internal class OkHttpCloudTransport(private val client: OkHttpClient) : CloudTransport {
    override suspend fun send(request: Request): CloudResponse = suspendCancellableCoroutine { result ->
        val call = client.newCall(request)
        result.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                result.resumeWithException(CloudFailure(CloudIssue.NETWORK))
            }

            override fun onResponse(call: Call, response: Response) {
                try {
                    response.use {
                        val source = it.body?.source()
                        if (source?.request(MAX_RESPONSE_BYTES + 1) == true) {
                            result.resumeWithException(CloudFailure(CloudIssue.RESPONSE))
                        } else {
                            result.resume(CloudResponse(it.code, source?.readUtf8().orEmpty()))
                        }
                    }
                } catch (_: IOException) {
                    result.resumeWithException(CloudFailure(CloudIssue.NETWORK))
                }
            }
        })
    }

    private companion object {
        const val MAX_RESPONSE_BYTES = 4L * 1024 * 1024
    }
}

internal class CloudHttp(
    private val transport: CloudTransport,
    private val host: HttpUrl = "https://ffkzzrzxfsquvjrvdkll.supabase.co/".toHttpUrl(),
    private val publicKey: String = PUBLISHABLE_KEY,
) {
    suspend fun request(
        method: String,
        path: String,
        query: Map<String, String> = emptyMap(),
        token: String? = null,
        body: JSONObject? = null,
        headers: Map<String, String> = emptyMap(),
    ): CloudResponse = send(
        method, path, query, token,
        body?.toString()?.toByteArray(Charsets.UTF_8), "application/json", headers
    )

    suspend fun upload(path: String, token: String, jpeg: ByteArray): CloudResponse =
        send("POST", path, emptyMap(), token, jpeg, "image/jpeg", mapOf("x-upsert" to "true"))

    fun url(path: String): String = host.newBuilder().addPathSegments(path).build().toString()

    private suspend fun send(
        method: String,
        path: String,
        query: Map<String, String>,
        token: String?,
        bytes: ByteArray?,
        contentType: String,
        headers: Map<String, String>,
    ): CloudResponse {
        val url = host.newBuilder().addPathSegments(path)
        query.forEach { (key, value) -> url.addQueryParameter(key, value) }
        val hasBody = method in setOf("POST", "PUT", "PATCH") || bytes != null
        val request = Request.Builder().url(url.build())
            .header("apikey", publicKey)
            .header("Accept", "application/json")
            .method(method, if (hasBody) (bytes ?: byteArrayOf()).toRequestBody(contentType.toMediaType()) else null)
        token?.let { request.header("Authorization", "Bearer $it") }
        headers.forEach { (key, value) -> request.header(key, value) }
        val response = transport.send(request.build())
        if (response.status !in 200..299) throw CloudFailure(issue(response))
        return response
    }

    private fun issue(response: CloudResponse): CloudIssue {
        val payload = try {
            response.value() as? JSONObject
        } catch (_: CloudFailure) {
            null
        }
        val code = (payload?.stringOrNull("error_code") ?: payload?.stringOrNull("code")).orEmpty().lowercase()
        val message = (payload?.stringOrNull("msg") ?: payload?.stringOrNull("message")).orEmpty().lowercase()
        return when {
            response.status == 429 || "rate_limit" in code || "rate limit" in message -> CloudIssue.RATE_LIMIT
            code in setOf("refresh_token_not_found", "refresh_token_already_used", "session_not_found", "user_not_found", "bad_jwt", "session_expired") ->
                CloudIssue.INVALID_SESSION
            code == "invalid_credentials" || "invalid login credentials" in message -> CloudIssue.INVALID_CREDENTIALS
            code == "email_not_confirmed" || "email not confirmed" in message -> CloudIssue.EMAIL_UNCONFIRMED
            code in setOf("email_exists", "user_already_exists") || "already registered" in message -> CloudIssue.ACCOUNT_EXISTS
            code == "weak_password" || "password should be at least" in message -> CloudIssue.WEAK_PASSWORD
            code in setOf("otp_expired", "otp_disabled") || "invalid otp" in message -> CloudIssue.INVALID_CODE
            response.status == 401 || "authentication_required" in message || "jwt expired" in message -> CloudIssue.AUTH_REQUIRED
            code in setOf("bad_json", "validation_failed") -> CloudIssue.RESPONSE
            else -> CloudIssue.UNAVAILABLE
        }
    }

    companion object {
        const val PUBLISHABLE_KEY = "sb_publishable_gkeYFtel1U35xqwsdaIXGQ_xC0ejEok"
    }
}
