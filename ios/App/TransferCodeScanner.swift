import AVFoundation
import ImageIO
import PhotosUI
import PixShaftCore
import SwiftUI
import Vision
import VisionKit

struct TransferCodeScanner: View {
  let onCode: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
  @State private var camera: CameraState = .checking
  @State private var showingPhotos = false
  @State private var photo: PhotosPickerItem?
  @State private var issue: String?
  @State private var finished = false

  private enum CameraState {
    case checking, ready, denied, unavailable, failed
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        if photo != nil {
          ProgressView("正在识别二维码…").frame(minHeight: 180)
        } else {
          cameraView
        }
        if let issue {
          Label(issue, systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("transfer.scan.issue")
        }
        Button {
          showingPhotos = true
        } label: {
          Label("从相册选择二维码", systemImage: "photo.on.rectangle")
        }
        .buttonStyle(ShaftPrimaryButton())
        .accessibilityIdentifier("transfer.scan.photo")
        .disabled(photo != nil || finished)
      }
      .padding(20)
      .frame(maxWidth: 480)
      .frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .navigationTitle("扫描迁移码")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("取消") {
          finished = true
          dismiss()
        }
        .accessibilityIdentifier("transfer.scan.cancel")
      }
    }
    .photosPicker(isPresented: $showingPhotos, selection: $photo, matching: .images)
    .task(id: scenePhase) {
      if scenePhase == .active { await checkCamera() }
    }
    .task(id: photo) {
      guard let photo else { return }
      defer { if !Task.isCancelled { self.photo = nil } }
      issue = nil
      do {
        guard let data = try await photo.loadTransferable(type: Data.self) else {
          throw CocoaError(.fileReadCorruptFile)
        }
        try Task.checkCancellation()
        let codes = try await Task.detached(priority: .userInitiated) {
          try Self.readCodes(in: data)
        }.value
        try Task.checkCancellation()
        accept(codes)
      } catch {
        if !Task.isCancelled { issue = "无法读取图片，请选择清晰的二维码截图。" }
      }
    }
  }

  @ViewBuilder private var cameraView: some View {
    switch camera {
    case .checking:
      ProgressView("正在准备相机…").frame(minHeight: 180)
    case .ready:
      if scenePhase == .active, !showingPhotos, !finished {
        TransferCamera { codes in
          if scenePhase == .active, !showingPhotos, photo == nil { accept(codes) }
        } unavailable: {
          camera = .failed
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .accessibilityLabel("将另一台设备上的 Shaft 迁移码对准相机")
      }
      Text("对准另一台设备上的 Shaft 迁移码。请让发送端保持在迁移页面。")
        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
    case .denied:
      ShaftStatus(title: "相机权限已关闭", icon: "camera",
                  message: "在系统设置中允许相机访问，或从相册选择迁移码截图。")
      Button("打开系统设置", systemImage: "gearshape") {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
      }
      .frame(minHeight: 44)
    case .unavailable:
      ShaftStatus(title: "当前设备无法使用相机扫描", icon: "qrcode",
                  message: "可以从相册选择另一台设备生成的 Shaft 迁移码截图。")
    case .failed:
      ShaftStatus(title: "相机暂时不可用", icon: "camera", message: "请重试，或选择迁移码截图。") {
        camera = .checking
        Task { await checkCamera() }
      }
    }
  }

  private func checkCamera() async {
    guard DataScannerViewController.isSupported else { camera = .unavailable; return }
    if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
      _ = await AVCaptureDevice.requestAccess(for: .video)
    }
    guard !Task.isCancelled else { return }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      camera = DataScannerViewController.isAvailable ? .ready : .failed
    case .denied:
      camera = .denied
    default:
      camera = .unavailable
    }
  }

  private func accept(_ codes: [String]) {
    guard !finished else { return }
    let valid = Set(codes.filter { ShaftTransferCode(rawValue: $0) != nil })
    guard valid.count == 1, let code = valid.first else {
      issue = valid.isEmpty
        ? "未识别到有效的 Shaft 迁移码，请确认二维码完整且清晰。"
        : "识别到多个迁移码，请只保留要接收的一个。"
      return
    }
    finished = true
    onCode(code)
  }

  nonisolated private static func readCodes(in data: Data) throws -> [String] {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 2400,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    return request.results?.compactMap(\.payloadStringValue) ?? []
  }
}

private struct TransferCamera: UIViewControllerRepresentable {
  let onCodes: ([String]) -> Void
  let unavailable: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])],
      recognizesMultipleItems: true,
      isHighFrameRateTrackingEnabled: false,
      isGuidanceEnabled: false,
      isHighlightingEnabled: true)
    scanner.delegate = context.coordinator
    DispatchQueue.main.async { [weak scanner] in
      guard let scanner, scanner.delegate != nil else { return }
      do { try scanner.startScanning() } catch { unavailable() }
    }
    return scanner
  }

  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
    context.coordinator.parent = self
  }

  static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
    scanner.delegate = nil
    scanner.stopScanning()
  }

  @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    var parent: TransferCamera

    init(parent: TransferCamera) { self.parent = parent }

    func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                     allItems: [RecognizedItem]) {
      scan(allItems)
    }

    func dataScanner(_ scanner: DataScannerViewController, didRemove removedItems: [RecognizedItem],
                     allItems: [RecognizedItem]) {
      if !allItems.isEmpty { scan(allItems) }
    }

    func dataScanner(_ scanner: DataScannerViewController,
                     becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
      parent.unavailable()
    }

    private func scan(_ items: [RecognizedItem]) {
      parent.onCodes(items.compactMap { item in
        guard case .barcode(let barcode) = item else { return nil }
        return barcode.payloadStringValue
      })
    }
  }
}
