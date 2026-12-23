package nulljosh.blackcomb

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ResolveTest {
    @Test
    fun emptyInputGivesNothing() {
        assertNull(resolve("  "))
    }

    @Test
    fun fullUrlIsKept() {
        assertEquals("http://a.b/c", resolve("http://a.b/c"))
    }

    @Test
    fun bareHostGetsHttps() {
        assertEquals("https://apple.com", resolve("apple.com"))
    }

    @Test
    fun phraseIsSearchedWithEncodedSpace() {
        assertEquals("https://www.google.com/search?q=hello%20world", resolve("hello world"))
    }

    @Test
    fun wordWithoutDotIsSearched() {
        assertTrue(resolve("swift")!!.startsWith("https://www.google.com/search"))
    }

    @Test
    fun chosenEngineIsUsed() {
        assertEquals("https://search.brave.com/search?q=hello", resolve("hello", SearchEngine.BRAVE))
    }

    @Test
    fun everyEngineEncodesTheQuery() {
        for (engine in SearchEngine.entries) {
            assertTrue(resolve("a b", engine)!!.contains("q=a%20b"), engine.name)
        }
    }
}

class HistoryTest {
    @Test
    fun newestFirst() {
        val history = History()
        history.record("One", "https://one.example", 1)
        history.record("Two", "https://two.example", 2)
        assertEquals(listOf("https://two.example", "https://one.example"), history.all.map { it.url })
    }

    @Test
    fun revisitMovesToTopWithoutDuplicating() {
        val history = History()
        history.record("One", "https://one.example", 1)
        history.record("Two", "https://two.example", 2)
        history.record("One again", "https://one.example", 3)
        assertEquals(listOf("https://one.example", "https://two.example"), history.all.map { it.url })
        assertEquals("One again", history.all[0].title)
    }

    @Test
    fun emptyTitleUsesTheAddress() {
        val history = History()
        history.record("", "https://one.example", 1)
        assertEquals("https://one.example", history.all[0].title)
    }

    @Test
    fun capDropsTheOldest() {
        val history = History(limit = 500)
        for (i in 0 until 501) history.record("Page $i", "https://site.example/$i", i.toLong())
        assertEquals(500, history.all.size)
        assertEquals("https://site.example/500", history.all[0].url)
        assertTrue(history.all.none { it.url == "https://site.example/0" })
    }
}
