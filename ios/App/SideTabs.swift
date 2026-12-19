import SwiftUI

/// An iPhone is never wide enough for the side list, so it is not offered there.
@MainActor var canShowSideTabs: Bool {
    #if os(macOS)
    true
    #else
    UIDevice.current.userInterfaceIdiom == .pad
    #endif
}

/// Tabs down the side of the window, with Favorites above them. Switched on in the View menu, the More menu
/// or Settings; the Mac and a full-width iPad have the room for it, an iPhone keeps the strip on top.
struct SideTabs: View {
    static let width: CGFloat = 232

    @ObservedObject var tabs: Tabs
    @ObservedObject var services: Services
    @ObservedObject private var library: Library
    @ObservedObject private var icons: SiteIcons
    private let columns = [GridItem(.adaptive(minimum: 40, maximum: 48), spacing: 8)]

    init(tabs: Tabs, services: Services) {
        self.tabs = tabs
        self.services = services
        _library = ObservedObject(wrappedValue: services.library)
        _icons = ObservedObject(wrappedValue: services.icons)
    }

    private var selection: Binding<UUID?> {
        Binding(get: { tabs.current }, set: { if let id = $0 { tabs.current = id } })
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            // The window buttons sit here; the rest of the strip drags the window, like the address row.
            Color.clear.frame(height: 40).contentShape(Rectangle())
                .gesture(WindowDragGesture()).allowsWindowActivationEvents(true)
            #endif
            List(selection: selection) {
                if !library.bookmarks.isEmpty {
                    Section("Favorites") {
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(library.bookmarks.prefix(12)) { favorite($0) }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section(tabs.activeGroupName ?? "Tabs") {
                    ForEach(tabs.pages) { SideTabRow(tabs: tabs, page: $0).tag($0.id) }
                        .onMove { tabs.move(from: $0, to: $1) }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Button { tabs.add() } label: {
                Label("New Tab", systemImage: "plus")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: SideTabs.width)
        .background(.bar)
    }

    private func favorite(_ bookmark: Bookmark) -> some View {
        Button { tabs.page.go(bookmark.url) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary)
                if let icon = icons.icon(for: bookmark.url) {
                    icon.resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 22, height: 22)
                } else {
                    Text(siteLetter(bookmark.url)).font(.headline).foregroundStyle(Color.accentColor)
                }
            }
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(bookmark.title)
        .accessibilityLabel(bookmark.title)
        .contextMenu {
            Button("Open in New Tab") { tabs.add(bookmark.url) }
            Button("Remove from Favorites", role: .destructive) { library.removeBookmarks([bookmark]) }
        }
    }
}

private struct SideTabRow: View {
    @ObservedObject var tabs: Tabs
    @ObservedObject var page: Page
    @ObservedObject private var icons = Services.shared.icons

    private var title: String { page.title.isEmpty ? "New Tab" : page.title }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if page.isPrivate {
                    Image(systemName: "eyeglasses")
                } else if let icon = icons.icon(for: page.address) {
                    icon.resizable().interpolation(.high).clipShape(RoundedRectangle(cornerRadius: 3))
                } else {
                    Image(systemName: "globe").foregroundStyle(.secondary)
                }
            }
            .frame(width: 16, height: 16)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            if tabs.pages.count > 1 {
                Button { tabs.close(page) } label: {
                    Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Close " + title)
            }
        }
        .accessibilityLabel((page.isPrivate ? "Private tab, " : "Tab, ") + title)
        .contextMenu {
            Button("Close Tab") { tabs.close(page) }.disabled(tabs.pages.count == 1)
            Button("Close Other Tabs") { tabs.closeOthers(than: page) }.disabled(tabs.pages.count == 1)
        }
    }
}
