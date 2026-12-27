package nulljosh.blackcomb

import javafx.application.Application
import javafx.geometry.Insets
import javafx.scene.Scene
import javafx.scene.control.Button
import javafx.scene.control.TextField
import javafx.scene.layout.BorderPane
import javafx.scene.layout.HBox
import javafx.scene.layout.Priority
import javafx.scene.web.WebView
import javafx.stage.Stage

/** The Windows and Linux window: back, forward, reload and an address bar over one page. */
class DesktopBrowser : Application() {
    override fun start(stage: Stage) {
        val view = WebView()
        val web = view.engine
        val address = TextField()
        address.promptText = "Search or enter address"
        address.setOnAction {
            resolve(address.text)?.let {
                web.load(it)
                view.requestFocus()
            }
        }
        web.locationProperty().addListener { _, _, url -> address.text = url }
        web.titleProperty().addListener { _, _, title ->
            stage.title = if (title.isNullOrEmpty()) "Blackcomb" else title
        }

        fun go(offset: Int) {
            val history = web.history
            if (history.currentIndex + offset in 0 until history.entries.size) history.go(offset)
        }
        val back = Button("Back").apply { setOnAction { go(-1) } }
        val forward = Button("Forward").apply { setOnAction { go(1) } }
        val reload = Button("Reload").apply { setOnAction { web.reload() } }

        HBox.setHgrow(address, Priority.ALWAYS)
        val bar = HBox(6.0, back, forward, reload, address).apply { padding = Insets(8.0) }

        stage.title = "Blackcomb"
        stage.scene = Scene(BorderPane(view, bar, null, null, null), 1100.0, 750.0)
        stage.show()
        address.requestFocus()
    }
}

fun main() {
    Application.launch(DesktopBrowser::class.java)
}
