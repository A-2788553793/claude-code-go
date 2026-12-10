package dev.claudecodego

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class RpcPolicyTest {
    @Test fun idsAndTokenAreBounded() {
        assertEquals("task_1-A", RpcPolicy.requireId("task_1-A"))
        for (id in listOf("", "../../x", "x:y", "a".repeat(129))) assertThrows(NativeFailure::class.java) { RpcPolicy.requireId(id) }
        assertThrows(NativeFailure::class.java) { RpcPolicy.token("short") }
        assertThrows(NativeFailure::class.java) { RpcPolicy.port(80) }
        assertTrue(RpcPolicy.secureEquals("abc", "abc")); assertFalse(RpcPolicy.secureEquals("abc", "abd"))
    }
    @Test fun canonicalPayloadHashIgnoresObjectOrder() {
        val a = JSONObject("{\"a\":1,\"b\":{\"x\":2,\"y\":3}}")
        val b = JSONObject("{\"b\":{\"y\":3,\"x\":2},\"a\":1}")
        assertEquals(RpcPolicy.fingerprint("phone_tap", a), RpcPolicy.fingerprint("phone_tap", b))
        assertNotEquals(RpcPolicy.fingerprint("phone_tap", a), RpcPolicy.fingerprint("phone_input", a))
    }
    @Test fun replayDoesNotExecuteTwiceAndCollisionIsRejected() {
        val ledger = CallLedger(); var executions = 0
        assertEquals("done", ledger.execute("task", "call", "hash") { executions++; "done" })
        assertEquals("done", ledger.execute("task", "call", "hash") { executions++; "wrong" })
        assertEquals(1, executions)
        assertThrows(NativeFailure::class.java) { ledger.execute("task", "call", "other") { "wrong" } }
    }
    @Test fun concurrentDuplicatesShareOneResult() {
        val ledger = CallLedger(); val count = AtomicInteger(); val started = CountDownLatch(1); val proceed = CountDownLatch(1)
        val pool = Executors.newFixedThreadPool(2)
        try {
            val a = pool.submit<String> { ledger.execute("t", "c", "hash") { count.incrementAndGet(); started.countDown(); proceed.await(); "result" } }
            started.await()
            val b = pool.submit<String> { ledger.execute("t", "c", "hash") { count.incrementAndGet(); "wrong" } }
            proceed.countDown()
            assertEquals("result", a.get()); assertEquals("result", b.get()); assertEquals(1, count.get())
        } finally { pool.shutdownNow() }
    }
    @Test fun fullLedgerDoesNotEvictPriorAction() {
        val ledger = CallLedger(maxEntries = 1)
        ledger.execute("t", "a", "h") { "retained" }
        assertThrows(NativeFailure::class.java) { ledger.execute("t", "b", "h") { "wrong" } }
        assertEquals("retained", ledger.execute("t", "a", "h") { "wrong" })
    }
    @Test fun completedEntriesExpireAfterReplayWindow() {
        var now = 0L
        val ledger = CallLedger(maxEntries = 1, replayWindowMs = 1000, clock = { now })
        ledger.execute("t", "a", "h") { "first" }
        now = 999
        assertEquals("first", ledger.execute("t", "a", "h") { "wrong" })
        assertThrows(NativeFailure::class.java) { ledger.execute("t", "b", "h") { "wrong" } }
        now = 1000
        assertEquals("second", ledger.execute("t", "b", "h") { "second" })
        assertEquals(1, ledger.size())
    }
    @Test fun ledgerNeverFillsPermanently() {
        var now = 0L
        val ledger = CallLedger(maxEntries = 4, replayWindowMs = 50, clock = { now })
        for (i in 0 until 2000) { now += 20; assertEquals("r$i", ledger.execute("t", "c$i", "h") { "r$i" }) }
        assertTrue(ledger.size() <= 4)
    }
    @Test fun pendingEntriesAreNeverEvicted() {
        var now = 0L
        val ledger = CallLedger(maxEntries = 1, replayWindowMs = 10, clock = { now })
        val started = CountDownLatch(1); val proceed = CountDownLatch(1)
        val pool = Executors.newFixedThreadPool(1)
        try {
            val pending = pool.submit<String> { ledger.execute("t", "slow", "h") { started.countDown(); proceed.await(); "slow" } }
            started.await()
            now = 1_000_000
            assertEquals("ledger_full", assertThrows(NativeFailure::class.java) { ledger.execute("t", "other", "h") { "wrong" } }.code)
            proceed.countDown()
            assertEquals("slow", pending.get())
        } finally { pool.shutdownNow() }
    }
}
