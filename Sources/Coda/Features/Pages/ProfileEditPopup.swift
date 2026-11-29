import SwiftUI
#if os(iOS)
import PhotosUI
import UIKit
#endif

/// Small anchored popover for editing the profile avatar or nickname.
/// Compact liquid-glass card (~240pt) floating just below the tapped avatar / name,
/// like the "..." menu on the profile page. Tap outside to dismiss.
/// The old centered translucent glass card ghosted against the page behind
/// it while animating; this one is anchored, so nothing doubles.
/// Edits are written back to NetEase; other platforms have no profile-update API.
struct ProfileEditPopup: View {
    enum Kind {
        case avatar
        case nickname
    }

    let kind: Kind
    let profile: UserProfile
    /// Anchor rect of the tapped avatar / name, in the overlay's coordinates.
    /// Nil falls back to a card near the top (iPad / macOS, where the hero has no anchors).
    let anchor: Anchor<CGRect>?
    let onSaved: () -> Void
    let onDismiss: () -> Void

    @State private var keyboardHeight: CGFloat = 0
    @State private var cardHeight: CGFloat = 200

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                card
                    .frame(width: 240)
                    .background {
                        GeometryReader { cardProxy in
                            Color.clear.preference(key: CardHeightKey.self, value: cardProxy.size.height)
                        }
                    }
                    .onPreferenceChange(CardHeightKey.self) { cardHeight = $0 }
                    .position(x: cardCenterX(in: proxy), y: cardCenterY(in: proxy))
                    .transition(.scale(scale: 0.9, anchor: .top).combined(with: .opacity))
                    .animation(.easeOut(duration: 0.25), value: keyboardHeight)
            }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            if let height = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height {
                keyboardHeight = height
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardHeight = 0
        }
        #endif
    }

    /// Dismisses the popup, resigning the keyboard first. A focused TextField
    /// removed mid-animation leaves the keyboard orphaned on screen, so the
    /// resign has to happen before the popup is torn down. Covers every
    /// dismiss path: tap outside, Cancel, and save success.
    private func dismiss() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        onDismiss()
    }

    private func cardCenterX(in proxy: GeometryProxy) -> CGFloat {
        guard let anchor else { return proxy.size.width / 2 }
        let rect = proxy[anchor]
        let halfWidth: CGFloat = 120
        return min(max(rect.midX, halfWidth + 12), proxy.size.width - halfWidth - 12)
    }

    private func cardCenterY(in proxy: GeometryProxy) -> CGFloat {
        guard let anchor else { return 180 + cardHeight / 2 }
        let rect = proxy[anchor]
        let idealTop = rect.maxY + 8
        // Keep the card above the keyboard; shift up only when it would collide.
        let maxBottom = proxy.size.height - keyboardHeight - 12
        let top = min(idealTop, max(8, maxBottom - cardHeight))
        return top + cardHeight / 2
    }

    @ViewBuilder
    private var card: some View {
        switch kind {
        case .avatar:
            AvatarEditCard(profile: profile, onSaved: onSaved, onDismiss: dismiss)
        case .nickname:
            NicknameEditCard(profile: profile, onSaved: onSaved, onDismiss: dismiss)
        }
    }
}

/// Measured card height, for the keyboard-aware vertical clamp.
private struct CardHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 200
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Liquid-glass compact card shell for the two edit cards.
private struct PopoverCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 10) {
            content()
        }
        .padding(14)
        .compatGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
    }
}

private struct AvatarEditCard: View {
    let profile: UserProfile
    let onSaved: () -> Void
    let onDismiss: () -> Void

    #if os(iOS)
    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var pickedJPEG: Data?
    @State private var pickedSize = 0
    #endif
    @State private var isUploading = false
    @State private var errorMessage: String?

