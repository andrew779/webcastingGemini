// VideoDetector.js

(function () {
    console.log("VideoDetector: Injected");

    function notifyVideoFound(src, type) {
        if (!src) return;

        // Log blobs for debugging, even if we filter them later
        if (src.startsWith("blob:")) {
            console.log("VideoDetector: Found BLOB (likely MSE/DASH) - cannot cast directly:", src);
            // We can't cast blobs via AirPlay. We rely on the network interceptor to find the manifest.
            return;
        }

        if (src.startsWith("data:")) return;

        // Basic Ad Filters
        if (src.includes("googlevideo.com") && !src.includes("videoplayback")) return;
        if (src.includes("doubleclick.net")) return;

        // Send to Swift
        window.webkit.messageHandlers.videoHandler.postMessage({
            "url": src,
            "type": type || "unknown"
        });
    }

    // 1. DOM Observer for <video> tags
    var observer = new MutationObserver(function (mutations) {
        mutations.forEach(function (mutation) {
            mutation.addedNodes.forEach(function (node) {
                if (node.tagName === 'VIDEO') {
                    attachListeners(node);
                    if (node.src) notifyVideoFound(node.src, "mutation");

                    // Check children <source>
                    var sources = node.getElementsByTagName('source');
                    for (var i = 0; i < sources.length; i++) {
                        if (sources[i].src) notifyVideoFound(sources[i].src, "source_tag");
                    }
                }
            });
        });
    });

    observer.observe(document, {
        childList: true,
        subtree: true,
        attributes: true,
        attributeFilter: ['src']
    });

    function attachListeners(videoNode) {
        videoNode.addEventListener('play', function () {
            notifyVideoFound(this.currentSrc || this.src, "play");
        });
        videoNode.addEventListener('loadedmetadata', function () {
            notifyVideoFound(this.currentSrc || this.src, "loadedmetadata");
        });
        videoNode.addEventListener('loadstart', function () {
            notifyVideoFound(this.currentSrc || this.src, "loadstart");
        });
    }

    // Initial scan
    function scan() {
        var videos = document.getElementsByTagName('video');
        for (var i = 0; i < videos.length; i++) {
            attachListeners(videos[i]);
            if (videos[i].src) notifyVideoFound(videos[i].src, "initial");
            var sources = videos[i].getElementsByTagName('source');
            for (var j = 0; j < sources.length; j++) {
                if (sources[j].src) notifyVideoFound(sources[j].src, "initial_source");
            }
        }
    }
    scan();
    // Re-scan periodically in case of dynamic frameworks (React/Vue) that bypass mutation observer
    setInterval(scan, 2000);

    // 2. Network Interception (XHR)
    var originalOpen = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (method, url) {
        if (typeof url === 'string') {
            var lower = url.toLowerCase();
            // Broader check for streaming manifests
            if (lower.includes('.m3u8') || lower.includes('.mp4') || lower.includes('manifest') || lower.includes('.flv')) {
                notifyVideoFound(url, "xhr");
            }
        }
        originalOpen.apply(this, arguments);
    };

    // 3. Network Interception (Fetch)
    var originalFetch = window.fetch;
    window.fetch = function (input, init) {
        var url = input;
        if (input instanceof Request) {
            url = input.url;
        }
        if (typeof url === 'string') {
            var lower = url.toLowerCase();
            if (lower.includes('.m3u8') || lower.includes('.mp4') || lower.includes('manifest') || lower.includes('.flv')) {
                notifyVideoFound(url, "fetch");
            }
        }
        return originalFetch.apply(this, arguments);
    };

})();
