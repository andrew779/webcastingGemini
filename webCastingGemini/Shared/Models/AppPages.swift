import Foundation

enum AppPages {
    private static let root = "https://andrew779.github.io/webcastingGemini/"
    private static var chinese: Bool { Bundle.main.preferredLocalizations.first == "zh-Hans" }

    static var sample: String { root + (chinese ? "sample-zh.html" : "sample.html") }
    static var support: String { root + (chinese ? "support.html" : "support-en.html") }
    static var privacy: String { root + (chinese ? "privacy.html" : "privacy-en.html") }
    static func isSample(_ address: String) -> Bool {
        address == root + "sample.html" || address == root + "sample-zh.html"
    }
    static func isSampleMedia(_ url: URL) -> Bool {
        url.absoluteString == root + "orbit.mp4"
    }
}
