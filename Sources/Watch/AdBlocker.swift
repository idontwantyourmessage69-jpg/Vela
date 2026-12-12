import WebKit

/// Everything that keeps ads and nags out of Watch mode, in three layers:
///
/// 1. **Network rules** (WKContentRuleList): ad, tracking and ad-stats requests never leave the phone.
/// 2. **Data pruning** (script at document start): ad entries are deleted from YouTube's player
///    data before the player sees them, so most ads are never scheduled.
/// 3. **Clean-up** (same script): anything that still slips through is muted, sped through and
///    skipped; promo cards and "Get Premium / Open the app" popups are hidden with CSS.
///
/// YouTube changes its ad delivery from time to time, so expect to update the selectors and keys here.
enum AdBlocker {
    static let ruleListID = "VelaAdRules-v1"

    /// Compiles (or reuses) the network rule list. Calls back on the main thread; nil if compilation failed.
    static func loadRules(_ completion: @escaping @MainActor (WKContentRuleList?) -> Void) {
        guard let store = WKContentRuleListStore.default() else {
            Task { @MainActor in completion(nil) }
            return
        }
        store.compileContentRuleList(forIdentifier: ruleListID, encodedContentRuleList: rulesJSON) { list, _ in
            Task { @MainActor in completion(list) }
        }
    }

    // MARK: - 1. Network rules

