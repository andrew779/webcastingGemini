// VideoDetector.js
// Captures media URLs from arbitrary websites by hooking the network APIs,
// observing <video> tags, and inspecting MediaSource SourceBuffer activity.
//
// Sends messages to the native side via window.webkit.messageHandlers.videoHandler.
// Message shape:
//   { kind: "video"|"log"|"error", url, type, title, pageUrl, userAgent, mime }
//   { kind: "time", url, time } while a page video plays, seeks or pauses

(function () {
    if (window.__videoDetectorInstalled) return;
    window.__videoDetectorInstalled = true;

    var BRIDGE = (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.videoHandler) || null;

    function post(payload) {
        if (!BRIDGE) return;
        try { BRIDGE.postMessage(payload); } catch (e) { /* ignore */ }
    }

    function log() {
        try {
            var parts = [];
            for (var i = 0; i < arguments.length; i++) {
                var a = arguments[i];
                parts.push(typeof a === "string" ? a : JSON.stringify(a));
            }
            post({ kind: "log", message: "[VideoDetector] " + parts.join(" ") });
        } catch (e) { /* ignore */ }
    }

    log("Injected at", location.href);

    // ---------------------------------------------------------------------
    // URL classification
    // ---------------------------------------------------------------------
    // SURFACE_RE — URLs we present to the user as "detected videos".
    // Only manifests and progressive containers; never raw segment chunks
    // (those can't be cast on their own and just spam the picker).
    var SURFACE_RE = new RegExp(
        "(\\.m3u8|\\.mpd|\\.mp4|\\.m4v|\\.mov|\\.webm|\\.flv|\\.f4v|\\.f4m)" +
        "|/(manifest|playlist|master|index)(\\.[a-z0-9]+|/|\\?|$)",
        "i"
    );

    // SEGMENT_RE — segment / chunk URLs. We *remember* these so MSE detection
    // can promote a recently-fetched manifest, but we never surface them.
    var SEGMENT_RE = new RegExp(
        "(\\.ts(?![a-z0-9])|\\.m4s|\\.aac|\\.vtt)" +
        "|/(segment|chunk|fragment|seg-|chunk-|frag-)",
        "i"
    );

    // Hot-link / ad / analytics noise we never want to surface
    var BLACKLIST_RE = new RegExp(
        "(doubleclick\\.net|googlesyndication|google-analytics|googletagmanager|" +
        "scorecardresearch|hm\\.baidu\\.com|cnzz\\.com|sentry\\.io|" +
        "tracking|pixel\\.|/ads?/|/beacon|trackmyclickk|bonuscaf)",
        "i"
    );

    function blockedHost(url) {
        try { return new URL(url, document.baseURI).hostname.toLowerCase().replace(/\.$/, "") === "s1-a1.global-cdn.me"; }
        catch (_) { return false; }
    }
    function isSurfaceMedia(url) {
        if (!url || typeof url !== "string") return false;
        if (BLACKLIST_RE.test(url) || blockedHost(url)) return false;
        return SURFACE_RE.test(url);
    }

    function isAnyMediaHint(url) {
        if (!url || typeof url !== "string") return false;
        if (BLACKLIST_RE.test(url) || blockedHost(url)) return false;
        return SURFACE_RE.test(url) || SEGMENT_RE.test(url);
    }

    // Track recent network URLs so MSE/SourceBuffer activity can promote them.
    var recentRequests = []; // newest first
    function rememberRequest(url) {
        if (!url || typeof url !== "string") return;
        if (url.startsWith("blob:") || url.startsWith("data:")) return;
        if (BLACKLIST_RE.test(url) || blockedHost(url)) return;
        if (recentRequests.indexOf(url) !== -1) return;
        recentRequests.unshift(url);
        if (recentRequests.length > 40) recentRequests.length = 40;
    }

    // Keep episode evidence local to the selected player, never to every
    // network request (ads and preloaded episodes share the same document).
    var seenUrls = Object.create(null);
    var players = new WeakMap();
    var frameID = Math.random().toString(36).slice(2);
    var serial = 0;
    var route = location.href;
    var previousSources = new Set();
    var selected = "";
    var clicked = "";
    var lastContext = "";
    var episodePattern = /第\s*[0-9零〇一二三四五六七八九十百两]+\s*[集话話期回]|\bS\d{1,2}\s*E\d{1,4}\b|\b(?:episode|ep|e)[\s._:#-]*\d{1,4}\b/i;
    function episode(text, allowNumber) {
        text = String(text || "").trim().slice(0, 200);
        var match = text.match(episodePattern);
        if (match) return match[0];
        return allowNumber && /^\d{1,3}$/.test(text) ? "EP " + text : "";
    }
    function episodeOf(node) {
        if (!node) return "";
        var list = node.closest('[class*="episode" i],[class*="playlist" i],[class*="play-list" i],[class*="anthology" i],[data-episode]');
        return episode(node.getAttribute("data-episode"), true) ||
            episode(node.getAttribute("aria-label") || node.title, !!list) ||
            episode(node.textContent, !!list || /\/play\//i.test(node.getAttribute("href") || ""));
    }
    function selection() {
        var nodes = document.querySelectorAll('[aria-current="page"],[aria-selected="true"],[data-episode].active,.active,.selected,.current,[class*="episode" i] [class*="active" i]');
        for (var i = 0; i < Math.min(nodes.length, 80); i++) {
            if ((nodes[i].textContent || "").length > 80) continue;
            var label = episodeOf(nodes[i]);
            if (label) return label;
        }
        return episode(document.title) || episode((document.querySelector("h1") || {}).textContent);
    }
    function changeEpisode(next) {
        previousSources = new Set(Object.keys(seenUrls));
        seenUrls = Object.create(null);
        recentRequests.length = 0;
        selected = next;
        route = location.href;
        if (window === window.top) post({kind:"route", pageUrl:route, episode:next});
    }
    function updateContext() {
        var next = selection();
        if (location.href !== route) {
            if (clicked && clicked === selected) route = location.href;
            else changeEpisode(clicked || next);
        } else if (next && selected && next !== selected && !clicked) {
            changeEpisode(next);
        } else if (next && (!clicked || next === clicked)) {
            selected = next;
            clicked = "";
        }
        var context = document.title + "|" + selected;
        if (window === window.top && lastContext !== context) {
            lastContext = context;
            post({kind:"context", pageUrl:route, title:document.title, episode:selected});
        }
    }
    document.addEventListener("click", function (e) {
        var node = e.target.closest && e.target.closest("a,button,[role=button],[data-episode],li");
        var label = episodeOf(node);
        if (!label || label === selected) return;
        clicked = label;
        changeEpisode(label);
        setTimeout(function () { if (clicked === label) clicked = ""; }, 3000);
    }, true);
    window.addEventListener("popstate", updateContext);
    window.addEventListener("hashchange", updateContext);
    setInterval(updateContext, 800);


    function decodeURIPath(path) {
        try { return decodeURIComponent(path); } catch (_) { return path; }
    }
    function notifyVideoFound(src, type, mime, element) {
        if (!src || typeof src !== "string") return;
        try {
            var parsed = new URL(src, document.baseURI);
            if (!/^https?:$/.test(parsed.protocol) || /\.(json|m4s|ts|vtt|aac)$/i.test(parsed.pathname)) return;
            src = parsed.href;
        } catch (_) { return; }
        var primary = false;
        if (element) {
            var rect = element.getBoundingClientRect();
            if (rect.width <= 2 && rect.height <= 2 && element.paused) return;
            primary = rect.width >= 180 && rect.height >= 100;
        }
        if (BLACKLIST_RE.test(src) || blockedHost(src)) return;

        if (primary || location.href !== route) updateContext();
        if (previousSources.has(src)) {
            if (type !== "src.changed" && type !== "video.playing" && type !== "video.loadstart") return;
            previousSources.delete(src);
        }
        var player = "";
        var playing = false;
        var duration = 0;
        if (element) {
            if (!players.has(element)) players.set(element, frameID + "-" + (++serial));
            player = players.get(element);
            var current = (element.currentSrc || element.src) === src;
            primary = primary && current;
            playing = current && !element.paused && !element.ended;
            if (current && Number.isFinite(element.duration)) duration = element.duration;
        }
        var ad = /(?:^|[._/-])(?:ads?|preroll|midroll|postroll|vast|advert|promo|trailer|empty[0-9]*)(?:[._/-]|$)/i.test(parsed.hostname + parsed.pathname);
        var label = episode(decodeURIPath(parsed.pathname));
        if (primary && !ad) {
            label = label || episode(element.title) || selected;
        }
        var score = (primary ? 4 : 0) + (playing ? 2 : 0) + (duration ? 1 : 0);
        var last = seenUrls[src];
        if (last && last.score >= score && !(primary && label && last.label !== label)) return;
        seenUrls[src] = {score:score, label:label};

        post({
            kind: "video", primary: primary, playing: playing, duration: duration,
            player: player, episode: label, ad: ad,
            url: src,
            type: type || "unknown",
            mime: mime || "",
            title: document.title || "",
            pageUrl: location.href,
            userAgent: navigator.userAgent
        });
    }

    // ---------------------------------------------------------------------
    // <video> element tracking
    // ---------------------------------------------------------------------
    // Casting continues from here. Live streams and blob: sources are skipped
    // because their position means nothing to another player.
    var reported = new WeakMap();
    function reportPosition(element, exact) {
        var src = element.currentSrc || element.src;
        var time = element.currentTime;
        if (!/^https?:/i.test(src || "") || !Number.isFinite(element.duration) || !Number.isFinite(time)) return;
        var last = reported.get(element);
        if (!exact && last && last.src === src && Math.abs(time - last.time) < 1) return;
        reported.set(element, {src: src, time: time});
        post({ kind: "time", url: src, time: time });
    }

    function attachListeners(node) {
        if (!node || node.__vdAttached) return;
        node.__vdAttached = true;

        ["play", "playing", "durationchange", "loadedmetadata", "loadstart", "canplay"].forEach(function (ev) {
            node.addEventListener(ev, function () {
                var src = this.currentSrc || this.src;
                if (src) notifyVideoFound(src, "video." + ev, "", this);
            });
        });
        ["timeupdate", "seeked", "pause"].forEach(function (ev) {
            node.addEventListener(ev, function () { reportPosition(this, ev !== "timeupdate"); });
        });
    }

    function scanVideos() {
        var videos = document.getElementsByTagName("video");
        for (var i = 0; i < videos.length; i++) {
            attachListeners(videos[i]);
            var v = videos[i];
            if (v.src) notifyVideoFound(v.src, "video.scan", "", v);
            if (v.currentSrc && (!v.src || v.currentSrc === v.src)) notifyVideoFound(v.currentSrc, "video.currentSrc", "", v);
            var sources = v.getElementsByTagName("source");
            for (var j = 0; j < sources.length; j++) {
                if (sources[j].src) notifyVideoFound(sources[j].src, "video.source", "", v);
            }
        }
    }

    var observer = new MutationObserver(function (mutations) {
        for (var i = 0; i < mutations.length; i++) {
            var m = mutations[i];
            if (m.type === "attributes" && /^(VIDEO|SOURCE)$/.test(m.target.tagName)) {
                var video = m.target.closest("video");
                if (video && m.target.src) notifyVideoFound(m.target.src, "src.changed", "", video);
            }
            if (m.addedNodes) {
                for (var j = 0; j < m.addedNodes.length; j++) {
                    var node = m.addedNodes[j];
                    if (node && node.tagName === "VIDEO") {
                        attachListeners(node);
                        if (node.src) notifyVideoFound(node.src, "mutation", "", node);
                    } else if (node && node.querySelectorAll) {
                        var nested = node.querySelectorAll("video");
                        for (var k = 0; k < nested.length; k++) {
                            attachListeners(nested[k]);
                            if (nested[k].src) notifyVideoFound(nested[k].src, "mutation.nested", "", nested[k]);
                        }
                    }
                }
            }
        }
    });
    try {
        observer.observe(document.documentElement || document, {
            childList: true, subtree: true, attributes: true, attributeFilter: ["src"]
        });
    } catch (e) { log("MutationObserver failed:", e && e.message); }

    scanVideos();
    setInterval(scanVideos, 5000);

    // ---------------------------------------------------------------------
    // Network interception
    // ---------------------------------------------------------------------
    try {
        var origOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function (method, url) {
            try {
                if (typeof url === "string") {
                    if (isAnyMediaHint(url)) rememberRequest(url);
                    if (isSurfaceMedia(url)) notifyVideoFound(url, "xhr");
                }
            } catch (e) { /* ignore */ }
            return origOpen.apply(this, arguments);
        };
    } catch (e) { log("XHR hook failed:", e && e.message); }

    try {
        var origFetch = window.fetch;
        if (typeof origFetch === "function") {
            window.fetch = function (input, init) {
                try {
                    var url = (input && input.url) ? input.url : input;
                    if (typeof url === "string") {
                        if (isAnyMediaHint(url)) rememberRequest(url);
                        if (isSurfaceMedia(url)) notifyVideoFound(url, "fetch");
                    }
                } catch (e) { /* ignore */ }
                return origFetch.apply(this, arguments);
            };
        }
    } catch (e) { log("fetch hook failed:", e && e.message); }

    // ---------------------------------------------------------------------
    // PerformanceObserver — catches Worker/SW-originated requests too
    // ---------------------------------------------------------------------
    try {
        if (typeof PerformanceObserver === "function") {
            var po = new PerformanceObserver(function (list) {
                var entries = list.getEntries();
                for (var i = 0; i < entries.length; i++) {
                    var name = entries[i].name;
                    if (isAnyMediaHint(name)) rememberRequest(name);
                    if (isSurfaceMedia(name)) notifyVideoFound(name, "performance");
                }
            });
            po.observe({ type: "resource", buffered: true });
        }
    } catch (e) { log("PerformanceObserver failed:", e && e.message); }

    // ---------------------------------------------------------------------
    // MediaSource / SourceBuffer hooks
    //
    // When a site uses MSE, the <video> src is a blob: URL and the actual
    // segments come in via SourceBuffer.appendBuffer. We can't read the
    // bytes meaningfully here, but we can promote any *recently fetched*
    // URL that didn't match our regex to a candidate.
    // ---------------------------------------------------------------------
    try {
        if (typeof MediaSource !== "undefined" && MediaSource.prototype && MediaSource.prototype.addSourceBuffer) {
            var origAdd = MediaSource.prototype.addSourceBuffer;
            MediaSource.prototype.addSourceBuffer = function (mime) {
                log("MSE addSourceBuffer:", mime);
                try {
                    var sb = origAdd.apply(this, arguments);
                    var origAppend = sb.appendBuffer;
                    var promoted = false;
                    sb.appendBuffer = function (buffer) {
                        if (!promoted) {
                            promoted = true;
                            // Prefer a manifest from the recent-request log; never surface a raw segment.
                            var manifest = null;
                            for (var i = 0; i < recentRequests.length; i++) {
                                if (isSurfaceMedia(recentRequests[i])) { manifest = recentRequests[i]; break; }
                            }
                            if (manifest) notifyVideoFound(manifest, "mse", mime);
                        }
                        return origAppend.apply(this, arguments);
                    };
                    return sb;
                } catch (e) {
                    log("MSE wrap failed:", e && e.message);
                    return origAdd.apply(this, arguments);
                }
            };
        }
    } catch (e) { log("MSE hook failed:", e && e.message); }

    // ---------------------------------------------------------------------
    // Error reporting
    // ---------------------------------------------------------------------
    window.addEventListener("error", function (e) {
        try {
            post({
                kind: "error",
                message: (e && e.message) ? String(e.message) : "window.error",
                source: (e && e.filename) ? String(e.filename) : "",
                line: (e && e.lineno) ? e.lineno : 0
            });
        } catch (_) { /* ignore */ }
    });

    // Console bridge — keep originals so the dev console still works.
    // Only forward our own [VideoDetector] logs to Swift; pass everything else
    // through so the page's console noise doesn't flood Xcode.
    function fmtArg(a) {
        if (a === null) return "null";
        if (a === undefined) return "undefined";
        if (typeof a === "string") return a;
        if (typeof a === "number" || typeof a === "boolean") return String(a);
        try { return JSON.stringify(a); } catch (_) { return String(a); }
    }
    try {
        var origConsoleLog = console.log;
        var origConsoleWarn = console.warn;
        var origConsoleError = console.error;
        console.log = function () {
            try {
                var msg = Array.prototype.slice.call(arguments).map(fmtArg).join(" ");
                if (msg.indexOf("[VideoDetector]") !== -1) {
                    post({ kind: "log", level: "log", message: msg });
                }
            } catch (_) {}
            return origConsoleLog.apply(console, arguments);
        };
        console.warn = function () {
            try {
                var msg = Array.prototype.slice.call(arguments).map(fmtArg).join(" ");
                if (msg.indexOf("[VideoDetector]") !== -1) {
                    post({ kind: "log", level: "warn", message: msg });
                }
            } catch (_) {}
            return origConsoleWarn.apply(console, arguments);
        };
        console.error = function () {
            try {
                var msg = Array.prototype.slice.call(arguments).map(fmtArg).join(" ");
                // Always forward errors — they're rare and useful.
                post({ kind: "log", level: "error", message: msg });
            } catch (_) {}
            return origConsoleError.apply(console, arguments);
        };
    } catch (e) { /* ignore */ }
})();
