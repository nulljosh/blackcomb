package nulljosh.blackcomb

import javafx.application.Application
import javafx.concurrent.Worker
import javafx.geometry.Insets
import javafx.geometry.Side
import javafx.scene.Scene
import javafx.scene.control.Button
import javafx.scene.control.ContextMenu
import javafx.scene.control.MenuButton
import javafx.scene.control.MenuItem
import javafx.scene.control.SeparatorMenuItem
import javafx.scene.control.TextField
import javafx.scene.layout.BorderPane
import javafx.scene.layout.HBox
import javafx.scene.layout.Priority
import javafx.scene.web.WebView
import javafx.stage.Stage
import java.io.File

/** The Windows and Linux window: an address bar with suggestions, bookmarks and history over one page. */
class DesktopBrowser : Application() {
    override fun start(stage: Stage) {
        val view = WebView()
        val web = view.engine
        val address = TextField()
        address.promptText = "Search or enter address"
        val store = Store(File(System.getProperty("user.home"), ".blackcomb"))
        val offers = ContextMenu()

        fun open(url: String) {
            offers.hide()
            web.load(url)
            view.requestFocus()
        }
        fun item(page: Bookmark) = MenuItem(page.title).apply {
            isMnemonicParsing = false // keep underscores in titles
            setOnAction { open(page.url) }
        }

        address.setOnAction { resolve(address.text)?.let { open(it) } }
        address.textProperty().addListener { _, _, text ->
            val found = if (address.isFocused) suggestions(text, store.bookmarks.all, store.history.all) else emptyList()
            offers.items.setAll(found.map { item(it) })
            if (found.isEmpty()) offers.hide() else if (!offers.isShowing) offers.show(address, Side.BOTTOM, 0.0, 0.0)
        }
        web.locationProperty().addListener { _, _, url ->
            address.text = url
            offers.hide()
        }
        web.titleProperty().addListener { _, _, title ->
            stage.title = if (title.isNullOrEmpty()) "Blackcomb" else title
        }
        web.loadWorker.stateProperty().addListener { _, _, state ->
            if (state == Worker.State.SUCCEEDED && web.location.startsWith("http")) {
                store.recordVisit(web.title.orEmpty(), web.location, System.currentTimeMillis())
            }
        }

        fun go(offset: Int) {
            val history = web.history
            if (history.currentIndex + offset in 0 until history.entries.size) history.go(offset)
        }
        val back = Button("Back").apply { setOnAction { go(-1) } }
        val forward = Button("Forward").apply { setOnAction { go(1) } }
        val reload = Button("Reload").apply { setOnAction { web.reload() } }

        val save = Button("Bookmark").apply {
            setOnAction {
                if (web.location.orEmpty().startsWith("http")) store.toggleBookmark(web.title.orEmpty(), web.location)
            }
        }
        val saved = MenuButton("Saved")
        saved.setOnShowing {
            val clear = MenuItem("Clear history").apply { setOnAction { store.clearHistory() } }
            saved.items.setAll(store.bookmarks.all.map { item(it) } + SeparatorMenuItem() + clear)
        }
        // A menu with nothing in it never opens, so start it with one line.
        saved.items.add(SeparatorMenuItem())

        HBox.setHgrow(address, Priority.ALWAYS)
        val bar = HBox(6.0, back, forward, reload, address, save, saved).apply { padding = Insets(8.0) }

        stage.title = "Blackcomb"
        stage.scene = Scene(BorderPane(view, bar, null, null, null), 1100.0, 750.0)
        stage.show()
        address.requestFocus()
    }
}

fun main() {
    Application.launch(DesktopBrowser::class.java)
}
