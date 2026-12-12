import PixShaftCore
import Security
import SwiftUI

struct Aria2View: View {
  @Environment(DownloadStore.self) private var store
  @Environment(AppPreferences.self) private var preferences
  let ids: Set<Int64>?
  @AppStorage("aria2Endpoint.v1") private var savedEndpoint = ""
  @AppStorage("downloadFilenameTemplate.v1") private var template = "{id}-p{page}"
  @State private var endpoint = ""
  @State private var token = ""
  @State private var selected: Set<Int64> = []
  @State private var sent: Set<String> = []
  @State private var operation: Task<Void, Never>?
  @State private var feedback: String?

  private var candidates: [ArtworkDownload] {
    guard let ids else { return store.downloads }
    return store.downloads.filter { ids.contains($0.id) }
  }

  var body: some View {
    Form {
      Section {
        TextField("aria2 RPC 地址", text: $endpoint)
          .textContentType(.URL)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        SecureField("RPC 密钥（可选）", text: $token)
          .textContentType(.password)
        Button("保存连接") { saveConnection() }
          .disabled(Aria2Client(endpoint: endpoint) == nil)
      } footer: {
        Text("可填写 HTTPS 地址，或使用 .local 主机访问局域网 aria2。默认路径为 /jsonrpc。")
      }
      Section("选择作品") {
        let allIDs = Set(candidates.map(\.id))
        let allSelected = !allIDs.isEmpty && allIDs.isSubset(of: selected)
        Button(allSelected ? "取消全选" : "全选", systemImage: allSelected ? "square" : "checkmark.square") {
          selected = allSelected ? [] : allIDs
        }
        .disabled(allIDs.isEmpty)
        ForEach(candidates) { item in
          Toggle(
            item.title,
            isOn: Binding(
              get: { selected.contains(item.id) },
              set: { value in
                if value { selected.insert(item.id) } else { selected.remove(item.id) }
              }))
        }
      }
      if let feedback {
        Text(feedback).font(.footnote).foregroundStyle(.secondary)
      }
    }
    .disabled(operation != nil)
    .navigationTitle("发送到 aria2")
    .safeAreaInset(edge: .bottom) {
      if operation != nil {
        HStack {
          ProgressView("发送下载任务…")
          Button("取消") { operation?.cancel() }
        }
        .padding(14)
      } else {
        Button("发送选中作品的原图任务") { send() }
          .buttonStyle(ShaftPrimaryButton())
          .disabled(selected.isEmpty || Aria2Client(endpoint: endpoint) == nil)
          .padding(12)
      }
    }
    .onAppear {
      endpoint = savedEndpoint
      if let rpc = Aria2Client(endpoint: savedEndpoint) { readSecret(for: rpc.endpoint) }
    }
    .onChange(of: endpoint) { old, new in
      let previous = Aria2Client(endpoint: old)?.endpoint
      let next = Aria2Client(endpoint: new)?.endpoint
      if previous != next {
        token = ""
        sent = []
        if let next { readSecret(for: next) }
      }
    }
    .onDisappear { operation?.cancel() }
  }

  private func readSecret(for endpoint: URL) {
    do {
      token = try EndpointKeychain.read(.aria2, account: endpoint.absoluteString)
    } catch { feedback = error.localizedDescription }
  }

  private func saveConnection() {
    guard let rpc = Aria2Client(endpoint: endpoint) else { return }
    do {
      try EndpointKeychain.write(token, service: .aria2, account: rpc.endpoint.absoluteString)
      savedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
      feedback = "连接设置已保存。"
    } catch {
      feedback = error.localizedDescription
    }
  }

  private func send() {
    guard operation == nil, let rpc = Aria2Client(endpoint: endpoint) else { return }
    let jobs = candidates.filter { selected.contains($0.id) }
      .flatMap { $0.aria2Jobs(template: template) }.filter { !sent.contains($0.id) }
    let token = token
    let route = preferences.imageRoute
    feedback = nil
    operation = Task {
      defer { operation = nil }
      var successes = 0
      var failures: [String] = []
      for job in jobs {
        if Task.isCancelled { break }
        do {
          _ = try await rpc.enqueue(job, token: token, imageRoute: route)
          sent.insert(job.id)
          successes += 1
        } catch {
          if Task.isCancelled { break }
          failures.append("\(job.filename) · \(error.localizedDescription)")
        }
      }
      let summary = "发送 \(successes) 项，\(failures.count) 项失败。"
      let details = failures.prefix(3).joined(separator: "\n")
      feedback = details.isEmpty ? summary : summary + "\n" + details
    }
  }
}

enum EndpointKeychain {
  enum Service: String {
    case aria2 = "org.pixshaft.ios.aria2"
    case webDAV = "org.pixshaft.ios.webdav"
    case cloudHistory = "org.pixshaft.ios.cloud-history"
    case plaza = "org.pixshaft.ios.plaza"
    case chat = "org.pixshaft.ios.chat"
  }

  static func read(_ service: Service, account: String) throws -> String {
    var query = item(service, account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let code = SecItemCopyMatching(query as CFDictionary, &result)
    if code == errSecItemNotFound { return "" }
    guard code == errSecSuccess else { throw KeychainError(code: code) }
    let data = result as? Data ?? Data()
    return String(decoding: data, as: UTF8.self)
  }

  static func write(_ secret: String, service: Service, account: String) throws {
    let query = item(service, account: account)
    if secret.isEmpty {
      let code = SecItemDelete(query as CFDictionary)
      guard code == errSecSuccess || code == errSecItemNotFound else {
        throw KeychainError(code: code)
      }
      return
    }
    let bytes = Data(secret.utf8)
    let changes = [kSecValueData as String: bytes]
    let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    if status == errSecSuccess { return }
    guard status == errSecItemNotFound else { throw KeychainError(code: status) }
    var newItem = query
    newItem[kSecValueData as String] = bytes
    newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let code = SecItemAdd(newItem as CFDictionary, nil)
    guard code == errSecSuccess else { throw KeychainError(code: code) }
  }

  private static func item(_ service: Service, account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service.rawValue,
      kSecAttrAccount as String: account,
    ]
  }

  private struct KeychainError: LocalizedError {
    let code: OSStatus
    var errorDescription: String? { "无法访问钥匙串中的服务凭据（\(code)）。" }
  }
}
