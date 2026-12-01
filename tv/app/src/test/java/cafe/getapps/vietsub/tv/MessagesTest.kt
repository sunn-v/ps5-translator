package cafe.getapps.vietsub.tv

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MessagesTest {
    // Đúng dạng TvLink bên Mac gửi (JSONSerialization).
    @Test fun parsesSubtitleAndPlacesItOverTheOriginal() {
        val m = Messages.parse("""{"t":"sub","id":7,"vi":"Jason: Bám chắc vào!","roi":{"x":0.1,"y":0.74,"w":0.8,"h":0.23},"font":36,"bg":0.85,"offset":0}""") as Sub
        assertEquals("Jason: Bám chắc vào!", m.vi)
        val (cx, cy) = m.center(1920, 1080)
        assertEquals(960.0, cx, 0.01)
        assertEquals((0.74 + 0.115) * 1080, cy, 0.01)
        assertEquals(36f, m.textPx(1080), 0.01f)
        assertEquals(72f, m.textPx(2160), 0.01f) // TV giao diện 4K: chữ to theo
    }

    @Test fun nullTextHidesSubtitle() {
        val m = Messages.parse("""{"t":"sub","id":0,"vi":null,"roi":{"x":0.1,"y":0.74,"w":0.8,"h":0.23}}""") as Sub
        assertNull(m.vi)
    }

    @Test fun parsesScreenBlocksAndIgnoresJunk() {
        val m = Messages.parse("""{"t":"screen","blocks":[{"x":0.42,"y":0.4,"w":0.14,"h":0.045,"lh":0.02,"vi":"Tập xong. Nghỉ ngơi."}]}""") as Screen
        assertEquals(1, m.blocks.size)
        assertEquals("Tập xong. Nghỉ ngơi.", m.blocks[0].vi)
        assertNull(Messages.parse("not json"))
        assertNull(Messages.parse("""{"t":"future"}"""))
    }
}
