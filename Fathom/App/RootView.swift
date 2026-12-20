import SwiftUI
import UIKit

/// 从 URL Scheme 带进来的解析请求。
struct DeepLinkRequest: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let kind: AnalysisKind

    init(text: String, kind: AnalysisKind) {
        self.text = text
        self.kind = kind
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "fathom" else { return nil }
        let host = url.host?.lowercased() ?? ""

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = components.queryItems ?? []

        switch host {
        case "analyze", "add":
            let raw = items.first(where: { $0.name == "text" })?.value ?? ""
            // 不带 text 时读剪贴板：这样快捷指令里只需要「打开 URL」一步。
            let source = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (UIPasteboard.general.string ?? "")
                : raw
            let normalized = TextNormalizer.normalize(source)
            guard !normalized.isEmpty else { return nil }
            self.text = normalized
            if let mode = items.first(where: { $0.name == "mode" })?.value,
               let kind = AnalysisKind(rawValue: mode) {
                self.kind = kind
            } else {
                self.kind = TextNormalizer.guessKind(normalized)
            }

        default:
            return nil
        }
    }
}

/// 只有两个标签页：库、设置。
///
/// 「解析」不再是独立页面——大多数输入来自分享面板和双击背面，
/// 剩下少量粘贴走「库」右上角的按钮，弹一张半屏就够。
struct RootView: View {
    let store: VocabularyStore

    @State private var deepLink: DeepLinkRequest?
    /// 已经收到、但现在还弹不出来的请求：旧解析页正在收起时先存这里。
    @State private var pendingRequest: DeepLinkRequest?
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView(store: store, onAnalyzeText: analyze(_:))
                .tabItem { Label("库", systemImage: "books.vertical") }
                .tag(0)

            SettingsView(store: store)
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(1)
        }
        .sheet(item: $deepLink, onDismiss: sheetDismissed) { request in
            AnalysisFlowView(
                text: request.text,
                kind: request.kind,
                vocabulary: store,
                autoStart: true,
                showsCloseButton: true,
                onClose: { deepLink = nil }
            )
            // 关键：每次请求都有一个新 id，让 SwiftUI 建一张全新的解析页。
            // 没有这一行，它会沿用上一句的 @State viewModel（结果、已开始标记都在里面），
            // 所以收起再弹出来看到的还是上一句。
            .id(request.id)
            .presentationDetents([.fraction(0.62), .large])
            .presentationDragIndicator(.visible)
        }
        .onOpenURL { url in
            // 扩展回传的结果：直接存进词库，不打断当前操作。
            if let result = DeepLinkCodec.result(from: url) {
                _ = store.add(result)
                selectedTab = 0
                return
            }
            if let request = DeepLinkRequest(url: url) {
                present(request)
            }
        }
    }

    /// 新请求进来时怎么处理：
    ///
    /// - 解析页没开着 → 直接开。
    /// - 解析页已经开着 → 不能只是换掉 deepLink 的值：SwiftUI 会让同一个
    ///   AnalysisFlowView 继续活着，它的 @State viewModel 里还是上一句的结果，
    ///   `didAutoStart` 也已经是 true，于是新句子根本不会开始解析。
    ///   所以先把旧页收起来，等它真正关闭（onDismiss）再弹新的一页。
    private func present(_ request: DeepLinkRequest) {
        if deepLink == nil && pendingRequest == nil {
            deepLink = request
            return
        }
        pendingRequest = request
        if deepLink != nil {
            deepLink = nil
        }
    }

    /// 旧解析页已经收起来了：如果这期间有新请求，现在把它弹出来。
    private func sheetDismissed() {
        guard let pending = pendingRequest else { return }
        pendingRequest = nil
        // 放到下一轮 runloop，避开「正在 dismiss 时不能马上 present」的时机问题。
        DispatchQueue.main.async {
            deepLink = pending
        }
    }

    private func analyze(_ text: String) {
        // 扩展唤起主 App 失败时，剪贴板里是一条「保存链接」，这里直接落库。
        if let result = DeepLinkCodec.result(fromPastedText: text) {
            _ = store.add(result)
            selectedTab = 0
            return
        }

        let normalized = TextNormalizer.normalize(text)
        guard !normalized.isEmpty else { return }
        present(DeepLinkRequest(text: normalized, kind: TextNormalizer.guessKind(normalized)))
    }
}
