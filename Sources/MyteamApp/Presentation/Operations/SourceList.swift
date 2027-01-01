import SwiftUI
import MyteamCore

struct SourceList: View {
    let store: AppStore
    @State private var editing: CollectRequest.Source?
    @State private var confirmingRemoval = false
    @State private var key = ""
    @State private var error: String?

    private func note(_ source: CollectRequest.Source) -> (String, String?) {
        switch source {
        case .hackerNews: ("海外开发者和创业者的讨论", nil)
        case .github: ("开发者的问题和需求，加密钥后次数更多。只需公开读取权限", "https://github.com/settings/personal-access-tokens")
        case .web: ("搜索公开网页，覆盖最广", "https://api-dashboard.search.brave.com")
        case .youtube: ("视频标题和简介，适合看竞品和内容热度", "https://console.cloud.google.com/apis/library/youtube.googleapis.com")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(CollectRequest.Source.allCases, id: \.self) { source in
                let text = note(source).0
                let saved = store.keyedSources.contains(source)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(source.rawValue).fontWeight(.semibold)
                            Text(saved ? "已加密钥" : source.needsKey ? "需要密钥" : "可用").scaledFont(.caption).foregroundStyle(saved || !source.needsKey ? moneyGreen : Palette.fine)
                        }
                        Text(text).foregroundStyle(Palette.fine)
                    }
                    Spacer()
                    if source.acceptsKey {
                        Button(saved ? "管理密钥…" : "设置密钥…") { key = ""; error = nil; editing = source }.buttonStyle(SoftButton())
                    }
                }
            }
        }.padding(.top, 8)
        .sheet(item: $editing, onDismiss: { key = ""; confirmingRemoval = false }) { source in
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("\(source.rawValue) 密钥").scaledFont(.title3.bold())
                    Spacer()
                    if let page = note(source).1, let url = URL(string: page) { Link("获取密钥 ↗", destination: url) }
                }
                SecureField("粘贴密钥", text: $key).textFieldStyle(.roundedBorder)
                Text("只存进这台 Mac 的钥匙串，查找时只发给 \(source.rawValue)，AI 看不到。请用官方接口密钥，不要填账号密码。平台可能按次收费，请在平台后台设好上限。")
                    .scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                if let error { Text(error).foregroundStyle(.red) }
                HStack {
                    if store.keyedSources.contains(source) {
                        Button("移除密钥", role: .destructive) { confirmingRemoval = true }
                            .confirmationDialog("从这台 Mac 移除 \(source.rawValue) 密钥？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                                Button("移除密钥", role: .destructive) {
                                    store.sources.remove(source)
                                    editing = nil
                                }
                            }
                    }
                    Spacer()
                    Button("取消") { editing = nil }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        do { try store.sources.save(key, for: source); key = ""; editing = nil }
                        catch { self.error = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction).disabled(key.isEmpty)
                }
            }.padding(22).frame(width: 440).foregroundStyle(Palette.ink).background(Palette.paper)
        }
    }
}

extension CollectRequest.Source: Identifiable { public var id: String { rawValue } }
