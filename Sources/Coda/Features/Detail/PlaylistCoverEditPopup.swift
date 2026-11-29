import SwiftUI
#if os(iOS)
import PhotosUI
import UIKit
#endif

/// Small anchored popover for changing a playlist cover.
/// Compact liquid-glass card (~240pt) floating just below the tapped cover,
/// like the "..." menu and the avatar / nickname edit popups. Tap outside to dismiss.
/// Only the owner's own NetEase playlists get here: other platforms have no
/// cover-change API, and other people's playlists, favorites and "我喜欢"
/// never open this popup.
/// The card is anchored to the cover, so the glass does not double against
/// the page behind it while animating; still, watch on device for the
/// ghosting the old avatar popup once had with translucent glass.
struct PlaylistCoverEditPopup: View {
    let playlistID: Int
    let coverURL: String?
    /// Anchor rect of the tapped cover, in the overlay's coordinates.
    /// Nil falls back to a card near the top.
    let anchor: Anchor<CGRect>?
    /// Called with the new cover URL after a successful upload.
    let onSaved: (String) -> Void
    let onDismiss: () -> Void

    @State private var cardHeight: CGFloat = 200

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }
                card
                    .frame(width: 240)
                    .background {
                        GeometryReader { cardProxy in
                            Color.clear.preference(key: CoverCardHeightKey.self, value: cardProxy.size.height)
                        }
                    }
                    .onPreferenceChange(CoverCardHeightKey.self) { cardHeight = $0 }
                    .position(x: cardCenterX(in: proxy), y: cardCenterY(in: proxy))
                    .transition(.scale(scale: 0.9, anchor: .top).combined(with: .opacity))
            }
        }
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
        // Keep the card on screen; shift up only when it would run off the bottom.
        let top = min(idealTop, max(8, proxy.size.height - 12 - cardHeight))
        return top + cardHeight / 2
    }

    @ViewBuilder
    private var card: some View {
        PlaylistCoverEditCard(playlistID: playlistID, coverURL: coverURL, onSaved: onSaved, onDismiss: onDismiss)
    }
}

/// Measured card height, for the vertical clamp.
private struct CoverCardHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 200
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Liquid-glass compact card shell for the cover editor. Same modifier as
/// the batch toolbar, the tab bar and the sidebar: native liquid glass on
/// iOS 26+, legacy material below.
private struct CoverPopoverCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 10) {
            content()
        }
        .padding(14)
        .modifier(FloatingGlassSurface(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)))
    }
}

private struct PlaylistCoverEditCard: View {
    let playlistID: Int
    let coverURL: String?
    let onSaved: (String) -> Void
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
        CoverPopoverCard {
            Text("更换封面")
                .font(.headline)
            #if os(iOS)
            Group {
                if let pickedImage {
                    Image(uiImage: pickedImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    CachedAsyncImage(url: coverURL?.resizedImageURL(256), animated: false) {
                        Image(systemName: "photo")
                            .resizable()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            PhotosPicker(selection: $pickedItem, matching: .images) {
                Label("从相册选择", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .onChange(of: pickedItem) { _ in Task { await loadPicked() } }
            #else
            Group {
                CachedAsyncImage(url: coverURL?.resizedImageURL(256), animated: false) {
                    Image(systemName: "photo")
                        .resizable()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("封面更换请在 iPhone 上操作。")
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
            let newCoverURL = try await NeteaseAPI.updatePlaylistCover(id: playlistID, imageData: jpeg, imgSize: pickedSize)
            ToastCenter.shared.show(String(localized: "封面已更新"))
            onSaved(newCoverURL)
            onDismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    #endif
}
