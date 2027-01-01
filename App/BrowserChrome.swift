import SwiftUI
import WebKit

@MainActor
struct TabBrowserView: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let passwordActionsAllowed: Bool
    let showSheet: (BrowserSheet) -> Void
    let share: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowHeight: CGFloat?
    @State private var keyboardVisible = false
    @State private var address = ""
    @State private var promptText = ""
    @State private var menuPresented = false
    @State private var loginReloadURL: URL?
    // Only the overlay observes per-frame gesture changes. WebSurface and chrome
    // do not rebuild for every finger position.
    @State private var swipe = AddressSwipeController()
    @FocusState private var addressFocused: Bool

    // The address field and sheets keep their own editing interface. Page
    // inputs share a compact toolbar, including forms without vault entries.
    private var editingPage: Bool {
        keyboardVisible && !addressFocused && tab.hasContent && !tab.pageUnavailable &&
            passwordActionsAllowed && !tab.isPageFullscreen && tab.dialog == nil
    }

    var body: some View {
        connectedBrowser.confirmationDialog("ログイン互換モード", isPresented: Binding(
            get: { loginReloadURL != nil },
            set: { if !$0 { loginReloadURL = nil } }
        ), titleVisibility: .visible, presenting: loginReloadURL) { target in
            Button("再読み込み") { tab.toggleLoginCompatibility(for: target) }
            Button("キャンセル", role: .cancel) {}
        } message: { target in
            if tab.loginCompatibilityEnabled {
                Text("通常の設定でページを再読み込みします。")
            } else {
                let host = target.host ?? "現在のサイト"
                Text("このタブの\(host)で広告ブロックと動画の拡張機能を停止します。新規ウィンドウが許可されている場合は自動で開けるようになります。再読み込みで入力内容が消える場合があります。")
            }
        }
    }

    private var browserLayout: some View {
        GeometryReader { geometry in
            // Keyboard avoidance shrinks the viewport, not the window. A portrait
            // iPad must not switch to landscape and lose address-field focus.
            let landscape = geometry.size.width > (windowHeight ?? geometry.size.height) && geometry.size.width > 550
            let showBar = !tab.isPageFullscreen && (editingPage || store.chromeVisible)
            let barAtTop = landscape || store.snapshot.settings.toolbarPosition == .top
            VStack(spacing: 0) {
                if showBar && barAtTop {
                    chrome(compact: landscape, width: geometry.size.width)
                        .opacity(store.overviewPresented ? 0 : 1).zIndex(10)
                }
                if !tab.isPageFullscreen && tab.isPrivate && !editingPage && !landscape && store.chromeVisible {
                    Label("プライベート · 履歴とタブを端末に保存しません", systemImage: "hand.raised").opacity(store.overviewPresented ? 0 : 1)
                        .font(.caption).foregroundStyle(.purple).padding(6).frame(maxWidth: .infinity)
                }
                if let error = tab.errorMessage, store.chromeVisible, !tab.isPageFullscreen {
                    HStack {
                        Text(error).font(.caption).lineLimit(landscape ? 1 : 3)
                        Spacer()
                        Button("閉じる", systemImage: "xmark") { tab.errorMessage = nil }.labelStyle(.iconOnly)
                    }.padding(8).background(Color.orange.opacity(0.12)).opacity(store.overviewPresented ? 0 : 1)
                }
                viewport(width: geometry.size.width)
                if showBar && !barAtTop {
                    chrome(compact: false, width: geometry.size.width)
                        .opacity(store.overviewPresented ? 0 : 1).zIndex(10)
                }
                PasswordSuggestionBar(tab: tab, allowed: passwordActionsAllowed && !addressFocused && !tab.isPageFullscreen) { showSheet(.passwords($0)) }
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .accessibilityHidden(menuPresented)
            .overlay {
                // Only the home-indicator strip is tappable. Leave the page's
                // viewport and its bottom controls at their original size.
                if !store.chromeVisible, !store.overviewPresented, !tab.isPageFullscreen,
                   !keyboardVisible, geometry.safeAreaInsets.bottom > 0 {
                    Button(action: store.revealChrome) {
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .frame(height: geometry.safeAreaInsets.bottom)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("ツールバーを表示")
                    .accessibilityIdentifier("revealBottomToolbar")
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(.container, edges: .bottom)
                }
            }
            .overlayPreferenceValue(BrowserMenuAnchor.self) { anchor in
                if menuPresented, let anchor {
                    GeometryReader { layout in
                        browserMenu(anchor: layout[anchor], size: layout.size)
                    }
                }
            }
            .onAppear { store.setLandscape(landscape) }
            .onChange(of: landscape) { _, value in addressFocused = false; swipe.cancel(); store.setLandscape(value) }
        }
    }

    private var connectedBrowser: some View {
        browserLayout
        .overlay {
            PasswordKeyboardObserver { visible, height in
                keyboardVisible = visible
                windowHeight = height
            }
                .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
        .background(store.overviewPresented ? Color.clear : Color(uiColor: .systemBackground))
        .onAppear { address = SearchAddress.display(tab.url) }
        .onChange(of: store.overviewPresented) { _, showing in if showing { menuPresented = false; tab.exitPageFullscreen(); addressFocused = false; swipe.cancel() } }
        .onChange(of: store.chromeVisible) { _, visible in if !visible { menuPresented = false } }
        .onChange(of: editingPage) { _, editing in if editing { swipe.cancel() } }
        .onChange(of: tab.errorMessage) { _, value in if value != nil { store.revealChrome() } }
        .onChange(of: tab.id) { _, _ in menuPresented = false; address = SearchAddress.display(tab.url); addressFocused = false }
        .onChange(of: tab.isPageFullscreen) { _, full in
            menuPresented = false
            addressFocused = false; swipe.cancel()
            if !full { store.revealChrome() }
            store.objectWillChange.send()
        }
        .onChange(of: tab.url) { _, url in if !addressFocused { address = SearchAddress.display(url) } }
        .onChange(of: addressFocused) { _, focused in if !focused { address = SearchAddress.display(tab.url) } }
        .onChange(of: tab.dialog?.id) { _, _ in promptText = tab.dialog?.defaultText ?? "" }
        .onDisappear { tab.dialog?.resolve(nil); tab.dialog = nil }
        .alert("Webページからのメッセージ", isPresented: Binding(get: { tab.dialog != nil }, set: { if !$0 { finishDialog(nil) } }), presenting: tab.dialog) { dialog in
            if dialog.kind == .prompt { TextField("入力", text: $promptText) }
            Button("OK") { finishDialog(dialog.kind == .prompt ? promptText : "OK") }
            if dialog.kind != .alert { Button("キャンセル", role: .cancel) { finishDialog(nil) } }
        } message: { dialog in Text(dialog.message) }
    }

    private func viewport(width: CGFloat) -> some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ZStack {
                    WebSurface(store: store).accessibilityIdentifier("webContent").accessibilityHidden(!tab.hasContent)
                    ZStack {
                        if !tab.hasContent {
                            HomePageView(store: store, isPrivate: tab.isPrivate).id(tab.id)
                                .simultaneousGesture(DragGesture(minimumDistance: 25).onEnded { value in
                                    guard abs(value.translation.height) > abs(value.translation.width) else { return }
                                    if value.translation.height > 25 { store.revealChrome() }
                                    else if value.translation.height < -25 { store.scrollChrome(delta: 40) }
                                })
                        }
                        if !tab.hasContent && !tab.isPrivate && addressFocused && store.searchSuggestions.enabled {
                            HomeSearchSuggestions(query: address, engine: store.snapshot.settings.searchEngine) { value in
                                addressFocused = false; store.search(value)
                            }
                        }
                        AddressSwipeOverlay(controller: swipe, store: store, width: width, height: geometry.size.height)
                            .allowsHitTesting(false).accessibilityHidden(true)
                        if tab.pageUnavailable {
                            VStack(spacing: 14) {
                                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                                Text("ページを読み込めませんでした").font(.headline)
                                if tab.canRetryPage {
                                    Button("再読み込み") { tab.retryPage() }.buttonStyle(.borderedProminent)
                                        .accessibilityIdentifier("failedPageReloadButton")
                                }
                                Button("タブ一覧") { store.revealChrome(); showSheet(.tabs) }.buttonStyle(.bordered)
                                    .accessibilityIdentifier("failedPageTabsButton")
                            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color(uiColor: .systemBackground))
                        }
                    }
                .overlay(alignment: .topTrailing) {
                    VStack(alignment: .trailing, spacing: 4) {
                    if tab.hasContent, !tab.selectedText.isEmpty {
                        let text = tab.selectedText
                        Button("自作ブラウザで検索", systemImage: "magnifyingglass") { store.searchSelection(text, from: tab) }
                            .font(.caption).buttonStyle(.borderedProminent).padding(8)
                            .accessibilityIdentifier("selectedTextSearchButton")
                    }
                    }
                    }.opacity(store.overviewPresented ? 0 : 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: width, height: geometry.size.height)
            .clipped().contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAction(named: Text(tab.isPageFullscreen ? "全画面を終了" : "バーを表示")) {
            if tab.isPageFullscreen { tab.exitPageFullscreen() }
            else { store.revealChrome() }
        }
    }
    private func changeSwipe(_ value: DragGesture.Value, width: CGFloat) {
        guard !swipe.settling, abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
        let next = value.translation.width < 0
        if swipe.session == nil || swipe.session?.towardNext != next {
            guard let current = store.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
            let target: BrowserTab?
            switch TabNavigation.destination(current: current, count: store.tabs.count, towardNext: next) {
            case .existing(let index): target = store.tabs[index]; store.loadPreview(store.tabs[index])
            case .create: target = nil
            case .none: swipe.cancel(); return
            }
            // Freeze decoded images once. Capturing/encoding a WebKit snapshot
            // on gesture start caused work on the main thread during dragging.
            swipe.session = AddressSwipeState(source: AddressSwipePage(tab), target: AddressSwipePage(target, isPrivate: tab.isPrivate), towardNext: next)
        }
        swipe.offset = min(width, max(-width, value.translation.width))
    }
    private func finishSwipe(_ value: DragGesture.Value, width: CGFloat) {
        guard let session = swipe.session, !swipe.settling else { return }
        let commit = abs(value.translation.width) > min(90, width * 0.22) || abs(value.predictedEndTranslation.width) > 130
        swipe.settling = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18), completionCriteria: .logicallyComplete) {
            swipe.offset = commit ? CGFloat(session.towardNext ? -1 : 1) * (width + 4) : 0
        } completion: {
            guard swipe.session?.id == session.id else { return }
            if commit { store.switchTab(towardNext: session.towardNext) }
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { swipe.cancel() }
        }
    }
    private func chrome(compact: Bool, width: CGFloat) -> some View {
        BrowserChrome(store: store, tab: tab, compact: compact, editingPage: editingPage, availableWidth: width, address: $address, addressFocused: $addressFocused, showSheet: showSheet, share: share,
                      swipeChanged: { changeSwipe($0, width: width) }, swipeEnded: { finishSwipe($0, width: width) },
                      openMenu: { addressFocused = false; menuPresented = true })
    }

    private func browserMenu(anchor: CGRect, size: CGSize) -> some View {
        let margin: CGFloat = 8
        let above = anchor.minY - 2 * margin
        let below = size.height - anchor.maxY - 2 * margin
        let opensAbove = above >= below
        let height = min(740, max(0, opensAbove ? above : below))
        let width = min(286, max(0, size.width - 2 * margin))
        let right = min(size.width - margin, max(margin + width, anchor.maxX))
        return ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture { menuPresented = false }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 0) { menuActions }
                }
                .defaultScrollAnchor(.bottom)
                menuRow("設定", systemImage: "slider.horizontal.3") { showSheet(.settings) }
                    .background(.regularMaterial)
            }
            .frame(width: width, height: height)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.22), radius: 14, y: 4)
            .offset(x: right - width, y: opensAbove ? anchor.minY - margin - height : anchor.maxY + margin)
            .accessibilityAction(.escape) { menuPresented = false }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func menuRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            menuPresented = false
            action()
        } label: {
            HStack(spacing: 12) {
                Text(title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: systemImage).foregroundStyle(.tint).frame(width: 23)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Divider().allowsHitTesting(false) }
    }

    @ViewBuilder private var menuActions: some View {
        let canShare = tab.url.map(WebURLPolicy.allows) ?? false
        menuRow("新しいタブ", systemImage: "plus") { _ = store.newTab(isPrivate: tab.isPrivate) }
        menuRow("新しいプライベートタブ", systemImage: "hand.raised") { _ = store.newTab(isPrivate: true) }
        menuRow("タブ一覧", systemImage: "square.on.square") { showSheet(.tabs) }
        menuRow("閉じたタブを戻す", systemImage: "arrow.uturn.backward") { store.restoreClosedTab() }.disabled(store.closedTabs.isEmpty)
        menuRow("ホーム", systemImage: "house") { store.showHome() }
        if let alternative = BrowserSitePolicy.redditWebAlternative(tab.url) {
            menuRow("Redditの旧Web表示で開く", systemImage: "globe") { tab.load(alternative) }
        }
        menuRow("お気に入りに追加", systemImage: "star") { store.addFavorite() }.disabled(!canShare)
        menuRow("ブックマークに追加", systemImage: "bookmark") { store.addBookmark() }.disabled(!canShare)
        menuRow("ブックマーク", systemImage: "book") { showSheet(.bookmarks) }
        menuRow("履歴", systemImage: "clock") { showSheet(.history) }
        menuRow("共有", systemImage: "square.and.arrow.up", action: share).disabled(!canShare)
        if tab.hasContent, let url = tab.url, let shortcut = HomeScreenShortcut(url: url, title: tab.title) {
            menuRow("ホーム画面に追加", systemImage: "plus.app") { showSheet(.homeScreenShortcut(shortcut)) }
        }
        menuRow("ページ内を検索", systemImage: "magnifyingglass") { tab.webView.findInteraction?.presentFindNavigator(showingReplace: false) }.disabled(!tab.hasContent)
        if tab.canReloadForLogin {
            menuRow(tab.loginCompatibilityEnabled ? "ログイン互換モードを解除" : "ログイン互換モード",
                    systemImage: "person.badge.key") { loginReloadURL = tab.url }
        }
        menuRow("パスワード", systemImage: "key") { showSheet(.passwords(PasswordPageRequest(tab: tab))) }
        menuRow("音声ミキサー", systemImage: "slider.vertical.3") { showSheet(.audioMixer) }
        HStack(spacing: 8) {
            Text("Watch HTMLで解析")
            Spacer(minLength: 0)
            LinkPasteButton { url in
                menuPresented = false
                store.analyzePastedLink(url)
            }
            .controlSize(.small)
            .accessibilityIdentifier("pasteWatchMenu")
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .frame(minHeight: 44)
        .overlay(alignment: .top) { Divider().allowsHitTesting(false) }
        if tab.url.map({ ["/watch", "/watch.html"].contains($0.path.lowercased()) }) == true {
            menuRow("このページをWatch HTMLの接続先にする", systemImage: "link.badge.plus") { store.useCurrentWatchHTML() }
        }
        menuRow("ダウンロード", systemImage: "arrow.down.circle") { showSheet(.downloads) }
    }
    private func finishDialog(_ value: String?) { let dialog = tab.dialog; tab.dialog = nil; dialog?.resolve(value) }
}

