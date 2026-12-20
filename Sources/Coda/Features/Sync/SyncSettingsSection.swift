import SwiftUI
import UniformTypeIdentifiers

struct SyncSettingsSection: View {
    @ObservedObject private var sync = SyncService.shared
    @EnvironmentObject private var fileImporter: FilePicker
    @State private var connectionError: String?

    private var errorMessage: String? { connectionError ?? sync.errorMessage }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Toggle("同步", isOn: Binding(
                    get: { sync.enabled },
                    set: { enabled in
                        Task {
                            connectionError = nil
                            if enabled {
                                do { if try await !sync.enable() { pickDirectory() } }
                                catch is CancellationError { return }
                                catch { connectionError = error.localizedDescription }
                            } else { await sync.disable() }
                        }
                    }
                ))
                Text("在设备间接续播放和同步设置。开启后请选择 iCloud Drive 中的文件夹，各设备选同一个")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            // Shown before sync is on too, so the choice comes before the first round.
            choice("同步账号", detail: "在一台设备上登录或退出，其他设备会跟着改变。关闭只影响本机：账号保持登录，本机上传的登录信息会从 iCloud 移除", isOn: sync.includesAccounts) { sync.setIncludesAccounts($0) }
            if sync.connected {
                manualButton("立即上传", systemImage: "icloud.and.arrow.up", activity: .upload, done: "已上传到 iCloud") {
                    await sync.uploadNow()
                }
                manualButton("立即同步", systemImage: "arrow.triangle.2.circlepath.icloud", activity: .sync, done: "同步完成") {
                    await sync.syncNow()
                }
                folderRow
            } else if sync.enabled || errorMessage != nil {
                Button("重新连接") { pickDirectory() }
                #if os(macOS)
                .controlSize(.small)
                #endif
            }
            if let error = errorMessage {
                Text(error).font(Theme.Typography.caption).foregroundStyle(.red)
            }
        } header: {
            SettingsPageHeader("iCloud 同步")
        }
    }

    private func choice(_ title: LocalizedStringKey, detail: LocalizedStringKey, isOn: Bool,
                        set: @escaping (Bool) -> Void) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Toggle(title, isOn: Binding(get: { isOn }, set: set))
            Text(detail)
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func manualButton(_ title: LocalizedStringKey, systemImage: String, activity: SyncService.ManualActivity,
                              done: String.LocalizationValue, action: @escaping () async -> Bool) -> some View {
        Button {
            Task {
                let succeeded = await action()
                ToastCenter.shared.show(succeeded ? String(localized: done)
                                                  : sync.errorMessage ?? String(localized: "同步未完成，请稍后再试"))
            }
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                #if os(iOS)
                Spacer()
                #endif
                if sync.manualActivity == activity { ProgressView().controlSize(.small) }
            }
            .contentShape(Rectangle())
        }
        .disabled(sync.manualActivity != nil)
    }

    private var folderRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                if let name = sync.directoryName { Text("同步文件夹：\(name)") }
                if let date = sync.lastSyncedAt {
                    Text("上次同步：\(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("更换") { pickDirectory() }
                .buttonStyle(.borderless)
        }
    }

    private func pickDirectory() {
        // Multiple selection on iOS, as for sources and plugins: re-signed
        // installs can leave a single-selection picker unresponsive. Never
        // `asCopy`: sync needs the folder itself, not a copy of it.
        #if os(iOS)
        let allowsMultipleSelection = true
        #else
        let allowsMultipleSelection = false
        #endif
        fileImporter.present([.folder], allowsMultipleSelection: allowsMultipleSelection) { result in
            switch result {
            case .success(let directories):
                guard let directory = directories.first else { return }
                guard directories.count == 1 else {
                    connectionError = String(localized: "只能选择一个同步文件夹，请重新选择")
                    return
                }
                connectionError = nil
                Task { await sync.connect(to: directory) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    connectionError = error.localizedDescription
                }
            }
        }
    }
}
