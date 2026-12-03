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

    // MARK: - 2 + 3. Page script

    static var pageScript: String {
        let css = cssSelectors.joined(separator: ",\n") + " { display: none !important; }"
            + "\nytm-rich-item-renderer:has(ytm-ad-slot-renderer), ytm-rich-item-renderer:has(ad-slot-renderer) { display: none !important; }"
        return scriptTemplate.replacingOccurrences(of: "__VELA_CSS__", with: css.replacingOccurrences(of: "`", with: ""))
    }

    private static let scriptTemplate = #"""
    (() => {
      if (window.__velaInstalled) return;
      window.__velaInstalled = true;

      const post = (msg) => {
        try { window.webkit.messageHandlers.vela.postMessage(msg); } catch (e) {}
      };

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

      // ---- Capture the audio the page's own player streams (used by Send to Listen) ----
      const currentVideoId = () => {
        const p = location.pathname;
        if (p === '/watch') return new URLSearchParams(location.search).get('v');
        if (p.startsWith('/shorts/')) return p.split('/')[2] || null;
        return null;
      };
      // Steer the player to AAC/H.264: WebM/Opus audio can't be turned into a song iOS plays.
      const preferMP4 = (Cls) => {
        if (!Cls || typeof Cls.isTypeSupported !== 'function') return;
        const original = Cls.isTypeSupported.bind(Cls);
        Cls.isTypeSupported = (type) => (/webm|opus|vp0?9|av01/i.test(type || '') ? false : original(type));
      };
      preferMP4(window.MediaSource);
      preferMP4(window.ManagedMediaSource);

      // ---- Save-audio pages (opened hidden by the app with #vela-capture) ----
      // However YouTube delivers media, its player hands the audio to the browser through an audio
      // SourceBuffer as plain MP4 fragments. Record those, play through at 16x muted, then send them over.
      const captureMode = location.hash.indexOf('vela-capture') >= 0;
      const capturedAudio = [];
      let capturedBytes = 0;
      const playerShowingAd = () => !!document.querySelector('.html5-video-player.ad-showing, .html5-video-player.ad-interrupting');

      const tagAudioBuffers = (Cls) => {
        if (!Cls || !Cls.prototype || typeof Cls.prototype.addSourceBuffer !== 'function') return;
        const original = Cls.prototype.addSourceBuffer;
        Cls.prototype.addSourceBuffer = function (type) {
          const buffer = original.apply(this, arguments);
          try { buffer.__velaAudio = /^audio\//i.test(String(type || '')); } catch (e) {}
          return buffer;
        };
      };
      if (captureMode) {
        tagAudioBuffers(window.MediaSource);
        tagAudioBuffers(window.ManagedMediaSource);
        if (window.SourceBuffer && SourceBuffer.prototype.appendBuffer) {
          const originalAppend = SourceBuffer.prototype.appendBuffer;
          SourceBuffer.prototype.appendBuffer = function (data) {
            if (this.__velaAudio && !playerShowingAd()) {
              try {
                const view = data instanceof ArrayBuffer
                  ? new Uint8Array(data)
                  : new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
                capturedAudio.push(new Uint8Array(view));
                capturedBytes += view.byteLength;
              } catch (e) {}
            }
            return originalAppend.apply(this, arguments);
          };
        }
      }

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

      // ---- 3. CSS: hide promo cards and nag popups ----
      const addStyle = () => {
        if (document.getElementById('vela-style')) return;
        const style = document.createElement('style');
        style.id = 'vela-style';
        style.textContent = `__VELA_CSS__`;
        (document.head || document.documentElement).appendChild(style);
      };
      addStyle();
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

        // Dismiss "Are you still watching?" style prompts and resume.
        const dialogButton = document.querySelector('ytm-confirm-dialog-renderer button, yt-confirm-dialog-renderer #confirm-button');
        if (dialogButton && /yes|continue|still/i.test(dialogButton.textContent || '')) dialogButton.click();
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

      // Everything the app needs to take this video's audio into Listen.
      window.__velaAudioSource = () => {
        const vid = currentVideoId() || '';
        const v = mainVideo();
        const src = v ? (v.currentSrc || v.src || '') : '';
        const d = videoDetails[vid] || {};
        return JSON.stringify({
          videoId: vid,
          capture: '',
          stream: src.startsWith('http') ? src : '',
          title: d.title || (document.title || '').replace(/ - YouTube$/, ''),
          author: d.author || '',
          length: d.length || '',
          userAgent: navigator.userAgent,
        });
      };

      // Drive a save-audio page: play muted at 16x to the end, then hand the recorded audio to the app.
      if (captureMode) {
        let finished = false;
        const started = Date.now();
        const toBase64 = (bytes) => {
          let text = '';
          for (let i = 0; i < bytes.length; i += 0x8000) {
            text += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
          }
          return btoa(text);
        };
        const finish = (ok, reason) => {
          if (finished) return;
          finished = true;
          const v = document.querySelector('video');
          if (v) { try { v.pause(); } catch (e) {} }
          if (!ok) { post({ type: 'captureFailed', reason: reason || 'Saving failed.' }); return; }
          const all = new Uint8Array(capturedBytes);
          let offset = 0;
          capturedAudio.forEach((part) => { all.set(part, offset); offset += part.length; });
          const size = 393216;
          const total = Math.ceil(all.length / size);
          for (let i = 0; i < total; i++) {
            post({ type: 'captureChunk', index: i, data: toBase64(all.subarray(i * size, (i + 1) * size)) });
          }
          const vid = currentVideoId() || '';
          const d = videoDetails[vid] || {};
          post({
            type: 'captureDone', chunks: total,
            title: d.title || (document.title || '').replace(/ - YouTube$/, ''),
            author: d.author || '', length: d.length || '',
          });
        };
        setInterval(() => {
          if (finished) return;
          const v = document.querySelector('video');
          if (v && !playerShowingAd()) {
            v.muted = true;
            if (v.playbackRate !== 16) { try { v.playbackRate = 16; } catch (e) {} }
            if (v.paused && !v.ended) { const p = v.play(); if (p && p.catch) p.catch(() => {}); }
            if (isFinite(v.duration) && v.duration > 0) {
              post({ type: 'captureProgress', fraction: Math.min(1, v.currentTime / v.duration) });
              if (v.ended || v.currentTime >= v.duration - 0.3) finish(true);
            }
          }
          const elapsed = Date.now() - started;
          if (elapsed > 30000 && capturedBytes === 0) finish(false, "YouTube's player didn't load any audio.");
          if (elapsed > 300000) finish(false, 'Saving took too long.');
        }, 250);
      }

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
