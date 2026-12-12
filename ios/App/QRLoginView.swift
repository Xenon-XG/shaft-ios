import CoreImage.CIFilterBuiltins
import PixShaftCore
import SwiftUI
import UIKit

struct QRLoginView: View {
  @Environment(SessionStore.self) private var session
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scene
  @AppStorage("shaftQRLoginEndpoint.v1") private var savedEndpoint = ""
  @State private var endpoint = ""
  @State private var signingKey = ""
  @FocusState private var editing: Bool
  @State private var attempt: UUID?
  @State private var active: ShaftQRLogin.Session?
  @State private var qr: UIImage?
  @State private var scannedBy: String?
  @State private var remaining = 0
  @State private var approval: ShaftAccountImport.Account?
  @State private var verifying = false
  @State private var feedback: String?

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        if let approval, let user = approval.user {
          identity(user)
        } else if let active {
          challenge(active)
        } else if attempt != nil {
          ProgressView("正在申请登录码…").padding(.top, 50)
        } else {
          instructions
        }
        if let feedback {
          Label(feedback, systemImage: "exclamationmark.circle")
            .font(.callout).foregroundStyle(.secondary)
        }
        if attempt != nil || approval != nil {
          Button("取消登录", role: .cancel) { clear() }.frame(minHeight: 44)
            .disabled(verifying)
        }
      }
      .frame(maxWidth: 480).frame(maxWidth: .infinity).padding(20)
    }
    .background(ShaftTheme.background)
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle("扫码或 PIN 登录")
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(verifying)
    .onAppear { if endpoint.isEmpty { endpoint = savedEndpoint } }
    .task(id: attempt) {
      if let attempt, let login = ShaftQRLogin(endpoint: endpoint, signingKey: signingKey) {
        await pair(login, id: attempt)
      }
    }
    .task(id: verifying) {
      if verifying, let approval { await verify(approval) }
    }
    .onDisappear {
      clear()
      signingKey = ""
    }
    .onChange(of: scene) {
      if scene == .background && !verifying { clear() }
    }
  }

  private var instructions: some View {
    VStack(spacing: 16) {
      Image(systemName: "qrcode").font(.largeTitle)
        .padding(20).foregroundStyle(.tint).background(ShaftTheme.placeholder, in: Circle())
      Text("让另一台设备授权登录").font(.title2.bold())
      Text("在这里生成登录码。用已登录的新版 Android Shaft 扫码，或在旧设备输入八位 PIN，核对设备后确认授权。")
        .foregroundStyle(.secondary)
      if session.canSignIn {
        VStack(alignment: .leading, spacing: 10) {
          Text("Shaft 登录服务").font(.headline)
          TextField("https://", text: $endpoint)
            .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
            .focused($editing)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Shaft 服务地址")
          Text("填写与旧设备相同、支持扫码登录的 HTTPS 服务地址。请仅使用可信的服务。")
            .font(.footnote).foregroundStyle(.secondary)
          DisclosureGroup("服务要求签名时填写") {
            SecureField("服务方提供的签名密钥", text: $signingKey)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
              .textFieldStyle(.roundedBorder).padding(.top, 8)
            Text("密钥只在本页使用，离开后清除。").font(.footnote).foregroundStyle(.secondary)
          }
        }
        Button("生成登录码", systemImage: "qrcode") {
          editing = false
          guard ShaftQRLogin(endpoint: endpoint, signingKey: signingKey) != nil else {
            feedback = "请检查 HTTPS 服务地址和可选的签名密钥。地址中不能包含密码或查询参数。"
            return
          }
          feedback = nil
          attempt = UUID()
        }
        .buttonStyle(ShaftPrimaryButton())
      } else {
        Text("接收授权后需要向 Pixiv 验证账号。请先设置与旧设备匹配的 Pixiv 登录配置。")
          .font(.callout).foregroundStyle(.secondary)
        NavigationLink { PixivLoginSettingsView() } label: {
          Label("设置 Pixiv 登录配置", systemImage: "key")
        }
        .buttonStyle(ShaftPrimaryButton())
        .accessibilityIdentifier("qrLogin.configure")
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private func challenge(_ active: ShaftQRLogin.Session) -> some View {
    VStack(spacing: 14) {
      if let scannedBy {
        Label("等待旧设备确认", systemImage: "iphone.and.arrow.forward").font(.title2.bold())
        Text(scannedBy).multilineTextAlignment(.center).privacySensitive()
        Text("如果这不是你的账号，请取消登录。").foregroundStyle(.secondary)
      } else {
        Text("用旧设备上的 Shaft 扫码").font(.headline)
        if let qr {
          Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
            .frame(maxWidth: 226).padding(18).background(.white, in: RoundedRectangle(cornerRadius: 18))
            .accessibilityLabel("一次性登录二维码").privacySensitive()
        }
        Text("也可以在旧设备上输入 PIN").foregroundStyle(.secondary)
        Text("\(active.pinCode.prefix(4)) \(active.pinCode.suffix(4))")
          .font(.largeTitle.bold().monospacedDigit()).foregroundStyle(.tint)
          .accessibilityLabel(active.pinCode.map(String.init).joined(separator: " ")).privacySensitive()
        Text("请勿向他人展示二维码或 PIN。").font(.footnote)
      }
      Text("剩余 \(remaining) 秒").font(.subheadline.monospacedDigit())
        .foregroundStyle(.secondary)
    }
    .task {
      while !Task.isCancelled {
        let seconds = await active.remainingSeconds
        guard !Task.isCancelled else { return }
        remaining = seconds
        guard seconds > 0 else { return }
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  private func identity(_ user: PixivTokens.User) -> some View {
    VStack(spacing: 14) {
      Label("旧设备已授权", systemImage: "checkmark.shield").font(.headline)
      if !user.name.isEmpty { Text(user.name).font(.title2.bold()) }
      Text("Pixiv ID \(String(user.id))").foregroundStyle(.secondary)
      if verifying {
        ProgressView("正在向 Pixiv 验证账号…")
      } else {
        Button("登录此账号", systemImage: "person.crop.circle.badge.checkmark") {
          feedback = nil
          verifying = true
        }
        .buttonStyle(ShaftPrimaryButton())
      }
    }
    .privacySensitive()
  }

  private func clear() {
    attempt = nil
    active = nil
    qr = nil
    scannedBy = nil
    approval = nil
    verifying = false
    feedback = nil
  }

  private func pair(_ login: ShaftQRLogin, id: UUID) async {
    do {
      let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
      let target = try await login.create(deviceName: UIDevice.current.model, appVersion: version)
      defer { Task { await target.cancel() } }
      let seconds = await target.remainingSeconds
      guard !Task.isCancelled, id == attempt else { return }
      savedEndpoint = login.endpoint.absoluteString
      remaining = seconds
      qr = Self.render(target.qrText)
      active = target
      while true {
        try await Task.sleep(for: target.pollInterval)
        let outcome = try await target.poll()
        guard !Task.isCancelled, id == attempt else { return }
        switch outcome {
        case .pending: continue
        case .scanned(let uid, let name, let device):
          scannedBy = [name, "Pixiv ID \(uid)", device].filter { !$0.isEmpty }.joined(separator: "\n")
          continue
        case .approved(let account):
          guard account.user != nil else { throw ShaftQRLogin.Failure.invalidResponse }
          clear()
          approval = account
        case .rejected:
          clear()
          feedback = "旧设备已拒绝登录。"
        case .expired:
          clear()
          feedback = "登录码已过期，请重新生成。"
        }
        return
      }
    } catch {
      guard !Task.isCancelled, id == attempt else { return }
      clear()
      feedback = (error as? ShaftQRLogin.Failure)?.errorDescription ?? "暂时无法连接登录服务，请检查网络和服务地址后重试。"
    }
  }

  private func verify(_ account: ShaftAccountImport.Account) async {
    guard let uid = account.user?.id else { return }
    let success = await session.restoreAccount(account, activate: true)
    guard !Task.isCancelled else { return }
    verifying = false
    guard success else {
      feedback = session.errorMessage ?? "无法向 Pixiv 验证账号，请检查登录配置后重试。"
      return
    }
    let queued = session.pendingImports.accounts.filter { $0.user?.id == uid }
    do { try session.forgetImports(Set(queued.map(\.id))) }
    catch {
      clear()
      feedback = "已保存账号，待恢复记录未能清理。请返回「导入与迁移」检查。"
      return
    }
    dismiss()
  }

  private static func render(_ value: String) -> UIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(value.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage,
          let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
    return UIImage(cgImage: image)
  }
}
