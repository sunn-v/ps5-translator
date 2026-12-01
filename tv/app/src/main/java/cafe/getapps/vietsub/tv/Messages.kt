package cafe.getapps.vietsub.tv

import org.json.JSONObject

/** Tin từ Mac (apple/VietSubKit/TvLink.swift): toạ độ tỉ lệ 0..1 của khung hình, gốc trên-trái. */
sealed interface TvMessage

/** Câu phụ đề đang hiện; `vi` null = ẩn. Kiểu chữ theo Cài đặt bên Mac (cỡ chữ tính ở 1080p). */
data class Sub(
    val vi: String?,
    val roiX: Double, val roiY: Double, val roiW: Double, val roiH: Double,
    val font: Double, val bg: Double, val offset: Double,
) : TvMessage {
    /** Tâm hộp phụ đề trên màn hình rộng [w] × cao [h] px: giữa vùng phụ đề gốc, dời theo `offset`. */
    fun center(w: Int, h: Int) = Pair((roiX + roiW / 2) * w, (roiY + roiH / 2 + offset) * h)
    fun textPx(h: Int) = (font * h / 1080).toFloat()
}

/** Khối chữ dịch màn hình (điện thoại, menu). */
data class Block(val x: Double, val y: Double, val w: Double, val h: Double, val lineHeight: Double, val vi: String)

data class Screen(val blocks: List<Block>) : TvMessage

object Messages {
    fun parse(text: String): TvMessage? = runCatching {
        val o = JSONObject(text)
        when (o.optString("t")) {
            "sub" -> {
                val r = o.getJSONObject("roi")
                Sub(
                    vi = if (o.isNull("vi")) null else o.getString("vi"),
                    roiX = r.getDouble("x"), roiY = r.getDouble("y"), roiW = r.getDouble("w"), roiH = r.getDouble("h"),
                    font = o.optDouble("font", 36.0), bg = o.optDouble("bg", 0.85), offset = o.optDouble("offset", 0.0),
                )
            }
            "screen" -> {
                val a = o.getJSONArray("blocks")
                Screen((0 until a.length()).map { i ->
                    val b = a.getJSONObject(i)
                    Block(b.getDouble("x"), b.getDouble("y"), b.getDouble("w"), b.getDouble("h"), b.getDouble("lh"), b.getString("vi"))
                })
            }
            else -> null
        }
    }.getOrNull() // tin lạ/hỏng (Mac bản khác) thì bỏ qua, không làm sập overlay
}
