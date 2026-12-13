import SwiftUI
import WebKit
import MessageUI
import UniformTypeIdentifiers

struct ShareRequest: Identifiable {
    let id = UUID()
    let url: URL
}

struct HomeScreenShortcut: Identifiable {
    let id = UUID()
    let site: URL
    let title: String
    let launchURL: URL

    init?(url: URL, title: String) {
        guard let launchURL = IncomingBrowserLink.make(url),
              (try? IncomingBrowserLink.destination(launchURL)) == url else { return nil }
        self.site = url
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = name.isEmpty ? (url.host ?? url.absoluteString) : name
        self.launchURL = launchURL
    }
}

enum BrowserSheet: Identifiable {
    case tabs, bookmarks, history, settings, downloads, audioMixer
    case homeScreenShortcut(HomeScreenShortcut)
    case passwords(PasswordPageRequest?)
    case connection(ConnectionRequest)
    case share(ShareRequest), message(ShareRequest), safari(ShareRequest)
    var id: String {
        switch self {
        case .connection(let request): "connection-" + request.id.uuidString
        case .tabs: "tabs"; case .bookmarks: "bookmarks"; case .history: "history"
        case .settings: "settings"; case .downloads: "downloads"; case .share(let payload): "share-" + payload.id.uuidString
        case .audioMixer: "audioMixer"
        case .homeScreenShortcut(let shortcut): "home-screen-" + shortcut.id.uuidString
        case .passwords: "passwords"
        case .message(let payload): "message-" + payload.id.uuidString
        case .safari(let payload): "safari-" + payload.id.uuidString
        }
    }
}