private struct BrowserMenuAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

@MainActor
private final class AddressSwipeController: ObservableObject {
    @Published var session: AddressSwipeState?
    @Published var offset: CGFloat = 0
    var settling = false
    func cancel() { session = nil; offset = 0; settling = false }
}
private struct AddressSwipeState {
    let id = UUID()
    let source: AddressSwipePage
    let target: AddressSwipePage
    let towardNext: Bool
}
private struct AddressSwipePage {
    let image: UIImage?
    let title: String
    let home: Bool
    let isPrivate: Bool
    @MainActor init(_ tab: BrowserTab?, isPrivate: Bool = false) {
        image = tab.flatMap { PreviewImages.shared.image($0) }
        title = tab?.title ?? "新しいタブ"
        home = tab?.hasContent != true
        self.isPrivate = tab?.isPrivate ?? isPrivate
    }
}
@MainActor
private struct AddressSwipeOverlay: View {
    @ObservedObject var controller: AddressSwipeController
    let store: BrowserStore
    let width: CGFloat
    let height: CGFloat
    var body: some View {
        if let session = controller.session {
            ZStack {
                // Opaque overview gray: never reveal the old live page in gaps.
                Color(uiColor: .systemGroupedBackground)
                page(session.source).offset(x: controller.offset)
                page(session.target).offset(x: controller.offset + CGFloat(session.towardNext ? 1 : -1) * (width + 4))
            }.frame(width: width, height: height).clipped()
        }
    }
    private func page(_ value: AddressSwipePage) -> some View {
        ZStack {
            Color(uiColor: .systemBackground)
            if value.home { HomePageView(store: store, isPrivate: value.isPrivate) }
            else if let image = value.image {
                Image(uiImage: image).resizable().scaledToFill().frame(width: width, height: height, alignment: .top).clipped()
            } else { VStack { Image(systemName: "globe").font(.largeTitle); Text(value.title).lineLimit(2) }.padding() }
        }.frame(width: width, height: height).clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

@MainActor
struct BrowserChrome: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let compact: Bool
    let editingPage: Bool
    let availableWidth: CGFloat
    @ScaledMetric(relativeTo: .body) private var addressFont = 17.0
    @Binding var address: String
    var addressFocused: FocusState<Bool>.Binding
    let showSheet: (BrowserSheet) -> Void
    let share: () -> Void
    let swipeChanged: (DragGesture.Value) -> Void
    let swipeEnded: (DragGesture.Value) -> Void
    let openMenu: () -> Void
    private var actions: [AddressBarAction] { store.toolbarActions }
    private var middle: Int { (actions.count + 1) / 2 }
    private var leftActions: [AddressBarAction] {
        store.presentation.customAddressButtons ? store.addressLeftActions : (compact ? Array(actions.prefix(middle)) : [])
    }
    private var rightActions: [AddressBarAction] {
        store.presentation.customAddressButtons ? store.addressRightActions : (compact ? Array(actions.dropFirst(middle)) : [])
    }
    private func sideWidth(_ values: [AddressBarAction]) -> CGFloat {
        let total = leftActions.count + rightActions.count
        guard total > 0 else { return 0 }
        let budget = max(0, availableWidth - (compact ? 96 : 58) - (compact ? 196 : 130))
        return min(CGFloat(values.count) * 32, budget * CGFloat(values.count) / CGFloat(total))
    }
    private func sideButtons(_ values: [AddressBarAction], left: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(values) { action in
                    actionButton(action, side: left ? "addressLeft-" : "addressRight-")
                }
            }
        }.frame(width: sideWidth(values), height: 36)
    }
    var body: some View {
        let matches = addressMatches
        VStack(spacing: 0) {
            if !compact && store.snapshot.settings.toolbarPosition == .bottom { suggestions(matches) }
            if editingPage {
                keyboardSite
                toolbarRow
            } else if compact {
                HStack(spacing: 4) {
                    if !leftActions.isEmpty { sideButtons(leftActions, left: true) }
                    addressEntry(matches.first).layoutPriority(1)
                    if !rightActions.isEmpty { sideButtons(rightActions, left: false) }
                    menu
                    hideButton
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .overlay(alignment: .bottom) { if tab.isLoading { ProgressView(value: tab.progress).frame(height: 2).clipped() } }
            } else {
                VStack(spacing: 4) {
                    if tab.isLoading { ProgressView(value: tab.progress).frame(height: 2) }
                    HStack(spacing: 4) {
                        if !leftActions.isEmpty { sideButtons(leftActions, left: true) }
                        addressEntry(matches.first).layoutPriority(1)
                        if !rightActions.isEmpty { sideButtons(rightActions, left: false) }
                        hideButton
                    }.padding(.horizontal, 8)
                    toolbarRow
                }.padding(.top, 6)
            }
            if compact || store.snapshot.settings.toolbarPosition == .top { suggestions(matches) }
        }
        .background(.regularMaterial).contentShape(Rectangle())
    }
    private var toolbarRow: some View {
        HStack(spacing: 0) {
            ForEach(actions) { action in actionButton(action) }
            menu
        }.padding(.horizontal, 4)
    }

    private var keyboardSite: some View {
        HStack(spacing: 4) {
            if tab.isPrivate {
                Image(systemName: "hand.raised.fill").foregroundStyle(.purple)
                    .accessibilityLabel("プライベート")
            }
            Text(verbatim: SearchAddress.keyboardSite(tab.url))
                .lineLimit(1).truncationMode(.head)
                .accessibilityIdentifier("keyboardSiteLabel")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.top, 2)
        .frame(maxWidth: .infinity)
    }

    private var addressMatches: [HistoryEntry] {
        addressFocused.wrappedValue ? HistoryPresentation.suggestions(address, history: store.snapshot.history, limit: compact ? 2 : 4) : []
    }
    private func suggestions(_ addressMatches: [HistoryEntry]) -> some View {
        let matches = Array(addressMatches.dropFirst())
        return Group {
            if !matches.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(matches) { item in
                            Button { address = item.url.absoluteString; addressFocused.wrappedValue = false; store.open(item.url) } label: {
                                HStack {
                                    Image(systemName: "clock")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.url.absoluteString).font(.caption).lineLimit(1)
                                        Text(item.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.up.left")
                                }.padding(.horizontal, 12).padding(.vertical, 7).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("addressSuggestion-" + item.id.uuidString)
                        }
                    }
                }.frame(height: CGFloat(matches.count) * 47).frame(maxHeight: compact ? 94 : 188)
            }
        }
    }
    private func addressEntry(_ match: HistoryEntry?) -> some View {
        HStack(spacing: compact ? 6 : 8) {
            Image(systemName: tab.url?.scheme == "http" ? "exclamationmark.circle" : "globe").font(.system(size: compact ? 12 : 15)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                TextField("URLまたは検索語", text: $address)
                    .font(.system(size: compact ? addressFont * 0.875 : addressFont)).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.webSearch).submitLabel(.go)
                .focused(addressFocused).accessibilityIdentifier("addressField")
                .onSubmit { let input = address; addressFocused.wrappedValue = false; store.navigate(input) }
                if let match {
                    Button {
                        address = match.url.absoluteString; addressFocused.wrappedValue = false; store.open(match.url)
                    } label: {
                        Label(match.url.absoluteString, systemImage: "clock").font(.caption2).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).foregroundStyle(.blue).accessibilityIdentifier("addressSuggestion-" + match.id.uuidString)
                }
            }
            if addressFocused.wrappedValue {
                Button("入力を消去", systemImage: "xmark.circle.fill") { address = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: compact ? 180 : 110, minHeight: compact ? 28 : 0)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 20).onChanged { value in
            guard store.features.swipeAddressToSwitchTabs, !addressFocused.wrappedValue else { return }
            swipeChanged(value)
        }.onEnded { value in
            guard store.features.swipeAddressToSwitchTabs, !addressFocused.wrappedValue else { return }
            swipeEnded(value)
        }, including: store.features.swipeAddressToSwitchTabs && !addressFocused.wrappedValue ? .all : .subviews)
        .padding(.horizontal, compact ? 8 : 12).padding(.vertical, compact ? 2 : 12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: compact ? 8 : 14))
    }
    private var hideButton: some View {
        Button { addressFocused.wrappedValue = false; store.hideChrome() } label: {
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 15)).frame(width: 30, height: compact ? 36 : 38)
        }
        .accessibilityLabel("バーを非表示").accessibilityIdentifier("hideChromeButton")
    }
    private func actionButton(_ action: AddressBarAction, side: String? = nil) -> some View {
        let small = compact || side != nil
        let buttonWidth: CGFloat = side != nil ? 32 : .infinity
        return Group {
            if action == .watchHTML {
                LinkPasteButton { url in
                    addressFocused.wrappedValue = false
                    store.analyzePastedLink(url)
                }
                .labelStyle(.iconOnly).controlSize(.small)
                .frame(maxWidth: buttonWidth, minHeight: small ? 36 : 44)
            } else {
                Button { performAddress(action) } label: {
                    Image(systemName: action == .reload && tab.isLoading ? "xmark" : action.symbol)
                        .font(.system(size: small ? 17 : 20))
                        .frame(maxWidth: buttonWidth, minHeight: small ? 36 : 44)
                }
            }
        }
        .frame(width: side == nil ? nil : 32)
        .accessibilityLabel(action == .reload && tab.isLoading ? "読み込みを停止" : action.label)
        .accessibilityIdentifier(side.map { $0 + action.rawValue } ?? (action.rawValue + "Button"))
        .disabled(disabledAddress(action))
    }
    private var menu: some View {
        Button(action: openMenu) {
            Image(systemName: "ellipsis.circle").font(.system(size: compact ? 18 : 20))
                .frame(maxWidth: compact && !editingPage ? 32 : .infinity, minHeight: compact ? 36 : 44).contentShape(Rectangle())
        }
        .anchorPreference(key: BrowserMenuAnchor.self, value: .bounds) { $0 }
        .accessibilityLabel("メニュー").accessibilityIdentifier("menuButton")
    }
    private func disabledAddress(_ action: AddressBarAction) -> Bool {
        if let legacy = action.legacy { return disabled(legacy) }
        if action == .previousViewedTab { return !store.canGoToPreviousViewedTab }
        if action == .nextViewedTab { return !store.canGoToNextViewedTab }
        if action == .zoomIn { return store.presentation.pageZoom >= 2 }
        if action == .zoomOut { return store.presentation.pageZoom <= 0.75 }
        if action == .find { return !tab.hasContent }
        if action == .favorite || action == .addBookmark { return disabled(.share) }
        return false
    }
    private func performAddress(_ action: AddressBarAction) {
        addressFocused.wrappedValue = false
        if let legacy = action.legacy { perform(legacy); return }
        switch action {
        case .previousViewedTab: store.goToViewedTab(forward: false)
        case .nextViewedTab: store.goToViewedTab(forward: true)
        case .zoomIn: store.changeZoom(increase: true)
        case .zoomOut: store.changeZoom(increase: false)
        case .home: store.showHome()
        case .history: showSheet(.history)
        case .find: tab.webView.findInteraction?.presentFindNavigator(showingReplace: false)
        case .downloads: showSheet(.downloads)
        case .favorite: store.addFavorite()
        case .addBookmark: store.addBookmark()
        case .settings: showSheet(.settings)
        default: break
        }
    }
    private func disabled(_ action: BrowserAction) -> Bool {
        switch action {
        case .back: !tab.canGoBack
        case .forward: !tab.canGoForward
        case .reload: !tab.hasContent
        case .share: tab.url.map { !WebURLPolicy.allows($0) } ?? true
        default: false
        }
    }
    private func perform(_ action: BrowserAction) {
        addressFocused.wrappedValue = false
        switch action {
        case .back: tab.webView.goBack()
        case .forward: tab.webView.goForward()
        case .reload:
            if tab.isLoading { tab.webView.stopLoading() }
            else if tab.webView.url != nil { tab.webView.reload() }
            else if let url = tab.url { tab.load(url) }
        case .newTab: _ = store.newTab(isPrivate: tab.isPrivate, atEnd: true)
        case .tabs: showSheet(.tabs)
        case .bookmarks: showSheet(.bookmarks)
        case .share: share()
        }
    }
}
