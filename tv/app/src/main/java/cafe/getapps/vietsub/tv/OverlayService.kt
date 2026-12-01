package cafe.getapps.vietsub.tv

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.concurrent.TimeUnit

/**
 * Tìm Mac đang chạy VietSub (Bonjour `_vietsub._tcp`), nhận phụ đề qua WebSocket và vẽ đè lên mọi thứ trên TV,
 * kể cả hình HDMI của PS5. Mất kết nối thì tự tìm lại.
 */
class OverlayService : Service() {
    companion object {
        const val TAG = "VietSubTV"
        private const val SERVICE_TYPE = "_vietsub._tcp."

        /** Trạng thái cho màn hình chính hiển thị (kèm log để xem bằng `adb logcat -s VietSubTV`). */
        @Volatile var status: String = "Chưa chạy"
            private set(value) {
                field = value
                Log.i(TAG, value)
            }
        @Volatile var running = false
            private set
    }

    private val main = Handler(Looper.getMainLooper())
    private val client = OkHttpClient.Builder().pingInterval(10, TimeUnit.SECONDS).build()
    private lateinit var wm: WindowManager
    private lateinit var nsd: NsdManager
    private var multicast: WifiManager.MulticastLock? = null
    private var root: FrameLayout? = null
    private var subView: TextView? = null
    private val blockViews = mutableListOf<TextView>()
    private var socket: WebSocket? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private var connecting = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        wm = getSystemService(WINDOW_SERVICE) as WindowManager
        nsd = getSystemService(NSD_SERVICE) as NsdManager
        // Một số TV lọc gói multicast khi không có ai giữ khoá này → không thấy dịch vụ Bonjour.
        multicast = (applicationContext.getSystemService(WIFI_SERVICE) as? WifiManager)
            ?.createMulticastLock("vietsub")?.apply { setReferenceCounted(false); acquire() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForegroundCompat()
        running = true
        if (root == null) addOverlay()
        if (socket == null && !connecting) discover()
        return START_STICKY
    }

    override fun onDestroy() {
        running = false
        status = "Đã dừng"
        socket?.close(1000, null)
        stopDiscovery()
        root?.let { wm.removeView(it) }
        root = null
        multicast?.release()
        super.onDestroy()
    }

    private fun startForegroundCompat() {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(NotificationChannel("overlay", "Phụ đề VietSub", NotificationManager.IMPORTANCE_LOW))
        val n = Notification.Builder(this, "overlay")
            .setContentTitle("VietSub TV đang hiện phụ đề")
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(1, n)
    }

    // ── Lớp vẽ đè ───────────────────────────────────────────────────