@MainActor
struct BrowserRootView: View {
    @EnvironmentObject private var updates: UpdateChecker
    @ObservedObject var store: BrowserStore
    @ObservedObject private var overview = TabOverviewPresentation.shared
    @State private var sheet: BrowserSheet?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var linkDocument = LinkFileDocument()
    @State private var exportLink = false
    @Environment(\.dynamicTypeSize) private var systemTextSize
    #if DEBUG
    @State private var preparedRegressionFixture = false
    @State private var preparedVideoFixture = false
    @State private var preparedAudioFixture = false
    @State private var preparedPlaybackFixture = false
    @State private var requestedPlaybackFixture = false
    @State private var preparedPasswordFixture = false
    @State private var preparedResilienceFixture = false
    private var resilienceFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-testing") && ProcessInfo.processInfo.arguments.contains("--ui-resilience-fixture")
    }
    private var audioFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-testing") && ProcessInfo.processInfo.arguments.contains("--ui-volume-fixture")
    }
    #endif

    var body: some View {
        fixtureContent
        .overlay(alignment: .bottomTrailing) {
            #if DEBUG
            if audioFixture {
                Button("ミキサー（検証）") { sheet = .audioMixer }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("audioMixerFixtureButton")
                    .padding(.trailing, 12).padding(.bottom, 145)
            } else if resilienceFixture, let selected = store.selectedTab {
                ResilienceFixtureControls(store: store, tab: selected)
                    .frame(width: 160).padding(.trailing, 10).padding(.bottom, 145)
            } else if OverviewMotionDiagnostics.fixture {
                OverviewMotionFixtureStatus().padding(.trailing, 10).padding(.bottom, 110)
            } else if AudioMixingController.fixture {
                VStack {
                    if !requestedPlaybackFixture {
                        Button("音声検証ページを開く") {
                            requestedPlaybackFixture = true
                            store.navigate("http://127.0.0.1:18765/concurrent-audio-a")
                        }.buttonStyle(.borderedProminent).accessibilityIdentifier("preparePlaybackFixture")
                    }
                    PlaybackAudioFixtureStatus()
                }.padding(.trailing, 10).padding(.bottom, 110)
            } else if BackgroundAudioController.fixturePath == "background-audio" {
                BackgroundAudioFixtureStatus().padding(.trailing, 10).padding(.bottom, 110)
            }
            #endif
        }
        .onChange(of: sheet?.id) { _, _ in updateInterfaceAvailability() }
        .onChange(of: overview.isPresented) { _, _ in updateInterfaceAvailability() }
        .onChange(of: store.selectedTab?.isPageFullscreen) { _, _ in updateInterfaceAvailability() }
        .onAppear {
            updateInterfaceAvailability()
            #if DEBUG
            if let path = BrowserRegressionFixtures.kind, !preparedRegressionFixture {
                preparedRegressionFixture = true
                var features = store.features; features.blockAdvertisements = false; store.updateFeatures(features)
                TabRetentionPreferences.shared.setLimit(TabRetentionPolicy.standardLimit)
                VideoOrientationController.shared.setEnabled(false)
                store.navigate("http://127.0.0.1:18765/" + path)
            }
            if (VideoOrientationController.fixture || VideoOrientationController.standardFixture) && !preparedVideoFixture {
                preparedVideoFixture = true
                VideoOrientationController.shared.setEnabled(false)
                var features = store.features; features.blockAdvertisements = false; store.updateFeatures(features)
                store.navigate("http://127.0.0.1:18765/" + (VideoOrientationController.standardFixture ? "standard-fullscreen" : "video-orientation-fixture"))
            }
            if PasswordVault.fixture && !preparedPasswordFixture {
                preparedPasswordFixture = true
                PasswordVault.shared.setAutomaticallyFill(false)
                PasswordVault.shared.setLockSeconds(300)
                var features = store.features; features.blockAdvertisements = false; store.updateFeatures(features)
                store.navigate("http://127.0.0.1:18765/password-vault-fixture")
            }
            if audioFixture && !preparedAudioFixture {
                preparedAudioFixture = true
                AudioMixingController.shared.setEnabled(true)
                store.navigate("http://127.0.0.1:18765/volume-fixture")
            }
            if let path = BackgroundAudioController.fixturePath, !preparedPlaybackFixture {
                preparedPlaybackFixture = true
                var features = store.features; features.blockAdvertisements = false; store.updateFeatures(features)
                VideoOrientationController.shared.setEnabled(false)
                if !AudioMixingController.fixture { store.navigate("http://127.0.0.1:18765/" + path) }
            }
            if resilienceFixture && !preparedResilienceFixture {
                preparedResilienceFixture = true
                AppPromotionBlocker.shared.setEnabled(true)
                // These cases exercise DOM compatibility/recovery, not network
                // filter compilation; no external filtering requests in fixtures.
                var features = store.features; features.blockAdvertisements = false; store.updateFeatures(features)
                let args = ProcessInfo.processInfo.arguments
                let path = args.contains("--ui-promotion-page") ? "app-promotion-fixture" : args.contains("--ui-normal-scroll-fixture") ? "scroll-fixture" : "locked-viewport"
                store.navigate("http://127.0.0.1:18765/" + path)
            }
            #endif
        }
        .fileExporter(isPresented: $exportLink, document: linkDocument, contentType: LinkFileDocument.contentType, defaultFilename: "Webリンク") { result in
            if case .failure = result { store.notice = "リンクを保存できませんでした。" }
        }
        .onReceive(NotificationCenter.default.publisher(for: .closeBrowserLibrary)) { _ in sheet = nil }
        .onChange(of: store.shareRequest?.id) { _, _ in
            if let payload = store.shareRequest { sheet = .share(payload) }
        }
        .persistentSystemOverlays(store.presentation.hideHomeIndicator ? .hidden : .automatic)
        .environment(\.dynamicTypeSize, store.presentation.interfaceTextSize.dynamicSize ?? systemTextSize)
        .statusBarHidden(store.landscape || store.selectedTab?.isPageFullscreen == true)
        .ignoresSafeArea(.container, edges: store.selectedTab?.isPageFullscreen == true ? .all : [])
        .alert("お知らせ", isPresented: Binding(
            get: { store.notice != nil },
            set: { if !$0 { store.notice = nil } }
        )) {
            Button("OK", role: .cancel) { store.notice = nil }
        } message: { Text(store.notice ?? "") }
        .confirmationDialog("別のアプリで開きますか？", isPresented: Binding(
            get: { store.externalURL != nil },
            set: { if !$0 { store.externalURL = nil } }
        ), titleVisibility: .visible, presenting: store.externalURL) { url in
            Button("開く") { UIApplication.shared.open(url); store.externalURL = nil }
            Button("キャンセル", role: .cancel) { store.externalURL = nil }
        } message: { url in Text(url.absoluteString) }
    }

    // Do not install a safe-area inset whose content compiles to EmptyView in
    // Release. The fixture must not participate in production layout at all.
    @ViewBuilder private var fixtureContent: some View {
        #if DEBUG
        if PasswordVault.fixture {
            connectedContent.safeAreaInset(edge: .top, spacing: 0) {
                if let tab = store.selectedTab {
                    HStack {
                        Button("保管庫（検証）") { sheet = .passwords(PasswordPageRequest(tab: tab)) }
                            .accessibilityIdentifier("passwordVaultFixtureButton")
                        Button("自動入力（検証）") { PasswordVault.shared.setAutomaticallyFill(true) }
                            .accessibilityIdentifier("enableAutomaticPasswordFixtureButton")
                        Button("ロック") { PasswordVault.shared.lock() }
                            .accessibilityIdentifier("lockPasswordFixtureButton")
                    }.font(.caption).buttonStyle(.borderedProminent).padding(4)
                }
            }
        } else if ["session-login", "photo-fixture"].contains(BrowserRegressionFixtures.kind ?? "") {
            connectedContent.safeAreaInset(edge: .top, spacing: 0) { BrowserRegressionFixtureControls(store: store) }
        } else if VideoOrientationController.fixture {
            connectedContent.safeAreaInset(edge: .top, spacing: 0) {
                VideoOrientationFixtureControls()
            }
        } else { connectedContent }
        #else
        connectedContent
        #endif
    }

    private var connectedContent: some View {
        browsingContent
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                updateBanner
                if let tab = store.selectedTab { PasswordSaveBanner(tab: tab, allowed: sheet == nil && !overview.isPresented && !tab.isPageFullscreen) }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: store.selectedID) { previous, _ in
            store.tabs.first(where: { $0.id == previous })?.exitPageFullscreen()
            PasswordFormController.shared.cancelPendingInteraction()
            BackgroundAudioController.shared.context(selected: store.selectedID)
            VideoOrientationController.shared.context(selected: store.selectedID, allowed: sheet == nil && !overview.isPresented)
        }
        .tint(store.selectedTab?.isPrivate == true ? .purple : .blue)
        .sheet(item: $sheet) { route in
            sheetContent(route)
                .persistentSystemOverlays(store.presentation.hideHomeIndicator ? .hidden : .automatic)
                .environment(\.dynamicTypeSize, store.presentation.interfaceTextSize.dynamicSize ?? systemTextSize)
        }
        .onChange(of: store.connectionRequest?.id) { _, _ in
            if let request = store.connectionRequest { sheet = .connection(request) }
        }
        .onChange(of: store.safariRequest?.id) { _, _ in
            if let payload = store.safariRequest { sheet = .safari(payload) }
        }
        .onChange(of: store.messageRequest?.id) { _, _ in
            if let payload = store.messageRequest {
                if MFMessageComposeViewController.canSendText() { sheet = .message(payload) }
                else { store.notice = "メッセージを送信できません。端末のメッセージ設定を確認してください。" }
            }
        }
        .onChange(of: store.saveLinkRequest?.id) { _, _ in
            if let payload = store.saveLinkRequest { linkDocument = LinkFileDocument(url: payload.url); exportLink = true }
        }
    }

    private var browsingContent: some View {
        ZStack {
            Group {
                if let tab = store.selectedTab {
                    TabBrowserView(store: store, tab: tab, passwordActionsAllowed: sheet == nil && !overview.isPresented,
                        showSheet: present, share: share)
                } else { ProgressView("Webサイトデータを消去中…") }
            }
            .allowsHitTesting(!overview.isPresented)
            .accessibilityHidden(overview.isPresented)
            .zIndex(overview.isPresented ? 2 : 0)
            if overview.isPresented {
                TabsView(store: store, dismiss: overview.close)
                    .allowsHitTesting(overview.phase == .overview)
                    .transition(.identity).zIndex(1)
            }
        }
    }
    private func present(_ route: BrowserSheet) {
        if route.id == "tabs" { overview.open(store) }
        else { sheet = route }
    }
    private func updateInterfaceAvailability() {
        let available = sheet == nil && !overview.isPresented
        BackgroundAudioController.shared.context(selected: store.selectedID)
        PasswordFormController.shared.setInterfaceAvailable(available && store.selectedTab?.isPageFullscreen != true)
        VideoOrientationController.shared.context(selected: store.selectedID, allowed: available)
    }
    @ViewBuilder private var updateBanner: some View {
        if updates.shouldPresent, let update = updates.available {
            HStack {
                Text("新しいバージョン \(update.displayVersion)").font(.callout)
                Spacer()
                Button("SideStore") { updates.openSideStore() }
                Button("閉じる", systemImage: "xmark") { updates.dismissedVersion = update.displayVersion }.labelStyle(.iconOnly)
            }.padding(10).background(.thinMaterial)
        }
    }
    @ViewBuilder private func sheetContent(_ route: BrowserSheet) -> some View {
        switch route {
        case .connection(let request): ConnectionPrompt(request: request)
        case .tabs: EmptyView() // Presented by the in-window canvas, never as a sheet.
        case .bookmarks: LibraryView(store: store, showHistory: false)
        case .history: LibraryView(store: store, showHistory: true)
        case .settings: SettingsView(store: store)
        case .downloads: DownloadsView(store: store)
        case .audioMixer: NavigationStack { AudioSourcesView(store: store) }
        case .homeScreenShortcut(let shortcut): HomeScreenShortcutView(shortcut: shortcut)
        case .passwords(let request): NavigationStack { PasswordVaultView(page: request) }
        case .share(let payload): ActivityView(items: [payload.url])
        case .message(let payload): MessageComposer(url: payload.url)
        case .safari(let payload): SafariScreen(url: payload.url)
        }
    }

    private func share() {
        guard let url = store.selectedTab?.url, WebURLPolicy.allows(url) else { return }
        sheet = .share(ShareRequest(url: url))
    }
}

