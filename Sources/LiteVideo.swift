import Foundation

// MARK: - Lite video / Memory Saver

/// Memory-saving routing and in-page diet for heavy video sites.
///
/// Desktop YouTube's watch page routinely keeps 700–1 GB of RAM alive in one
/// WebContent process: a huge SPA, the recommendations/comments feed and large
/// Media Source video buffers. When Memory Saver is on (the default), YouTube
/// is loaded through its lightweight mobile web app with a Mobile Safari user
/// agent, played chunks are evicted from MSE buffers and non-player DOM is
/// trimmed. Desktop pages can still be forced by turning Memory Saver off.
enum LiteVideo {
    static let mobileUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static let desktopHosts: Set<String> = ["youtube.com", "www.youtube.com"]
    private static let mobileHost = "m.youtube.com"

    // MARK: URL classification

    static func isYouTubeHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "youtube.com" || host == "www.youtube.com" || host == mobileHost
    }

    static func isYouTubeURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        return isYouTubeHost(url.host)
    }

    static func isMobileYouTubeURL(_ url: URL?) -> Bool {
        url?.host?.lowercased() == mobileHost
    }

    /// True when a page loaded with this URL needs the Mobile Safari user agent
    /// so YouTube serves its lightweight mobile web app.
    static func usesMobileUserAgent(for url: URL?, memorySaverEnabled: Bool) -> Bool {
        memorySaverEnabled && isMobileYouTubeURL(url)
    }

    static func isYouTubeVideoPage(_ url: URL?) -> Bool {
        guard let url else { return false }
        let parts = url.path.split(separator: "/").map(String.init)
        if url.host?.lowercased() == "youtu.be" {
            return parts.first.map(isValidVideoID) ?? false
        }
        guard isYouTubeURL(url) else { return false }
        if parts.first == "watch" { return videoID(in: url) != nil }
        return parts.count >= 2 && (parts[0] == "shorts" || parts[0] == "live")
    }

    /// The lightweight mobile URL for a desktop YouTube link, or nil when the
    /// URL is already mobile / not a page we should rewrite.
    static func liteURL(for url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }

        let parts = url.path.split(separator: "/").map(String.init)

        if host == "youtu.be" {
            guard let id = parts.first, isValidVideoID(id) else { return nil }
            return mobileWatchURL(videoID: id, original: url)
        }

        guard desktopHosts.contains(host) else { return nil }
        if parts.first == "embed" || parts.first == "redirect" { return nil }

        // Watch / shorts / live links become the mobile watch page.
        if parts.first == "watch", let id = videoID(in: url) {
            return mobileWatchURL(videoID: id, original: url)
        }
        if parts.count >= 2, parts[0] == "shorts" || parts[0] == "live", isValidVideoID(parts[1]) {
            return mobileWatchURL(videoID: parts[1], original: url)
        }

        // Home, search, channel, playlist and feed pages: keep the path/query
        // on the mobile host, which serves a much smaller app.
        comps.scheme = "https"
        comps.host = mobileHost
        var items = (comps.queryItems ?? []).filter { $0.name != "app" }
        items.append(URLQueryItem(name: "app", value: "m"))
        comps.queryItems = items
        return comps.url
    }

    /// Converts a mobile YouTube page back to its desktop counterpart.
    static func desktopURL(for url: URL) -> URL? {
        guard isMobileYouTubeURL(url),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        comps.scheme = "https"
        comps.host = "www.youtube.com"
        let items = (comps.queryItems ?? []).filter { $0.name != "app" }
        comps.queryItems = items
        return comps.url
    }

    /// The URL that should actually be loaded for `url` under the current
    /// Memory Saver preference.
    static func routedURL(for url: URL, memorySaverEnabled: Bool) -> URL {
        if memorySaverEnabled, let lite = liteURL(for: url) { return lite }
        return url
    }

    private static func mobileWatchURL(videoID id: String, original url: URL) -> URL? {
        var out = URLComponents()
        out.scheme = "https"
        out.host = mobileHost
        out.path = "/watch"
        var items = [
            URLQueryItem(name: "v", value: id),
            URLQueryItem(name: "app", value: "m")
        ]
        if let rawStart = queryValue(named: ["t", "start"], in: url),
           let seconds = parseTimestamp(rawStart), seconds > 0 {
            items.append(URLQueryItem(name: "t", value: "\(seconds)s"))
        }
        if let list = queryValue(named: ["list"], in: url), !list.isEmpty {
            items.append(URLQueryItem(name: "list", value: list))
        }
        out.queryItems = items
        return out.url
    }

    private static func queryValue(named names: [String], in url: URL) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for name in names {
            if let value = items.first(where: { $0.name == name })?.value, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Extracts the YouTube video ID from watch, shorts, live, embed or youtu.be URLs.
    static func videoID(in url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        let id: String?
        if host == "youtu.be" {
            id = parts.first
        } else if isYouTubeHost(host) {
            if parts.first == "watch" {
                id = queryValue(named: ["v"], in: url)
            } else if parts.count >= 2, ["shorts", "live", "embed"].contains(parts[0]) {
                id = parts[1]
            } else {
                id = nil
            }
        } else {
            return nil
        }
        guard let id, isValidVideoID(id) else { return nil }
        return id
    }

    static func videoID(for url: URL?) -> String? {
        guard let url else { return nil }
        return videoID(in: url)
    }

    /// Applies a playback timestamp so switching between desktop and mobile
    /// keeps the user at the same point in the video.
    static func withTimestamp(_ seconds: Int, appliedTo url: URL) -> URL {
        guard seconds > 0, videoID(in: url) != nil,
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (comps.queryItems ?? []).filter { $0.name != "t" && $0.name != "start" }
        items.append(URLQueryItem(name: "t", value: "\(seconds)s"))
        comps.queryItems = items
        return comps.url ?? url
    }

    private static func isValidVideoID(_ id: String) -> Bool {
        guard (6...20).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-"
        }
    }

    private static func parseTimestamp(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if let plain = Int(s) { return plain }
        var total = 0, current = 0, matched = false
        for ch in s {
            if let digit = ch.wholeNumberValue {
                current = current * 10 + digit
            } else if ch == "h" {
                total += current * 3600; current = 0; matched = true
            } else if ch == "m" {
                total += current * 60; current = 0; matched = true
            } else if ch == "s" {
                total += current; current = 0; matched = true
            } else {
                return nil
            }
        }
        total += current
        return matched ? total : nil
    }

    // MARK: In-page Memory Saver script

    /// Injected at document start on every page while Memory Saver is on; the
    /// script itself activates only on YouTube hosts. It:
    /// 1. Tracks MSE SourceBuffers and evicts played chunks older than 10 s
    ///    behind playback so long videos don't balloon in RAM.
    /// 2. Hides and prunes the heavy comments / recommendations / reels /
    ///    live-chat / cinematic DOM that isn't needed while watching.
    /// 3. Restores a compact volume control on m.youtube.com, whose mobile
    ///    player omits a volume slider.
    static func dietScriptSource() -> String {
        #"""
        (function() {
          var host = location.hostname.toLowerCase();
          var isYT = /(^|\.)youtube\.com$/.test(host);
          var isMobileYT = host === 'm.youtube.com';
          if (!isYT) { return; }
          var key = Symbol.for('north.memoryDiet');
          if (window[key]) { return; }
          try { Object.defineProperty(window, key, { value: true }); } catch (e) { window[key] = true; }

          // 1. Evict already-played MSE chunks and clear resource timing noise.
          var buffers = [];
          if (typeof MediaSource !== 'undefined' && MediaSource.prototype && MediaSource.prototype.addSourceBuffer) {
            var origAdd = MediaSource.prototype.addSourceBuffer;
            MediaSource.prototype.addSourceBuffer = function() {
              var sb = origAdd.apply(this, arguments);
              buffers.push(sb);
              if (buffers.length > 12) { buffers.splice(0, buffers.length - 12); }
              return sb;
            };
          }
          setInterval(function() {
            try {
              var v = document.querySelector('video');
              if (!v || !isFinite(v.currentTime)) { return; }
              var cutoff = v.currentTime - 10;
              if (cutoff <= 0) { return; }
              for (var i = buffers.length - 1; i >= 0; i--) {
                var sb = buffers[i];
                try {
                  if (sb.updating) { continue; }
                  var b = sb.buffered;
                  if (b && b.length > 0 && b.start(0) < cutoff) {
                    sb.remove(b.start(0), cutoff);
                  }
                } catch (err) {
                  // A detached SourceBuffer throws; drop it from the list.
                  if (err && (err.name === 'InvalidStateError' || err.name === 'NotFoundError')) {
                    buffers.splice(i, 1);
                  }
                }
              }
            } catch (e) {}
            try { performance.clearResourceTimings && performance.clearResourceTimings(); } catch (e) {}
          }, 5000);

          // 2. Hide/prune non-player bloat. The video player, title, channel
          //    and controls stay fully usable.
          var hideSelectors = [
            '#cinematics',
            '#related',
            '#comments',
            'ytd-watch-next-secondary-results-renderer',
            'ytd-comments',
            'ytd-live-chat-frame',
            'ytd-merch-shelf-renderer',
            'ytm-comment-section-renderer',
            'ytm-comments-entry-point-header-renderer',
            'ytm-reel-shelf-renderer',
            'ytm-compact-video-renderer',
            'ytm-video-with-context-renderer',
            'div.related-items-container',
            'ytm-single-column-watch-next-results-renderer .related-chips-slot-wrapper'
          ].join(', ');

          var volumeCSS = isMobileYT ? [
            '#ob-ytm-volume {',
            '  position: absolute;',
            '  right: 12px;',
            '  bottom: 48px;',
            '  z-index: 2147483647;',
            '  display: inline-flex;',
            '  align-items: center;',
            '  gap: 6px;',
            '  padding: 4px 10px 4px 8px;',
            '  border-radius: 999px;',
            '  background: rgba(15, 15, 15, 0.78);',
            '  color: #fff;',
            '  opacity: 0.72;',
            '  transition: opacity 0.15s ease;',
            '  pointer-events: auto;',
            '}',
            '#ob-ytm-volume:hover, #ob-ytm-volume:focus-within { opacity: 1; }',
            '#ob-ytm-mute {',
            '  all: unset;',
            '  display: inline-flex;',
            '  align-items: center;',
            '  justify-content: center;',
            '  width: 22px;',
            '  height: 22px;',
            '  cursor: pointer;',
            '  color: #fff;',
            '}',
            '#ob-ytm-slider {',
            '  width: 72px;',
            '  height: 4px;',
            '  margin: 0;',
            '  accent-color: #fff;',
            '  cursor: pointer;',
            '}'
          ].join('\n') : '';

          var injectCSS = function() {
            if (document.getElementById('ob-memory-diet-style')) { return; }
            var style = document.createElement('style');
            style.id = 'ob-memory-diet-style';
            style.textContent = hideSelectors + ' { display: none !important; }\n' + volumeCSS;
            (document.head || document.documentElement).appendChild(style);
          };

          // 3. Mobile YouTube volume pill.
          var VOL_KEY = 'north.ytm.volume';
          var MUTE_KEY = 'north.ytm.muted';
          var boundVideo = null;

          var volumeSVG = function(muted, vol) {
            if (muted || vol <= 0) {
              return '<svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor"><path d="M16.5 12c0-1.77-1.02-3.29-2.5-4.03v2.21l2.45 2.45c.03-.2.05-.41.05-.63zm2.5 0c0 .94-.2 1.82-.54 2.64l1.51 1.51C20.63 14.91 21 13.5 21 12c0-4.28-2.99-7.86-7-8.77v2.06c2.89.86 5 3.54 5 6.71zM4.27 3L3 4.27 7.73 9H3v6h4l5 5v-6.73l4.25 4.25c-.67.52-1.42.93-2.25 1.18v2.06c1.38-.31 2.63-.95 3.69-1.81L19.73 21 21 19.73l-9-9L4.27 3zM12 4L9.91 6.09 12 8.18V4z"/></svg>';
            }
            if (vol < 0.5) {
              return '<svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor"><path d="M7 9v6h4l5 5V4l-5 5H7zm11.5 3c0-1.77-1.02-3.29-2.5-4.03v8.05c1.48-.73 2.5-2.25 2.5-4.02z"/></svg>';
            }
            return '<svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor"><path d="M3 9v6h4l5 5V4L7 9H3zm13.5 3c0-1.77-1.02-3.29-2.5-4.03v8.05c1.48-.73 2.5-2.25 2.5-4.02zM14 3.23v2.06c2.89.86 5 3.54 5 6.71s-2.11 5.85-5 6.71v2.06c4.01-.91 7-4.49 7-8.77s-2.99-7.86-7-8.77z"/></svg>';
          };

          var ensureMobileVolumeControl = function() {
            if (!isMobileYT) { return; }
            var video = document.querySelector('video');
            if (!video) { return; }
            var hostEl = document.querySelector('#movie_player')
              || document.querySelector('.player-container')
              || document.querySelector('#player')
              || video.parentElement;
            if (!hostEl) { return; }

            var box = document.getElementById('ob-ytm-volume');
            if (!box) {
              box = document.createElement('div');
              box.id = 'ob-ytm-volume';
              var stop = function(e) { if (e.stopPropagation) { e.stopPropagation(); } };
              ['click', 'mousedown', 'pointerdown', 'touchstart'].forEach(function(ev) {
                box.addEventListener(ev, stop);
              });

              var muteBtn = document.createElement('button');
              muteBtn.id = 'ob-ytm-mute';
              muteBtn.type = 'button';
              muteBtn.title = 'Mute / Unmute';
              muteBtn.setAttribute('aria-label', 'Mute');

              var slider = document.createElement('input');
              slider.id = 'ob-ytm-slider';
              slider.type = 'range';
              slider.min = '0';
              slider.max = '1';
              slider.step = '0.02';
              slider.setAttribute('aria-label', 'Volume');

              var syncUI = function(v) {
                if (!v) { return; }
                var muted = !!v.muted || v.volume === 0;
                var vol = isFinite(v.volume) ? v.volume : 1;
                slider.value = muted ? '0' : String(vol);
                muteBtn.innerHTML = volumeSVG(muted, vol);
                muteBtn.setAttribute('aria-label', muted ? 'Unmute' : 'Mute');
              };

              var savePrefs = function(v) {
                try {
                  localStorage.setItem(VOL_KEY, String(v.volume));
                  localStorage.setItem(MUTE_KEY, v.muted ? '1' : '0');
                } catch (e) {}
              };

              muteBtn.addEventListener('click', function(e) {
                stop(e);
                var v = document.querySelector('video');
                if (!v) { return; }
                if (v.muted || v.volume === 0) {
                  v.muted = false;
                  if (v.volume === 0) { v.volume = 0.5; }
                } else {
                  v.muted = true;
                }
                savePrefs(v);
                syncUI(v);
              });

              slider.addEventListener('input', function(e) {
                stop(e);
                var v = document.querySelector('video');
                if (!v) { return; }
                var val = Math.min(1, Math.max(0, parseFloat(slider.value) || 0));
                v.volume = val;
                v.muted = val === 0;
                savePrefs(v);
                syncUI(v);
              });

              box._obSyncUI = syncUI;
              box.appendChild(muteBtn);
              box.appendChild(slider);
            }

            if (box.parentElement !== hostEl) {
              var computedPos = '';
              try { computedPos = getComputedStyle(hostEl).position; } catch (e) {}
              if (hostEl.style && (computedPos === 'static' || !computedPos)) {
                hostEl.style.position = 'relative';
              }
              hostEl.appendChild(box);
            }

            if (boundVideo !== video) {
              boundVideo = video;
              try {
                var savedVol = parseFloat(localStorage.getItem(VOL_KEY));
                if (isFinite(savedVol) && savedVol >= 0 && savedVol <= 1) { video.volume = savedVol; }
                var savedMute = localStorage.getItem(MUTE_KEY);
                if (savedMute === '1') { video.muted = true; }
                else if (savedMute === '0') { video.muted = false; }
              } catch (e) {}
              video.addEventListener('volumechange', function() { box._obSyncUI && box._obSyncUI(video); });
            }
            box._obSyncUI && box._obSyncUI(video);
          };

          var prune = function() {
            injectCSS();
            var pruneSel = '#cinematics, ytd-live-chat-frame, ytm-comment-section-renderer, ytm-reel-shelf-renderer, ytm-comments-entry-point-header-renderer';
            var nodes = document.querySelectorAll(pruneSel);
            for (var i = 0; i < nodes.length; i++) {
              if (nodes[i].parentNode) { nodes[i].parentNode.removeChild(nodes[i]); }
            }
            if (isMobileYT) { ensureMobileVolumeControl(); }
          };

          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', prune, { once: true });
          } else {
            prune();
          }
          setInterval(prune, isMobileYT ? 2000 : 8000);
        })();
        """#
    }
}
