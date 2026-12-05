package com.anywherelan.awl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class NetworkSelectionTest {
    @Test
    fun followsTheSystemNetworkThroughHandoverAndLoss() {
        val changes = mutableListOf<NetworkSnapshot?>()
        val selection = NetworkSelection(bestMatching = true) { _, next -> changes.add(next) }
        val old = NetworkSnapshot(1, listOf("192.0.2.1"), false)
        val next = NetworkSnapshot(2, listOf("192.0.2.2"), false)

        selection.add(old, priority = 5)
        selection.available(next.handle)
        selection.capabilitiesChanged(next.handle, priority = 0)
        selection.lost(old.handle)
        assertEquals(old, selection.current)
        selection.propertiesChanged(next)
        assertEquals(next, selection.current)
        selection.lost(next.handle)
        assertNull(selection.current)
        selection.add(next, priority = 0)
        assertEquals(listOf(old, next, null, next), changes)
    }

    @Test
    fun legacySelectionPrefersHigherPriorityAndKeepsTheCurrentNetworkOnTies() {
        val selection = NetworkSelection(bestMatching = false) { _, _ -> }
        val cellular = NetworkSnapshot(1, emptyList(), false)
        val wifi = NetworkSnapshot(2, emptyList(), false)
        val otherWifi = NetworkSnapshot(3, emptyList(), false)

        selection.add(cellular, priority = 3)
        selection.add(wifi, priority = 1)
        assertEquals(cellular, selection.current)
        selection.capabilitiesChanged(wifi.handle, priority = 4)
        selection.add(otherWifi, priority = 4)
        assertEquals(wifi, selection.current)
        selection.lost(wifi.handle)
        assertEquals(otherWifi, selection.current)
        selection.lost(otherWifi.handle)
        assertEquals(cellular, selection.current)
    }

    @Test
    fun publishesChangesInDnsAndPrivateDnsOnTheSameNetwork() {
        val changes = mutableListOf<NetworkSnapshot?>()
        val selection = NetworkSelection(bestMatching = true) { _, next -> changes.add(next) }
        val initial = NetworkSnapshot(1, listOf("192.0.2.1"), false)
        val newDns = initial.copy(dnsServers = listOf("192.0.2.2"))
        val strict = newDns.copy(privateDnsStrict = true)

        selection.add(initial, priority = 4)
        selection.propertiesChanged(newDns)
        selection.propertiesChanged(newDns)
        selection.propertiesChanged(strict)
        assertEquals(listOf(initial, newDns, strict), changes)
    }

    @Test
    fun ignoresPropertiesForClearedCandidates() {
        val changes = mutableListOf<NetworkSnapshot?>()
        val selection = NetworkSelection(bestMatching = true) { _, next -> changes.add(next) }
        val initial = NetworkSnapshot(1, emptyList(), false)

        selection.add(initial, priority = 4)
        selection.clear()
        selection.propertiesChanged(initial.copy(privateDnsStrict = true))
        assertNull(selection.current)
        assertEquals(listOf(initial), changes)
    }

    private fun NetworkSelection.add(snapshot: NetworkSnapshot, priority: Int) {
        available(snapshot.handle)
        capabilitiesChanged(snapshot.handle, priority)
        propertiesChanged(snapshot)
    }
}
