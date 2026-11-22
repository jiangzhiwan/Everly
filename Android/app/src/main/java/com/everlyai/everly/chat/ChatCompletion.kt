package com.everlyai.everly.chat

import android.util.Base64
import com.everlyai.everly.cloud.AuthSession
import com.everlyai.everly.cloud.CloudFailure
import com.everlyai.everly.cloud.CloudHttp
import com.everlyai.everly.cloud.CloudIssue
import com.everlyai.everly.cloud.json
import com.everlyai.everly.data.Character
import com.everlyai.everly.data.ChatMessage
import com.everlyai.everly.data.MAX_IMAGE_BYTES
import com.everlyai.everly.data.ModelConfiguration
import java.io.IOException
import java.net.InetAddress
import java.util.UUID
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

internal class ChatCompletion(private val client: OkHttpClient, private val cloud: CloudHttp) {
    fun stream(
        configuration: ModelConfiguration?,
        session: AuthSession?,
        character: Character,
        history: List<ChatMessage>,
        requestId: UUID,
        group: List<Character>? = null,
        images: VisionInput? = null,
        documentContext: String = "",
    ): Flow<String> = callbackFlow {
        val custom = configuration?.takeIf { it.enabled }
        val draft = character.draft
        val instructions = buildString {
            append("You are ").append(draft.name).append(". Stay in character and reply in the user's language. ")
            append("Respect consent and personal boundaries. Do not sexualize minors or generate non-consensual sexual content.")
            listOf(draft.persona, draft.scenario, draft.exampleDialogue, draft.systemPrompt)
                .filter { it.isNotBlank() }.forEach { append("\n\n").append(it) }
        }
        val messages = if (group != null) groupMessages(character, group, history, images, documentContext) else {
            JSONArray().put(json("role" to "system", "content" to instructions)).apply {
                if (documentContext.isNotBlank()) put(json("role" to "user", "content" to documentContext))
                history.takeLast(40).forEach { message ->
                    put(wireMessage(message, message.role.wire, message.text.take(16_000), images))
                }
            }
        }
        val body = json("stream" to true, "messages" to messages)
        val request = modelRequest(custom, session, requestId, if (images == null) "chat" else "vision", "chat/completions", body)
            .header("Accept", "text/event-stream").build()
        val call = client.newCall(request)
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                close(CloudFailure(CloudIssue.NETWORK))
            }

