import WebKit

/// Ad and tracker blocking for Browse (any website). Same idea as Watch's network rules,
/// with a general list of ad and tracking servers, plus CSS that hides common ad slots and,
/// optionally, cookie banners. Sites on the "allowed" list are left alone.
enum WebBlocker {
    static let ruleListID = "VelaWebRules"

    /// Compiles the rules for the current settings. Calls back on the main thread; nil if compilation failed.
    static func loadRules(allowed: [String], hideCookieBanners: Bool,
                          _ completion: @escaping @MainActor (WKContentRuleList?) -> Void) {
        guard let store = WKContentRuleListStore.default() else {
            Task { @MainActor in completion(nil) }
            return
        }
        let json = rulesJSON(allowed: allowed, hideCookieBanners: hideCookieBanners)
        store.compileContentRuleList(forIdentifier: ruleListID, encodedContentRuleList: json) { list, error in
            if let error { Diagnostics.log("Blocker rules didn't compile: \(error.localizedDescription)", area: "Browse") }
            Task { @MainActor in completion(list) }
        }
    }

    /// Ad networks, trackers and analytics. Blocked wherever they appear.
    static let blockedDomains = [
        // Google ads and measurement
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "googletagservices.com",
        "googletagmanager.com", "google-analytics.com", "adservice.google.com", "imasdk.googleapis.com", "2mdn.net",
        // Ad exchanges and networks
        "adnxs.com", "adsrvr.org", "amazon-adsystem.com", "criteo.com", "criteo.net", "pubmatic.com",
        "rubiconproject.com", "openx.net", "casalemedia.com", "indexww.com", "smartadserver.com", "yieldmo.com",
        "sharethrough.com", "teads.tv", "33across.com", "triplelift.com", "contextweb.com", "lijit.com",
        "sovrn.com", "media.net", "adform.net", "adition.com", "bidswitch.net", "spotxchange.com", "spotx.tv",
        "springserve.com", "gumgum.com", "undertone.com", "zedo.com", "revcontent.com", "mgid.com",
        "adroll.com", "advertising.com", "yieldlab.net", "smaato.net", "inmobi.com", "adcolony.com",
        "applovin.com", "unityads.unity3d.com", "moatads.com", "adsafeprotected.com", "doubleverify.com",
        "serving-sys.com", "flashtalking.com", "innovid.com", "eyeota.net", "bluekai.com", "demdex.net",
        "everesttech.net", "rlcdn.com", "agkn.com", "mathtag.com", "turn.com", "tapad.com", "liadm.com",
        "id5-sync.com", "crwdcntrl.net", "exelator.com", "krxd.net", "omnitagjs.com", "adsymptotic.com",
        "outbrain.com", "taboola.com", "zemanta.com", "nativo.com", "ad.gt", "adlightning.com",
        "confiant-integrations.net", "pubnation.com", "ezoic.net", "ezojs.com", "mediavine.com",
        "adthrive.com", "raptive.com", "freestar.com", "carbonads.com", "buysellads.com", "popads.net",
        "propellerads.com", "popcash.net", "exoclick.com", "juicyads.com", "trafficjunky.net", "adsterra.com",
        // Trackers and analytics
        "scorecardresearch.com", "quantserve.com", "quantcount.com", "chartbeat.com", "chartbeat.net",
        "hotjar.com", "hotjar.io", "mouseflow.com", "fullstory.com", "crazyegg.com", "luckyorange.com",
        "clarity.ms", "segment.io", "segment.com", "mixpanel.com", "amplitude.com", "heap.io", "heapanalytics.com",
        "newrelic.com", "nr-data.net", "branch.io", "app-measurement.com", "connect.facebook.net",
        "facebook.com/tr", "ads.linkedin.com", "px.ads.linkedin.com", "analytics.tiktok.com", "ads.tiktok.com",
        "analytics.twitter.com", "ads-twitter.com", "static.ads-twitter.com", "ads.pinterest.com",
        "ct.pinterest.com", "bat.bing.com", "sc-static.net", "tr.snapchat.com", "pixel.wp.com",
        "stats.wp.com", "omtrdc.net", "2o7.net", "adobedtm.com", "tealiumiq.com", "tiqcdn.com",
        "yandex.ru/metrika", "mc.yandex.ru", "adsco.re", "permutive.com", "permutive.app", "parsely.com",
        "cxense.com", "piano.io", "onesignal.com", "pushcrew.com", "sumo.com", "optimizely.com",
    ]

