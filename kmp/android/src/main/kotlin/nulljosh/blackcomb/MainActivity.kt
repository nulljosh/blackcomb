package nulljosh.blackcomb

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Bundle
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ListPopupWindow
import android.widget.PopupMenu
import java.io.File

/** The Android screen: an address bar with suggestions over one page, with the buttons underneath. */
class MainActivity : Activity() {
    private lateinit var web: WebView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val store = Store(File(filesDir, ".blackcomb"))
        web = WebView(this)
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = true

        val address = EditText(this).apply {
            hint = "Search or enter address"
            setSingleLine()
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            imeOptions = EditorInfo.IME_ACTION_GO
            setSelectAllOnFocus(true)
        }
        val offers = ListPopupWindow(this).apply {
            anchorView = address
            inputMethodMode = ListPopupWindow.INPUT_METHOD_NEEDED
        }

        fun open(url: String) {
            offers.dismiss()
            getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(address.windowToken, 0)
            web.requestFocus()
            address.setText(url)
            web.loadUrl(url)
        }

        address.setOnEditorActionListener { _, action, event ->
            val enter = event?.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_DOWN
            if (action == EditorInfo.IME_ACTION_GO || enter) {
                resolve(address.text.toString())?.let { open(it) }
                true
            } else {
                false
            }
        }
        address.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(text: Editable?) {
                val found = if (address.hasFocus()) {
                    suggestions(text.toString(), store.bookmarks.all, store.history.all)
                } else {
                    emptyList()
                }
                if (found.isEmpty()) {
                    offers.dismiss()
                    return
                }
                offers.setAdapter(
                    ArrayAdapter(this@MainActivity, android.R.layout.simple_list_item_1, found.map { it.title }),
                )
                offers.setOnItemClickListener { _, _, position, _ -> open(found[position].url) }
                offers.show()
            }
        })

        web.webViewClient = object : WebViewClient() {
            private var failed = false

            // Mail and phone links go to the system; other app links are ignored.
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val scheme = request.url.scheme
                if (scheme == "http" || scheme == "https") return false
                if (scheme == "mailto" || scheme == "tel") {
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, request.url))
                    } catch (_: ActivityNotFoundException) {
                        // Nothing on this device handles it.
                    }
                }
                return true
            }

            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
                failed = false
            }

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) failed = true
            }

            override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
                if (!address.hasFocus()) address.setText(url)
            }

            override fun onPageFinished(view: WebView, url: String) {
                if (!failed && url.startsWith("http")) {
                    store.recordVisit(view.title.orEmpty(), url, System.currentTimeMillis())
                }
            }
        }

        fun button(label: String, action: (Button) -> Unit) = Button(this, null, android.R.attr.borderlessButtonStyle).apply {
            text = label
            isAllCaps = false
            setOnClickListener { action(this) }
        }
        val bar = LinearLayout(this)
        listOf(
            button("Back") { web.goBack() },
            button("Forward") { web.goForward() },
            button("Reload") { web.reload() },
            button("Bookmark") {
                val url = web.url.orEmpty()
                if (url.startsWith("http")) store.toggleBookmark(web.title.orEmpty(), url)
            },
            button("Saved") { anchor ->
                val menu = PopupMenu(this, anchor)
                for (page in store.bookmarks.all) {
                    menu.menu.add(page.title).setOnMenuItemClickListener { open(page.url); true }
                }
                menu.menu.add("Clear history").setOnMenuItemClickListener { store.clearHistory(); true }
                menu.show()
            },
        ).forEach { bar.addView(it, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)) }

        val screen = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.WHITE)
            addView(address)
            addView(web, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
            addView(bar)
        }
        setContentView(screen)
        address.requestFocus()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (web.canGoBack()) web.goBack() else super.onBackPressed()
    }
}
