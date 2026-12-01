package cafe.getapps.vietsub.tv

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/** Màn hình chính (điều khiển bằng remote): xin quyền vẽ đè, bật/tắt phụ đề, xem trạng thái kết nối. */
class MainActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var permission: TextView
    private lateinit var status: TextView
    private lateinit var toggle: Button
    private lateinit var grant: Button

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pad = 48
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad * 2, pad, pad * 2, pad)
            gravity = Gravity.CENTER_VERTICAL
        }
        col.addView(TextView(this).apply { text = "VietSub TV"; textSize = 32f })
        col.addView(TextView(this).apply {
            text = "Hiện phụ đề tiếng Việt từ Mac (app VietSub) đè lên hình PS5 qua HDMI. Mac và TV phải cùng mạng."
            textSize = 18f
        })
        permission = TextView(this).apply { textSize = 18f; setPadding(0, pad, 0, 0) }
        col.addView(permission)
        grant = Button(this).apply {
            text = "Mở cài đặt quyền hiển thị trên ứng dụng khác"
            setOnClickListener {
                runCatching {
                    startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
                }.onFailure { permission.text = permissionHelp(missingScreen = true) }
            }
        }
        col.addView(grant)
        toggle = Button(this).apply { setOnClickListener { if (OverlayService.running) stopOverlay() else startIfAllowed() } }
        col.addView(toggle)
        status = TextView(this).apply { textSize = 18f; setPadding(0, pad / 2, 0, 0) }
        col.addView(status)
        setContentView(col)
    }

    override fun onResume() {
        super.onResume()
        startIfAllowed()
        refresh()
    }

    override fun onPause() {
        handler.removeCallbacksAndMessages(null)
        super.onPause()
    }

    private fun startIfAllowed() {
        if (Settings.canDrawOverlays(this) && !OverlayService.running) startOverlay()
    }

    private fun refresh() {
        val allowed = Settings.canDrawOverlays(this)
        permission.text = if (allowed) "✓ Đã có quyền vẽ đè lên màn hình" else permissionHelp(missingScreen = false)
        grant.visibility = if (allowed) android.view.View.GONE else android.view.View.VISIBLE
        toggle.isEnabled = allowed
        toggle.text = if (OverlayService.running) "Tắt phụ đề" else "Bật phụ đề"
        status.text = OverlayService.status
        if (!grant.hasFocus() && !toggle.hasFocus()) (if (allowed) toggle else grant).requestFocus()
        handler.postDelayed(::refresh, 1000)
    }

    /** Google TV có máy ẩn mục cấp quyền này: hướng dẫn cấp bằng adb từ máy tính. */
    private fun permissionHelp(missingScreen: Boolean) = buildString {
        append("✗ Chưa có quyền hiển thị trên ứng dụng khác.")
        if (missingScreen) append(" TV này ẩn mục cài đặt đó.")
        append("\nCấp từ máy tính: adb shell appops set $packageName SYSTEM_ALERT_WINDOW allow")
    }
}
