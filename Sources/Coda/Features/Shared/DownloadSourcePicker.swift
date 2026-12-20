import SwiftUI

/// A song waiting for the user to pick its download quality.
struct DownloadSourceRequest: Identifiable {
    let id = UUID()
    let track: Track
}

/// Single-song download sheet: download at the preferred quality or choose a specific tier.
struct DownloadSourcePicker: View {
    let track: Track
    @ObservedObject private var settings = SettingsManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.name).font(.headline).lineLimit(2)
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(.vertical, 2)
                }
                Section {
                    Button { download(quality: settings.preferredDownloadQuality) } label: {
                        LabeledContent("使用默认下载音质", value: settings.preferredDownloadQuality.displayName)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    DownloadQualityMenu(title: "选择指定音质下载", showsIcon: false) { download(quality: $0) }
                } header: {
                    Text("下载音质")
                } footer: {
                    Text("优先从歌曲所属平台获取，不可用时自动查找其他已启用平台。")
                }
            }
            .pageFormRows()
            .pageFormStyle()
            .navigationTitle("下载歌曲")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 300, idealHeight: 340)
        #endif
    }

    private var subtitle: String {
        [track.artistNames, track.album.name].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func download(quality: AudioQuality) {
        let track = track
        dismiss()
        MeteredDownloadCenter.shared.confirmNetwork(bulk: false, count: 1, network: DownloadManager.shared.network) { metered in
            Task { await DownloadManager.shared.enqueue(track: track, quality: quality.rawValue, allowsMetered: metered) }
        }
    }
}

/// A source row: title, a detail line, and its state on the trailing edge.
struct SourceOptionLabel: View {
    let title: String
    let detail: String
    /// In red under the detail: no permission, or a tier the file does not hold.
    var warning: String? = nil
    var isLoading = false
    var isAvailable = true
    var isBest = false
    var isCurrent = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).foregroundStyle(isAvailable || isLoading ? .primary : .secondary)
                    if isBest {
                        Text("最佳")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Theme.accent.opacity(0.12), in: Capsule())
                    }
                }
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let warning, !warning.isEmpty {
                    Text(warning).font(.caption).foregroundStyle(.red).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if isLoading {
                ProgressView().controlSize(.small)
            } else if isCurrent {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
            } else if isAvailable {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