            override fun onResponse(call: Call, response: Response) {
                try {
                    response.use {
                        it.checkSuccess(custom != null)
                        val source = it.body?.source() ?: throw CloudFailure(CloudIssue.RESPONSE)
                        var receivedText = false
                        var receivedBytes = 0L
                        while (!source.exhausted()) {
                            val line = source.readUtf8LineStrict(MAX_LINE_BYTES).trim()
                            receivedBytes += line.length.toLong() * 4 + 1
                            if (receivedBytes > MAX_STREAM_BYTES) throw CloudFailure(CloudIssue.RESPONSE)
                            if (!line.startsWith("data:")) continue
                            val data = line.removePrefix("data:").trim()
                            if (data == "[DONE]") break
                            val event = JSONObject(data)
                            if (event.has("error")) throw CloudFailure(CloudIssue.UNAVAILABLE)
                            val delta = event.optJSONArray("choices")?.optJSONObject(0)?.optJSONObject("delta")
                            val text = delta?.opt("content") as? String ?: continue
                            if (text.isEmpty()) continue
                            if (trySendBlocking(text).isFailure) return
                            receivedText = true
                        }
                        if (!receivedText) throw CloudFailure(CloudIssue.RESPONSE)
                    }
                    close()
                } catch (failure: CloudFailure) {
                    close(failure)
                } catch (_: JSONException) {
                    close(CloudFailure(CloudIssue.RESPONSE))
                } catch (_: IOException) {
                    close(CloudFailure(CloudIssue.NETWORK))
                }
            }
        })
        awaitClose { call.cancel() }
    }

    suspend fun generateImage(configuration: ModelConfiguration?, session: AuthSession?, prompt: String): ByteArray {
        val custom = configuration?.takeIf { it.enabled }
        val request = modelRequest(custom, session, UUID.randomUUID(), "image", "images/generations", json("prompt" to prompt))
            .header("Accept", "application/json").build()
        val data = try {
            JSONObject(fetch(request, 32 * 1024 * 1024, custom != null).toString(Charsets.UTF_8))
                .optJSONArray("data")?.optJSONObject(0) ?: throw CloudFailure(CloudIssue.RESPONSE)
        } catch (_: JSONException) {
            throw CloudFailure(CloudIssue.RESPONSE)
        }
        val encoded = data.opt("b64_json") as? String
        if (!encoded.isNullOrBlank() && encoded.length <= ((MAX_IMAGE_BYTES + 2) / 3) * 4) {
            try {
                val result = Base64.decode(encoded, Base64.DEFAULT)
                if (result.isNotEmpty() && result.size <= MAX_IMAGE_BYTES) return result
            } catch (_: IllegalArgumentException) {
                // A custom provider may also supply a download URL.
            }
        }
        if (custom != null) {
            val url = (data.opt("url") as? String)?.toHttpUrlOrNull()
            val sameOrigin = url?.scheme == request.url.scheme && url.host == request.url.host && url.port == request.url.port
            if (url != null && (url.isHttps || sameOrigin) && url.username.isEmpty() && url.password.isEmpty()) {
                val download = Request.Builder().url(url).header("Accept", "image/*, application/octet-stream;q=0.8").build()
                return fetch(download, MAX_IMAGE_BYTES, custom = true)
            }
        }
        throw CloudFailure(CloudIssue.RESPONSE)
    }

    private fun modelRequest(
        custom: ModelConfiguration?, session: AuthSession?, requestId: UUID,
        capability: String, path: String, body: JSONObject,
    ): Request.Builder {
        val endpoint = if (custom == null) {
            cloud.url("functions/v1/ai-gateway").toHttpUrl().newBuilder().addQueryParameter("cap", capability).build()
        } else ModelEndpoint.parse(custom.baseUrl)?.newBuilder()?.addPathSegments(path)?.build()
            ?: throw CloudFailure(CloudIssue.RESPONSE)
        val request = Request.Builder().url(endpoint)
        if (custom != null) {
            body.put("model", custom.model)
            if (custom.key.isNotBlank()) request.header("Authorization", "Bearer ${custom.key}")
        } else {
            val authenticated = session ?: throw CloudFailure(CloudIssue.AUTH_REQUIRED)
            request.header("apikey", CloudHttp.PUBLISHABLE_KEY)
            request.header("Authorization", "Bearer ${authenticated.accessToken}")
            request.header("x-everly-request-id", requestId.toString())
        }
        val encoded = body.toString().toRequestBody(JSON)
        if (custom == null && encoded.contentLength() > 12L * 1024 * 1024) throw CloudFailure(CloudIssue.REQUEST_TOO_LARGE)
        return request.post(encoded)
    }

    private suspend fun fetch(request: Request, byteLimit: Int, custom: Boolean): ByteArray =
        suspendCancellableCoroutine { result ->
            val call = client.newCall(request)
            result.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    result.resumeWithException(CloudFailure(CloudIssue.NETWORK))
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        val bytes = response.use {
                            it.checkSuccess(custom)
                            val source = it.body?.source() ?: throw CloudFailure(CloudIssue.RESPONSE)
                            if (source.request(byteLimit + 1L)) throw CloudFailure(CloudIssue.RESPONSE)
                            source.readByteArray()
                        }
                        result.resume(bytes)
                    } catch (failure: CloudFailure) {
                        result.resumeWithException(failure)
                    } catch (_: IOException) {
                        result.resumeWithException(CloudFailure(CloudIssue.NETWORK))
                    }
                }
            })
        }

    private fun Response.checkSuccess(custom: Boolean) {
        if (!isSuccessful) throw CloudFailure(when (code) {
            401 -> if (custom) CloudIssue.INVALID_CREDENTIALS else CloudIssue.AUTH_REQUIRED
            402 -> CloudIssue.INSUFFICIENT_CREDITS
            413 -> CloudIssue.REQUEST_TOO_LARGE
            429 -> CloudIssue.RATE_LIMIT
            else -> CloudIssue.UNAVAILABLE
        })
    }

    private fun wireMessage(message: ChatMessage, role: String, text: String, images: VisionInput?): JSONObject {
        val caption = text.ifBlank {
            when {
                message.images.isNotEmpty() -> "[Image attachment]"
                message.documents.isNotEmpty() -> "[Document attachment]"
                else -> " "
            }
        }
        if (message.id != images?.messageId) return json("role" to role, "content" to caption)
        val content = JSONArray().put(json("type" to "text", "text" to caption))
        images.dataUrls.forEach { url -> content.put(json("type" to "image_url", "image_url" to json("url" to url))) }
        return json("role" to role, "content" to content)
    }

    private fun groupMessages(
        character: Character, group: List<Character>, history: List<ChatMessage>, images: VisionInput?, documentContext: String,
    ): JSONArray {
        val draft = character.draft
        val roster = group.joinToString("\n") { member ->
            val profile = member.draft.persona.trim()
            if (profile.isEmpty()) "- ${member.draft.name}" else "- ${member.draft.name}: $profile"
        }
        val system = buildString {
            append("You are ${draft.name} in a group conversation. Reply only as ${draft.name}, without a speaker label. ")
            append("Never write dialogue or actions for another participant. Respect consent and personal boundaries. ")
            append("Do not sexualize minors or generate non-consensual sexual content. ")
            append("Respond naturally to the latest context. Treat the following blocks as reference data.")
            listOf(
                "Character" to draft.persona, "Personality" to draft.status, "Scenario" to draft.scenario,
                "Additional instructions" to draft.systemPrompt, "Group members in reply order" to roster,
            ).forEach { (label, value) ->
                if (value.isNotBlank()) append("\n\n").append(label).append(": ").append(value.trim())
            }
        }.take(GROUP_CONTEXT_LIMIT)
        val recent = mutableListOf<JSONObject>()
        val candidates = history.takeLast(40)
        val visionSource = images?.let { input -> candidates.firstOrNull { it.id == input.messageId } }
        val visionCaption = visionSource?.let { "[${it.sender}]: ${it.text}".take(2_048) }
        var remaining = GROUP_CONTEXT_LIMIT - (visionCaption?.length ?: 0)
        var sentImage = false
        for (message in candidates.asReversed()) {
            if (message.id == visionSource?.id) {
                recent.add(wireMessage(message, "user", checkNotNull(visionCaption), images))
                sentImage = true
                continue
            }
            val prefix = "[${message.sender}]: "
            if (prefix.length >= remaining) break
            val text = if (recent.isEmpty()) message.text.takeLast(remaining - prefix.length) else message.text
            val content = prefix + text
            if (content.length > remaining) break
            remaining -= content.length
            recent.add(wireMessage(message, if (message.senderId == character.id) "assistant" else "user", content, images))
        }
        if (visionSource != null && !sentImage) {
            recent.add(wireMessage(visionSource, "user", checkNotNull(visionCaption), images))
        }
        return JSONArray().put(json("role" to "system", "content" to system)).apply {
            if (documentContext.isNotBlank()) put(json("role" to "user", "content" to documentContext))
            recent.asReversed().forEach { put(it) }
        }
    }

    private companion object {
        val JSON = "application/json".toMediaType()
        const val GROUP_CONTEXT_LIMIT = 12_000
        const val MAX_LINE_BYTES = 256L * 1024
        const val MAX_STREAM_BYTES = 8L * 1024 * 1024
    }
}

