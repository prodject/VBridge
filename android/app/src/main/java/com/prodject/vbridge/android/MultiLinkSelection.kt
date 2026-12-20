package com.prodject.vbridge.android

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import com.prodject.vbridge.core.mobile.Mobile
import org.json.JSONArray
import org.json.JSONObject

internal data class ServerLatency(val milliseconds: Long?, val status: String)

internal object MultiLinkRanking {
    fun best(ids: List<String>, preferred: String, samples: Map<String, ServerLatency>): String? =
        ids.filter { samples[it]?.let { sample -> sample.status == "ok" && (sample.milliseconds ?: -1) >= 0 } == true }
            .minWithOrNull(compareBy<String> { samples.getValue(it).milliseconds }.thenBy { if (it == preferred) 0 else 1 })
}

/** Host-only ICMP, never an authenticated tunnel or a service-health claim. */
internal class MultiLinkSelection {
    var samples by mutableStateOf<Map<String, ServerLatency>>(emptyMap())
        private set
    var checking by mutableStateOf(false)
        private set
    private val lock = Mutex()
    private var generation = 0
    private var cacheKey = ""
    private var checkedAt = 0L
    private fun key(profiles: List<ClientProfile>) = profiles.joinToString("\n") { "${it.id}:${it.host}" }

    fun sample(profile: ClientProfile): ServerLatency? =
        samples[profile.id].takeIf { cacheKey.lineSequence().contains(key(listOf(profile))) }

    fun cancel() { generation++; checking = false }

    suspend fun refresh(profiles: List<ClientProfile>, force: Boolean = false) = lock.withLock {
        if (profiles.isEmpty()) return@withLock
        val requestKey = key(profiles)
        val now = android.os.SystemClock.elapsedRealtime()
        if (!force && requestKey == cacheKey && now - checkedAt < 30_000) return@withLock
        val attempt = ++generation
        checking = true
        try {
            val result = withContext(Dispatchers.IO) {
                val request = JSONArray().apply { profiles.forEach { put(JSONObject().put("id", it.id).put("host", it.host)) } }
                JSONObject(Mobile.probeServers(request.toString())).getJSONArray("samples").objects().associate { sample ->
                    sample.getString("id") to ServerLatency(if (sample.has("latencyMs")) sample.getLong("latencyMs") else null, sample.getString("status"))
                }
            }
            currentCoroutineContext().ensureActive()
            if (generation == attempt) {
                samples = result.filterKeys { id -> profiles.any { it.id == id } }
                cacheKey = requestKey; checkedAt = android.os.SystemClock.elapsedRealtime()
            }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            if (generation == attempt) {
                samples = profiles.associate { it.id to ServerLatency(null, "unavailable") }
                cacheKey = requestKey; checkedAt = android.os.SystemClock.elapsedRealtime()
            }
        } finally { if (generation == attempt) checking = false }
    }

    suspend fun resolve(profile: ClientProfile, store: ClientStore): String {
        val subId = profile.subscriptionId ?: return profile.id
        if (!store.isAutomatic(subId)) return profile.id
        refresh(store.profiles().filter { it.subscriptionId == subId })
        currentCoroutineContext().ensureActive()
        val current = store.profiles().firstOrNull { it.id == profile.id && it.subscriptionId == subId }
        if (store.selectedId() != profile.id || current == null) throw CancellationException()
        val candidates = store.profiles().filter { it.subscriptionId == subId }
        val valid = candidates.mapNotNull { p -> sample(p)?.let { p.id to it } }.toMap()
        val id = if (store.isAutomatic(subId)) MultiLinkRanking.best(candidates.map { it.id }, current.id, valid) ?: current.id else current.id
        store.select(id)
        return id
    }
}
