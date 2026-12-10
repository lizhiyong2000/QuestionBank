//
//  LaTeXPreviewView.swift
//  QuestionBank
//
//  WKWebView 承载离线 MathJax 预览。
//

import SwiftUI
import WebKit

struct LaTeXPreviewView: NSViewRepresentable {
    var html: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = .textBackgroundColor
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        context.coordinator.pendingHTML = html

        if let url = Bundle.main.url(forResource: "preview", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.loadHTMLString(
                "<html><body style=\"font-family:-apple-system;padding:20px;color:#888\">预览资源缺失，请重新构建应用。</body></html>",
                baseURL: nil
            )
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(html)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        private var isReady = false
        var pendingHTML: String?
        private var lastRenderedHTML: String?

        func update(_ html: String) {
            pendingHTML = html
            guard isReady, html != lastRenderedHTML else { return }
            render(html)
        }

        private func render(_ html: String) {
            guard let webView,
                  let data = try? JSONEncoder().encode(html),
                  let literal = String(data: data, encoding: .utf8) else { return }
            lastRenderedHTML = html
            webView.evaluateJavaScript("window.setContent(\(literal));")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = true
            if let pendingHTML {
                render(pendingHTML)
            }
        }
    }
}
