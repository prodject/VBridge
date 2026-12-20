package com.prodject.vbridge.android

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal class SubscriptionStateError(val code: String) : Exception(code)
internal data class ClientSubscriptionRecord(val json: String) {
    private val value get() = JSONObject(json)
    val id get() = value.getString("id")
    val url get() = value.getString("url")
    val name get() = value.optString("name", "Multi-Link")
    val etag get() = value.optString("etag").takeIf { it.isNotBlank() }
    val expiresAt get() = value.optLong("expiresAt").takeIf { it > 0 }
    val lastSyncAt get() = value.optLong("lastSyncAt")
}

/** Pure planning. The encrypted vault is written once after every entry is
 * validated, retaining unrelated profiles and concurrently renewed accounts. */
internal object SubscriptionState {
    fun records(vault: JSONObject): List<ClientSubscriptionRecord> =
        (vault.optJSONArray("subscriptions") ?: JSONArray()).objects().map { ClientSubscriptionRecord(it.toString()) }

    fun apply(vault: JSONObject, result: JSONObject, imported: JSONObject?, expectedId: String? = null,
              now: Long = System.currentTimeMillis()): JSONObject {
        val next = JSONObject(vault.toString())
        val id = result.getString("id")
        val url = result.getString("url")
        val records = records(next)
        val existing = records.firstOrNull { it.id == id }
        if (expectedId != null && records.none { it.id == expectedId }) return next
        if (existing != null && existing.url != url) throw SubscriptionStateError("invalid")
        val metadata: JSONObject
        if (result.optBoolean("notModified")) {
            if (existing?.etag == null || existing.etag != result.optString("etag")) throw SubscriptionStateError("cache")
            if (existing.expiresAt?.let { it <= now } == true) throw SubscriptionStateError("expired")
            metadata = JSONObject(existing.json).put("lastSyncAt", now)
        } else {
            val payload = result.getJSONObject("payload")
            if (payload.optInt("version") != 1 || imported == null) throw SubscriptionStateError("invalid")
            if (payload.optLong("expiresAt").let { it > 0 && it <= now }) throw SubscriptionStateError("expired")
            val entries = imported.getJSONArray("entries").objects()
            val ids = entries.map { it.getString("id") }
            if (ids.toSet().size != ids.size) throw SubscriptionStateError("invalid")
            val previous = (next.optJSONArray("clients") ?: JSONArray()).objects()
            val old = previous.filter { it.optString("subId") == id }.associateBy { it.optString("subEntryId") }
            val profiles = entries.map { entry ->
                val entryId = entry.getString("id")
                JSONObject(entry.getJSONObject("profile").toString()).apply {
                    put("id", old[entryId]?.getString("id") ?: UUID.randomUUID().toString())
                    put("subId", id); put("subEntryId", entryId); put("subName", payload.optString("name", "Multi-Link"))
                    put("useDION", true); remove("cookie"); remove("hashes")
                }
            }
            val all = previous.filterNot { it.optString("subId") == id } + profiles
            next.put("clients", JSONArray().apply { all.forEach(::put) })
            if (all.none { it.getString("id") == next.optString("selected") }) next.put("selected", profiles.firstOrNull()?.getString("id") ?: all.firstOrNull()?.getString("id").orEmpty())
            metadata = JSONObject().put("id", id).put("url", url).put("name", payload.optString("name", "Multi-Link"))
                .put("updatedAt", payload.optLong("updatedAt")).put("expiresAt", payload.optLong("expiresAt"))
                .put("entryIds", JSONArray(ids)).put("lastSyncAt", now)
        }
        metadata.put("etag", result.optString("etag"))
        next.put("subscriptions", JSONArray().apply {
            records.filterNot { it.id == id }.forEach { put(JSONObject(it.json)) }; put(metadata)
        })
        return next
    }

    fun remove(vault: JSONObject, id: String): JSONObject {
        val next = JSONObject(vault.toString())
        val clients = (next.optJSONArray("clients") ?: JSONArray()).objects().filterNot { it.optString("subId") == id }
        next.put("clients", JSONArray().apply { clients.forEach(::put) })
        next.put("subscriptions", JSONArray().apply { records(next).filterNot { it.id == id }.forEach { put(JSONObject(it.json)) } })
        if (clients.none { it.getString("id") == next.optString("selected") }) next.put("selected", clients.firstOrNull()?.getString("id").orEmpty())
        return next
    }
}

internal fun JSONArray.objects(): List<JSONObject> = (0 until length()).map { getJSONObject(it) }
