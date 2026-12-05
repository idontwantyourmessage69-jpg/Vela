import Foundation
import WebKit

/// Ad and tracker blocking for Browse (any website), in four layers:
///
/// 1. **Network rules** (WKContentRuleList): requests to ad and tracking servers never leave the phone.
///    Built from EasyList and Peter Lowe's list (downloaded, refreshed weekly) plus a small built-in list.
/// 2. **Hiding rules**: EasyList's ad-slot selectors, general and per-site, plus optional cookie banners.
/// 3. **Sticky ad bars**: a page script removes fixed ad bars stuck to the bottom of the screen.
/// 4. **Tap to hide**: anything else can be tapped away, and stays hidden on that site.
enum WebBlocker {
    static let ruleListID = "VelaWebRules"

    // MARK: - Filter lists

    struct FilterSet: Codable {
        var domains: [String]
        var thirdPartyDomains: [String]
        var generic: [String]
        var site: [String: [String]]
        var updated: Date
    }

    /// What the compiled blocker covers (shown in Browse Settings).
    struct Summary {
        var serversBlocked = 0
        var hidingRules = 0
        var listsUpdated: Date?
        var note: String?
    }

    enum Level: String { case full, domainsOnly, builtIn }

    private static let easyListURL = URL(string: "https://easylist.to/easylist/easylist.txt")!
    private static let hostsURL = URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=nohtml&showintro=0&mimetype=plaintext")!

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Browse", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var filtersFile: URL { folder.appendingPathComponent("filters.json") }

    static func savedFilters() -> FilterSet? {
        guard let data = try? Data(contentsOf: filtersFile) else { return nil }
        return try? JSONDecoder().decode(FilterSet.self, from: data)
    }

    /// Downloads fresh lists when the saved ones are missing or a week old. nil = nothing new.
    static func refreshFilters(force: Bool = false) async -> FilterSet? {
        if !force, let saved = savedFilters(), Date().timeIntervalSince(saved.updated) < 7 * 86400 { return nil }
        do {
            async let easy = URLSession.shared.data(from: easyListURL)
            async let hosts = URLSession.shared.data(from: hostsURL)
            let (easyData, _) = try await easy
            let (hostsData, _) = try await hosts
            let easyText = String(decoding: easyData, as: UTF8.self)
            let hostsText = String(decoding: hostsData, as: UTF8.self)
            guard easyText.contains("##") else { return nil }
            let set = await Task.detached(priority: .utility) { parse(easyList: easyText, hosts: hostsText) }.value
            if let data = try? JSONEncoder().encode(set) { try? data.write(to: filtersFile, options: .atomic) }
            return set
        } catch {
            Diagnostics.log("Couldn't download ad lists: \(error.localizedDescription)", area: "Browse")
            return nil
        }
    }

    private static let unsupported = [":-abp", ":has-text", ":contains", ":xpath", ":upward", ":remove", ":style",
                                      ":matches-", ":min-text", ":watch-attr", ":nth-ancestor", ":others", "+js(",
                                      ":if(", ":if-not", "{", "}"]

    private static func usable(selector: String) -> Bool {
        guard !selector.isEmpty, selector.count < 300 else { return false }
        return !unsupported.contains { selector.contains($0) }
    }

    private static func plainDomain(_ text: Substring) -> Bool {
        !text.isEmpty && text.contains(".") && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }

    static func parse(easyList: String, hosts: String) -> FilterSet {
        var domains = Set<String>()
        var thirdParty = Set<String>()
        var generic = Set<String>()
        var site: [String: Set<String>] = [:]

        for raw in easyList.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") || line.hasPrefix("@@") { continue }
            if line.contains("#@#") || line.contains("#?#") || line.contains("#$#") || line.contains("#%#") { continue }

            if let range = line.range(of: "##") {
                let selector = String(line[range.upperBound...])
                guard usable(selector: selector) else { continue }
                let scope = line[..<range.lowerBound]
                if scope.isEmpty {
                    generic.insert(selector)
                } else {
                    for domain in scope.split(separator: ",") where !domain.hasPrefix("~") && plainDomain(domain) {
                        site[domain.lowercased(), default: []].insert(selector)
                    }
                }
                continue
            }

            // ||ads.example.com^ or ||ads.example.com^$third-party
            guard line.hasPrefix("||") else { continue }
            let body = line.dropFirst(2)
            guard let caret = body.firstIndex(of: "^") else { continue }
            let domain = body[..<caret]
            let rest = body[body.index(after: caret)...]
            guard plainDomain(domain) else { continue }
            if rest.isEmpty {
                domains.insert(domain.lowercased())
            } else if rest.hasPrefix("$") {
                let options = rest.dropFirst().split(separator: ",")
                if options.contains(where: { $0.hasPrefix("domain=") || $0.hasPrefix("~") || $0 == "popup" || $0.hasPrefix("csp") || $0.hasPrefix("redirect") }) { continue }
                if options.contains("third-party") { thirdParty.insert(domain.lowercased()) } else { domains.insert(domain.lowercased()) }
            }
        }

