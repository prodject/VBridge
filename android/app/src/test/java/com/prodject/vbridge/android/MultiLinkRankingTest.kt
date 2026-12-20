package com.prodject.vbridge.android

import org.junit.Assert.*
import org.junit.Test

class MultiLinkRankingTest {
    @Test fun fastestReplyWinsAndTiesKeepSelectedServer() {
        val samples = mapOf("de" to ServerLatency(42, "ok"), "fi" to ServerLatency(61, "ok"), "nl" to ServerLatency(null, "no_reply"))
        assertEquals("de", MultiLinkRanking.best(listOf("de", "fi", "nl"), "fi", samples))
        assertEquals("fi", MultiLinkRanking.best(listOf("de", "fi"), "fi", samples + ("fi" to ServerLatency(42, "ok"))))
    }
    @Test fun neverSelectAnotherSubscriptionOrFabricateAvailability() {
        val samples = mapOf("foreign" to ServerLatency(1, "ok"), "nl" to ServerLatency(null, "no_reply"), "fi" to ServerLatency(-1, "ok"))
        assertNull(MultiLinkRanking.best(listOf("nl", "fi"), "nl", samples))
        assertNull(MultiLinkRanking.best(emptyList(), "", samples))
    }
}
