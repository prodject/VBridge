package com.prodject.vbridge.android

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class SubscriptionStateTest {
    private fun result() = JSONObject("""{"id":"subscription","url":"https://host/sub/secret","etag":"one","payload":{"version":1,"name":"Devices","updatedAt":1},"notModified":false}""")
    private fun entries(name: String = "Phone") = JSONObject().put("entries", JSONArray().put(JSONObject().put("id", "entry").put("profile", JSONObject().put("name", name).put("host", "host").put("port", 46000).put("useDION", true))))

    @Test fun preservesIdsSelectionAndAccountsOnRefresh() {
        val original = JSONObject().put("dionAuthorization", "rotated account").put("vkCookie", "local account")
            .put("clients", JSONArray().put(JSONObject().put("id", "manual").put("name", "Manual"))).put("selected", "manual")
        val first = SubscriptionState.apply(original, result(), entries(), now = 100)
        val old = first.getJSONArray("clients").objects().first { it.optString("subId") == "subscription" }
        val selected = JSONObject(first.toString()).put("selected", old.getString("id"))
        val second = SubscriptionState.apply(selected, result(), entries("Renamed"), now = 200)
        val profile = second.getJSONArray("clients").objects().first { it.optString("subId") == "subscription" }
        assertEquals(old.getString("id"), profile.getString("id"))
        assertEquals("Renamed", profile.getString("name"))
        assertEquals(profile.getString("id"), second.getString("selected"))
        assertEquals("rotated account", second.getString("dionAuthorization"))
        assertEquals("local account", second.getString("vkCookie"))
        assertEquals(1, original.getJSONArray("clients").length())
    }

    @Test fun failedOrExpiredPayloadCannotMutateOriginal() {
        val first = SubscriptionState.apply(JSONObject(), result(), entries(), now = 100)
        val before = first.toString()
        val bad = result().put("payload", JSONObject().put("version", 1).put("expiresAt", 1))
        try { SubscriptionState.apply(first, bad, entries(), now = 200); fail("Expired payload accepted") } catch (_: SubscriptionStateError) { }
        assertEquals(before, first.toString())
        val duplicate = entries().apply { getJSONArray("entries").put(getJSONArray("entries").getJSONObject(0)) }
        try { SubscriptionState.apply(first, result(), duplicate); fail("Duplicate accepted") } catch (_: SubscriptionStateError) { }
        assertEquals(before, first.toString())
    }

    @Test fun deletionCannotBeResurrectedByLateResponse() {
        val first = SubscriptionState.apply(JSONObject(), result(), entries(), now = 100)
        val removed = SubscriptionState.remove(first, "subscription")
        val late = SubscriptionState.apply(removed, result(), entries(), expectedId = "subscription", now = 200)
        assertEquals(0, late.getJSONArray("clients").length())
        assertTrue(SubscriptionState.records(late).isEmpty())
    }

    @Test fun cacheResponseRequiresCompleteCacheAndEmptyPayloadRemovesOnlyOwnProfiles() {
        val original = JSONObject().put("clients", JSONArray().put(JSONObject().put("id", "manual"))).put("selected", "manual")
        val first = SubscriptionState.apply(original, result(), entries(), now = 100)
        val cached = result().put("notModified", true)
        val refreshed = SubscriptionState.apply(first, cached, null, now = 200)
        assertEquals(200L, SubscriptionState.records(refreshed).first().lastSyncAt)
        first.getJSONArray("subscriptions").getJSONObject(0).remove("etag")
        try { SubscriptionState.apply(first, cached, null); fail("Incomplete cache accepted") } catch (_: SubscriptionStateError) { }
        val empty = SubscriptionState.apply(refreshed, result(), JSONObject().put("entries", JSONArray()), now = 300)
        assertEquals(1, empty.getJSONArray("clients").length())
        assertEquals("manual", empty.getJSONArray("clients").getJSONObject(0).getString("id"))
    }
}