        for raw in hosts.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if plainDomain(Substring(line)) { domains.insert(line.lowercased()) }
        }
        thirdParty.subtract(domains)
        return FilterSet(domains: domains.sorted(), thirdPartyDomains: thirdParty.sorted(), generic: generic.sorted(),
                         site: site.mapValues { $0.sorted() }, updated: Date())
    }

    // MARK: - Built-in list (always on, also the fallback)

    static let builtInDomains = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "googletagservices.com",
        "googletagmanager.com", "google-analytics.com", "adservice.google.com", "imasdk.googleapis.com", "2mdn.net",
        "adnxs.com", "adsrvr.org", "amazon-adsystem.com", "criteo.com", "criteo.net", "pubmatic.com",
        "rubiconproject.com", "openx.net", "casalemedia.com", "indexww.com", "smartadserver.com", "yieldmo.com",
        "sharethrough.com", "teads.tv", "33across.com", "triplelift.com", "lijit.com", "sovrn.com", "media.net",
        "adform.net", "bidswitch.net", "spotxchange.com", "gumgum.com", "revcontent.com", "mgid.com", "adroll.com",
        "moatads.com", "adsafeprotected.com", "doubleverify.com", "serving-sys.com", "flashtalking.com",
        "outbrain.com", "taboola.com", "zemanta.com", "nativo.com", "ad.gt", "pubnation.com", "ezoic.net", "ezojs.com",
        "mediavine.com", "adthrive.com", "raptive.com", "freestar.com", "carbonads.com", "buysellads.com",
        "popads.net", "propellerads.com", "exoclick.com", "adsterra.com", "scorecardresearch.com", "quantserve.com",
        "chartbeat.com", "hotjar.com", "clarity.ms", "mixpanel.com", "amplitude.com", "connect.facebook.net",
        "bat.bing.com", "permutive.com", "id5-sync.com", "liadm.com", "rlcdn.com", "demdex.net", "omtrdc.net",
    ]

    static let builtInSelectors = [
        "ins.adsbygoogle", ".adsbygoogle", "[id^=\"google_ads_iframe\"]", "[id^=\"div-gpt-ad\"]", "[id^=\"aswift_\"]",
        "[id^=\"taboola-\"]", ".trc_related_container", ".OUTBRAIN", "amp-ad", "[data-ad-slot]", "[data-ad-unit]",
        "[data-google-query-id]", "[aria-label=\"Advertisement\"]", ".adthrive-ad", ".adthrive-footer",
        "[id^=\"ezoic-pub-ad\"]", ".mv-ad-box", "#ad_position_box", ".GoogleActiveViewElement", "[data-freestar-ad]",
        ".adhesion", ".adhesion-ad", ".sticky-ad", ".sticky-footer-ad", ".anchor-ad", "#sticky-ad", "#adhesion",
    ]

    static let cookieSelectors = [
        "#onetrust-banner-sdk", "#onetrust-consent-sdk", ".onetrust-pc-dark-filter", "#CybotCookiebotDialog",
        "#CybotCookiebotDialogBodyUnderlay", ".qc-cmp2-container", "#qc-cmp2-container", ".fc-consent-root",
        "#usercentrics-root", ".cc-window", ".cc-banner", "#cookie-law-info-bar", ".cookie-notice-container",
        "#cookie-notice", "#truste-consent-track", ".truste_overlay", "#didomi-host", "[id^=\"sp_message_container\"]",
        ".osano-cm-window", "#iubenda-cs-banner",
    ]

    // MARK: - Building and compiling

    private static func domainFilter(_ domain: String) -> String {
        let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
        return "^[^:]+://+([^:/]+\\.)?" + escaped + "[:/]"
    }

    private static func hide(_ selectors: [String], ifDomain: [String]? = nil) -> [String: Any] {
        var trigger: [String: Any] = ["url-filter": ".*"]
        if let ifDomain { trigger["if-domain"] = ifDomain }
        return ["trigger": trigger, "action": ["type": "css-display-none", "selector": selectors.joined(separator: ", ")]]
    }

    static func rules(filters: FilterSet?, level: Level, allowed: [String], hideCookies: Bool) -> ([[String: Any]], Summary) {
        var rules: [[String: Any]] = []
        var summary = Summary()
        let block: [String: Any] = ["type": "block"]

        var domains = Set(builtInDomains)
        if level != .builtIn, let filters { domains.formUnion(filters.domains) }
        for domain in domains.sorted() {
            rules.append(["trigger": ["url-filter": domainFilter(domain)], "action": block])
        }
        if level != .builtIn, let filters {
            for domain in filters.thirdPartyDomains where !domains.contains(domain) {
                rules.append(["trigger": ["url-filter": domainFilter(domain), "load-type": ["third-party"]], "action": block])
            }
            summary.serversBlocked = domains.count + filters.thirdPartyDomains.count
            summary.listsUpdated = filters.updated
        } else {
            summary.serversBlocked = domains.count
        }

        var selectors = builtInSelectors
        if level == .full, let filters { selectors += filters.generic }
        var start = 0
        while start < selectors.count {
            let end = min(start + 400, selectors.count)
            rules.append(hide(Array(selectors[start..<end])))
            start = end
        }
        summary.hidingRules = selectors.count
        if level == .full, let filters {
            for (domain, list) in filters.site {
                rules.append(hide(list, ifDomain: ["*" + domain]))
                summary.hidingRules += list.count
            }
        }
        if hideCookies { rules.append(hide(cookieSelectors)) }

        // Allowed sites: everything above is switched off on their pages.
        if !allowed.isEmpty {
            rules.append(["trigger": ["url-filter": ".*", "if-domain": allowed.map { "*" + $0 }],
                          "action": ["type": "ignore-previous-rules"]])
        }
        return (rules, summary)
    }

    /// Gets the rule list for these settings: reuses the compiled one if nothing changed,
    /// otherwise compiles (falling back to smaller sets if WebKit rejects a list).
    @MainActor
    static func ruleList(allowed: [String], hideCookies: Bool) async -> (WKContentRuleList?, Summary) {
        guard let store = WKContentRuleListStore.default() else { return (nil, Summary(note: "Blocking isn't available")) }
        let filters = savedFilters()
        let base = "v3|\(filters?.updated.timeIntervalSince1970 ?? 0)|\(allowed.joined(separator: ","))|\(hideCookies)"

        for level in [Level.full, .domainsOnly, .builtIn] {
            if level != .builtIn && filters == nil { continue }
            let key = base + "|" + level.rawValue
            let (json, summary) = await Task.detached(priority: .userInitiated) { () -> (String, Summary) in
                let (list, summary) = rules(filters: filters, level: level, allowed: allowed, hideCookies: hideCookies)
                let data = (try? JSONSerialization.data(withJSONObject: list)) ?? Data("[]".utf8)
                return (String(decoding: data, as: UTF8.self), summary)
            }.value
            if UserDefaults.standard.string(forKey: "browseRulesKey") == key,
               let cached = await lookUp(store) {
                return (cached, summary)
            }
            if let list = await compile(store, json: json) {
                UserDefaults.standard.set(key, forKey: "browseRulesKey")
                var result = summary
                if level == .domainsOnly { result.note = "Hiding rules from the lists couldn't be used; servers are still blocked." }
                if level == .builtIn && filters != nil { result.note = "The downloaded lists couldn't be used; using Vela's own list." }
                return (list, result)
            }
        }
        return (nil, Summary(note: "Blocking rules couldn't be prepared"))
    }

    @MainActor
    private static func lookUp(_ store: WKContentRuleListStore) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: ruleListID) { list, _ in continuation.resume(returning: list) }
        }
    }

    @MainActor
    private static func compile(_ store: WKContentRuleListStore, json: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            store.compileContentRuleList(forIdentifier: ruleListID, encodedContentRuleList: json) { list, error in
                if let error { Diagnostics.log("Blocker rules didn't compile: \(error.localizedDescription)", area: "Browse") }
                continuation.resume(returning: list)
            }
        }
    }

    // MARK: - Page scripts

    /// Some consent tools lock page scrolling while their banner shows; undo that.
    static let unlockScrollScript = """
    (() => {
      const fix = () => {
        if (!document.querySelector('#onetrust-banner-sdk, #CybotCookiebotDialog, .qc-cmp2-container, .fc-consent-root, #usercentrics-root, #didomi-host, [id^="sp_message_container"]')) return;
        for (const el of [document.documentElement, document.body]) {
          if (el && getComputedStyle(el).overflow === 'hidden') el.style.setProperty('overflow', 'auto', 'important');
        }
      };
      setTimeout(fix, 1200);
      setTimeout(fix, 3500);
    })();
    """

    /// Removes ad bars pinned to the bottom of the screen (fixed or sticky, holding an ad frame or
    /// named like an ad). Checks a few times while the page settles, and when it changes.
    static let stickyAdScript = """
    (() => {
      if (window.__velaSticky) return;
      window.__velaSticky = true;
      const adName = /(^|[-_\\s])(ad|ads|advert|advertisement|adhesion|anchor-?ad|sticky-?ad|banner-?ad|adunit|ad-?slot|dfp|gpt|google_ads)([-_\\s]|$)/i;
      const adInside = 'iframe, ins.adsbygoogle, [id^="google_ads"], [id^="div-gpt-ad"], [id^="aswift_"], [data-ad-slot], [data-google-query-id]';
      let removed = 0;
      const looksLikeAd = (el) => {
        const name = (el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '');
        if (adName.test(name)) return true;
        const frame = el.querySelector(adInside);
        if (!frame) return false;
        if (frame.tagName !== 'IFRAME') return true;
        const src = frame.getAttribute('src') || '';
        return src === '' || src.startsWith('about:') || /ads|doubleclick|googlesyndication|adnxs|amazon-adsystem|criteo|taboola|outbrain|pubmatic|rubicon|openx/i.test(src);
      };
      const scan = () => {
        const vh = window.innerHeight;
        let count = 0;
        const walk = (node, depth) => {
          for (const el of node.children) {
            if (++count > 3000) return;
            const s = getComputedStyle(el);
            if ((s.position === 'fixed' || s.position === 'sticky') && s.display !== 'none') {
              const r = el.getBoundingClientRect();
              if (r.height > 0 && r.height < vh * 0.4 && r.top > vh * 0.45 && looksLikeAd(el)) {
                el.style.setProperty('display', 'none', 'important');
                removed++;
                window.webkit?.messageHandlers?.velaBrowse?.postMessage({ type: 'sticky', count: removed });
                continue;
              }
            }
            if (depth < 4) walk(el, depth + 1);
          }
        };
        if (document.body) walk(document.body, 0);
      };
      [800, 2000, 4000, 7000, 11000, 16000].forEach(t => setTimeout(scan, t));
      let pending = null;
      const later = () => { if (!pending) pending = setTimeout(() => { pending = null; scan(); }, 1500); };
      window.addEventListener('scroll', later, { passive: true });
      new MutationObserver(later).observe(document.documentElement, { childList: true, subtree: true });
    })();
    """

    /// Tap-to-hide: a see-through layer catches the tap (even on ad frames), hides what's under it,
    /// and tells the app the element's selector so it stays hidden on that site.
    static let zapperScript = """
    (() => {
      if (window.__velaZap) return;
      let layer = null;
      const simple = (s) => /^[A-Za-z][\\w-]*$/.test(s);
      const selectorFor = (el) => {
        const parts = [];
        let e = el;
        for (let d = 0; e && e.nodeType === 1 && e !== document.body && e !== document.documentElement && d < 5; d++) {
          if (e.id && simple(e.id)) { parts.unshift('#' + e.id); break; }
          let p = e.tagName.toLowerCase();
          const cls = [...e.classList].filter(simple).slice(0, 2);
          if (cls.length) p += '.' + cls.join('.');
          const parent = e.parentElement;
          if (parent) {
            const same = [...parent.children].filter(c => c.tagName === e.tagName);
            if (same.length > 1) p += ':nth-of-type(' + (same.indexOf(e) + 1) + ')';
          }
          parts.unshift(p);
          e = e.parentElement;
        }
        return parts.join(' > ');
      };
      const pick = (x, y) => {
        layer.style.pointerEvents = 'none';
        let el = document.elementFromPoint(x, y);
        layer.style.pointerEvents = 'auto';
        // Climb out of wrappers that only hold this one thing.
        while (el && el.parentElement && el.parentElement !== document.body && el.parentElement.children.length === 1) el = el.parentElement;
        return el;
      };
      window.__velaZap = (on) => {
        if (on && !layer) {
          layer = document.createElement('div');
          layer.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:rgba(80,200,255,0.08);outline:3px dashed rgba(80,200,255,0.8);outline-offset:-3px;';
          layer.addEventListener('click', (ev) => {
            ev.preventDefault(); ev.stopPropagation();
            const el = pick(ev.clientX, ev.clientY);
            if (!el || el === document.body || el === document.documentElement) return;
            const selector = selectorFor(el);
            el.style.setProperty('display', 'none', 'important');
            window.webkit.messageHandlers.velaBrowse.postMessage({ type: 'zap', host: location.hostname, selector });
          }, true);
          document.documentElement.appendChild(layer);
        } else if (!on && layer) {
          layer.remove();
          layer = null;
        }
      };
    })();
    """

    /// CSS for elements hidden with tap-to-hide, for the sites they were hidden on.
    static func hiddenElementsScript(_ hidden: [String: [String]]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: hidden)) ?? Data("{}".utf8)
        let json = String(decoding: data, as: UTF8.self)
        return """
        (() => {
          const map = \(json);
          const host = location.hostname.replace(/^www\\./, '');
          const rules = [];
          for (const site in map) {
            if (host === site || host.endsWith('.' + site)) rules.push(...map[site]);
          }
          if (!rules.length) return;
          const style = document.createElement('style');
          style.textContent = rules.map(s => s + '{display:none!important}').join('\\n');
          (document.head || document.documentElement).appendChild(style);
        })();
        """
    }
}
