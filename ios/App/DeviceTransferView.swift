import PixShaftCore
import SwiftUI

struct DeviceTransferView: View {
  @Environment(SessionStore.self) private var session
  @Environment(WebDAVAutomaticBackup.self) private var backups
  @State private var scanning = false
  @State private var code: ShaftTransferCode?
  @State private var progress: ShaftTransferProgress?
  @State private var failure: String?
  @State private var finished = false
  @State private var active = false

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        if finished {
          ShaftStatus(title: "已接收旧设备资料", icon: "checkmark.circle.fill",
                      message: "已合并到本机，可以返回「我的」查看。")
        } else if let owner = session.user?.id {
          if let progress {
            transferStatus(progress)
          } else {
            instructions(owner: owner)
          }
        } else {
          ShaftSignInPrompt(title: "请先登录旧设备上的 Pixiv 账号", icon: "person.crop.circle")
        }
      }
      .padding(20).frame(maxWidth: 580).frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .navigationTitle("接收换机资料")
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(active)
    .sheet(isPresented: $scanning) {
      NavigationStack {
        TransferCodeScanner { value in
          code = ShaftTransferCode(rawValue: value)
          failure = code == nil ? "请扫描旧设备上 Shaft 生成的换机二维码。" : nil
          scanning = false
        }
      }
    }
    .task(id: active) {
      if active, let code, let owner = session.user?.id { await receive(code, owner: owner) }
    }
    .onChange(of: session.revision) {
      if progress != .applying {
        active = false
        code = nil
        progress = nil
      }
    }
  }

  private func instructions(owner: Int64) -> some View {
    VStack(spacing: 18) {
      Image(systemName: "iphone.gen3.radiowaves.left.and.right")
        .font(.largeTitle).foregroundStyle(.tint)
        .padding(22).background(ShaftTheme.placeholder, in: Circle())
      Text("从 Android Shaft 接收").font(.title2.bold())
      VStack(alignment: .leading, spacing: 16) {
        Label("两台设备连接同一 Wi-Fi，登录 Pixiv ID \(String(owner))。", systemImage: "wifi")
        Label("在旧设备打开换机功能，选择发送资料，生成二维码。", systemImage: "qrcode")
        Label("核对两端的六位数字，在旧设备上确认发送。", systemImage: "checkmark.shield")
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16).background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 18))
      if let failure {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
      }
      if code != nil {
        Text("接收后会应用兼容的设置，合并浏览记录、屏蔽项、稍后再看、精华和词典。当前登录账号会保留。")
          .font(.callout).foregroundStyle(.secondary)
        Button("接收并合并", systemImage: "arrow.down.circle") {
          failure = nil
          progress = .connecting
          active = true
        }
        .buttonStyle(ShaftPrimaryButton())
        Button("重新扫码", systemImage: "qrcode.viewfinder") { scanning = true }
      } else {
        Button("扫描换机二维码", systemImage: "qrcode.viewfinder") { scanning = true }
          .buttonStyle(ShaftPrimaryButton())
      }
    }
  }

  private func transferStatus(_ progress: ShaftTransferProgress) -> some View {
    VStack(spacing: 18) {
      switch progress {
      case .connecting: ProgressView("正在连接旧设备…")
      case .waiting(let digits):
        Text("核对换机数字").font(.headline)
        Text(digits).font(.largeTitle.bold().monospacedDigit()).foregroundStyle(.tint)
          .accessibilityLabel(digits.map(String.init).joined(separator: " "))
        Text("数字一致时，请在旧设备上确认发送。").foregroundStyle(.secondary)
      case .preparing: ProgressView("旧设备正在准备资料…")
      case .receiving(let percent):
        ProgressView(value: Double(percent), total: 100) {
          Text("正在接收 \(percent)%")
        }
      case .applying: ProgressView("正在合并到本机…")
      }
      if progress != .applying {
        Button("取消接收", role: .cancel) {
          active = false
          self.progress = nil
          code = nil
        }
        .frame(minHeight: 44)
      }
    }
    .padding(.vertical, 40)
  }

  private func receive(_ code: ShaftTransferCode, owner: Int64) async {
    do {
      let connection = try ShaftTransferConnection(
        address: code.address, port: code.port, fingerprint: code.fingerprint)
      let receiver = ShaftTransferReceiver(transport: connection)
      try await receiver.receive(code: code, owner: owner) { phase in
        if !Task.isCancelled { progress = phase }
      } restore: { backup in
        guard session.user?.id == owner else { throw ShaftTransferError.differentAccount }
        try await backups.restore(backup)
      }
      finished = true
    } catch {
      if Task.isCancelled { return }
      failure = error.localizedDescription
    }
    active = false
    self.code = nil
    progress = nil
  }
}
