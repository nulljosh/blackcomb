package nulljosh.blackcomb

import java.io.File

/** Keeps bookmarks and history in two text files on this computer, one page per line. */
class Store(private val folder: File) {
    private val bookmarkFile = File(folder, "bookmarks.tsv")
    private val historyFile = File(folder, "history.tsv")

    val bookmarks = Bookmarks()
    val history = History()

    init {
        // Files are newest first and both lists add to the front, so read from the bottom up.
        for (line in lines(bookmarkFile).asReversed()) {
            val parts = line.split('\t')
            if (parts.size == 2) bookmarks.toggle(parts[1], parts[0])
        }
        for (line in lines(historyFile).asReversed()) {
            val parts = line.split('\t')
            if (parts.size == 3) history.record(parts[1], parts[0], parts[2].toLongOrNull() ?: 0)
        }
    }

    fun toggleBookmark(title: String, url: String) {
        bookmarks.toggle(title, url)
        write(bookmarkFile, bookmarks.all.map { "${it.url}\t${clean(it.title)}" })
    }

    fun recordVisit(title: String, url: String, visited: Long) {
        history.record(title, url, visited)
        saveHistory()
    }

    fun clearHistory() {
        history.clear()
        saveHistory()
    }

    private fun saveHistory() =
        write(historyFile, history.all.map { "${it.url}\t${clean(it.title)}\t${it.visited}" })

    private fun lines(file: File) = if (file.exists()) file.readLines() else emptyList()

    private fun write(file: File, lines: List<String>) {
        folder.mkdirs()
        file.writeText(lines.joinToString("\n"))
    }

    private fun clean(title: String) = title.replace(Regex("[\t\r\n]+"), " ")
}
