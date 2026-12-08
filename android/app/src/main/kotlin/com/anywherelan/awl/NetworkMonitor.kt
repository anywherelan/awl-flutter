package com.anywherelan.awl

import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.util.concurrent.Executor

internal data class NetworkSnapshot(
    val handle: Long,
    val dnsServers: List<String>,
    val privateDnsStrict: Boolean,
)

// The service worker owns the subscription and all changes to the snapshot.
internal class NetworkMonitor(
    private val connectivity: ConnectivityManager,
    private val worker: Executor,
    onChanged: (NetworkSnapshot?, NetworkSnapshot?) -> Unit,
) {
    private val request = NetworkRequest.Builder()
        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        .build()
    private val selection = NetworkSelection(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S, onChanged)
    private var callback: ConnectivityManager.NetworkCallback? = null

    val current: NetworkSnapshot? get() = selection.current

    fun start() {
        check(callback == null)
        val listener = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = post {
                selection.available(network.networkHandle)
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                    // Oreo guarantees capabilities and link properties after onAvailable.
                    // On older versions read them from the worker until an update arrives.
                    readNetwork(network)?.let { (snapshot, priority) ->
                        selection.capabilitiesChanged(snapshot.handle, priority)
                        selection.propertiesChanged(snapshot)
                    }
                }
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = post {
                selection.capabilitiesChanged(network.networkHandle, priority(caps))
            }

            override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = post {
                selection.propertiesChanged(snapshot(network, properties))
            }

            override fun onLost(network: Network) = post {
                selection.lost(network.networkHandle)
            }

            private fun post(update: () -> Unit) {
                worker.execute { if (callback === this) update() }
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            connectivity.registerBestMatchingNetworkCallback(request, listener, Handler(Looper.getMainLooper()))
        } else {
            connectivity.registerNetworkCallback(request, listener)
        }
        callback = listener

        initialNetwork()?.let { (snapshot, priority) ->
            selection.available(snapshot.handle)
            selection.capabilitiesChanged(snapshot.handle, priority)
            selection.propertiesChanged(snapshot)
        }
    }

    fun stop() {
        val listener = callback ?: return
        callback = null
        selection.clear()
        connectivity.unregisterNetworkCallback(listener)
    }

    private fun initialNetwork(): Pair<NetworkSnapshot, Int>? {
        connectivity.activeNetwork?.let(::readNetwork)?.let { return it }
        // The default network can still be a VPN when the service restarts.
        @Suppress("DEPRECATION")
        return connectivity.allNetworks.asSequence()
            .mapNotNull(::readNetwork)
            .maxByOrNull { it.second }
    }

    private fun readNetwork(network: Network): Pair<NetworkSnapshot, Int>? {
        val caps = connectivity.getNetworkCapabilities(network) ?: return null
        if (!matchesRequest(caps)) return null
        val properties = connectivity.getLinkProperties(network) ?: return null
        return snapshot(network, properties) to priority(caps)
    }

    private fun matchesRequest(caps: NetworkCapabilities): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) return request.canBeSatisfiedBy(caps)
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_TRUSTED)
    }

    private fun snapshot(network: Network, properties: LinkProperties) = NetworkSnapshot(
        handle = network.networkHandle,
        dnsServers = properties.dnsServers.mapNotNull { it.hostAddress },
        privateDnsStrict = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && properties.privateDnsServerName != null,
    )

    private fun priority(caps: NetworkCapabilities): Int {
        val validation = if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) 3 else 0
        val transport = when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> 2
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> 1
            else -> 0
        }
        return validation + transport
    }
}

internal class NetworkSelection(
    private val bestMatching: Boolean,
    private val onChanged: (NetworkSnapshot?, NetworkSnapshot?) -> Unit,
) {
    private data class Candidate(var priority: Int? = null, var snapshot: NetworkSnapshot? = null)

    private val candidates = linkedMapOf<Long, Candidate>()
    var current: NetworkSnapshot? = null
        private set

    fun available(handle: Long) {
        if (bestMatching && handle !in candidates) {
            // Keep current until the replacement has capabilities and link properties,
            // so a handover is published as one network change.
            candidates.clear()
        }
        candidates.putIfAbsent(handle, Candidate())
    }

    fun capabilitiesChanged(handle: Long, priority: Int) {
        val candidate = candidates[handle] ?: return
        candidate.priority = priority
        if (candidate.snapshot != null) publish()
    }

    fun propertiesChanged(snapshot: NetworkSnapshot) {
        val candidate = candidates[snapshot.handle] ?: return
        candidate.snapshot = snapshot
        if (candidate.priority != null) publish()
    }

    fun lost(handle: Long) {
        if (candidates.remove(handle) != null) publish()
    }

    fun clear() {
        candidates.clear()
        current = null
    }

    private fun publish() {
        val previous = current
        val next = candidates.values.asSequence()
            .filter { it.priority != null && it.snapshot != null }
            .maxWithOrNull(compareBy<Candidate> { it.priority }.thenBy { it.snapshot?.handle == previous?.handle })
            ?.snapshot
        if (next == previous) return
        current = next
        onChanged(previous, next)
    }
}
