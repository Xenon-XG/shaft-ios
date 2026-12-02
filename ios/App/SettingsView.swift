import PixShaftCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
  @Environment(AppPreferences.self) private var preferences
  @Environment(DownloadStore.self) private var downloads
  @Environment(\.colorScheme) private var scheme
  @AppStorage("recordBrowsingHistory.v1") private var recordHistory = true
  @State private var lockError: String?

  var body: some View {
    @Bindable var preferences = preferences
    @Bindable var downloads = downloads
    Form {
      Section("账号") {
        NavigationLink("Pixiv 登录配置") { PixivLoginSettingsView() }
      }
      Section("外观") {
        Picker("界面", selection: $preferences.appearance) {
          ForEach(AppAppearance.allCases) { appearance in
            Text(appearance.rawValue).tag(appearance)
          }
        }
        Picker("主题色", selection: $preferences.accent) {
          ForEach(AppAccent.allCases) { accent in
            Label(accent.rawValue, systemImage: "circle.fill")
              .foregroundStyle(accent.color(in: scheme))
              .tag(accent)
          }
        }
        NavigationLink("作品布局") { GalleryOptionsView() }
        if UIDevice.current.userInterfaceIdiom == .pad {
          Toggle("横屏双栏浏览", isOn: $preferences.tabletTwoPane)
        }
      }
      Section("网络") {
        NavigationLink("连接与图片来源") { NetworkSettingsView() }
      }
      Section("下载") {
        Toggle("仅通过 Wi-Fi 下载原图", isOn: $downloads.wifiOnly)
      }
      Section("数据") {
        NavigationLink("备份与恢复") { BackupSettingsView() }
      }
      Section("内容") {
        Toggle("记录浏览历史与阅读统计", isOn: $recordHistory)
        Picker("AI 作品", selection: $preferences.filter.aiVisibility) {
          Text("不限").tag(ContentFilter.AIVisibility.all)
          Text("隐藏 AI 作品").tag(ContentFilter.AIVisibility.exclude)
          Text("仅显示 AI 作品").tag(ContentFilter.AIVisibility.only)
        }
        NavigationLink("屏蔽管理") { BlockedContentView() }
        NavigationLink("同义词词典") { TagSynonymSettingsView() }
      }
      Section {
        Toggle(
          "应用锁",
          isOn: Binding(
            get: { preferences.lockEnabled },
            set: { enabled in
              Task {
                do { try await preferences.changeLock(to: enabled) } catch {
                  lockError = error.localizedDescription
                }
              }
            }
          )
        )
        .disabled(preferences.authenticating)
      } footer: {
        Text("启用后，重新打开 PixShaft 时需要使用面容、指纹或设备密码解锁。")
      }
    }
    .navigationTitle("设置")
    .alert(
      "应用锁设置失败",
      isPresented: Binding(
        get: { lockError != nil }, set: { if !$0 { lockError = nil } }
      )
    ) {
      Button("好", role: .cancel) { lockError = nil }
    } message: {
      Text(lockError ?? "")
    }
  }
}

private struct BlockedContentView: View {
  @Environment(AppPreferences.self) private var preferences
  @State private var tag = ""
  @State private var artist = ""
  @State private var importing = false
  @State private var exporting = false
  @State private var exportFile: BinaryExportFile?
  @State private var importTask: Task<Void, Never>?
  @State private var feedback: String?

