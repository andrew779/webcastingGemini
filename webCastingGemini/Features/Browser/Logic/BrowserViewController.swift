import UIKit
import WebKit
import SwiftUI
import Combine

class BrowserViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {
    
    var webView: WKWebView!
    var viewModel: BrowserViewModel?
    private var cancellables = Set<AnyCancellable>()
    
    override func viewDidLoad() {
        super.viewDidLoad()
        setupWebView()
        setupBindings()
        
        // Load initial if available
        if let vm = viewModel, let url = URL(string: vm.currentURLString) {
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
                case .stop:
                    self.webView.stopLoading()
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
                viewModel.pageTitle = self.webView.title ?? "New Tab"
            default:
                break
            }
        }
    }
    
    // MARK: - WKNavigationDelegate
    
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        viewModel?.isLoading = false
        viewModel?.didFinishLoading()
    }
    
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        viewModel?.didStartNavigation()
    }
    
    // MARK: - Video Detection
    
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "videoHandler", let body = message.body as? [String: Any] {
            if let urlString = body["url"] as? String, let url = URL(string: urlString) {
                verifyAndNotify(url: url)
            }
        }
    }
    
    func verifyAndNotify(url: URL) {
        // Optimization: If it looks like HLS/MP4, trust it to avoid "Referer" 403 blocks.
        if url.pathExtension.lowercased() == "m3u8" || url.pathExtension.lowercased() == "mp4" {
            self.fetchTitleAndNotify(validUrl: url)
            return
        }
        
        // Simple HEAD verification for unknown blobs/urls
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        
        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            guard let self = self else { return }
            guard let httpResponse = response as? HTTPURLResponse else { return }
            
            let contentType = (httpResponse.allHeaderFields["Content-Type"] as? String ?? "").lowercased()
            
            // Logic: Is it valid video content?
            if contentType.contains("video") || contentType.contains("mpegurl") {
                self.fetchTitleAndNotify(validUrl: url)
            }
        }.resume()
    }
    
    func fetchTitleAndNotify(validUrl: URL) {
        DispatchQueue.main.async {
            self.webView.evaluateJavaScript("document.title") { (result, error) in
                let pageTitle = (result as? String) ?? "Detected Video"
                
                let video = DetectedVideo(
                    title: pageTitle,
                    url: validUrl,
                    quality: "Auto",
                    isPreferred: validUrl.absoluteString.contains(".m3u8")
                )
                self.viewModel?.addDetectedVideo(video)
            }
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
