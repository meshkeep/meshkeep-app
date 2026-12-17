package m0lte.meshkeep

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Binds the process to the depot's WiFi network for a visit (spec #222).
// Android routes over mobile data when the joined WiFi has no internet; the
// depot's access point never has. `bind` waits for a WiFi network on the depot's
// subnet and makes it the process default; `release` undoes both and fails a bind
// still waiting. Callbacks
// run on the main looper: Flutter takes method channel results only there.
class DepotWifiBinder(context: Context, messenger: BinaryMessenger) {
    private val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var pending: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    init {
        MethodChannel(messenger, "meshkeep/depot_wifi").setMethodCallHandler { call, result ->
            when (call.method) {
                "bind" -> bind(result)
                "release" -> {
                    release()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun bind(result: MethodChannel.Result) {
        // A bind still waiting is failed, never left unanswered.
        release()
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            // The depot's network may be seen before its addresses are known,
            // so judge it when they arrive. Any other WiFi (home, say) is
            // ignored, at first bind and after a loss alike.
            override fun onLinkPropertiesChanged(network: Network, lp: LinkProperties) {
                if (callback !== this || !isDepot(lp)) return
                // The depot has no internet: a network Android confirmed
                // has some is not it.
                val caps = cm.getNetworkCapabilities(network)
                if (caps == null ||
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                ) return
                val bound = cm.bindProcessToNetwork(network)
                // After a loss the depot may come back: bind again, but the
                // call was answered already.
                val r = pending ?: return
                pending = null
                mainHandler.removeCallbacks(timeout)
                if (bound) {
                    r.success(null)
                } else {
                    release()
                    r.error("bind", "could not bind to WiFi", null)
                }
            }

            override fun onUnavailable() {
                if (callback !== this) return
                expire()
            }

            override fun onLost(network: Network) {
                if (callback === this) cm.bindProcessToNetwork(null)
            }
        }
        pending = result
        callback = cb
        // Android cancels its own timeout once any WiFi matches, even one
        // that is not the depot, so the wait is timed here.
        mainHandler.postDelayed(timeout, WAIT_MS.toLong())
        cm.requestNetwork(request, cb, mainHandler)
    }

    private val timeout = Runnable { expire() }

    private fun expire() {
        val r = pending ?: return
        pending = null
        release()
        r.error("unavailable", "no depot WiFi network", null)
    }

    fun release() {
        mainHandler.removeCallbacks(timeout)
        cm.bindProcessToNetwork(null)
        callback?.let {
            try {
                cm.unregisterNetworkCallback(it)
            } catch (_: IllegalArgumentException) {
            }
        }
        callback = null
        pending?.error("released", "bind cancelled", null)
        pending = null
    }

    // The depot's access point hands out 192.168.4.0/24 and is 192.168.4.1
    // (depotWifiUrl in ws_transport.dart).
    private fun isDepot(lp: LinkProperties): Boolean =
        lp.linkAddresses.any {
            val a = it.address.address
            a.size == 4 && a[0] == 192.toByte() && a[1] == 168.toByte() && a[2] == 4.toByte()
        }

    private companion object {
        const val WAIT_MS = 10_000
    }
}