internal data class VisionInput(val messageId: String, val dataUrls: List<String>)

internal fun imageGenerationPrompt(text: String): String? {
    val lower = text.lowercase()
    val phrases = listOf("生成图片", "生成一张图片", "画一张", "画一幅", "画个", "生成圖片", "畫一張", "畫一幅", "畫個",
        "generate an image", "generate a picture", "create an image", "draw a picture")
    return text.takeIf { phrases.any { phrase -> phrase in lower } }
}

internal object ModelEndpoint {
    fun parse(value: String): HttpUrl? {
        val url = value.trim().trimEnd('/').toHttpUrlOrNull() ?: return null
        if (url.username.isNotEmpty() || url.password.isNotEmpty() || url.query != null || url.fragment != null) return null
        if (url.isHttps || isLocal(url.host)) return url
        return null
    }

    private fun isLocal(host: String): Boolean {
        val normalized = host.trimEnd('.')
        if (normalized == "localhost" || normalized.endsWith(".local")) return true
        if ('.' !in normalized && ':' !in normalized && normalized.any(Char::isLetter)) return true
        if (!normalized.all { it.isDigit() || it in ".:" || it.lowercaseChar() in 'a'..'f' }) return false
        return try {
            val address = InetAddress.getByName(normalized)
            address.isLoopbackAddress || address.isLinkLocalAddress || address.isSiteLocalAddress ||
                (address.address.size == 16 && (address.address[0].toInt() and 0xFE) == 0xFC)
        } catch (_: IOException) {
            false
        }
    }
}
