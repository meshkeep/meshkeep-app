package m0lte.meshkeep

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Binds the process to the WiFi network for a depot visit (spec #222).
// Android routes over mobile data when the joined WiFi has no internet; the
// depot's access point never has. `bind` asks for a WiFi network and, once
// given one, makes it the process default; `release` undoes both. Callbacks
// run on the main looper: Flutter takes method channel results only there.
class DepotWifiBinder(context: Context, messenger: BinaryMessenger) {
    private val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private var callback: ConnectivityManager.NetworkCallback? = null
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
        release()
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .build()
        var answered = false
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val bound = cm.bindProcessToNetwork(network)
                // After a loss the network may come back: bind to it again,
                // but the call was answered already.
                if (answered) return
                answered = true
                if (bound) {
                    result.success(null)
                } else {
                    release()
                    result.error("bind", "could not bind to WiFi", null)
                }
            }

            override fun onUnavailable() {
                if (answered) return
                answered = true
                release()
                result.error("unavailable", "no WiFi network", null)
            }

            override fun onLost(network: Network) {
                cm.bindProcessToNetwork(null)
            }
        }
        callback = cb
        cm.requestNetwork(request, cb, mainHandler, WAIT_MS)
    }

    fun release() {
        cm.bindProcessToNetwork(null)
        callback?.let {
            try {
                cm.unregisterNetworkCallback(it)
            } catch (_: IllegalArgumentException) {
            }
        }
        callback = null
    }

    private companion object {
        const val WAIT_MS = 10_000
    }
}