    /// Common ad slots. Specific enough not to catch ordinary page parts.
    static let adSelectors = [
        "ins.adsbygoogle", ".adsbygoogle", "[id^=\"google_ads_iframe\"]", "[id^=\"div-gpt-ad\"]",
        "[id^=\"taboola-\"]", ".trc_related_container", ".OUTBRAIN", "[data-widget-id^=\"outbrain\"]",
        ".ad-slot", ".ad-container", ".ad-wrapper", ".ad-banner", ".advertisement", ".sponsored-content",
        "[data-ad-slot]", "[data-ad-unit]", "[data-google-query-id]", "amp-ad", "amp-embed[type=\"taboola\"]",
        "[aria-label=\"Advertisement\"]", ".mv-ad-box", ".adthrive-ad", "[id^=\"ezoic-pub-ad\"]",
    ]

    /// Cookie and consent pop-ups from the common consent tools.
    static let cookieSelectors = [
        "#onetrust-banner-sdk", "#onetrust-consent-sdk", ".onetrust-pc-dark-filter", "#CybotCookiebotDialog",
        "#CybotCookiebotDialogBodyUnderlay", ".qc-cmp2-container", "#qc-cmp2-container", ".fc-consent-root",
        "#usercentrics-root", ".cc-window", ".cc-banner", "#cookie-law-info-bar", ".cookie-notice-container",
        "#cookie-notice", "#truste-consent-track", ".truste_overlay", "#didomi-host", "#sp_message_container",
        "[id^=\"sp_message_container\"]", ".osano-cm-window", "#iubenda-cs-banner", ".cmp-container",
    ]

    static func rulesJSON(allowed: [String], hideCookieBanners: Bool) -> String {
        var rules: [String] = []
        for plain in blockedDomains {
            // "facebook.com/tr" style entries block a path on that domain.
            let escaped = plain.replacingOccurrences(of: ".", with: "\\\\.")
            if plain.contains("/") {
                rules.append(#"{"trigger":{"url-filter":"^[^:]+://+([^:/]+\\.)?\#(escaped)"},"action":{"type":"block"}}"#)
            } else {
                rules.append(#"{"trigger":{"url-filter":"^[^:]+://+([^:/]+\\.)?\#(escaped)[:/]"},"action":{"type":"block"}}"#)
            }
        }
        rules.append(#"{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":"\#(adSelectors.joined(separator: ", ").replacingOccurrences(of: "\"", with: "\\\""))"}}"#)
        if hideCookieBanners {
            rules.append(#"{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":"\#(cookieSelectors.joined(separator: ", ").replacingOccurrences(of: "\"", with: "\\\""))"}}"#)
        }
        // Allowed sites: everything above is switched off on their pages.
        let domains = allowed.map { "\"*\($0)\"" }
        if !domains.isEmpty {
            rules.append(#"{"trigger":{"url-filter":".*","if-domain":[\#(domains.joined(separator: ","))]},"action":{"type":"ignore-previous-rules"}}"#)
        }
        return "[" + rules.joined(separator: ",") + "]"
    }

    /// Some consent tools also lock page scrolling while their banner shows; undo that.
    static let unlockScrollScript = """
    (() => {
      const fix = () => {
        for (const el of [document.documentElement, document.body]) {
          if (!el) continue;
          const s = getComputedStyle(el);
          if (s.overflow === 'hidden' && document.querySelector('#onetrust-banner-sdk, #CybotCookiebotDialog, .qc-cmp2-container, .fc-consent-root, #usercentrics-root, #didomi-host, [id^="sp_message_container"]')) {
            el.style.setProperty('overflow', 'auto', 'important');
          }
        }
      };
      setTimeout(fix, 1200);
      setTimeout(fix, 3500);
    })();
    """
}
