import PixShaftCore
import SwiftUI

struct PublicChatView: View {
  @AppStorage("shaftPublicChatService.v1") private var endpoint = ""
  @State private var editing = false
  @State private var input = ""

  var body: some View {
    Group {
      if let chat = ShaftPublicChat(endpoint: endpoint) {
        PublicChatTimeline(chat: chat).id(chat.endpoint)
      } else {
        VStack(spacing: 12) {
          ShaftStatus(title: "公开聊天室", icon: "bubble.left.and.bubble.right",
                      message: "连接兼容的 Shaft 聊天服务，即可阅读公共房间的消息和回复。")
          Button("连接聊天服务") { configure() }.buttonStyle(ShaftPrimaryButton())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("公开聊天室")
    .toolbar {
      if !endpoint.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          Button { configure() } label: { Label("聊天服务", systemImage: "gearshape") }
        }
      }
    }
    .sheet(isPresented: $editing) {
      NavigationStack {
        Form {
          Section("聊天服务地址") {
            TextField("HTTPS 根地址", text: $input)
              .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
          }
          if !endpoint.isEmpty {
            Button("断开连接", role: .destructive) { endpoint = ""; editing = false }
          }
        }
        .navigationTitle("聊天服务").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = false } }
          ToolbarItem(placement: .confirmationAction) {
            Button("连接") {
              if let chat = ShaftPublicChat(endpoint: input) { endpoint = chat.endpoint.absoluteString; editing = false }
            }
            .disabled(ShaftPublicChat(endpoint: input) == nil)
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
  }

  private func configure() {
    input = endpoint
    editing = true
  }
}

private struct PublicChatTimeline: View {
  let chat: ShaftPublicChat
  @State private var messages: [PublicChatMessage] = []
  @State private var loading = false
  @State private var hasOlder = false
  @State private var error: String?
  @State private var failedOlder = false

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if let error {
            ShaftStatus(title: "聊天记录加载失败", icon: "wifi.exclamationmark", message: error) {
              Task { await load(older: failedOlder, proxy: proxy) }
            }
          }
          if loading {
            ProgressView("加载消息…").frame(maxWidth: .infinity, minHeight: 44)
          } else if hasOlder {
            Button("更早消息") { Task { await load(older: true, proxy: proxy) } }
              .frame(maxWidth: .infinity, minHeight: 44)
          } else if messages.isEmpty, error == nil {
            ShaftStatus(title: "暂时没有公开消息", icon: "bubble.left")
          }
          ForEach(messages) { message in
            VStack(alignment: .leading, spacing: 6) {
              HStack(alignment: .firstTextBaseline) {
                Text(message.author).font(.subheadline.bold())
                Spacer()
                Text(message.date, format: .dateTime.month().day().hour().minute())
                  .font(.caption).foregroundStyle(ShaftTheme.muted)
              }
              if let reply = message.reply {
                Text("\(reply.name ?? "用户 \(reply.uid)") · \(reply.text ?? "原消息已移除")")
                  .font(.caption).foregroundStyle(ShaftTheme.muted).padding(7)
                  .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 7))
              }
              if let text = message.text, !text.isEmpty { Text(text).textSelection(.enabled) }
              if let id = message.artworkID, id > 0 {
                NavigationLink(value: ArtworkRoute.id(id)) { Label("作品 \(id)", systemImage: "photo") }
              }
              if let sticker = message.stickerID { Label("贴纸 \(sticker)", systemImage: "face.smiling").font(.caption) }
              if message.hasAttachment == true { Label("图片附件", systemImage: "photo.on.rectangle").font(.caption) }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 14))
            .id(message.id)
          }
        }
        .padding(16).frame(maxWidth: 720).frame(maxWidth: .infinity)
      }
      .defaultScrollAnchor(.bottom)
      .refreshable { await load(older: false, proxy: proxy) }
      .task { await load(older: false, proxy: proxy) }
    }
  }

  private func load(older: Bool, proxy: ScrollViewProxy) async {
    guard !loading else { return }
    loading = true
    error = nil
    defer { loading = false }
    let anchor = messages.first?.id
    do {
      let page = try await chat.messages(before: older ? anchor : nil)
      try Task.checkCancellation()
      if older {
        messages.insert(contentsOf: page, at: 0)
        hasOlder = !page.isEmpty
        if let anchor, !page.isEmpty { await Task.yield(); proxy.scrollTo(anchor, anchor: .top) }
      } else {
        let seen = Set(messages.map(\.id))
        if !messages.isEmpty, let first = page.first, let last = messages.last, first.id <= last.id {
          messages.append(contentsOf: page.filter { !seen.contains($0.id) })
          messages.sort { $0.id < $1.id }
        } else {
          messages = page
          hasOlder = !page.isEmpty
        }
        if let latest = messages.last { await Task.yield(); proxy.scrollTo(latest.id, anchor: .bottom) }
      }
    } catch {
      if !Task.isCancelled { failedOlder = older; self.error = error.localizedDescription }
    }
  }
}
