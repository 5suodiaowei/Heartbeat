// SPDX-License-Identifier: GPL-3.0-only
// 一起听剪贴板邀请检测：抄自上游 4934cc9（GPL-3.0-only），只抄一起听这一支，
// 不含歌曲链接识别（Heartbeat 没有歌曲链接打开流程）。
// 行为：App 启动/回到前台时，只在剪贴板内容变了（UIPasteboard.changeCount
// 变了）才读一次剪贴板，里面有一起听邀请链接就弹提示；点“查看邀请”
// 打开房间页，邀请框里已经填好那条链接，用户自己点加入。
// changeCount 没变时完全不读剪贴板，不会每次回前台都触发系统粘贴提示；
// hasStrings 只检测不读内容，也不会触发提示。
import SwiftUI

#if os(iOS)
import UIKit

/// 从剪贴板/搜索框文本里抠出的一起听邀请：整段原文（进房间页后填进邀请框）
/// + 房间号（用于去重/标识）。
struct ListenTogetherClipboardInvitation: Hashable, Identifiable {
    let invitationText: String
    let roomID: String

    var id: String { roomID }
}

/// 只认一起听邀请链接的解析器：原实现 `NeteaseMusicLinkParser` 里
/// listenTogether 那一支原样抽出来。普通歌曲分享链接（/song?id=）不会命中，
/// 因为它既不含 /listen-together/ 路径，也解不出 roomId + inviterId。
enum ListenTogetherLinkParser {
    static func parse(_ text: String) -> ListenTogetherClipboardInvitation? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 多条链接时取最后一条：最后贴的那条才是用户这次想进的。
        for url in detectedURLs(in: trimmed).reversed() where isNeteaseURL(url) {
            guard isListenTogetherURL(url),
                  let invitation = try? ListenTogetherInvitation(text: url.absoluteString)
            else { continue }
            return ListenTogetherClipboardInvitation(
                invitationText: trimmed,
                roomID: invitation.roomID
            )
        }
        return nil
    }

    private static func detectedURLs(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue
        ) else {
            return URL(string: text).map { [$0] } ?? []
        }

        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var urls = detector.matches(
            in: text,
            options: [],
            range: range
        ).compactMap(\.url)

        if let directURL = URL(string: text),
           !urls.contains(directURL) {
            urls.append(directURL)
        }
        return urls
    }

    private static func isNeteaseURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "music.163.com"
            || host.hasSuffix(".music.163.com")
    }

    private static func isListenTogetherURL(_ url: URL) -> Bool {
        if url.path.lowercased().contains("/listen-together/") {
            return true
        }
        // 官方网页版链接是 fragment 形式：music.163.com/#/listen-together?...，
        // 这时 path 只是 "/"，房间信息在 fragment 里。
        if let fragment = url.fragment?.lowercased(),
           fragment.contains("listen-together") {
            return true
        }
        return false
    }
}

