package nulljosh.blackcomb

import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals

class StoreTest {
    @Test
    fun bookmarksAndHistorySurviveARestart() {
        val folder = Files.createTempDirectory("blackcomb").toFile()
        val first = Store(folder)
        first.toggleBookmark("One", "https://one.example")
        first.toggleBookmark("Two\twith a tab", "https://two.example")
        first.recordVisit("One", "https://one.example", 1)
        first.recordVisit("", "https://two.example", 2)

        val second = Store(folder)
        assertEquals(listOf("Two with a tab", "One"), second.bookmarks.all.map { it.title })
        assertEquals(listOf("https://two.example", "https://one.example"), second.history.all.map { it.url })
        assertEquals(listOf(2L, 1L), second.history.all.map { it.visited })

        second.clearHistory()
        assertEquals(emptyList(), Store(folder).history.all)
        assertEquals(2, Store(folder).bookmarks.all.size)
        folder.deleteRecursively()
    }
}
