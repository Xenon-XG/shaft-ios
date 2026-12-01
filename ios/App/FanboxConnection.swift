import Foundation
import Observation
import PixShaftCore
import SwiftUI
import WebKit

@MainActor
@Observable
final class FanboxConnection {
  let websiteData = WKWebsiteDataStore(
    forIdentifier: UUID(uuidString: "C115A5E0-06B2-4F39-B06D-AF7B9C1015EE")!)
  private(set) var access: FanboxAccess?
  private(set) var revision = UUID()
  private(set) var clearing = false

  func reload() async {
    guard !clearing else { return }
    let current = revision
    let cookies: [HTTPCookie] = await withCheckedContinuation { result in
      websiteData.httpCookieStore.getAllCookies { result.resume(returning: $0) }
    }
    guard !Task.isCancelled, revision == current, !clearing else { return }
    let cookie = cookies.first { cookie in
      let domain = cookie.domain.lowercased()
      return cookie.name == "FANBOXSESSID" && cookie.isSecure && cookie.path == "/"
        && (domain == ".fanbox.cc" || domain == "api.fanbox.cc")
        && (cookie.expiresDate.map { $0 > .now } ?? true)
    }
    let updated = cookie.flatMap { FanboxAccess(sessionCookieValue: $0.value) }
    if updated != access {
      access = updated
      revision = UUID()
    }
  }

  func signOut() async {
    guard !clearing else { return }
    clearing = true
    access = nil
    revision = UUID()
    await withCheckedContinuation { (result: CheckedContinuation<Void, Never>) in
      websiteData.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
        result.resume()
      }
    }
    clearing = false
  }
}

struct FanboxLoginSheet: View {
  @Environment(\.dismiss) private var dismiss
  let websiteData: WKWebsiteDataStore
  @State private var error: String?
  @State private var retry = 0

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if let error {
          HStack {
            Text(error).font(.footnote)
            Spacer()
            Button("重试") {
              self.error = nil
              retry += 1
            }
          }
          .padding(12)
        }
        FanboxLoginBrowser(websiteData: websiteData) { error = $0 }
          .id(retry)
      }
      .navigationTitle("登录 FANBOX")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
  }
}

private struct FanboxLoginBrowser: UIViewRepresentable {
  let websiteData: WKWebsiteDataStore
  let report: (String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(report: report) }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = websiteData
    let browser = WKWebView(frame: .zero, configuration: configuration)
    browser.navigationDelegate = context.coordinator
    if let url = URL(string: "https://www.fanbox.cc/login") {
      browser.load(URLRequest(url: url))
    }
    return browser
  }

  func updateUIView(_ uiView: WKWebView, context: Context) {}

  final class Coordinator: NSObject, WKNavigationDelegate {
    private let report: (String) -> Void

    init(report: @escaping (String) -> Void) { self.report = report }

    func webView(
      _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      if navigationAction.targetFrame?.isMainFrame == false {
        decisionHandler(.allow)
        return
      }
      let officialHosts = ["www.fanbox.cc", "fanbox.cc", "accounts.pixiv.net", "www.pixiv.net"]
      guard let url = navigationAction.request.url, let host = url.host?.lowercased(),
        officialHosts.contains(host), url.scheme == "https", url.user == nil, url.password == nil,
        url.port == nil || url.port == 443
      else {
        decisionHandler(.cancel)
        report("请在 FANBOX 或 Pixiv 官方页面完成登录。")
        return
      }
      if navigationAction.targetFrame == nil {
        decisionHandler(.cancel)
        webView.load(navigationAction.request)
      } else {
        decisionHandler(.allow)
      }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
      guard (error as? URLError)?.code != .cancelled else { return }
      report(error.localizedDescription)
    }
  }
}
