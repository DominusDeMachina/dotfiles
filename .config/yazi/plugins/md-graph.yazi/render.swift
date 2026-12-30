import AppKit
import WebKit

// Вход: локальный файл, префикс кэша, размер PNG, масштаб экрана и номер страницы с нуля.
let args = CommandLine.arguments
func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
let folder = URL(fileURLWithPath: args[0]).deletingLastPathComponent()
@MainActor func resource(_ name: String) throws -> String {
    try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
}

@MainActor final class Renderer: NSObject, WKNavigationDelegate {
    let view: WKWebView
    let source: String
    let width: Int
    let index: Int
    init(_ text: String) throws {
        guard let width = Int(args[3]), let height = Int(args[4]),
              let scale = Double(args[5]), let index = Int(args[6]), index >= 0,
              (100...4096).contains(width), (120...4096).contains(height),
              (1...3).contains(scale) else { stop("Invalid preview geometry") }
        self.width = width
        self.index = index
        source = text
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        var scripts = ["vendor/markdown-it.js", "vendor/highlight.js"]
        if text.localizedCaseInsensitiveContains("mermaid") { scripts.append("vendor/mermaid.js") }
        for file in scripts + ["preview.js"] {
            config.userContentController.addUserScript(WKUserScript(
                source: try resource(file), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let size = CGRect(x: 0, y: 0, width: floor(Double(width) / scale), height: floor(Double(height) / scale))
        view = WKWebView(frame: size, configuration: config)
        super.init()
        view.navigationDelegate = self
        // Документ загружается как данные. Скрипты и сетевые обращения из разметки запрещены.
        view.loadHTMLString("""
            <!doctype html><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
            <style>\(try resource("preview.css"))</style>
            <div id="viewport"><main></main></div><footer></footer>
            """, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                let value: Any? = try await view.callAsyncJavaScript(
                    "return await layout(markdown)", arguments: ["markdown": source], in: nil, contentWorld: .page)
                guard let count = value as? Int, count >= 1 else { stop("Invalid page count") }
                // Готовим максимум две страницы, без снимка документа целиком.
                if index < count {
                    for page in index ..< min(index + 2, count) {
                        try await capture(page, count)
                    }
                }
                let end = URL(fileURLWithPath: args[2] + "-\(count).end")
                if !FileManager.default.fileExists(atPath: end.path) {
                    try Data().write(to: end, options: .atomic)
                }
                print(count)
                exit(0)
            } catch { stop(String(describing: error)) }
        }
    }

    func capture(_ page: Int, _ count: Int) async throws {
        let path = URL(fileURLWithPath: args[2] + "-\(page).png")
        let _: Any? = try await view.callAsyncJavaScript("showPage(page, count)",
            arguments: ["page": page, "count": count], in: nil, contentWorld: .page)
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(width) / (NSScreen.main?.backingScaleFactor ?? 1))
        let image = try await view.takeSnapshot(configuration: config)
        guard let raster = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: raster).representation(using: .png, properties: [:])
        else { stop("Cannot encode PNG") }
        try png.write(to: path, options: .atomic)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { stop("WebKit stopped") }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        stop(error.localizedDescription)
    }
}

guard args.count == 7 else { stop("Missing arguments") }
umask(0o077)
alarm(12)
do {
    let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: args[1]))
    let data = try input.read(upToCount: 2_097_153) ?? Data()
    try input.close()
    guard data.count <= 2_097_152, let source = String(data: data, encoding: .utf8) else {
        stop("Expected UTF-8 Markdown up to 2 MiB")
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let renderer = try Renderer(source)
    withExtendedLifetime(renderer) { app.run() }
} catch { stop(error.localizedDescription) }
