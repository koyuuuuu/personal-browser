import SwiftUI
import WebKit

/// Only explicit preferences for ordinary tabs go to disk, keyed by origin.
/// Automatically detected sites and private overrides die with the tab.
@MainActor
final class BrowserIdentityPreferences {
    static let detectionKey = "browser.identity.detect.v1"
    private static let overridesKey = "browser.identity.overrides.v1"
    private let isPrivate: Bool
    private var privateModes: [String: String] = [:]
    private var detected = Set<String>()
    init(isPrivate: Bool) { self.isPrivate = isPrivate }

    static func clearSavedSites() {
        UserDefaults.standard.removeObject(forKey: overridesKey)
    }

    private var modes: [String: String] {
        if isPrivate { return privateModes }
        return UserDefaults.standard.dictionary(forKey: Self.overridesKey) as? [String: String] ?? [:]
    }

    func mode(_ origin: String) -> BrowserIdentity {
        BrowserIdentity(rawValue: modes[origin] ?? "") ?? .automatic
    }

    func set(_ mode: BrowserIdentity, for origin: String) {
        var updated = modes
        updated[origin] = mode == .automatic ? nil : mode.rawValue
        if isPrivate { privateModes = updated }
        else { UserDefaults.standard.set(updated, forKey: Self.overridesKey) }
    }

    var detectionEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.detectionKey) as? Bool ?? true
    }

    func rememberDetection(_ origin: String) -> Bool {
        detected.insert(origin).inserted
    }

    func userAgent(for url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "https", let origin = ConnectionSecurity.origin(url) else { return nil }
        return BrowserNavigationPolicy.playerUserAgent(for: url, os: ProcessInfo.processInfo.operatingSystemVersion,
            isPad: UIDevice.current.userInterfaceIdiom == .pad, identity: mode(origin),
            detected: detectionEnabled && detected.contains(origin))
    }

    // Only inspect a short warning or a visible error panel in the main document.
    // The isolated script returns a boolean. Never send page text or input values.
    static let warningScript = #"""
    (() => {
      const body = document.body;
      if (!body || document.visibilityState !== 'visible' || document.designMode === 'on' ||
          document.querySelector('input[type=password],input[autocomplete=one-time-code],[contenteditable=true]') ||
          document.activeElement?.matches('input,select,textarea,[contenteditable]') ||
          Array.from(document.querySelectorAll('video,audio')).some(m => !m.paused && !m.ended)) return false;
      const message = element => {
        if (element.closest('[hidden],[aria-hidden=true],article,pre,code,blockquote')) return false;
        if (element.querySelector('article,pre,blockquote')) return false;
        // Avoid forcing layout for the text of an entire news feed or timeline.
        const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT);
        let count = 0, length = 0, sample = '', node;
        while ((node = walker.nextNode())) {
          if (++count > 120) return false;
          if (node.parentElement?.closest('script,style,noscript,template')) continue;
          length += node.length;
          if (length > 1400) return false;
          if (/ブラウザ|browser/i.test(node.data) && node.parentElement?.checkVisibility &&
              !node.parentElement.checkVisibility({checkOpacity:true, checkVisibilityCSS:true})) continue;
          sample += node.data;
        }
        if (!/ブラウザ|browser/i.test(sample) || !/Safari|Chrome/i.test(sample) || !element.getClientRects().length) return false;
        if (element.checkVisibility && !element.checkVisibility({checkOpacity:true, checkVisibilityCSS:true})) return false;
        const text = element.innerText?.trim().replace(/\s+/g,' ') || '';
        if (!text || text.length > 550) return false;
        const jp = text.replace(/\s/g,'');
        const unsupported = /^(?:この|お使いの|ご利用(?:中)?の|お使いになっている)ブラウザ[ー]?(?:は|には|では|に)?(?:サポートされていません|サポートしていません|対応していません|非対応です)/.test(jp) ||
          /^(?:(?:your|this) browser (?:is (?:not supported|unsupported)|isn't supported)|(?:unsupported browser|browser not supported))\b/i.test(text);
        return unsupported && /Safari|Chrome/i.test(text) &&
          /(?:開いて|ご利用|お使い|お試し|使用して|切り替え|アクセスして|推奨|\b(?:open|use|try|switch|supported browsers)\b)/i.test(text);
      };
      const panels = document.querySelectorAll('[role=alert],[role=dialog],dialog[open],main,[class*="unsupported" i],[class*="browser-error" i]');
      for (let i = 0; i < Math.min(panels.length, 12); i++) {
        if (panels[i] instanceof HTMLElement && message(panels[i])) return true;
      }
      return !body.querySelector('[role=alert],[role=dialog],dialog[open],main') && message(body);
    })()
    """#
}

@MainActor
struct BrowserIdentitySettings: View {
    @ObservedObject var store: BrowserStore
    let closeSettings: () -> Void
    @AppStorage(BrowserIdentityPreferences.detectionKey) private var detect = true
    var body: some View {
        Form {
            Section {
                Toggle("非対応の案内を自動検出", isOn: $detect)
            } footer: {
                Text("SafariやChromeを指定する案内を検出すると、このタブで同じサイトを一度だけSafari互換で開き直します。自動検出をオフにしても、AuDeeとニコニコチャンネル＋には互換設定を適用します。")
            }
            if let tab = store.selectedTab, let url = tab.url, url.scheme?.lowercased() == "https",
               let origin = ConnectionSecurity.origin(url) {
                BrowserSiteIdentitySettings(tab: tab, url: url, origin: origin, closeSettings: closeSettings)
                    .id(origin)
            } else {
                Text("サイトごとの変更は、対象のHTTPSページを開いてから設定してください。")
            }
        }
        .navigationTitle("ブラウザの識別情報")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct BrowserSiteIdentitySettings: View {
    @ObservedObject var tab: BrowserTab
    let url: URL
    let origin: String
    let closeSettings: () -> Void
    @State private var selection: BrowserIdentity = .automatic
    @State private var confirmReload = false

    var body: some View {
        Section {
            Picker("このサイトの識別情報", selection: $selection) {
                Text("自動").tag(BrowserIdentity.automatic)
                Text("Safari互換").tag(BrowserIdentity.safari)
                Text("WebKit標準").tag(BrowserIdentity.webKit)
            }.pickerStyle(.inline)
            Button("設定を適用して再読み込み") { confirmReload = true }
                .disabled(!tab.canReloadForLogin || tab.url != url)
        } header: {
            Text(origin).textCase(nil)
        } footer: {
            Text(tab.isPrivate ? "変更はこのプライベートタブ内だけで有効です。" : "選択はこのサイトだけに保存し、次の読み込みから使います。WebKit標準を選ぶと自動切り替えも停止します。")
        }
        .onAppear { selection = tab.identity.mode(origin) }
        .onChange(of: selection) { _, value in
            if value != tab.identity.mode(origin) { tab.identity.set(value, for: origin) }
        }
        .confirmationDialog("再読み込みで入力内容や再生位置が失われる場合があります。", isPresented: $confirmReload, titleVisibility: .visible) {
            Button("再読み込み") { tab.reloadWithIdentity(url); closeSettings() }
            Button("キャンセル", role: .cancel) {}
        }
    }
}
