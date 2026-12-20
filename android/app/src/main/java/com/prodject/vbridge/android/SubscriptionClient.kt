package com.prodject.vbridge.android

import com.prodject.vbridge.core.mobile.Mobile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.Locale

internal object SubscriptionClient {
    fun isURL(value: String): Boolean = value.trim().lowercase(Locale.ROOT).let { it.startsWith("http://") || it.startsWith("https://") }
    suspend fun update(store: ClientStore, url: String, etag: String? = null, expectedId: String? = null) = withContext(Dispatchers.IO) {
        val known = store.subscriptions().map { it.id }.toSet()
        val result = JSONObject(Mobile.fetchSubscription(url.trim(), etag.orEmpty()))
        coroutineContext.ensureActive()
        val imported = if (result.optBoolean("notModified")) null else JSONObject(Mobile.importSubscription(result.getJSONObject("payload").toString()))
        coroutineContext.ensureActive()
        val id = result.getString("id")
        store.applySubscription(result, imported, expectedId ?: id.takeIf { it in known })
    }

    fun message(error: Throwable): String {
        val text = error.message.orEmpty().lowercase(Locale.ROOT)
        return when {
            (error as? SubscriptionStateError)?.code == "expired" || "expired" in text -> appText(R.string.multilink_expired)
            "removed or revoked" in text -> appText(R.string.multilink_revoked)
            else -> appText(R.string.multilink_failed)
        }
    }
}