    var body: some View {
        PopoverCard {
            Text("编辑头像")
                .font(.headline)
            #if os(iOS)
            Group {
                if let pickedImage {
                    Image(uiImage: pickedImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    CachedAsyncImage(url: profile.avatarUrl?.resizedImageURL(256), animated: false) {
                        Image(systemName: "person.crop.circle.fill")
                            .resizable()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(Circle())
            PhotosPicker(selection: $pickedItem, matching: .images) {
                Label("从相册选择", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .onChange(of: pickedItem) { _ in Task { await loadPicked() } }
            #else
            CachedAsyncImage(url: profile.avatarUrl?.resizedImageURL(256), animated: false) {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            }
            .frame(width: 64, height: 64)
            .clipShape(Circle())
            Text("头像更换请在 iPhone 上操作。")
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Button("取消", role: .cancel) { onDismiss() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                Button("保存") {
                    #if os(iOS)
                    Task { await save() }
                    #endif
                }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                    #if os(iOS)
                    .disabled(pickedJPEG == nil || isUploading)
                    #else
                    .disabled(true)
                    #endif
            }
            if isUploading {
                ProgressView("正在上传…")
            }
        }
    }

    #if os(iOS)
    private func loadPicked() async {
        guard let item = pickedItem else { return }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                errorMessage = "读取照片失败"
                return
            }
            let (jpeg, size) = Self.squareJPEG(image, maxEdge: 1024)
            guard let jpeg else {
                errorMessage = "读取照片失败"
                return
            }
            pickedImage = UIImage(data: jpeg)
            pickedJPEG = jpeg
            pickedSize = size
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Center square-crop, scaled to at most `maxEdge` pixels, as JPEG.
    /// NetEase crops server-side too; sending a square avoids a lopsided crop.
    private static func squareJPEG(_ image: UIImage, maxEdge: Int) -> (Data?, Int) {
        let side = min(image.size.width, image.size.height)
        guard side > 0 else { return (nil, 0) }
        let target = max(1, Int((side * min(1, CGFloat(maxEdge) / side)).rounded()))
        let scale = CGFloat(target) / side
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: target, height: target), format: format)
        let cropped = renderer.image { _ in
            let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let origin = CGPoint(x: -((image.size.width - side) / 2) * scale,
                                 y: -((image.size.height - side) / 2) * scale)
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
        return (cropped.jpegData(compressionQuality: 0.9), target)
    }

    private func save() async {
        guard let jpeg = pickedJPEG, pickedSize > 0 else { return }
        isUploading = true
        errorMessage = nil
        defer { isUploading = false }
        do {
            try await NeteaseAPI.uploadAvatar(imageData: jpeg, imgSize: pickedSize)
            ToastCenter.shared.show(String(localized: "头像已更新"))
            onSaved()
            onDismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    #endif
}

private struct NicknameEditCard: View {
    let profile: UserProfile
    let onSaved: () -> Void
    let onDismiss: () -> Void

    @State private var nickname: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    init(profile: UserProfile, onSaved: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.profile = profile
        self.onSaved = onSaved
        self.onDismiss = onDismiss
        _nickname = State(initialValue: profile.nickname)
    }

    private var trimmed: String {
        nickname.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        PopoverCard {
            Text("编辑用户名")
                .font(.headline)
            TextField("昵称", text: $nickname)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .submitLabel(.done)
                .onChange(of: nickname) { value in
                    if value.count > 30 { nickname = String(value.prefix(30)) }
                }
                .onSubmit { Task { await save() } }
            Text("最多 30 个字符，保存后网易云上的名字也会同步更新。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Button("取消", role: .cancel) { onDismiss() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                Button("保存") { Task { await save() } }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                    .disabled(trimmed.isEmpty || trimmed == profile.nickname || isSaving)
            }
            if isSaving {
                ProgressView("正在保存…")
            }
        }
        .onAppear { focused = true }
        .onDisappear { focused = false }
    }

    private func save() async {
        guard !trimmed.isEmpty, trimmed != profile.nickname else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await NeteaseAPI.updateNickname(trimmed)
            ToastCenter.shared.show(String(localized: "昵称已更新"))
            onSaved()
            onDismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