/// 剪贴板一起听邀请检测：挂在 App 根视图上（与 `.coordinateListenTogether()` 并排）。
/// 每次回到前台都查，但只在剪贴板内容变了（changeCount 变了）才真读剪贴板；
/// 内容没变时完全不读，不会每次回前台都触发系统粘贴提示。记下上次查过的
/// 剪贴板内容，内容没变就不重复弹；没登录/已在房间时不记这次内容，下次
/// 回来再查（登录后回来也能弹到）。
struct ListenTogetherClipboardInvitationModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var listenTogether: ListenTogetherStore

    @State private var lastPasteboardChangeCount: Int?
    @State private var lastCheckedClipboardText: String?
    @State private var activeAlert: ListenTogetherClipboardAlert?
    @State private var presentedInvitation: ListenTogetherClipboardInvitation?
    // 粘贴被拒的提示只给一次：拒绝后检测不会悄悄死掉——剪贴板再换新内容时
    // 还会再试一次（系统会再弹粘贴提示），但这条提示不再重复出现。
    @AppStorage("listenTogether.clipboardPasteDeniedNoticeShown")
    private var pasteDeniedNoticeShown = false

    func body(content: Content) -> some View {
        content
            .task {
                inspectClipboardIfNeeded()
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
                inspectClipboardIfNeeded()
            }
            .alert(
                activeAlertTitle,
                isPresented: Binding(
                    get: { activeAlert != nil },
                    set: { isPresented in
                        if !isPresented {
                            activeAlert = nil
                        }
                    }
                ),
                presenting: activeAlert
            ) { alert in
                switch alert {
                case .invitation(let invitation):
                    Button(String(localized: "查看邀请")) {
                        ButtonHaptics.tap()
                        presentedInvitation = invitation
                        activeAlert = nil
                    }
                    Button(String(localized: "忽略"), role: .cancel) {
                        ButtonHaptics.tap()
                        activeAlert = nil
                    }
                case .pasteboardDenied:
                    Button(String(localized: "知道了"), role: .cancel) {
                        ButtonHaptics.tap()
                        activeAlert = nil
                    }
                }
            } message: { alert in
                switch alert {
                case .invitation:
                    Text(String(localized: "是否查看剪贴板里的一起听邀请？加入前仍可核对邀请链接。"))
                case .pasteboardDenied:
                    Text(String(localized: "剪贴板访问被拒绝，无法自动检测一起听邀请。"))
                }
            }
            .listenTogetherInvitationSheet(invitation: $presentedInvitation)
    }

    private var activeAlertTitle: String {
        switch activeAlert {
        case .invitation:
            return String(localized: "发现一起听邀请")
        case .pasteboardDenied:
            return String(localized: "无法读取剪贴板")
        case nil:
            return ""
        }
    }

    private func inspectClipboardIfNeeded() {
        guard scenePhase == .active else { return }
        // 只在网易云账号登录时才检测/提示：authenticatedAccountID 只在
        // 当前是网易云且已登录时才有值（AccountStore.swift），一起听是网易云功能，
        // 没登录提示了也进不去。没登录时不记这次检查，登录后回到前台会再查。
        guard AccountStore.shared.authenticatedAccountID != nil else { return }
        // 已经在房间里时不再弹；也不记这次剪贴板内容，退房后回来还能弹。
        guard !listenTogether.isInRoom else { return }

        let pasteboard = UIPasteboard.general
        // changeCount 只在剪贴板内容变时才变：内容没变就不读剪贴板，
        // 不会每次回前台都触发系统的粘贴提示。先记下这次的 changeCount
        // 再读内容——同一次内容最多只读（只弹提示）一次。
        let changeCount = pasteboard.changeCount
        guard changeCount != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = changeCount
        // hasStrings 是只检测不读内容的 API，不会触发粘贴提示：
        // 剪贴板里没有文字时直接跳过，不读也不弹。
        guard pasteboard.hasStrings else { return }
        guard let text = pasteboard.string, !text.isEmpty else {
            // 有文字却读不到：用户在粘贴提示里点了拒绝。只提示一次，
            // 告诉他自动检测已停，而不是悄悄失效；剪贴板再换新内容时
            // 还会再试一次（系统会再弹粘贴提示），这次拒绝不会永久锁死检测。
            if !pasteDeniedNoticeShown {
                pasteDeniedNoticeShown = true
                activeAlert = .pasteboardDenied
            }
            return
        }
        // 内容变了才记：同一条邀请只弹一次（点了“忽略”也不会反复弹），
        // 剪贴板换了新邀请才再弹；不是邀请链接的内容也记下来，免得每
        // 次回前台都重复解析。
        guard text != lastCheckedClipboardText else { return }
        lastCheckedClipboardText = text
        guard let invitation = ListenTogetherLinkParser.parse(text) else {
            return
        }
        activeAlert = .invitation(invitation)
    }
}

/// 剪贴板检测弹出的提示：邀请提示和粘贴被拒提示共用一个 alert。
private enum ListenTogetherClipboardAlert: Identifiable {
    case invitation(ListenTogetherClipboardInvitation)
    case pasteboardDenied

    var id: String {
        switch self {
        case .invitation(let invitation):
            return "invitation-\(invitation.roomID)"
        case .pasteboardDenied:
            return "pasteboard-denied"
        }
    }
}

/// 邀请页的 sheet 壳：ListenTogetherView 本身不自带 NavigationStack（随
/// Destination 推入，与听歌识曲页同款），所以 sheet 里包一层 NavigationStack
/// 再加关闭按钮；样式与原实现的 sheet 一致（.medium/.large，可拖动指示条）。
private struct ListenTogetherInvitationSheetContent: View {
    @Environment(\.dismiss) private var dismiss
    let invitation: ListenTogetherClipboardInvitation

    var body: some View {
        NavigationStack {
            ListenTogetherView(invitationText: invitation.invitationText)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "关闭")) {
                            ButtonHaptics.tap()
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

extension View {
    /// App 回到前台/打开时检测剪贴板里的一起听邀请（挂在根视图上）。
    func recognizesListenTogetherClipboardInvitation() -> some View {
        modifier(ListenTogetherClipboardInvitationModifier())
    }

    /// 从一条已识别的邀请打开房间页（剪贴板提示和搜索框识别共用）。
    func listenTogetherInvitationSheet(
        invitation: Binding<ListenTogetherClipboardInvitation?>
    ) -> some View {
        sheet(item: invitation) { invitation in
            ListenTogetherInvitationSheetContent(invitation: invitation)
        }
    }
}

#endif