  var body: some View {
    List {
      Section("标签") {
        HStack {
          TextField("新增屏蔽标签", text: $tag).onSubmit(addTag)
          Button("添加") { addTag() }.disabled(tag.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        ForEach(preferences.filter.tags.sorted(), id: \.self) { value in
          entry(value) { preferences.filter.unblockTag(value) }
        }
      }
      Section("画师") {
        HStack {
          TextField("画师 ID 或 Pixiv 链接", text: $artist)
            .textInputAutocapitalization(.never)
            .onSubmit(addCreator)
          Button("添加") { addCreator() }.disabled(artistID == nil)
        }
        ForEach(preferences.filter.artists.sorted(), id: \.self) { id in
          entry("画师 \(id)") { preferences.filter.artists.remove(id) }
        }
      }
      if !preferences.filter.artworks.isEmpty {
        Section("插画与漫画") {
          ForEach(preferences.filter.artworks.sorted(), id: \.self) { id in
            entry("作品 \(id)") { preferences.filter.artworks.remove(id) }
          }
        }
      }
      if !preferences.filter.novels.isEmpty {
        Section("小说") {
          ForEach(preferences.filter.novels.sorted(), id: \.self) { id in
            entry("小说 \(id)") { preferences.filter.novels.remove(id) }
          }
        }
      }
    }
    .navigationTitle("屏蔽管理")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("合并 JSON 备份") { importing = true }
          Button("导出屏蔽列表") { export() }
        } label: {
          if importTask != nil {
            ProgressView().accessibilityLabel("正在导入屏蔽列表")
          } else {
            Label("屏蔽备份选项", systemImage: "ellipsis.circle")
          }
        }
        .disabled(importTask != nil)
      }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url): mergeBackup(at: url)
      case .failure(let error): feedback = error.localizedDescription
      }
    }
    .fileExporter(
      isPresented: $exporting, document: exportFile, contentType: .json,
      defaultFilename: "PixShaft-ContentFilter"
    ) { result in
      if case .failure(let error) = result { feedback = error.localizedDescription }
      exportFile = nil
    }
    .alert(
      "屏蔽备份",
      isPresented: Binding(get: { feedback != nil }, set: { if !$0 { feedback = nil } })
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(feedback ?? "")
    }
    .onDisappear { importTask?.cancel() }
  }

  private func export() {
    do {
      exportFile = BinaryExportFile(data: try ContentFilterBackup.export(preferences.filter))
      exporting = true
    } catch {
      feedback = error.localizedDescription
    }
  }

  private func mergeBackup(at url: URL) {
    guard importTask == nil else { return }
    importTask = Task {
      defer { importTask = nil }
      do {
        let imported = try await Task.detached(priority: .utility) {
          let scoped = url.startAccessingSecurityScopedResource()
          defer { if scoped { url.stopAccessingSecurityScopedResource() } }
          let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
          return try ContentFilterBackup.importing(bytes, into: ContentFilter())
        }.value
        try Task.checkCancellation()
        preferences.filter.mergeBlocklist(imported)
        feedback = "已合并屏蔽列表。"
      } catch {
        if !Task.isCancelled { feedback = error.localizedDescription }
      }
    }
  }

  private func entry(_ title: String, remove: @escaping () -> Void) -> some View {
    HStack {
      Text(title)
      Spacer()
      Button("解除屏蔽", action: remove)
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
    }
  }

  private var artistID: Int64? {
    let input = artist.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let id = Artist.id(fromLink: input) ?? Int64(input), id > 0 else { return nil }
    return id
  }

  private func addTag() {
    preferences.filter.blockTag(tag)
    tag = ""
  }

  private func addCreator() {
    guard let artistID else { return }
    preferences.filter.artists.insert(artistID)
    artist = ""
  }
}

struct WorkFilterMenu: View {
  @Environment(AppPreferences.self) private var preferences
  let work: CommentWork
  let creator: Int64?
  let tags: [String]

  var body: some View {
    Menu {
      switch work {
      case .illustration(let id):
        if preferences.filter.artworks.contains(id) {
          Button("解除屏蔽此作品") { preferences.filter.artworks.remove(id) }
        } else {
          Button("屏蔽此作品") { preferences.filter.artworks.insert(id) }
        }
      case .novel(let id):
        if preferences.filter.novels.contains(id) {
          Button("解除屏蔽此小说") { preferences.filter.novels.remove(id) }
        } else {
          Button("屏蔽此小说") { preferences.filter.novels.insert(id) }
        }
      }
      if let creator, creator > 0 {
        if preferences.filter.artists.contains(creator) {
          Button("解除屏蔽此画师") { preferences.filter.artists.remove(creator) }
        } else {
          Button("屏蔽此画师") { preferences.filter.artists.insert(creator) }
        }
      }
      if !tags.isEmpty {
        Menu("屏蔽标签") {
          ForEach(Array(Set(tags)).sorted(), id: \.self) { tag in
            Button(tag) { preferences.filter.blockTag(tag) }
          }
        }
      }
    } label: {
      Label("屏蔽选项", systemImage: "line.3.horizontal.decrease.circle")
    }
  }
}
