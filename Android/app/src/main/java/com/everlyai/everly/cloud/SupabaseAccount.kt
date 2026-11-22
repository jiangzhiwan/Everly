package com.everlyai.everly.cloud

import java.util.UUID
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

internal data class AccountSnapshot(
    val tier: String,
    val source: String,
    val availableCredits: Long,
    val reservedCredits: Long,
    val subscription: Subscription,
    val limits: Limits,
    val pricing: Map<String, Long>,
    val autonomousInteractionsToday: Int?,
    val largeDocumentParsesToday: Int?,
) {
    data class Subscription(
        val status: String, val plan: String, val periodEnd: String?, val cancelAtPeriodEnd: Boolean,
        val scheduledPlan: String?,
    )

    data class Limits(
        val maxCharacters: Int?, val maxConversationsPerCharacter: Int?,
        val largeDocumentParsing: Boolean, val dailyAutonomousInteractions: Int?,
    )

    companion object {
        fun decode(value: JSONObject): AccountSnapshot = decodeAccount {
            val access = value.getJSONObject("access")
            val subscription = value.getJSONObject("subscription")
            val credits = value.getJSONObject("credits")
            val limits = value.getJSONObject("limits")
            val pricing = value.getJSONObject("pricing")
            val usage = value.getJSONObject("usage_today")
            AccountSnapshot(
                tier = access.getString("effective_tier"),
                source = access.getString("source"),
                availableCredits = credits.getLong("available"),
                reservedCredits = credits.getLong("reserved"),
                subscription = Subscription(
                    subscription.getString("status"), subscription.getString("plan"),
                    subscription.stringOrNull("period_end"), subscription.getBoolean("cancel_at_period_end"),
                    subscription.stringOrNull("scheduled_plan"),
                ),
                limits = Limits(
                    limits.intOrNull("max_characters"), limits.intOrNull("max_conversations_per_character"),
                    limits.getBoolean("large_document_parsing"), limits.intOrNull("daily_autonomous_interactions"),
                ),
                pricing = pricing.keys().asSequence().associateWith(pricing::getLong),
                autonomousInteractionsToday = usage.intOrNull("autonomous_interaction"),
                largeDocumentParsesToday = usage.intOrNull("large_document_parsing"),
            )
        }
    }
}

internal data class CloudProfile(
    val id: UUID,
    val nickname: String,
    val avatarUrl: String? = null,
    val preferredAddress: String? = null,
    val interactionPace: String? = null,
    val interests: String? = null,
) {
    fun encode(): JSONObject = json(
        "id" to id.toString(), "nickname" to nickname, "avatar_url" to avatarUrl,
        "preferred_address" to preferredAddress, "interaction_pace" to interactionPace, "interests" to interests,
    )

    companion object {
        fun decode(value: JSONObject): CloudProfile = decodeAccount {
            CloudProfile(
                AuthSession.userId(value) ?: throw CloudFailure(CloudIssue.RESPONSE),
                value.getString("nickname"), value.stringOrNull("avatar_url"),
                value.stringOrNull("preferred_address"), value.stringOrNull("interaction_pace"),
                value.stringOrNull("interests"),
            )
        }
    }
}

internal data class CreditEntry(
    val category: String, val amount: Long, val occurredAt: String, val capability: String?, val reference: String,
)

internal class SupabaseAccount(private val http: CloudHttp) : AccountReader {
    override suspend fun state(session: AuthSession): AccountSnapshot =
        AccountSnapshot.decode(rpc(session, "get_my_account_state", json()).objectValue())

    override suspend fun profile(session: AuthSession): CloudProfile? {
        val result = http.request(
            "GET", "rest/v1/profiles",
            query = mapOf(
                "id" to "eq.${session.userId}",
                "select" to "id,nickname,avatar_url,preferred_address,interaction_pace,interests",
            ),
            token = session.accessToken,
        )
        return result.rows(CloudProfile::decode).firstOrNull()
    }

    suspend fun saveProfile(session: AuthSession, profile: CloudProfile): CloudProfile {
        if (session.userId != profile.id) throw CloudFailure(CloudIssue.AUTH_REQUIRED)
        val result = http.request(
            "POST", "rest/v1/profiles", mapOf("on_conflict" to "id"), session.accessToken, profile.encode(),
            mapOf("Prefer" to "resolution=merge-duplicates,return=representation"),
        )
        return result.rows(CloudProfile::decode).firstOrNull() ?: throw CloudFailure(CloudIssue.RESPONSE)
    }

    suspend fun uploadAvatar(session: AuthSession, jpeg: ByteArray): String {
        val path = "avatars/${session.userId}/avatar.jpg"
        http.upload("storage/v1/object/$path", session.accessToken, jpeg)
        return http.url("storage/v1/object/public/$path") + "?v=${System.currentTimeMillis()}"
    }

    suspend fun statement(session: AuthSession, direction: String, limit: Int, before: String?): List<CreditEntry> {
        val args = json("p_direction" to direction, "p_limit" to limit)
        before?.let { args.put("p_before_at", it) }
        return rpc(session, "get_my_credit_statement", args).rows {
            CreditEntry(it.getString("category"), it.getLong("amount"), it.getString("occurred_at"),
                it.stringOrNull("capability"), it.getString("reference"))
        }
    }

    suspend fun deleteAccount(session: AuthSession, confirmation: String) {
        http.request(
            "POST", "functions/v1/delete-account", token = session.accessToken,
            body = json("confirm_email" to normalizeEmail(confirmation)),
        )
    }

    suspend fun checkout(session: AuthSession, product: String, interval: String?, eventKey: UUID): AccountSnapshot =
        simulate(
            session, eventKey, json("action" to "checkout", "product_code" to product, "billing_interval" to interval),
        )

    suspend fun cancelRenewal(session: AuthSession, eventKey: UUID): AccountSnapshot =
        simulate(session, eventKey, json("action" to "cancel_at_period_end"))

    private suspend fun rpc(session: AuthSession, name: String, args: JSONObject): CloudResponse =
        http.request("POST", "rest/v1/rpc/$name", token = session.accessToken, body = args)

    private suspend fun simulate(session: AuthSession, eventKey: UUID, args: JSONObject): AccountSnapshot {
        args.put("event_key", eventKey.toString())
        val response = http.request(
            "POST", "functions/v1/subscription-simulator", token = session.accessToken, body = args,
        ).objectValue()
        return AccountSnapshot.decode(response.optJSONObject("account_state") ?: response)
    }
}

private fun JSONObject.intOrNull(key: String): Int? = if (isNull(key)) null else getInt(key)

private inline fun <T> CloudResponse.rows(transform: (JSONObject) -> T): List<T> = decodeAccount {
    val values = value() as? JSONArray ?: throw CloudFailure(CloudIssue.RESPONSE)
    List(values.length()) { transform(values.getJSONObject(it)) }
}

private inline fun <T> decodeAccount(block: () -> T): T = try {
    block()
} catch (_: JSONException) {
    throw CloudFailure(CloudIssue.RESPONSE)
}