    private fun addOverlay() {
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            // không lấy focus/chạm: remote và tay cầm vẫn điều khiển app bên dưới (Inputs/HDMI)
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        )
        val r = FrameLayout(this)
        val sub = TextView(this).apply {
            setTextColor(Color.WHITE)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            setPadding(24, 8, 24, 8)
            visibility = View.GONE
        }
        r.addView(sub, FrameLayout.LayoutParams(FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT))
        wm.addView(r, params)
        root = r
        subView = sub
    }

    private fun apply(m: TvMessage) {
        val r = root ?: return
        val w = r.width.takeIf { it > 0 } ?: resources.displayMetrics.widthPixels
        val h = r.height.takeIf { it > 0 } ?: resources.displayMetrics.heightPixels
        when (m) {
            is Sub -> showSubtitle(m, w, h)
            is Screen -> showBlocks(m, r, w, h)
        }
    }

    private fun showSubtitle(m: Sub, w: Int, h: Int) {
        val v = subView ?: return
        if (m.vi.isNullOrBlank()) {
            v.visibility = View.GONE
            return
        }
        v.text = m.vi
        v.setTextSize(TypedValue.COMPLEX_UNIT_PX, m.textPx(h))
        v.maxWidth = (m.roiW * w).toInt()
        v.background = rounded(m.bg)
        v.visibility = View.VISIBLE
        val (cx, cy) = m.center(w, h)
        v.post { // cần kích thước thật sau khi đo để căn tâm
            v.x = (cx - v.width / 2).toFloat()
            v.y = (cy - v.height / 2).toFloat()
        }
    }

    private fun showBlocks(m: Screen, r: FrameLayout, w: Int, h: Int) {
        blockViews.forEach { r.removeView(it) }
        blockViews.clear()
        for (b in m.blocks) {
            val v = TextView(this).apply {
                text = b.vi
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_PX, maxOf(14f, (b.lineHeight * h * 0.78).toFloat()))
                background = rounded(0.88)
                setPadding(6, 2, 6, 2)
                x = (b.x * w).toFloat() - 6
                y = (b.y * h).toFloat() - 2
            }
            r.addView(v, FrameLayout.LayoutParams((b.w * w).toInt() + 12, FrameLayout.LayoutParams.WRAP_CONTENT))
            blockViews += v
        }
    }

    private fun rounded(alpha: Double) = GradientDrawable().apply {
        setColor(Color.argb((alpha.coerceIn(0.0, 1.0) * 255).toInt(), 0, 0, 0))
        cornerRadius = 10f
    }

    // ── Tìm Mac + WebSocket ─────────────────────────────────────────

    private fun discover() {
        stopDiscovery()
        status = "Đang tìm Mac chạy VietSub…"
        val l = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(info: NsdServiceInfo) {
                if (socket == null && !connecting) resolve(info)
            }
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, code: Int) { retryLater("Không tìm được (lỗi $code)") }
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
        }
        discovery = l
        nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, l)
    }

    private fun stopDiscovery() {
        discovery?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        discovery = null
    }

    @Suppress("DEPRECATION") // resolveService vẫn chạy trên Android 14; API mới chỉ có từ 34
    private fun resolve(info: NsdServiceInfo) {
        connecting = true
        nsd.resolveService(info, object : NsdManager.ResolveListener {
            override fun onResolveFailed(i: NsdServiceInfo, code: Int) { connecting = false }
            override fun onServiceResolved(i: NsdServiceInfo) {
                val host = i.host?.hostAddress ?: run { connecting = false; return }
                main.post { connect(i.serviceName, host, i.port) }
            }
        })
    }

    private fun connect(name: String, host: String, port: Int) {
        stopDiscovery()
        status = "Đang nối tới $name…"
        val url = if (host.contains(':')) "ws://[$host]:$port" else "ws://$host:$port"
        socket = client.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
            override fun onOpen(ws: WebSocket, response: Response) {
                connecting = false
                status = "Đã nối với $name — phụ đề sẽ hiện đè lên hình TV"
            }
            override fun onMessage(ws: WebSocket, text: String) {
                val m = Messages.parse(text) ?: return
                main.post { apply(m) }
            }
            override fun onClosed(ws: WebSocket, code: Int, reason: String) = lost(ws, "Mac đã ngắt")
            override fun onFailure(ws: WebSocket, t: Throwable, response: Response?) = lost(ws, "Mất kết nối: ${t.message}")
        })
    }

    private fun lost(ws: WebSocket, why: String) {
        main.post { onLost(ws, why) }
    }

    private fun onLost(ws: WebSocket, why: String) {
        if (socket !== ws) return
        Log.i(TAG, why)
        socket = null
        connecting = false
        subView?.visibility = View.GONE
        root?.let { r -> blockViews.forEach { r.removeView(it) } }
        blockViews.clear()
        retryLater(why)
    }

    private fun retryLater(why: String) {
        status = "$why — thử lại sau 3 giây"
        main.postDelayed({ if (running && socket == null) discover() }, 3000)
    }
}

/** Bật service vẽ đè (foreground). */
fun Context.startOverlay() = startForegroundService(Intent(this, OverlayService::class.java))
fun Context.stopOverlay() = stopService(Intent(this, OverlayService::class.java))
