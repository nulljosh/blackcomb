package nulljosh.blackcomb

/** Search engines the address bar can use. Same list and addresses as ios/App/Browser.swift. */
enum class SearchEngine(val title: String, private val base: String) {
    DUCKDUCKGO("DuckDuckGo", "https://duckduckgo.com/"),
    BRAVE("Brave Search", "https://search.brave.com/search"),
    ECOSIA("Ecosia", "https://www.ecosia.org/search"),
    STARTPAGE("Startpage", "https://www.startpage.com/do/search"),
    GOOGLE("Google", "https://www.google.com/search");

    fun searchUrl(query: String): String = "$base?q=${percentEncode(query)}"
}

/** Turns what the user typed into a URL: a scheme-less host gets https, anything else becomes a search. */
fun resolve(input: String, engine: SearchEngine = SearchEngine.GOOGLE): String? {
    val s = input.trim()
    if (s.isEmpty()) return null
    if (s.contains("://")) return s
    if (!s.contains(' ') && s.contains('.')) return "https://$s"
    return engine.searchUrl(s)
}

/** Newest first, capped at [limit]. Visiting a page again moves it to the top instead of duplicating it. */
class History(private val limit: Int = 500) {
    data class Item(val title: String, val url: String, val visited: Long)

    private val items = ArrayList<Item>()

    val all: List<Item> get() = items.toList()

    fun record(title: String, url: String, visited: Long) {
        items.removeAll { it.url == url }
        items.add(0, Item(if (title.isEmpty()) url else title, url, visited))
        while (items.size > limit) items.removeAt(items.size - 1)
    }

    fun clear() = items.clear()
}

data class Bookmark(val title: String, val url: String)

/** Newest first. Same rules as ios/App/Library.swift. */
class Bookmarks {
    private val items = ArrayList<Bookmark>()

    val all: List<Bookmark> get() = items.toList()

    /** Adds the page, or removes it if it is already saved. */
    fun toggle(title: String, url: String) {
        if (!items.removeAll { it.url == url }) {
            items.add(0, Bookmark(if (title.isEmpty()) url else title, url))
        }
    }
}

/**
 * What the address bar offers as you type: bookmarks, then history, matching the title or the address.
 * A site whose name starts with what you typed comes first.
 */
fun suggestions(query: String, bookmarks: List<Bookmark>, history: List<History.Item>, limit: Int = 6): List<Bookmark> {
    val q = query.trim().lowercase()
    if (q.isEmpty()) return emptyList()
    fun bare(url: String) = url.lowercase().removePrefix("https://").removePrefix("http://").removePrefix("www.")
    return (bookmarks + history.map { Bookmark(it.title, it.url) })
        .distinctBy { it.url }
        .filter { bare(it.url).contains(q) || it.title.lowercase().contains(q) }
        .sortedBy { if (bare(it.url).startsWith(q)) 0 else 1 }
        .take(limit)
}

private const val HEX = "0123456789ABCDEF"

private fun percentEncode(value: String): String {
    val out = StringBuilder()
    for (byte in value.encodeToByteArray()) {
        val code = byte.toInt() and 0xFF
        val ch = code.toChar()
        if (ch in 'A'..'Z' || ch in 'a'..'z' || ch in '0'..'9' || ch in "-._~") {
            out.append(ch)
        } else {
            out.append('%').append(HEX[code shr 4]).append(HEX[code and 0x0F])
        }
    }
    return out.toString()
}
