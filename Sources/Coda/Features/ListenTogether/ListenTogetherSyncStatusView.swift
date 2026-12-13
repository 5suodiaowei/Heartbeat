import SwiftUI

#if os(iOS)

/// 房间页里的同步状态卡片：是否已同步、上次同步时间、手动立即同步。
struct ListenTogetherSyncStatusView: View {
    @EnvironmentObject private var listenTogether: ListenTogetherStore

    @State private var isRefreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 13) {
                statusIcon

                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle)
                        .font(.headline)

                    Text(statusDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Text(
                    listenTogether.isHost
                        ? String(localized: "房主")
                        : String(localized: "参与者")
                )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        statusColor.opacity(0.12),
                        in: .capsule
                    )
            }

            Divider()

            HStack(spacing: 12) {
                lastSyncLabel

                Spacer()

                Button {
                    ButtonHaptics.tap()
                    refresh()
                } label: {
                    if isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(String(localized: "正在同步播放"))
                    } else {
                        Label(
                            String(localized: "立即同步"),
                            systemImage: "arrow.clockwise"
                        )
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRefreshing)
            }
            .font(.footnote)
        }
        .padding(.vertical, 5)
        .animation(
            .default,
            value: listenTogether.connectionState
        )
    }

    @ViewBuilder
    private var statusIcon: some View {
        ZStack {
            Circle()
                .fill(statusColor.opacity(0.14))

            if listenTogether.connectionState == .reconnecting {
                ProgressView()
                    .tint(statusColor)
                    .controlSize(.small)
            } else {
                Image(systemName: statusSystemImage)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(statusColor)
            }
        }
        .frame(width: 42, height: 42)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var lastSyncLabel: some View {
        if let lastSyncDate = listenTogether.lastSyncDate {
            Label {
                HStack(spacing: 3) {
                    Text(String(localized: "上次同步"))
                    Text(lastSyncDate, style: .relative)
                }
            } icon: {
                Image(systemName: "clock")
            }
            .foregroundStyle(.secondary)
        } else {
            Label(
                String(localized: "等待首次同步"),
                systemImage: "clock"
            )
            .foregroundStyle(.secondary)
        }
    }

    private var statusTitle: String {
        switch listenTogether.connectionState {
        case .idle:
            String(localized: "正在准备同步播放…")
        case .connected:
            String(localized: "播放已同步。")
        case .reconnecting:
            String(localized: "正在恢复房间连接…")
        }
    }

    private var statusDetail: String {
        switch listenTogether.connectionState {
        case .idle:
            String(localized: "正在读取房间播放状态…")
        case .connected:
            String(localized: "正在与房间同步播放…")
        case .reconnecting:
            String(localized: "正在尝试重新连接一起听房间…")
        }
    }

    private var statusSystemImage: String {
        switch listenTogether.connectionState {
        case .idle:
            "clock"
        case .connected:
            "checkmark"
        case .reconnecting:
            "arrow.clockwise"
        }
    }

    private var statusColor: Color {
        switch listenTogether.connectionState {
        case .idle:
            .secondary
        case .connected:
            .green
        case .reconnecting:
            .orange
        }
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task { @MainActor in
            await listenTogether.refresh()
            isRefreshing = false
        }
    }
}
#endif
