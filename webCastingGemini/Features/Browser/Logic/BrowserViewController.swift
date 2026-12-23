import UIKit
import WebKit
import SwiftUI
import Combine

class BrowserViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {

    var webView: WKWebView!
    var viewModel: BrowserViewModel?
    private var cancellables = Set<AnyCancellable>()
    private var cachedUserAgent: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        setupWebView()
        setupBindings()

        // Load initial if available
        if let vm = viewModel, !vm.currentURLString.isEmpty, let url = URL(string: vm.currentURLString) {
            webView.load(URLRequest(url: url))
        }
    }

    func setupWebView() {
        view.backgroundColor = .black // Seamless blend

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        // Inject VideoDetector.js
        if let scriptPath = Bundle.main.path(forResource: "VideoDetector", ofType: "js"),
           let scriptSource = try? String(contentsOfFile: scriptPath, encoding: .utf8) {
            let userScript = WKUserScript(source: scriptSource, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            config.userContentController.addUserScript(userScript)
        } else {
            print("Error: VideoDetector.js not found")
        }

        config.userContentController.add(self, name: "videoHandler")
        webView = WKWebView(frame: .zero, configuration: config)

        // Only force iPad User Agent on Mac (Catalyst OR Designed for iPad)
        // This ensures meaningful HLS streams instead of Desktop BLOBS.
        var isMac: Bool = false
        #if targetEnvironment(macCatalyst)
        isMac = true
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac {
            isMac = true
        }
        #endif

        if isMac {
            // Force Mobile User Agent on Mac/Catalyst to ensure we get HLS (.m3u8) streams
            // instead of Desktop MSE/DASH blobs that are hard to detect/cast.
             let iPadUserAgent = "Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
             webView.customUserAgent = iPadUserAgent
             cachedUserAgent = iPadUserAgent
        }

        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), // Or top of view if fully immersive
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor) // Full height
        ])

        webView.addObserver(self, forKeyPath: #keyPath(WKWebView.estimatedProgress), options: .new, context: nil)
        webView.addObserver(self, forKeyPath: #keyPath(WKWebView.canGoBack), options: .new, context: nil)
        webView.addObserver(self, forKeyPath: #keyPath(WKWebView.canGoForward), options: .new, context: nil)
        webView.addObserver(self, forKeyPath: #keyPath(WKWebView.url), options: .new, context: nil)
        webView.addObserver(self, forKeyPath: #keyPath(WKWebView.title), options: .new, context: nil)
    }

    func setupBindings() {
        guard let viewModel = viewModel else { return }

        viewModel.actionSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] action in
                guard let self = self else { return }
                switch action {
                case .load(let url):
                    self.webView.load(URLRequest(url: url))
                case .goBack:
                    if self.webView.canGoBack { self.webView.goBack() }
                case .goForward:
                    if self.webView.canGoForward { self.webView.goForward() }
                case .reload:
                    self.webView.reload()
                case .pausePageMedia:
                    self.webView.pauseAllMediaPlayback(completionHandler: nil)
                case .stop:
                    self.webView.stopLoading()
                    self.viewModel?.isLoading = false
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - KVO

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
        guard let viewModel = viewModel else { return }

        DispatchQueue.main.async {
            switch keyPath {
            case "estimatedProgress":
                viewModel.estimatedProgress = self.webView.estimatedProgress
                viewModel.isLoading = self.webView.isLoading
            case "canGoBack":
                viewModel.canGoBack = self.webView.canGoBack
            case "canGoForward":
                viewModel.canGoForward = self.webView.canGoForward
            case "URL":
                 viewModel.urlDidChange(self.webView.url)
            case "title":
                viewModel.pageTitle = self.webView.title ?? ""
            default:
                break
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        viewModel?.isLoading = false
        viewModel?.didFinishLoading()
        // Cache the live UA for use in HEAD verification + proxy upstream requests.
        if cachedUserAgent == nil {
            webView.evaluateJavaScript("navigator.userAgent") { [weak self] result, _ in
                if let ua = result as? String { self?.cachedUserAgent = ua }
            }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        viewModel?.didStartNavigation()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        viewModel?.isLoading = false
        viewModel?.failure = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    // MARK: - Video Detection

    private struct Observation: Sendable {
        let primary: Bool
        let player: String
        let playing: Bool
        let ad: Bool
        let episode: String
        let duration: Double?
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "videoHandler", let body = message.body as? [String: Any] else { return }

        let kind = (body["kind"] as? String) ?? "video"
        let episode = String((body["episode"] as? String ?? "").prefix(40))
        if kind == "context" || kind == "route" {
            guard message.frameInfo.isMainFrame else { return }
            if kind == "route" { viewModel?.changeEpisode(episode) }
            else { viewModel?.updateContext(title: body["title"] as? String ?? "", episode: episode) }
            return
        }
        if kind == "time" {
            if let url = (body["url"] as? String).flatMap(URL.init(string:)), let time = body["time"] as? Double {
                viewModel?.recordPosition(time, for: url)
            }
            return
        }
        switch kind {
        #if DEBUG
        case "log":
            let level = (body["level"] as? String) ?? "log"
            let msg = (body["message"] as? String) ?? ""
            print("[WebView/\(level)] \(msg)")
        case "error":
            let msg = (body["message"] as? String) ?? ""
            let src = (body["source"] as? String) ?? ""
            let line = (body["line"] as? Int) ?? 0
            print("[WebView/ERROR] \(msg) at \(src):\(line)")
        #endif
        default:
            guard kind == "video" else { return }
            guard let urlString = body["url"] as? String, let url = URL(string: urlString) else { return }
            let title = message.frameInfo.isMainFrame ? (body["title"] as? String ?? "") : (webView.title ?? "")
            let duration = body["duration"] as? Double
            let observation = Observation(primary: body["primary"] as? Bool ?? false,
                                          player: String((body["player"] as? String ?? "").prefix(64)),
                                          playing: body["playing"] as? Bool ?? false,
                                          ad: body["ad"] as? Bool ?? false,
                                          episode: episode,
                                          duration: duration.flatMap { (0...8640000).contains($0) && $0 > 0 ? $0 : nil })
            let pageURL = (body["pageUrl"] as? String) ?? webView.url?.absoluteString
            let userAgent = (body["userAgent"] as? String) ?? cachedUserAgent
            let mime = (body["mime"] as? String) ?? ""
            verifyAndNotify(url: url,
                            pageTitle: title,
                            referer: pageURL,
                            userAgent: userAgent,
                            mimeHint: mime, observation: observation)
        }
    }

    private func verifyAndNotify(url: URL,
                         pageTitle: String,
                         referer: String?,
                         userAgent: String?,
                         mimeHint: String, observation: Observation) {
        guard ["https", "http"].contains(url.scheme), url.host != nil, !DetectedVideo.blocked(url),
              !["m4s","ts","vtt","aac","json"].contains(url.pathExtension.lowercased()) else { return }
        let generation = viewModel?.generation
        // Optimization: If it looks like HLS/MP4 (or the page already told us the MIME),
        // trust it without a HEAD request — many CDNs 403 a HEAD without correct Referer.
        let lowerURL = url.absoluteString.lowercased()
        let trustedExt = lowerURL.contains(".m3u8") || lowerURL.contains(".mpd")
            || lowerURL.contains(".mp4")
            || lowerURL.contains(".webm") || lowerURL.contains(".flv")
        let trustedMime = mimeHint.lowercased().contains("mpegurl")
            || mimeHint.lowercased().contains("mp4")
            || mimeHint.lowercased().contains("dash")
            || mimeHint.lowercased().hasPrefix("video/")
        if trustedExt || trustedMime {
            self.notify(validUrl: url, pageTitle: pageTitle, referer: referer, userAgent: userAgent, contentType: mimeHint, observation: observation, generation: generation)
            return
        }

        // HEAD verification — include Referer + UA so hot-link-protected CDNs respond.
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        if let r = referer { request.setValue(r, forHTTPHeaderField: "Referer") }
        if let ua = userAgent { request.setValue(ua, forHTTPHeaderField: "User-Agent") }
        request.timeoutInterval = 8.0

        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            guard let self = self else { return }
            guard let httpResponse = response as? HTTPURLResponse else { return }

            let contentType = (httpResponse.allHeaderFields["Content-Type"] as? String ?? "").lowercased()

            if contentType.contains("video") || contentType.contains("mpegurl") || contentType.contains("dash+xml") {
                self.notify(validUrl: url, pageTitle: pageTitle, referer: referer, userAgent: userAgent, contentType: contentType, observation: observation, generation: generation)
            }
        }.resume()
    }

    private func notify(validUrl: URL,
                        pageTitle: String,
                        referer: String?,
                        userAgent: String?,
                        contentType: String, observation: Observation, generation: UUID?) {
        DispatchQueue.main.async {
            guard self.viewModel?.generation == generation else { return }
            let resolvedTitle: String = {
                if !pageTitle.isEmpty { return pageTitle }
                return self.webView.title?.isEmpty == false ? self.webView.title! : String(localized: "Detected video")
            }()
            let lower = validUrl.absoluteString.lowercased()
            let quality: String
            if lower.contains(".m3u8") || contentType.contains("mpegurl") { quality = "HLS" }
            else if lower.contains(".mpd") || contentType.contains("dash+xml") { quality = "DASH" }
            else if lower.contains(".mp4") || contentType.contains("mp4") { quality = "MP4" }
            else { quality = "Auto" }

            var video = DetectedVideo(
                title: resolvedTitle,
                url: validUrl,
                quality: quality,
                isPreferred: lower.contains(".m3u8") || contentType.contains("mpegurl"),
                referer: referer,
                userAgent: userAgent
            )
            video.primary = observation.primary
            video.playing = observation.playing
            video.playerID = observation.player
            video.episode = observation.episode
            video.likelyAd = observation.ad
            video.observedDuration = observation.duration
            self.viewModel?.addDetectedVideo(video)
        }
    }

    deinit {
        webView?.removeObserver(self, forKeyPath: "estimatedProgress")
        webView?.removeObserver(self, forKeyPath: "canGoBack")
        webView?.removeObserver(self, forKeyPath: "canGoForward")
        webView?.removeObserver(self, forKeyPath: "URL")
        webView?.removeObserver(self, forKeyPath: "title")
    }
}

// MARK: - SwiftUI Bridge

struct BrowserView: UIViewControllerRepresentable {
    @ObservedObject var viewModel: BrowserViewModel

    func makeUIViewController(context: Context) -> BrowserViewController {
        let vc = BrowserViewController()
        vc.viewModel = viewModel
        return vc
    }

    func updateUIViewController(_ uiViewController: BrowserViewController, context: Context) {
        // We do not need to push updates manually, as the VM uses Combine subscribers in the VC.
        // However, if the VM reference changes, we might need to reset.
        if uiViewController.viewModel !== viewModel {
            uiViewController.viewModel = viewModel
            uiViewController.setupBindings()
        }
    }
}
