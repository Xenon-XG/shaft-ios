import Foundation

#if canImport(FoundationXML)
  import FoundationXML
#endif

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct WebDAVLocation: Equatable, Sendable {
  public let root: URL
  public let folder: String
  fileprivate let folders: [String]

  public init?(endpoint: String, folder: String) {
    guard
      var components = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
      components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
      components.user == nil, components.password == nil, components.query == nil,
      components.fragment == nil, (1...65_535).contains(components.port ?? 443)
    else { return nil }
    let folders = folder.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard !folders.isEmpty, folders.allSatisfy(Self.allowsComponent),
      components.path.split(separator: "/").allSatisfy({ Self.allowsComponent(String($0)) })
    else { return nil }
    components.scheme = "https"
    if !components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath += "/" }
    guard let root = components.url else { return nil }
    self.root = root
    self.folders = folders
    self.folder = folders.joined(separator: "/")
  }

  fileprivate static func allowsComponent(_ segment: String) -> Bool {
    !segment.isEmpty && segment != "." && segment != ".." && !segment.contains("/")
      && !segment.contains("\\") && segment.rangeOfCharacter(from: .controlCharacters) == nil
  }
}

public struct WebDAVBackupFile: Hashable, Identifiable, Sendable {
  public let name: String
  public let date: Date
  public let bytes: Int64?
  public var id: String { name }

  fileprivate init?(name: String, bytes: Int64?) {
    guard WebDAVLocation.allowsComponent(name),
      name.range(
        of: #"^(?:Pix)?Shaft-Backup_\d{8}T\d{6}(?:\d{3})?Z_.+\.json(?:\.gz)?$"#,
        options: .regularExpression) != nil
    else { return nil }
    let stamp = String(name.split(separator: "_", maxSplits: 2)[1])
    guard let date = Self.clock(milliseconds: stamp.count == 19).date(from: stamp) else { return nil }
    self.name = name
    self.date = date
    self.bytes = bytes
  }

  fileprivate static func clock(milliseconds: Bool) -> DateFormatter {
    let clock = DateFormatter()
    clock.locale = Locale(identifier: "en_US_POSIX")
    clock.timeZone = TimeZone(secondsFromGMT: 0)
    clock.dateFormat = milliseconds ? "yyyyMMdd'T'HHmmssSSS'Z'" : "yyyyMMdd'T'HHmmss'Z'"
    return clock
  }
}

public struct WebDAVBackupClient: Sendable {
  public let location: WebDAVLocation
  private let authorization: String?
  private let transport: PixivClient
  private let unmeteredNetworkOnly: Bool

  public init(
    location: WebDAVLocation, username: String, password: String,
    transport: PixivClient = PixivClient(), unmeteredNetworkOnly: Bool = false
  ) {
    self.location = location
    self.transport = transport
    self.unmeteredNetworkOnly = unmeteredNetworkOnly
    authorization = username.isEmpty
      ? nil : "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
  }

  public func checkConnection() async throws {
    let (data, status) = try await properties(at: location.root, depth: 0)
    _ = try listing(data, status: status)
  }

  public func backups() async throws -> [WebDAVBackupFile] {
    let folder = directory(location.folders)
    let (data, status) = try await properties(at: folder, depth: 1)
    if status == 404 { return [] }
    var found: [String: WebDAVBackupFile] = [:]
    for item in try listing(data, status: status) where !item.isCollection {
      guard let url = URL(string: item.href, relativeTo: folder)?.absoluteURL,
        url.scheme == folder.scheme, url.host == folder.host, url.port == folder.port,
        url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
        url.pathComponents.dropLast().elementsEqual(folder.pathComponents),
        let file = WebDAVBackupFile(name: url.lastPathComponent, bytes: item.bytes)
      else { continue }
      found[file.name] = file
    }
    return found.values.sorted {
      $0.date == $1.date ? $0.name < $1.name : $0.date > $1.date
    }
  }