    private static let blockedDomains = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "googletagservices.com",
        "googletagmanager.com",
        "google-analytics.com",
        "adservice.google.com",
        "imasdk.googleapis.com",
        "2mdn.net",
    ]

    /// YouTube's own ad and ad-measurement endpoints.
    private static let blockedYouTubePaths = [
        "/pagead/",
        "/api/stats/ads",
        "/api/stats/atr",
        "/ptracking",
        "/get_midroll_info",
        "/youtubei/v1/player/ad_break",
        "/pcs/activeview",
        "/generate_204",
    ]

    static var rulesJSON: String {
        var rules: [String] = []
        // Regex "\." written JSON-escaped as "\\.".
        for plain in blockedDomains {
            let domain = plain.replacingOccurrences(of: ".", with: "\\\\.")
            rules.append(#"{"trigger":{"url-filter":"^[^:]+://+([^:/]+\\.)?\#(domain)[:/]"},"action":{"type":"block"}}"#)
        }
        for path in blockedYouTubePaths {
            let escaped = path.replacingOccurrences(of: ".", with: "\\\\.")
            rules.append(#"{"trigger":{"url-filter":"^[^:]+://+([^:/]+\\.)?youtube\\.com\#(escaped)"},"action":{"type":"block"}}"#)
        }
        // Belt and braces: hide the common ad containers even before our script runs.
        rules.append(#"{"trigger":{"url-filter":".*","if-domain":["*youtube.com"]},"action":{"type":"css-display-none","selector":"\#(cssSelectors.joined(separator: ", "))"}}"#)
        return "[" + rules.joined(separator: ",") + "]"
    }

    // MARK: - 3. CSS for promo cards and nag popups

    static let cssSelectors = [
        // In-feed and search ads
        "ytm-promoted-sparkles-web-renderer",
        "ytm-promoted-sparkles-text-search-renderer",
        "ytm-promoted-video-renderer",
        "ytm-ad-slot-renderer",
        "ad-slot-renderer",
        "ytm-display-ad-renderer",
        "ytm-in-feed-ad-layout-renderer",
        "ytm-companion-ad-renderer",
        "ytm-companion-slot",
        "ytm-brand-video-singleton-renderer",
        "ytm-statement-banner-renderer",
        "ytm-banner-promo-renderer",
        "ytm-paid-content-overlay-renderer",
        // Player overlays
        ".ytp-ad-overlay-container",
        ".ytp-ad-message-container",
        ".ytp-ad-image-overlay",
        ".ytp-ad-text-overlay",
        ".video-ads",
        // Upsell and "open the app" nags
        "ytm-mealbar-promo-renderer",
        "ytm-upsell-dialog-renderer",
        "ytm-app-promo-renderer",
        "ytm-premium-promo-renderer",
        "ytd-enforcement-message-view-model",
        "ytm-enforcement-message-view-model",
    ]

    /// Shorts shelves, tiles, the Shorts tab and Shorts in search (hidden while "Hide Shorts" is on).
    static let shortsSelectors = [
        "ytm-reel-shelf-renderer",
        "ytm-reel-item-renderer",
        "ytm-shorts-lockup-view-model",
        "ytm-shorts-lockup-view-model-v2",
        "ytm-rich-section-renderer:has(ytm-reel-shelf-renderer)",
        "ytm-rich-section-renderer:has(ytm-shorts-lockup-view-model)",
        "ytm-rich-section-renderer:has(ytm-shorts-lockup-view-model-v2)",
        "grid-shelf-view-model:has(ytm-shorts-lockup-view-model)",
        "grid-shelf-view-model:has(ytm-shorts-lockup-view-model-v2)",
        "ytm-item-section-renderer:has(> lazy-list > ytm-reel-shelf-renderer:only-child)",
        "ytm-video-with-context-renderer:has(a[href^=\"/shorts/\"])",
        "ytm-compact-video-renderer:has(a[href^=\"/shorts/\"])",
        "ytm-rich-item-renderer:has(a[href^=\"/shorts/\"])",
        "ytm-pivot-bar-item-renderer:has(.pivot-shorts)",
        "ytd-reel-shelf-renderer",
        "ytd-rich-shelf-renderer[is-shorts]",
        "ytd-guide-entry-renderer:has(a[title=\"Shorts\"])",
        "ytd-mini-guide-entry-renderer:has(a[title=\"Shorts\"])",
    ]

    // MARK: - 2 + 3. Page script

    static var pageScript: String {
        let hide = " { display: none !important; }"
        let shorts: [String] = shortsSelectors.map { (s: String) -> String in "html.vela-no-shorts " + s }
        var parts: [String] = []
        parts.append(cssSelectors.joined(separator: ",\n") + hide)
        parts.append("ytm-rich-item-renderer:has(ytm-ad-slot-renderer), ytm-rich-item-renderer:has(ad-slot-renderer)" + hide)
        parts.append(shorts.joined(separator: ",\n") + hide)
        let css = parts.joined(separator: "\n")
        return scriptTemplate.replacingOccurrences(of: "__VELA_CSS__", with: css.replacingOccurrences(of: "`", with: ""))
    }

    private static let scriptTemplate = #"""
    (() => {
      if (window.__velaInstalled) return;
      window.__velaInstalled = true;

      const post = (msg) => {
        try { window.webkit.messageHandlers.vela.postMessage(msg); } catch (e) {}
      };

      // ---- Search on a video page opens Vela's search sheet, so the video isn't thrown away ----
      if (window.top === window) {
        const isSearchButton = (el) => {
          const b = el && el.closest ? el.closest('button, [role="button"], a') : null;
          if (!b) return false;
          const label = (b.getAttribute('aria-label') || b.getAttribute('title') || '').toLowerCase();
          return label.includes('search') && !!b.closest('header, ytm-mobile-topbar-renderer, .mobile-topbar-header');
        };
        // Stopping the touch also stops the click iOS would make from it, so open on whichever comes first.
        let lastOpen = 0;
        const intercept = (e) => {
          if (location.pathname !== '/watch' || !isSearchButton(e.target)) return;
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          if (Date.now() - lastOpen > 800) { lastOpen = Date.now(); post({ type: 'openSearch' }); }
        };
        ['touchend', 'click'].forEach((t) => document.addEventListener(t, intercept, { capture: true, passive: false }));
      }

      // Video details seen in player data, by video id (title / channel / length for Send to Listen).
      const videoDetails = {};

      // ---- 2. Strip ad data before the player reads it ----
      const AD_KEYS = ['adPlacements', 'adSlots', 'playerAds', 'adBreakHeartbeatParams', 'adBreakParams'];
      const prune = (o) => {
        if (!o || typeof o !== 'object') return o;
        try {
          if (Array.isArray(o)) { o.forEach(prune); return o; }
          for (const k of AD_KEYS) { if (k in o) delete o[k]; }
          const d = o.videoDetails;
          if (d && d.videoId) videoDetails[d.videoId] = { title: d.title || '', author: d.author || '', length: d.lengthSeconds || '' };
          if (o.playerResponse && typeof o.playerResponse === 'object') prune(o.playerResponse);
        } catch (e) {}
        return o;
      };

      // Which video is open (for Send to Listen).
      const currentVideoId = () => {
        const p = location.pathname;
        if (p === '/watch') return new URLSearchParams(location.search).get('v');
        if (p.startsWith('/shorts/')) return p.split('/')[2] || null;
        return null;
      };
      const originalParse = JSON.parse;
      JSON.parse = function (text, reviver) {
        return prune(originalParse.call(this, text, reviver));
      };

      const originalJson = Response.prototype.json;
      Response.prototype.json = function () {
        return originalJson.call(this).then(prune);
      };

      ['ytInitialPlayerResponse', 'playerResponse'].forEach((name) => {
        let value;
        try {
          Object.defineProperty(window, name, {
            configurable: true,
            get: () => value,
            set: (v) => { value = prune(v); },
          });
        } catch (e) {}
      });

      // ---- Keep playing when the screen locks or the app goes to the background ----
      try {
        Object.defineProperty(document, 'hidden', { configurable: true, get: () => false });
        Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => 'visible' });
        Object.defineProperty(document, 'webkitHidden', { configurable: true, get: () => false });
      } catch (e) {}
      document.addEventListener('visibilitychange', (e) => e.stopImmediatePropagation(), true);
      document.addEventListener('webkitvisibilitychange', (e) => e.stopImmediatePropagation(), true);

      // ---- Never ask "Are you still watching?" ----
      // YouTube decides from the time of your last interaction (window._lact): always report "just now".
      try {
        Object.defineProperty(window, '_lact', { configurable: true, get: () => Date.now(), set: () => {} });
      } catch (e) {}

      // ---- Recovery after locking the phone: clear stuck PiP / full-screen states ----
      window.__velaRecover = () => {
        try {
          document.querySelectorAll('video').forEach((v) => {
            if (v.webkitPresentationMode && v.webkitPresentationMode !== 'inline' && v.webkitSetPresentationMode) {
              v.webkitSetPresentationMode('inline');
            }
          });
          if (document.webkitFullscreenElement && document.webkitExitFullscreen) document.webkitExitFullscreen();
          if (document.fullscreenElement && document.exitFullscreen) document.exitFullscreen().catch(() => {});
        } catch (e) {}
        return 0;
      };

      // ---- 3. CSS: hide promo cards and nag popups ----
      const addStyle = () => {
        if (document.getElementById('vela-style')) return;
        const style = document.createElement('style');
        style.id = 'vela-style';
        style.textContent = `__VELA_CSS__`;
        (document.head || document.documentElement).appendChild(style);
      };
      addStyle();

      // ---- Hide Shorts (Watch Settings): hide them in feeds and search, and open any Short as a normal video ----
      window.__velaApplyShorts = () => {
        const on = window.__velaHideShorts !== false;
        document.documentElement.classList.toggle('vela-no-shorts', on);
        if (on && location.pathname.startsWith('/shorts/')) {
          const id = location.pathname.split('/')[2];
          if (id) location.replace('/watch?v=' + id);
        }
      };
      window.__velaApplyShorts();
      let lastShortsPath = location.pathname;
      setInterval(() => {
        if (location.pathname !== lastShortsPath) { lastShortsPath = location.pathname; window.__velaApplyShorts(); }
        else if (!document.documentElement.classList.contains('vela-no-shorts') && window.__velaHideShorts !== false) window.__velaApplyShorts();
      }, 700);
      document.addEventListener('DOMContentLoaded', addStyle);

      // ---- 3. Skip any ad that still plays ----
      const SKIP_BUTTONS = [
        '.ytp-ad-skip-button',
        '.ytp-ad-skip-button-modern',
        '.ytp-skip-ad-button',
        '.ytp-ad-skip-button-container button',
        'button[class*="skip-button"]',
      ];
      let inAd = false;
      let mutedByUs = false;

      const tick = () => {
        const player = document.querySelector('.html5-video-player, #movie_player');
        const video = document.querySelector('video');
        const adShowing = !!player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting'));

        if (adShowing && video) {
          if (!inAd) { inAd = true; post({ type: 'adSkipped' }); }
          if (!video.muted) { video.muted = true; mutedByUs = true; }
          try { video.playbackRate = 16; } catch (e) {}
          // Short clips are standalone ads: jump to the end. (Long ones may be stitched into the video, so only fast-forward.)
          if (isFinite(video.duration) && video.duration > 0 && video.duration < 150) {
            try { video.currentTime = Math.max(0, video.duration - 0.1); } catch (e) {}
          }
          for (const sel of SKIP_BUTTONS) {
            const button = document.querySelector(sel);
            if (button) button.click();
          }
        } else if (inAd) {
          inAd = false;
          if (video) {
            try { video.playbackRate = 1; } catch (e) {}
            if (mutedByUs) { video.muted = false; }
          }
          mutedByUs = false;
        }

        // If an "Are you still watching? / Video paused" prompt appears anyway: answer it and resume.
        const dialogs = document.querySelectorAll('ytm-confirm-dialog-renderer, yt-confirm-dialog-renderer, ytm-dialog, tp-yt-paper-dialog, [role="dialog"]');
        dialogs.forEach((dialog) => {
          if (!/still watching|still there|continue watching|video paused/i.test(dialog.textContent || '')) return;
          const buttons = Array.from(dialog.querySelectorAll('button, [role="button"]'));
          const yes = buttons.find((b) => /^\s*(yes|continue|keep watching|play)/i.test(b.textContent || ''));
          if (yes) yes.click();
          const v = document.querySelector('video');
          if (v && v.paused && !v.ended) { const p = v.play(); if (p && p.catch) p.catch(() => {}); }
        });
      };
      setInterval(tick, 250);

      // ---- Tell the app when a video starts, so music pauses ----
      // The home feed autoplays muted previews; the app ignores those (they mustn't pause music or end PiP).
      document.addEventListener('play', (e) => {
        const v = e.target;
        if (!v || v.tagName !== 'VIDEO' || inAd) return;
        const path = location.pathname;
        post({ type: 'videoPlay', muted: !!v.muted, main: path.startsWith('/watch') || path.startsWith('/shorts') });
      }, true);

      // ---- Picture in Picture ----
      // YouTube marks its videos as PiP-disabled; undo that, and give the app a toggle to call.
      const mainVideo = () => {
        const videos = Array.from(document.querySelectorAll('video'));
        return videos.find((v) => !v.paused) || videos.find((v) => v.readyState > 0) || videos[0] || null;
      };
      const isPiP = (v) => !!v && (v.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === v);

      const unlockPiP = () => {
        document.querySelectorAll('video').forEach((v) => {
          if (v.disablePictureInPicture) v.disablePictureInPicture = false;
          if (v.hasAttribute('disablepictureinpicture')) v.removeAttribute('disablepictureinpicture');
        });
      };
      setInterval(unlockPiP, 1000);

      const reportVideo = () => {
        const v = mainVideo();
        post({ type: 'videoState', present: !!v, playing: !!v && !v.paused && !v.ended, pip: isPiP(v) });
      };
      ['play', 'pause', 'ended', 'emptied', 'loadedmetadata', 'webkitpresentationmodechanged', 'enterpictureinpicture', 'leavepictureinpicture']
        .forEach((name) => document.addEventListener(name, reportVideo, true));

      // ---- Drag the player down to minimise it into PiP (app then shows YouTube home) ----
      let drag = null;
      const playerArea = (el) => el && el.closest && el.closest('#player-container-id, .player-container, ytm-player, #player, .html5-video-player');
      const inFullscreen = () => !!(document.fullscreenElement || document.webkitFullscreenElement);
      document.addEventListener('touchstart', (e) => {
        drag = null;
        if (e.touches.length !== 1 || inFullscreen() || !location.pathname.startsWith('/watch')) return;
        const area = playerArea(e.target);
        if (!area || !mainVideo()) return;
        const t = e.touches[0];
        drag = { x: t.clientX, y: t.clientY, area };
      }, { passive: true, capture: true });
      document.addEventListener('touchmove', (e) => {
        if (!drag) return;
        const t = e.touches[0];
        const dy = t.clientY - drag.y;
        const dx = Math.abs(t.clientX - drag.x);
        if (dy > 0 && dx < 60) {
          const d = Math.min(dy, 220);
          drag.area.style.transition = 'none';
          drag.area.style.transform = `translateY(${d * 0.6}px) scale(${1 - d / 900})`;
        }
      }, { passive: true, capture: true });
      const endDrag = (e) => {
        if (!drag) return;
        const t = e.changedTouches && e.changedTouches[0];
        const dy = t ? t.clientY - drag.y : 0;
        const dx = t ? Math.abs(t.clientX - drag.x) : 999;
        const area = drag.area;
        drag = null;
        area.style.transition = 'transform 0.25s ease';
        area.style.transform = '';
        if (dy > 110 && dx < 80) post({ type: 'dragDown' });
      };
      document.addEventListener('touchend', endDrag, { passive: true, capture: true });
      document.addEventListener('touchcancel', endDrag, { passive: true, capture: true });

      // ---- SponsorBlock: skip sponsor reads and similar segments (community-submitted) ----
      // Privacy: only the first 4 characters of a hash of the video id are sent; the match is picked out here.
      const sb = { videoId: null, segments: [], done: new Set() };
      const sbSettings = () => window.__velaSponsorBlock || { enabled: true, categories: ['sponsor', 'selfpromo', 'interaction'] };
      const sha256Hex = async (text) => {
        const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
        return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
      };
      const loadSegments = async (vid) => {
        sb.videoId = vid;
        sb.segments = [];
        sb.done = new Set();
        const settings = sbSettings();
        if (!vid || !settings.enabled || !settings.categories.length) return;
        try {
          const prefix = (await sha256Hex(vid)).slice(0, 4);
          const url = 'https://sponsor.ajay.app/api/skipSegments/' + prefix
            + '?categories=' + encodeURIComponent(JSON.stringify(settings.categories));
          const response = await fetch(url);
          if (!response.ok) return;
          const list = await response.json();
          const match = (list || []).find((entry) => entry.videoID === vid);
          if (sb.videoId !== vid || !match) return;
          sb.segments = (match.segments || [])
            .filter((s) => !s.actionType || s.actionType === 'skip')
            .map((s) => ({ start: s.segment[0], end: s.segment[1], category: s.category, id: s.UUID }));
        } catch (e) {}
      };
      window.__velaSBReset = () => { sb.videoId = null; };
      setInterval(() => {
        const vid = currentVideoId();
        if (vid !== sb.videoId) loadSegments(vid);
        if (!sb.segments.length || inAd) return;
        const v = mainVideo();
        if (!v || v.paused) return;
        const t = v.currentTime;
        for (const s of sb.segments) {
          // Skip each segment once (seeking back into it lets you watch it).
          if (t >= s.start && t < s.end - 0.4 && !sb.done.has(s.id)) {
            sb.done.add(s.id);
            v.currentTime = s.end;
            post({ type: 'sponsorSkipped', category: s.category, seconds: s.end - s.start });
          }
        }
      }, 400);

      window.__velaVideoState = () => {
        const v = mainVideo();
        return !v ? 'none' : (v.paused || v.ended) ? 'paused' : 'playing';
      };

      // mode: 'toggle' | 'enter' | 'exit'. Returns what happened, for the app to show.
      window.__velaPiP = (mode) => {
        unlockPiP();
        const v = mainVideo();
        if (!v) return 'no-video';
        const inPiP = isPiP(v);
        const want = mode === 'enter' ? true : mode === 'exit' ? false : !inPiP;
        if (want === inPiP) return inPiP ? 'pip' : 'inline';
        try {
          if (v.webkitSupportsPresentationMode && v.webkitSupportsPresentationMode('picture-in-picture')) {
            v.webkitSetPresentationMode(want ? 'picture-in-picture' : 'inline');
          } else if (want && v.requestPictureInPicture) {
            v.requestPictureInPicture();
          } else if (!want && document.exitPictureInPicture) {
            document.exitPictureInPicture();
          } else {
            return 'unsupported';
          }
          return want ? 'pip' : 'inline';
        } catch (e) {
          return 'error';
        }
      };
    })();
    """#
}
