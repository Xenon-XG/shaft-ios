import Darwin
import ImageIO
import PixShaftCore
import SwiftUI

struct NetworkSettingsView: View {
  @Environment(AppPreferences.self) private var preferences
  @State private var proxyDraft = ""

  var body: some View {
    @Bindable var preferences = preferences
    Form {
      Section {
        Picker("图片来源", selection: $preferences.imageSource) {
          ForEach(AppImageSource.allCases) { source in
            Text(source.rawValue).tag(source)
          }
        }
        if preferences.imageSource == .custom {
          TextField("反代地址（HTTPS）", text: $proxyDraft)
            .textContentType(.URL)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          Button("保存反代地址") {
            preferences.imageProxy = proxyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
          }
          .disabled(!validProxy || proxyDraft == preferences.imageProxy)
          if !proxyDraft.isEmpty, !validProxy {
            Text("请输入 HTTPS 基础地址。可指定路径前缀。")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
        }
      } footer: {
        Text("选择镜像或自定义反代后，Pixiv 图片和动图会从该服务器加载。")
      }
      Section {
        NavigationLink("网络诊断") { NetworkDiagnosticsView() }
      }
    }
    .navigationTitle("网络")
    .onAppear { proxyDraft = preferences.imageProxy }
  }

  private var validProxy: Bool { PixivImageRoute(proxyURL: proxyDraft) != nil }
}

private struct NetworkDiagnosticsView: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @State private var results: [Diagnostic: CheckResult] = [:]
  @State private var run = 0
  @State private var running = false

  var body: some View {
    List {
      ForEach(Diagnostic.allCases) { check in
        VStack(alignment: .leading, spacing: 7) {
          HStack {
            Text(check.rawValue).font(.headline)
            Spacer()
            if let result = results[check] {
              Image(systemName: result.success ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(result.success ? Color.green : Color.orange)
                .accessibilityLabel(result.success ? "成功" : "失败")
            } else if running {
              ProgressView().accessibilityLabel("检查中")
            }
          }
          if let result = results[check] {
            Text(result.message)
              .font(.footnote)
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
          }
        }
        .padding(.vertical, 4)
      }
    }
    .navigationTitle("网络诊断")
    .toolbar {
      Button("开始检查") { run &+= 1 }.disabled(running)
    }
    .task(id: run) {
      guard run != 0 else { return }
      running = true
      results = [:]
      defer { running = false }
      let client = session.client
      let route = preferences.imageRoute
      await withTaskGroup(of: (Diagnostic, CheckResult).self) { group in
        for check in Diagnostic.allCases {
          group.addTask { (check, await check.perform(client: client, route: route)) }
        }
        for await (check, result) in group where !Task.isCancelled {
          results[check] = result
        }
      }
    }
  }
}

private struct CheckResult: Sendable {
  let success: Bool
  let message: String
}

private enum Diagnostic: String, CaseIterable, Identifiable, Sendable {
  case dns = "DNS 解析"
  case app = "Pixiv App API"
  case web = "Pixiv 网页接口"
  case image = "图片下载"
  case fanbox = "FANBOX 公开接口"

  var id: Self { self }

  func perform(client: PixivClient, route: PixivImageRoute) async -> CheckResult {
    let start = ContinuousClock.now
    do {
      let detail: String
      switch self {
      case .dns:
        let hosts = ["app-api.pixiv.net", "www.pixiv.net", route.host]
        let lookup = Task.detached(priority: .utility) { try hosts.map(Self.resolve) }
        let resolved = try await lookup.value
        return CheckResult(success: true, message: resolved.joined(separator: "\n"))
      case .app:
        let feed = try await client.feed(.recommendations)
        detail = "加载了 \(feed.items.count) 个访客推荐作品"
      case .web:
        let feed = try await client.feed(.ranking(.daily))
        detail = "加载了 \(feed.items.count) 个日榜作品"
      case .image:
        let source = URL(
          string:
            "https://i.pximg.net/c/540x540_10_webp/img-master/img/2019/04/14/20/24/04/74202270_p0_square1200.jpg"
        )!
        let data = try await client.image(at: source, route: route)
        guard CGImageSourceCreateWithData(data as CFData, nil) != nil else {
          throw PixivError.unexpectedResponse
        }
        detail = "\(route.host) · \(data.count.formatted(.byteCount(style: .file)))"
      case .fanbox:
        let entries = try await client.fanboxRecommendations()
        detail = "加载了 \(entries.count) 位推荐创作者"
      }
      let elapsed = start.duration(to: .now).components
      let millis = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
      return CheckResult(success: true, message: "\(detail) · \(millis) ms")
    } catch {
      return CheckResult(success: false, message: error.localizedDescription)
    }
  }

  private static func resolve(_ host: String) throws -> String {
    var records: UnsafeMutablePointer<addrinfo>?
    let status = getaddrinfo(host, nil, nil, &records)
    guard status == 0, let records else {
      throw DNSFailure(host: host, message: String(cString: gai_strerror(status)))
    }
    defer { freeaddrinfo(records) }
    var current: UnsafeMutablePointer<addrinfo>? = records
    var addresses = Set<String>()
    while let entry = current {
      let item = entry.pointee
      var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let length = socklen_t(buffer.count)
      if getnameinfo(item.ai_addr, item.ai_addrlen, &buffer, length, nil, 0, NI_NUMERICHOST) == 0 {
        let address = String(
          decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        addresses.insert(address)
      }
      current = item.ai_next
    }
    guard !addresses.isEmpty else { throw DNSFailure(host: host, message: "没有返回 IP 地址") }
    return "\(host) · \(addresses.sorted().joined(separator: "、"))"
  }

  private struct DNSFailure: LocalizedError {
    let host: String
    let message: String

    var errorDescription: String? { "\(host) · \(message)" }
  }
}