  public func upload(_ backup: ShaftBackup, unlessPresent previousName: String? = nil) async throws
    -> String
  {
    if let previousName, try await backups().contains(where: { $0.name == previousName }) {
      return previousName
    }
    let bytes = try backup.encode(compressed: true)
    for index in location.folders.indices {
      let folder = directory(location.folders.prefix(through: index))
      let (_, status) = try await send("MKCOL", to: folder)
      if status != 405 { try requireSuccess(status) }
    }
    let stamp = WebDAVBackupFile.clock(milliseconds: true).string(from: .now)
    let unique = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let name = "PixShaft-Backup_\(stamp)_iOS_\(unique).json.gz"
    let url = directory(location.folders).appending(path: name, directoryHint: .notDirectory)
    let (_, status) = try await send(
      "PUT", to: url, body: bytes,
      headers: ["Content-Type": "application/gzip", "If-None-Match": "*"])
    try requireSuccess(status)
    return name
  }

  public func download(_ file: WebDAVBackupFile) async throws -> ShaftBackup {
    if let bytes = file.bytes, bytes > GzipBackup.maximumSize { throw ShaftBackupError.tooLarge }
    let url = directory(location.folders).appending(path: file.name, directoryHint: .notDirectory)
    let (data, status) = try await send("GET", to: url)
    try requireSuccess(status)
    return try ShaftBackup.read(data)
  }

  private func directory(_ folders: some Sequence<String>) -> URL {
    folders.reduce(location.root) { $0.appending(path: $1, directoryHint: .isDirectory) }
  }

  private func properties(at url: URL, depth: Int) async throws -> (Data, Int) {
    let xml = #"<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/></d:prop></d:propfind>"#
    return try await send(
      "PROPFIND", to: url, body: Data(xml.utf8),
      headers: ["Depth": String(depth), "Content-Type": "application/xml; charset=utf-8"])
  }

  private func send(
    _ method: String, to url: URL, body: Data? = nil, headers: [String: String] = [:]
  ) async throws -> (Data, Int) {
    try Task.checkCancellation()
    var request = URLRequest(url: url, timeoutInterval: 60)
    request.httpMethod = method
    request.httpBody = body
    if unmeteredNetworkOnly {
      request.allowsCellularAccess = false
      #if canImport(Darwin)
        request.allowsExpensiveNetworkAccess = false
        request.allowsConstrainedNetworkAccess = false
      #endif
    }
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
    for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
    let (bytes, response) = try await transport.httpResponse(for: request)
    return (bytes, response.statusCode)
  }

  private func requireSuccess(_ status: Int) throws {
    guard (200..<300).contains(status) else { throw Failure.http(status) }
  }

  private func listing(_ data: Data, status: Int) throws -> [WebDAVResponse] {
    try requireSuccess(status)
    guard status == 207 else { throw Failure.malformed }
    let reader = WebDAVMultistatus()
    let parser = XMLParser(data: data)
    parser.delegate = reader
    parser.shouldProcessNamespaces = true
    parser.shouldResolveExternalEntities = false
    guard parser.parse(), reader.isMultistatus else { throw Failure.malformed }
    return reader.responses
  }

  private enum Failure: LocalizedError {
    case malformed
    case http(Int)

    var errorDescription: String? {
      switch self {
      case .malformed: "服务器未返回有效的 WebDAV 列表。"
      case .http(401), .http(403): "WebDAV 认证失败，请检查用户名、应用密码和目录权限。"
      case .http(let status): "WebDAV 请求失败（HTTP \(status)）。"
      }
    }
  }
}

private struct WebDAVResponse {
  var href = ""
  var bytes: Int64?
  var isCollection = false
}

private final class WebDAVMultistatus: NSObject, XMLParserDelegate {
  private(set) var isMultistatus = false
  private(set) var responses: [WebDAVResponse] = []
  private var depth = 0
  private var item: WebDAVResponse?
  private var text = ""

  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    depth += 1
    guard namespaceURI == "DAV:" else { return }
    if depth == 1 { isMultistatus = elementName == "multistatus" }
    if depth == 2, elementName == "response" { item = WebDAVResponse() }
    if elementName == "collection" { item?.isCollection = true }
    if elementName == "href" || elementName == "getcontentlength" { text = "" }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

  func parser(
    _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
    qualifiedName: String?
  ) {
    defer { depth -= 1 }
    guard namespaceURI == "DAV:" else { return }
    if depth == 3, elementName == "href" {
      item?.href = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if elementName == "getcontentlength" {
      item?.bytes = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    if depth == 2, elementName == "response", let item, !item.href.isEmpty {
      responses.append(item)
      self.item = nil
    }
  }
}
