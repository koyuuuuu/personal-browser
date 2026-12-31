import SwiftUI
import WebKit
import UniformTypeIdentifiers
import AVFoundation
import Security
import CryptoKit
import Combine

@MainActor
final class JavaScriptDialog: Identifiable {
    enum Kind { case alert, confirm, prompt }
    let id = UUID()
    let kind: Kind
    let message: String
    let defaultText: String
    private var completion: ((String?) -> Void)?

    init(kind: Kind, message: String, defaultText: String = "", completion: @escaping (String?) -> Void) {
        self.kind = kind
        self.message = message
        self.defaultText = defaultText
        self.completion = completion
    }

    func resolve(_ value: String?) {
        let callback = completion
        completion = nil
        callback?(value)
    }
}

// Only the media adapters run in the page's JavaScript world. Verification
// widgets need their own DOM APIs and must not send player messages to the parent.
@MainActor
enum PageMediaScript {
    // Evaluate in each frame before any page-world prototype changes. Check
    // route components only: a return URL in the query is not a login page.
    static let prefix = #"""
    if (!(location.protocol === 'https:' && (
        location.origin === 'https://challenges.cloudflare.com' ||
        location.origin === 'https://account.nicovideo.jp' ||
        location.origin === 'https://dash.cloudflare.com' ||
        location.pathname.startsWith('/cdn-cgi/challenge-platform/') ||
        /^(?:login|signin|auth|sso)\./i.test(location.hostname) ||
        /\/(?:log[-_]?in|sign[-_]?in|oauth2?|authorize|sso|saml|auth|webauthn)(?:[/.]|$)/i.test(location.pathname) ||
        /^#!?\/(?:log[-_]?in|sign[-_]?in|oauth2?|authorize|sso|saml|auth)(?:[/?]|$)/i.test(location.hash)
    ))) {
    """#

    static func make(_ source: String) -> WKUserScript {
        WKUserScript(source: prefix + "\n" + source + "\n}", injectionTime: .atDocumentStart,
                     forMainFrameOnly: false, in: .page)
    }
}

@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, UIScrollViewDelegate {
    let id: UUID
    let isPrivate: Bool
    private var liveWebView: WKWebView?
    private var suppliedConfiguration: WKWebViewConfiguration?
    var webView: WKWebView {
        if let liveWebView { return liveWebView }
        return createWebView()
    }
    var existingWebView: WKWebView? { liveWebView }
    var isLive: Bool { liveWebView != nil }
    var openerTabID: UUID?
    private(set) var hasUnsavedInput = false
    func markEditedInput() { hasUnsavedInput = true }
    var canSuspend: Bool {
        !isProtectedForMedia && !isPageFullscreen && !snapshotInProgress && !isLoading && !hasUnsavedInput &&
        dialog == nil && pendingConnection == nil && downloads.isEmpty &&
        (lastTopLevelRequest.map { BrowserNavigationPolicy.canReplay(method: $0.httpMethod, hasBody: $0.httpBody != nil || $0.httpBodyStream != nil) } ?? true)
    }
    var isCapturingPreview: Bool { snapshotInProgress }
    var isProtectedForMedia: Bool { hasActiveMedia || isPictureInPicture || hasMixingPlayback }
    @Published private(set) var hasMixingPlayback = false
    @Published private(set) var hasPasswordForms = false
    @Published private(set) var isPageFullscreen = false
    private var quietFullscreen: QuietFullscreenController?
    func setPageFullscreen(_ value: Bool) {
        guard isPageFullscreen != value else { return }
        isPageFullscreen = value; onStateChange?()
    }
    func exitPageFullscreen() { quietFullscreen?.exit() }
    private var previousScrollY: CGFloat?
    var onConnectionRequest: ((ConnectionRequest) -> Void)?
    var trustsCertificate: ((String, String) -> Bool)?
    var rememberCertificate: ((String, String) -> Void)?
    var rememberHTTP: ((URL) -> Void)?
    private var pendingConnection: ConnectionRequest?
    private var navigationGrants: [String: String] = [:]
    private var certificateWarningShown = false
    private var pageZoom = 1.0
    var onVerticalScroll: ((CGFloat) -> Void)?
    var onRevealChrome: (() -> Void)?
    var onPreview: ((Data, URL, String) -> Void)?
    @Published var url: URL?
    @Published var title = "新しいタブ"
    @Published var progress = 0.0
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var hasContent = false
    @Published var errorMessage: String?
    @Published private(set) var pageUnavailable = false
    @Published private(set) var automaticRecoveryCount = 0
    var documentScrollLocked = false
    var mayRecoverAutomatically: (() -> Bool)?
    private var recoveryPolicy = PageRecoveryPolicy()
    private var recoveryTask: Task<Void, Never>?
    private var pendingRecoveryRequest: URLRequest?
    private var lastNavigationWasDownload = false
    @Published var dialog: JavaScriptDialog?
    @Published private(set) var selectedText = ""
    var onSearchText: ((String) -> Void)?
    @Published private(set) var hasActiveMedia = false
    @Published private(set) var isPictureInPicture = false
    @Published var previewData: Data? { didSet { previewGeneration = UUID() } }
    private(set) var previewGeneration = UUID()
    var preferences = FeaturePreferences()
    var swipeNavigation = true
    var onVisit: ((URL, String) -> Void)?
    var onStateChange: (() -> Void)?
    var onPopup: ((WKWebViewConfiguration, Bool) -> WKWebView?)?
    var onClose: (() -> Void)?
    var onExternalURL: ((URL) -> Void)?
    var prefersApplication: ((URL) -> Bool)?
    var onPreferBrowser: ((URL) -> Void)?
    var onPreferApplication: ((URL) -> Void)?
    let identity: BrowserIdentityPreferences
    private var warningCheck: Task<Void, Never>?
    private var warningGeneration = UUID()
    private var committedGET = false
    private var submittedForm = false
    private var lastTopLevelRequest: URLRequest?
    private var expectedInterruptions: [URL: Date] = [:]
    private var retriedInterruptedURLs = Set<URL>()
    var onOpenLink: ((URL, Bool) -> Void)?
    var onShareLink: ((URL) -> Void)?
    var onAnalyzeLink: ((URL) -> Void)?
    var onMessageLink: ((URL) -> Void)?
    var onSaveLink: ((URL) -> Void)?
    var onOpenInBrowser: ((URL) -> Void)?
    var onOpenInSafari: ((URL) -> Void)?
    var onDownload: ((URL) -> Void)?
    private var observations: [NSKeyValueObservation] = []
    private var mediaFrames: [String: Bool] = [:]
    private var pipFrames: [String: Bool] = [:]
    private var suspendedPageScripts: [WKUserScript] = []
    @Published private var compatibilityOrigin: String?
    private var appliedRules: [WKContentRuleList] = []
    private var appliedBlockingID: UUID?
    private var blockingRequest = UUID()
    private var blockingObserver: AnyCancellable?
    private var pendingRequest: URL?
    private var snapshotInProgress = false
    private var downloads: [ObjectIdentifier: (WKDownload, URL?)] = [:]
    var activeDownloadURLs: [URL] { downloads.values.compactMap { $0.1 } }

    init(id: UUID = UUID(), isPrivate: Bool, configuration: WKWebViewConfiguration? = nil) {
        identity = BrowserIdentityPreferences(isPrivate: isPrivate)
        self.id = id; self.isPrivate = isPrivate; self.suppliedConfiguration = configuration
        super.init()
        blockingObserver = ContentBlocking.shared.$configurationID.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let view = self.liveWebView else { return }
                await self.configureBlocking(for: self.url, view: view)
            }
        }
    }

    private func createWebView() -> WKWebView {
        let configuration = suppliedConfiguration ?? WKWebViewConfiguration()
        suppliedConfiguration = nil
        if configuration.websiteDataStore.isPersistent != !isPrivate {
            configuration.websiteDataStore = isPrivate ? .nonPersistent() : .default()
        }
        configuration.allowsInlineMediaPlayback = true
        // Hard-disable the banner-producing native Element Fullscreen path,
        // including calls from unpatched/new realms. The quiet adapter supplies
        // page capabilities and routes to video/app-window presentation.
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.allowsPictureInPictureMediaPlayback = preferences.enablePictureInPicture
        configuration.mediaTypesRequiringUserActionForPlayback = [.audio, .video]
        // A popup may share the parent's controller. Give each tab its own
        // message channel while preserving WebKit's process/opener/data store.
        configuration.userContentController = WKUserContentController()
        let handler = MediaMessageHandler(tab: self)
        configuration.userContentController.add(handler, name: "personalBrowserMedia")
        configuration.userContentController.addUserScript(PageMediaScript.make(Self.mediaScript))
        let view = SelectedTextWebView(frame: .zero, configuration: configuration)
        view.onSelection = { [weak self] in self?.selectedText = $0 }
        view.onSearch = { [weak self] in self?.onSearchText?($0) }
        liveWebView = view
        quietFullscreen = QuietFullscreenController(tab: self, view: view)
        configuration.userContentController.add(PageEditObserver(tab: self), contentWorld: .defaultClient, name: "browserPageEdited")
        configuration.userContentController.addUserScript(WKUserScript(source: PageEditObserver.source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        AudioMixingController.shared.attach(view, pictureInPicture: $isPictureInPicture) { [weak self] value in
            if self?.hasMixingPlayback != value { self?.hasMixingPlayback = value }
        }
        AudioSourcesController.shared.attach(view, tabID: id)
        BackgroundAudioController.shared.attach(view, tabID: id)
        VideoOrientationController.shared.attach(view, tabID: id)
        PasswordFormController.shared.attach(view, tabID: id, isPrivate: isPrivate,
            trusted: { [weak self] in self?.passwordPageTrusted == true },
            found: { [weak self] value in if self?.hasPasswordForms != value { self?.hasPasswordForms = value } },
            filled: { [weak self] in self?.markEditedInput() })
        AppPromotionBlocker.shared.attach(view, excluded: preferences.blockingExceptions) { [weak self] in self?.documentScrollLocked = $0 }
        view.navigationDelegate = self; view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = swipeNavigation
        view.isFindInteractionEnabled = true
        view.scrollView.delegate = self
        view.pageZoom = pageZoom
        observations = [
            view.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.progress = view.estimatedProgress }
            },
            view.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.isLoading = view.isLoading }
            },
            view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.canGoBack = view.canGoBack }
            },
            view.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.canGoForward = view.canGoForward }
            },
            view.observe(\.url, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in
                    guard let self, let url = view.url else { return }
                    (view as? SelectedTextWebView)?.clearSelection()
                    self.url = url; self.onStateChange?()
                    // A single-page app can change routes without didFinish.
                    if !view.isLoading { self.scheduleWarningCheck(view) }
                }
            },
            view.observe(\.title, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in
                    guard let self, let title = view.title, !title.isEmpty else { return }
                    self.title = title; self.onStateChange?()
                }
            }
        ]
        if let target = pendingRequest ?? url {
            pendingRequest = nil
            Task { @MainActor [weak self, weak view] in
                guard let self, let view else { return }
                await self.configureBlocking(for: target, view: view)
                guard self.liveWebView === view else { return }
                self.configureUserAgent(for: target, view: view)
                view.load(URLRequest(url: target))
            }
        }
        return view
    }

    var passwordPageTrusted: Bool {
        UIApplication.shared.applicationState == .active && passwordOriginTrusted
    }
    // The layout remains stable during the system authentication overlay.
    // Credential operations still require passwordPageTrusted (active app).
    var passwordOriginTrusted: Bool {
        guard let view = liveWebView, !view.isLoading, !pageUnavailable,
              mayRecoverAutomatically?() == true,
              let url = view.url else { return false }
        #if DEBUG
        if PasswordVault.fixture, url.absoluteString == "http://127.0.0.1:18765/password-vault-fixture" { return true }
        #endif
        guard url.scheme?.lowercased() == "https", view.hasOnlySecureContent,
              let trust = view.serverTrust, SecTrustEvaluateWithError(trust, nil) else { return false }
        return true
    }

    func applyPreferences(_ value: FeaturePreferences, swipe: Bool) {
        preferences = value; swipeNavigation = swipe
        liveWebView?.allowsBackForwardNavigationGestures = swipe
        if let view = liveWebView { Task { await self.configureBlocking(for: self.url, view: view) } }
    }

    func applyPresentation(_ value: PresentationPreferences) {
        if pageZoom != value.pageZoom { pageZoom = value.pageZoom; liveWebView?.pageZoom = pageZoom }
    }

    // A manual exception belongs to this tab and this exact HTTPS origin.
    // A different port, subdomain, or external identity provider gets its own policy.
    private func usesCompatibilityMode(_ target: URL?) -> Bool {
        guard let target, let compatibilityOrigin else { return false }
        return ConnectionSecurity.origin(target) == compatibilityOrigin
    }

    var loginCompatibilityEnabled: Bool { usesCompatibilityMode(url) }

    var canReloadForLogin: Bool {
        guard let view = liveWebView, let current = view.url, !view.isLoading,
              current.scheme?.lowercased() == "https", WebURLPolicy.allows(current),
              let request = lastTopLevelRequest, request.httpMethod == "GET",
              let requested = request.url, ConnectionSecurity.origin(requested) == ConnectionSecurity.origin(current)
        else { return false }
        return canRetryPage
    }

    func toggleLoginCompatibility(for confirmedURL: URL) {
        guard canReloadForLogin, let view = liveWebView, let current = view.url,
              current == confirmedURL else { return }
        compatibilityOrigin = usesCompatibilityMode(current) ? nil : ConnectionSecurity.origin(current)
        // The visible history item can originate from a POST even after a
        // provisional GET was cancelled. Only start a fresh GET here.
        view.load(URLRequest(url: current, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    private func configureBlocking(for url: URL?, view: WKWebView) async {
        let compatible = usesCompatibilityMode(url)
        var excluded = preferences.blockingExceptions
        if compatible, let host = url?.host?.lowercased() { excluded.append(host) }
        AppPromotionBlocker.shared.update(view, excluded: excluded)
        let request = UUID(); blockingRequest = request
        guard !compatible, preferences.shouldBlock(url) else {
            for list in appliedRules { view.configuration.userContentController.remove(list) }
            appliedRules = []; appliedBlockingID = nil; return
        }
        let blocker = ContentBlocking.shared, identity = blocker.configurationID
        guard appliedBlockingID != identity else { return }
        let lists = await blocker.rules()
        guard blockingRequest == request, liveWebView === view, !usesCompatibilityMode(url),
              preferences.shouldBlock(url), blocker.configurationID == identity else { return }
        guard !lists.isEmpty else { errorMessage = "広告フィルターを準備できませんでした。設定で状態を確認してください。"; return }
        for list in appliedRules { view.configuration.userContentController.remove(list) }
        for list in lists { view.configuration.userContentController.add(list) }
        appliedRules = lists; appliedBlockingID = identity
        if !isPrivate { Task { await blocker.checkForUpdates() } }
    }

    func load(_ url: URL) {
        guard WebURLPolicy.allows(url) else { return }
        cancelPageRecovery(resetBudget: true)
        lastNavigationWasDownload = false
        pageUnavailable = false
        pendingConnection?.resolve(allow: false); pendingConnection = nil; navigationGrants = [:]; certificateWarningShown = false
        retriedInterruptedURLs.removeAll()
        lastTopLevelRequest = URLRequest(url: url)
        errorMessage = nil; hasContent = true; self.url = url
        if let view = liveWebView {
            Task { @MainActor [weak self, weak view] in
                guard let self, let view else { return }
                await self.configureBlocking(for: url, view: view)
                guard self.liveWebView === view else { return }
                self.configureUserAgent(for: url, view: view)
                view.load(URLRequest(url: url))
            }
        } else { pendingRequest = url }
        onStateChange?()
    }

    func capturePreview() {
        guard !snapshotInProgress, !isPageFullscreen, !pageUnavailable, let view = liveWebView, hasContent, !hasActiveMedia, !isPictureInPicture,
              UIApplication.shared.applicationState == .active, view.window != nil, view.alpha == 1, view.superview?.alpha == 1,
              let capturedURL = url, WebURLPolicy.allows(capturedURL), view.bounds.width > 1, view.bounds.height > 1 else { return }
        snapshotInProgress = true
        let capturedTitle = title
        let config = WKSnapshotConfiguration(); config.snapshotWidth = 360; config.rect = view.bounds
        view.takeSnapshot(with: config) { [weak self, weak view] image, _ in
            guard let self else { return }
            self.snapshotInProgress = false
            guard self.liveWebView === view, self.url == capturedURL else { return }
            if let data = image?.jpegData(compressionQuality: 0.5), data.count <= 500_000 {
                self.previewData = data
                self.onPreview?(data, capturedURL, capturedTitle)
            }
            self.onStateChange?()
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { previousScrollY = 0 }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isDragging else { return }
        let current = scrollView.panGestureRecognizer.translation(in: scrollView).y
        defer { previousScrollY = current }
        guard let previousScrollY else { return }
        onVerticalScroll?(previousScrollY - current)
    }
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        let translation = scrollView.panGestureRecognizer.translation(in: scrollView)
        // Top-edge pulling can produce no didScroll callback on short pages.
        if translation.y > 25 && abs(translation.y) > abs(translation.x) && velocity.y <= 0 { onRevealChrome?() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { capturePreview() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { capturePreview() } }

    func suspend() {
        guard canSuspend else { return }
        releaseWebView(); isLoading = false; canGoBack = false; canGoForward = false
    }

    private func releaseWebView() {
        cancelWarningCheck()
        committedGET = false
        quietFullscreen?.detach(); quietFullscreen = nil
        cancelPageRecovery(resetBudget: false)
        if let view = liveWebView {
            view.configuration.userContentController.removeScriptMessageHandler(forName: "browserPageEdited", contentWorld: .defaultClient)
            PasswordFormController.shared.detach(view)
            AppPromotionBlocker.shared.detach(view)
            AudioSourcesController.shared.detach(view)
            BackgroundAudioController.shared.detach(view)
            VideoOrientationController.shared.detach(view)
            AudioMixingController.shared.detach(view)
        }
        hasMixingPlayback = false
        selectedText = ""
        dialog?.resolve(nil); dialog = nil
        liveWebView?.scrollView.delegate = nil
        liveWebView?.stopLoading(); liveWebView?.navigationDelegate = nil; liveWebView?.uiDelegate = nil
        liveWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "personalBrowserMedia")
        suspendedPageScripts.removeAll()
        observations.removeAll(); appliedRules = []; appliedBlockingID = nil; blockingRequest = UUID(); liveWebView = nil
        mediaFrames.removeAll(); pipFrames.removeAll(); hasActiveMedia = false; isPictureInPicture = false
    }

    func updateMedia(_ payload: [String: Any]) {
        guard let frame = payload["frame"] as? String else { return }
        mediaFrames[frame] = payload["playing"] as? Bool ?? false
        pipFrames[frame] = payload["pip"] as? Bool ?? false
        let active = mediaFrames.values.contains(true), pip = pipFrames.values.contains(true)
        guard active != hasActiveMedia || pip != isPictureInPicture else { return }
        hasActiveMedia = active; isPictureInPicture = pip
        if active {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        onStateChange?()
    }

    private static let mediaScript = """
    (() => {
      const frame = Math.random().toString(36).slice(2), players = new Set();
      let lastStatus = '';
      const report = () => {
        let playing = false, pip = false;
        players.forEach(v => { if (!v.isConnected) players.delete(v); else {
          playing ||= !v.paused && !v.ended;
          pip ||= v.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === v;
        }});
        const status = (playing||pip) + ':' + pip;
        if (status === lastStatus) return;
        lastStatus = status;
        window.webkit.messageHandlers.personalBrowserMedia.postMessage({frame,playing:playing||pip,pip});
      };
      const scan = () => { document.querySelectorAll('video,audio').forEach(v => {
        if (players.has(v)) return; players.add(v);
        ['play','playing','pause','ended','enterpictureinpicture','leavepictureinpicture','webkitpresentationmodechanged'].forEach(e => v.addEventListener(e,report));
      }); report(); };
      document.addEventListener('DOMContentLoaded', () => { scan(); new MutationObserver(scan).observe(document.documentElement,{childList:true,subtree:true}); });
      window.addEventListener('pagehide', () => window.webkit.messageHandlers.personalBrowserMedia.postMessage({frame,playing:false,pip:false}));
    })();
    """

    func loadTestFixture() {
        if ProcessInfo.processInfo.arguments.contains("--ui-adblock-fixture") {
            load(URL(string: "http://127.0.0.1:18765/blocking-fixture")!); return
        }
        hasContent = true
        let view = webView
        url = URL(string: "https://fixture.invalid")
        view.stopLoading()
        view.loadHTMLString("""
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>テストページ</title><h1>オフラインのテストページ</h1>
        <p>ネット接続を使わずにWebKit表示を確認します。</p>
        <button onclick="document.getElementById('result').textContent='操作成功'">ページ内ボタン</button>
        <p id="result"></p><div style="height:1800px">スクロール検証用のページ</div><p>ページの下部</p>
        """, baseURL: URL(string: "https://fixture.invalid"))
    }

    func dispose() {
        for (_, item) in downloads {
            item.0.cancel { _ in }
            if let target = item.1 { try? FileManager.default.removeItem(at: target) }
        }
        pendingConnection?.resolve(allow: false); pendingConnection = nil
        downloads.removeAll(); releaseWebView()
        prefersApplication = nil; onPreferBrowser = nil; onPreferApplication = nil
        onConnectionRequest = nil; trustsCertificate = nil; rememberCertificate = nil; rememberHTTP = nil
        onPreview = nil; onVerticalScroll = nil; onRevealChrome = nil; onVisit = nil; onStateChange = nil; onPopup = nil; onClose = nil; onExternalURL = nil
        onAnalyzeLink = nil; onMessageLink = nil; onSaveLink = nil; onOpenLink = nil; onShareLink = nil; onOpenInSafari = nil; onOpenInBrowser = nil; onDownload = nil
        onSearchText = nil
        mayRecoverAutomatically = nil
    }

    // Set the WebView's UA, not just a URLRequest header: the player uses
    // JavaScript and subsequent session requests. Never switch for subframes.
    private func configureUserAgent(for target: URL?, view: WKWebView) {
        guard view === liveWebView else { return }
        let agent = identity.userAgent(for: target)
        if view.customUserAgent != agent { view.customUserAgent = agent }
    }

    func reloadWithIdentity(_ target: URL) {
        guard canReloadForLogin, let view = liveWebView, view.url == target else { return }
        cancelWarningCheck()
        configureUserAgent(for: target, view: view)
        // Never replay the history item, which might have come from a POST.
        view.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    private func cancelWarningCheck() {
        warningCheck?.cancel()
        warningCheck = nil
        warningGeneration = UUID()
    }

    private func canDetectWarning(_ view: WKWebView, target: URL, origin: String) -> Bool {
        guard view === liveWebView, committedGET, view.url == target, !view.isLoading,
              view.customUserAgent == nil, !usesCompatibilityMode(target), !pageUnavailable,
              !hasUnsavedInput, !hasPasswordForms, !isProtectedForMedia, !isPageFullscreen,
              dialog == nil, pendingConnection == nil, !certificateWarningShown, !lastNavigationWasDownload,
              identity.detectionEnabled, identity.mode(origin) == .automatic,
              identity.userAgent(for: target) == nil, let request = lastTopLevelRequest else { return false }
        return BrowserNavigationPolicy.canRetryIdentity(target, request: request)
    }

    private func scheduleWarningCheck(_ view: WKWebView) {
        guard view === liveWebView else { return }
        cancelWarningCheck()
        guard let target = view.url, let origin = ConnectionSecurity.origin(target),
              canDetectWarning(view, target: target, origin: origin) else { return }
        let generation = warningGeneration
        // Bound checks for asynchronous warnings. No permanent DOM observer.
        warningCheck = Task { @MainActor [weak self, weak view] in
            for delay in [400, 1500, 4000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, let view, self.warningGeneration == generation,
                      self.canDetectWarning(view, target: target, origin: origin) else { return }
                guard self.mayRecoverAutomatically?() == true, UIApplication.shared.applicationState == .active else { continue }
                checkBrowserWarning(view, script: BrowserIdentityPreferences.warningScript) { [weak self, weak view] found in
                    guard found, let self, let view, self.warningGeneration == generation,
                          self.mayRecoverAutomatically?() == true, UIApplication.shared.applicationState == .active,
                          self.canDetectWarning(view, target: target, origin: origin), self.canReloadForLogin,
                          self.identity.rememberDetection(origin) else { return }
                    self.reloadWithIdentity(target)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === liveWebView else { return }
        configureUserAgent(for: webView.url, view: webView)
        committedGET = !submittedForm && (lastTopLevelRequest.map {
            $0.httpMethod == "GET" && $0.httpBody == nil && $0.httpBodyStream == nil
        } ?? false)
        // Some identity providers open a window only after an asynchronous
        // response. Permit this only for an explicitly opted-in document.
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically =
            preferences.allowPopups && usesCompatibilityMode(webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Re-arm future documents, including history restores without a new
        // response. Adding user scripts does not execute them in this document.
        if webView === liveWebView, !suspendedPageScripts.isEmpty, !usesCompatibilityMode(webView.url) {
            configurePageMediaScripts(webView.configuration.userContentController, suspended: false)
        }
        pageUnavailable = false
        if let url = webView.url {
            self.url = url
            onVisit?(url, webView.title ?? url.host ?? "ページ")
        }
        scheduleWarningCheck(webView)
        capturePreview()
        onStateChange?()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        cancelWarningCheck()
        committedGET = false
        quietFullscreen?.reset()
        hasUnsavedInput = false
        PasswordFormController.shared.reset(webView)
        VideoOrientationController.shared.reset(webView)
        BackgroundAudioController.shared.reset(webView)
        cancelPageRecovery(resetBudget: false)
        pageUnavailable = false; documentScrollLocked = false
        errorMessage = nil; navigationGrants = [:]; certificateWarningShown = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !webView.isLoading { configureUserAgent(for: webView.url, view: webView) }
        show(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        show(error)
    }

    private func show(_ error: Error) {
        let failure = error as NSError, code = (error as NSError).code
        if failure.domain == NSURLErrorDomain && code == NSURLErrorCancelled { return }
        if BrowserNavigationPolicy.isInterrupted(domain: failure.domain, code: code) {
            let failedURL = (failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
                ?? (failure.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
            expectedInterruptions = expectedInterruptions.filter { $0.value > Date() }
            if let failedURL, expectedInterruptions.removeValue(forKey: failedURL) != nil { return }
            if let request = lastTopLevelRequest, let target = request.url,
               failedURL == nil || failedURL == target,
               BrowserNavigationPolicy.canReplay(method: request.httpMethod, hasBody: request.httpBody != nil || request.httpBodyStream != nil),
               WebURLPolicy.allows(target), retriedInterruptedURLs.insert(target).inserted, let view = liveWebView {
                // Retry once through public load(_:), without the link-activation
                // app handoff. Never replay POSTs or hide persistent failures.
                view.load(request); return
            }
        }
        errorMessage = error.localizedDescription
        pageUnavailable = true; isLoading = false; onRevealChrome?()
        if !lastNavigationWasDownload, PageRecoveryPolicy.isTransient(domain: failure.domain, code: code) {
            pendingRecoveryRequest = lastTopLevelRequest
            recoverPageIfNeeded()
        }
        if [NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid].contains(code),
           let original = url, let alternative = ConnectionSecurity.httpAlternative(original), pendingConnection == nil, !certificateWarningShown {
            let request = ConnectionRequest(kind: .http, url: original) { [weak self] allow, remember in
                guard let self else { return }
                self.pendingConnection = nil
                if allow { if remember { self.rememberHTTP?(original) }; self.load(alternative) }
            }
            pendingConnection = request; onConnectionRequest?(request)
        }
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { completionHandler(.performDefaultHandling, nil); return }
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) { completionHandler(.performDefaultHandling, nil); return }
        var parts = URLComponents(); parts.scheme = "https"; parts.host = challenge.protectionSpace.host
        parts.port = challenge.protectionSpace.port > 0 ? challenge.protectionSpace.port : 443
        guard let url = parts.url, let origin = ConnectionSecurity.origin(url), let certificate = SecTrustGetCertificateAtIndex(trust, 0) else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        if navigationGrants[origin] == fingerprint || trustsCertificate?(origin, fingerprint) == true {
            completionHandler(.useCredential, URLCredential(trust: trust)); return
        }
        pendingConnection?.resolve(allow: false)
        certificateWarningShown = true
        let request = ConnectionRequest(kind: .certificate, url: url, fingerprint: fingerprint) { [weak self] allow, remember in
            guard let self else { completionHandler(.cancelAuthenticationChallenge, nil); return }
            self.pendingConnection = nil
            if allow {
                self.navigationGrants[origin] = fingerprint
                if remember { self.rememberCertificate?(origin, fingerprint) }
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else { completionHandler(.cancelAuthenticationChallenge, nil) }
        }
        pendingConnection = request
        if let onConnectionRequest { onConnectionRequest(request) }
        else { request.resolve(allow: false) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        PasswordFormController.shared.reset(webView)
        VideoOrientationController.shared.reset(webView)
        BackgroundAudioController.shared.reset(webView)
        mediaFrames.removeAll(); pipFrames.removeAll(); hasActiveMedia = false; isPictureInPicture = false
        hasMixingPlayback = false; isLoading = false; pageUnavailable = true
        errorMessage = "ページの表示処理が終了しました。"
        onRevealChrome?()
        if !lastNavigationWasDownload, var request = lastTopLevelRequest {
            if let visible = webView.url {
                guard WebURLPolicy.allows(visible) else { return }
                request.url = visible
            }
            pendingRecoveryRequest = request
            recoverPageIfNeeded()
        }
    }

    private func cancelPageRecovery(resetBudget: Bool) {
        recoveryTask?.cancel(); recoveryTask = nil; pendingRecoveryRequest = nil
        if resetBudget { recoveryPolicy.userNavigation() }
    }

    func recoverPageIfNeeded() {
        guard hasContent, pageUnavailable, recoveryTask == nil, mayRecoverAutomatically?() == true,
              UIApplication.shared.applicationState == .active,
              let view = liveWebView, let request = pendingRecoveryRequest, let target = request.url,
              WebURLPolicy.allows(target) else { return }
        recoveryTask = Task { @MainActor [weak self, weak view] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, let view, !Task.isCancelled else { return }
            self.recoveryTask = nil
            guard self.liveWebView === view, self.pageUnavailable,
                  self.mayRecoverAutomatically?() == true, UIApplication.shared.applicationState == .active else { return }
            self.pendingRecoveryRequest = nil
            guard self.recoveryPolicy.claim(method: request.httpMethod, hasBody: request.httpBody != nil || request.httpBodyStream != nil) else { return }
            self.automaticRecoveryCount += 1
            self.onRevealChrome?()
            var retry = request; retry.cachePolicy = .reloadIgnoringLocalCacheData
            view.load(retry)
        }
    }

    var canRetryPage: Bool {
        guard !lastNavigationWasDownload else { return false }
        guard let request = lastTopLevelRequest else { return url.map(WebURLPolicy.allows) ?? false }
        return BrowserNavigationPolicy.canReplay(method: request.httpMethod, hasBody: request.httpBody != nil || request.httpBodyStream != nil)
    }
    func retryPage() {
        guard canRetryPage, let target = lastTopLevelRequest?.url ?? url else { return }
        load(target)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        let topLevel = navigationAction.targetFrame?.isMainFrame != false
        let safeReplay = BrowserNavigationPolicy.canReplay(method: navigationAction.request.httpMethod,
            hasBody: navigationAction.request.httpBody != nil || navigationAction.request.httpBodyStream != nil)
        if WebURLPolicy.allows(url), navigationAction.targetFrame?.isMainFrame == true {
            lastNavigationWasDownload = false
            if [.linkActivated, .formSubmitted, .formResubmitted, .backForward, .reload].contains(navigationAction.navigationType) {
                cancelPageRecovery(resetBudget: true)
            }
            submittedForm = [.formSubmitted, .formResubmitted].contains(navigationAction.navigationType)
            lastTopLevelRequest = navigationAction.request
        }
        // Let WebKit perform ordinary navigation and create its own auxiliary
        // browsing contexts. Cancelling/reloading loses opener/sessionStorage,
        // referrer/initiator context and named-window checkout state.
        if WebURLPolicy.allows(url), topLevel, safeReplay,
           navigationAction.navigationType == .linkActivated, !navigationAction.shouldPerformDownload,
           prefersApplication?(url) == true {
            expectedInterruptions[url] = Date().addingTimeInterval(5)
            decisionHandler(.cancel)
            openRelatedApplication(url, remember: false) { [weak self] in
                self?.loadInBrowser(navigationAction.request, newWindow: navigationAction.targetFrame == nil)
            }
            return
        }
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            if navigationAction.shouldPerformDownload { pendingRecoveryRequest = nil; lastNavigationWasDownload = true; decisionHandler(.download) }
            else if navigationAction.targetFrame?.isMainFrame == true {
                Task { @MainActor in
                    await self.configureBlocking(for: url, view: webView)
                    self.configureUserAgent(for: url, view: webView)
                    decisionHandler(.allow)
                }
            } else { decisionHandler(.allow) }
        } else {
            expectedInterruptions[url] = Date().addingTimeInterval(5)
            decisionHandler(.cancel)
            if ["mailto", "tel", "sms", "itms-apps"].contains(scheme), topLevel,
               navigationAction.navigationType == .linkActivated { onExternalURL?(url) }
        }
    }

    private func loadInBrowser(_ request: URLRequest, newWindow: Bool) {
        guard let url = request.url, WebURLPolicy.allows(url) else { return }
        if newWindow {
            guard preferences.allowPopups, let view = liveWebView,
                  let configuration = view.configuration.copy() as? WKWebViewConfiguration,
                  let popup = onPopup?(configuration, isPrivate) else { return }
            popup.load(request); return
        }
        guard let view = liveWebView else { load(url); return }
        Task { @MainActor [weak self, weak view] in
            guard let self, let view else { return }
            await self.configureBlocking(for: url, view: view)
            guard self.liveWebView === view else { return }
            self.hasContent = true; self.url = url; view.load(request)
        }
    }
    private func openRelatedApplication(_ url: URL, remember: Bool = true, fallback: (() -> Void)? = nil) {
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] opened in
            Task { @MainActor in
                guard let self else { return }
                if opened { if remember { self.onPreferApplication?(url) } }
                else if let fallback { fallback() }
                else { self.errorMessage = "このリンクに対応するアプリを開けませんでした。ブラウザで開くこともできます。" }
            }
        }
    }

    private func configurePageMediaScripts(_ controller: WKUserContentController, suspended: Bool) {
        if suspended {
            guard suspendedPageScripts.isEmpty else { return }
            let scripts = controller.userScripts
            suspendedPageScripts = scripts.filter { $0.source.hasPrefix(PageMediaScript.prefix) }
            guard !suspendedPageScripts.isEmpty else { return }
            controller.removeAllUserScripts()
            for script in scripts where !script.source.hasPrefix(PageMediaScript.prefix) {
                controller.addUserScript(script)
            }
        } else if !suspendedPageScripts.isEmpty {
            // Keep any isolated-world preference changes made during verification.
            suspendedPageScripts.forEach(controller.addUserScript)
            suspendedPageScripts.removeAll()
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.canShowMIMEType {
            if navigationResponse.isForMainFrame, webView === liveWebView {
                // A server redirect may land on a different site. Set the final
                // document policy before its scripts start, without replaying it.
                configureUserAgent(for: navigationResponse.response.url, view: webView)
                let http = navigationResponse.response as? HTTPURLResponse
                let challenge = http?.url?.scheme?.lowercased() == "https" &&
                    http?.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
                let compatible = usesCompatibilityMode(navigationResponse.response.url)
                configurePageMediaScripts(webView.configuration.userContentController, suspended: challenge || compatible)
                if compatibilityOrigin != nil {
                    // A server redirect can change origin after the initial policy decision.
                    Task { @MainActor in
                        await self.configureBlocking(for: navigationResponse.response.url, view: webView)
                        decisionHandler(.allow)
                    }
                    return
                }
            }
            decisionHandler(.allow)
        } else {
            if navigationResponse.isForMainFrame { configureUserAgent(for: webView.url, view: webView) }
            pendingRecoveryRequest = nil
            lastNavigationWasDownload = true
            decisionHandler(.download)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        guard preferences.allowPopups else {
            errorMessage = "新しいウィンドウをブロックしました。設定で「新しいウィンドウを開くリンクを許可」をオンにできます。"
            return nil
        }
        if webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically {
            guard navigationAction.sourceFrame.isMainFrame, mayRecoverAutomatically?() == true,
                  usesCompatibilityMode(webView.url) else { return nil }
            // The popup starts with WebKit's normal gesture requirement.
            if let separate = configuration.preferences.copy() as? WKPreferences {
                separate.javaScriptCanOpenWindowsAutomatically = false
                configuration.preferences = separate
            }
        }
        // Use WebKit's supplied configuration so window.opener/authentication state is retained.
        return onPopup?(configuration, isPrivate)
    }

    func webViewDidClose(_ webView: WKWebView) { onClose?() }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        guard let link = elementInfo.linkURL, WebURLPolicy.allows(link) else { completionHandler(nil); return }
        let menu = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            guard let self else { return nil }
            let applications = ExternalApplication.allCases.filter { self.preferences.externalApplications.contains($0.rawValue) }.map { app in
                UIAction(title: app.label, image: UIImage(systemName: "arrow.up.forward.app")) { [weak self] _ in
                    guard let destination = app.destination(for: link) else { return }
                    UIApplication.shared.open(destination) { opened in
                        if !opened { Task { @MainActor in self?.errorMessage = "このアプリを開けませんでした。共有から別のアプリを選べます。" } }
                    }
                }
            }
            let related = UIAction(title: "対応するアプリ", image: UIImage(systemName: "app")) { [weak self] _ in
                self?.openRelatedApplication(link)
            }
            var appActions: [UIMenuElement] = []
            if WatchHTML.youtubeURL(link) != nil {
                appActions.append(UIAction(title: "YouTube", image: UIImage(systemName: "play.rectangle")) { [weak self] _ in
                    self?.openRelatedApplication(link)
                })
            }
            appActions += [related]
            appActions += applications
            appActions += [
                UIAction(title: "Safariの画面で開く", image: UIImage(systemName: "safari")) { [weak self] _ in self?.onOpenInSafari?(link) },
                UIAction(title: "既定のブラウザで開く", image: UIImage(systemName: "globe")) { [weak self] _ in self?.onOpenInBrowser?(link) },
                UIAction(title: "ファイルにリンクを保存", image: UIImage(systemName: "folder")) { [weak self] _ in self?.onSaveLink?(link) },
                UIAction(title: "メール", image: UIImage(systemName: "envelope")) { _ in
                    var parts = URLComponents(); parts.scheme = "mailto"; parts.queryItems = [URLQueryItem(name: "body", value: link.absoluteString)]
                    if let url = parts.url { UIApplication.shared.open(url) }
                },
                UIAction(title: "メッセージ", image: UIImage(systemName: "message")) { [weak self] _ in self?.onMessageLink?(link) }
            ]
            for name in ["メモ", "ChatGPT", "Claude", "その他のアプリ"] {
                appActions.append(UIAction(title: name + "（共有から選択）", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.onShareLink?(link) })
            }
            // Linked images include WebKit's system image-save action here.
            // Preserve those actions alongside the browser's link commands.
            return UIMenu(children: suggested + [
                UIAction(title: "このタブで開く", image: UIImage(systemName: "arrow.up.right")) { [weak self] _ in self?.onPreferBrowser?(link); self?.load(link) },
                UIAction(title: "新しいタブで開く", image: UIImage(systemName: "plus.square")) { [weak self] _ in self?.onPreferBrowser?(link); self?.onOpenLink?(link, self?.isPrivate ?? false) },
                UIAction(title: "リンクをコピー", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.url = link },
                UIAction(title: "共有", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.onShareLink?(link) },
                UIAction(title: "Watch HTMLで解析", image: UIImage(systemName: "play.rectangle.on.rectangle")) { [weak self] _ in self?.onAnalyzeLink?(link) },
                UIMenu(title: "アプリで開く", image: UIImage(systemName: "arrow.up.forward.app"), children: appActions)
            ])
        }
        completionHandler(menu)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { begin(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { begin(download) }
    private func begin(_ download: WKDownload) {
        guard !isPrivate else {
            errorMessage = "プライベートタブのファイルは端末に残さない設定です。通常タブでダウンロードしてください。"
            download.cancel { _ in }; return
        }
        downloads[ObjectIdentifier(download)] = (download, nil); download.delegate = self
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var name = suggestedFilename.isEmpty ? "download" : (suggestedFilename as NSString).lastPathComponent
            if (name as NSString).pathExtension.isEmpty, let mime = response.mimeType,
               let type = UTType(mimeType: mime), type.conforms(to: .image) || type.conforms(to: .movie),
               let suffix = type.preferredFilenameExtension {
                name += "." + suffix
            }
            let target = folder.appendingPathComponent(String(UUID().uuidString.prefix(8)) + "-" + name)
            downloads[ObjectIdentifier(download)] = (download, target)
            completionHandler(target)
        } catch { errorMessage = "保存先を作成できませんでした。"; completionHandler(nil) }
    }
    func downloadDidFinish(_ download: WKDownload) {
        if let item = downloads.removeValue(forKey: ObjectIdentifier(download)), let target = item.1 {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: target.path)
            onDownload?(target)
        }
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let item = downloads.removeValue(forKey: ObjectIdentifier(download)), let target = item.1 { try? FileManager.default.removeItem(at: target) }
        errorMessage = "ダウンロードできませんでした。接続と空き容量を確認してください。"
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        if ["fullscreen", "full screen", "全画面", "フルスクリーン"].contains(where: { message.range(of: $0, options: .caseInsensitive) != nil }) {
            completionHandler(); return
        }
        dialog?.resolve(nil)
        dialog = JavaScriptDialog(kind: .alert, message: message) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        dialog?.resolve(nil)
        dialog = JavaScriptDialog(kind: .confirm, message: message) { completionHandler($0 != nil) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        dialog?.resolve(nil)
        dialog = JavaScriptDialog(kind: .prompt, message: prompt, defaultText: defaultText ?? "", completion: completionHandler)
    }
}

@MainActor
private final class MediaMessageHandler: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?
    init(tab: BrowserTab) { self.tab = tab }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let value = message.body as? [String: Any] { tab?.updateMedia(value) }
    }
}

/// The surface stays mounted while chrome, tabs, home, and scene phase change.
/// Media WebViews remain attached to the window so PiP keeps its render surface.
struct WebSurface: UIViewControllerRepresentable {
    @ObservedObject var store: BrowserStore
    func makeUIViewController(context: Context) -> WebSurfaceController { WebSurfaceController() }
    func updateUIViewController(_ controller: WebSurfaceController, context: Context) { controller.surface.synchronize(store) }
}