@MainActor
private struct HomeScreenShortcutView: View {
    let shortcut: HomeScreenShortcut
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var status: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("追加するサイト") {
                    Text(shortcut.title).textSelection(.enabled)
                    Text(shortcut.site.absoluteString)
                        .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Section {
                    Button("起動リンクをコピーしてショートカットを作成", systemImage: "arrow.up.forward.app") {
                        copyLaunchURL()
                        openURL(URL(string: "shortcuts://create-shortcut")!) { accepted in
                            if !accepted { status = "起動リンクをコピーしました。「ショートカット」アプリを開き、＋を押してください。" }
                        }
                    }.accessibilityIdentifier("homeScreenShortcutCreateButton")
                    Button("起動リンクだけコピー", systemImage: "doc.on.doc", action: copyLaunchURL)
                    if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text("追加したアイコンをタップすると、このサイトをPersonal Browserの新しいタブで開きます。")
                }
                Section("ショートカットでの操作") {
                    Text("1. 「URL」アクションにコピーしたリンクを貼り付ける")
                    Text("2. 「URLを開く」アクションを追加する")
                    Text("3. 名前を付けて、上部のメニューから「ホーム画面に追加」を選ぶ")
                }
            }
            .navigationTitle("ホーム画面に追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
        }
    }

    private func copyLaunchURL() {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: shortcut.launchURL.absoluteString]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(15 * 60)]
        )
        status = "起動リンクをコピーしました。"
    }
}

#if DEBUG
@MainActor
private struct ResilienceFixtureControls: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var promotions = AppPromotionBlocker.shared
    var body: some View {
        VStack(spacing: 3) {
            Text("\(tab.automaticRecoveryCount)").accessibilityIdentifier("automaticPageRecoveryCount")
            Button("表示終了を通知") {
                if let view = tab.existingWebView { tab.webViewWebContentProcessDidTerminate(view) }
            }.accessibilityIdentifier("simulatePageTerminationButton")
            Button("接続失敗") { store.navigate("http://127.0.0.1:18769/unavailable") }
                .accessibilityIdentifier("loadUnavailablePageButton")
            Button("誘導対策を切替") { promotions.setEnabled(!promotions.enabled) }
                .accessibilityIdentifier("toggleAppPromotionFixtureButton")
            Button("再読込（検証）") { tab.retryPage() }.accessibilityIdentifier("reloadResilienceFixtureButton")
        }.font(.caption).buttonStyle(.borderedProminent)
    }
}
#endif

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.view.accessibilityIdentifier = "shareSheet"
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 1, height: 1)
        }
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
