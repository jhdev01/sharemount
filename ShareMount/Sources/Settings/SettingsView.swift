import SwiftUI

enum SettingsPage: Hashable {
    case drive(Share.ID)
    case folder(LinkedFolder.ID)
    case general
}

/// Lets the window controller choose which page Settings shows.
final class SettingsRouter: ObservableObject {
    @Published var page: SettingsPage?
}

struct SettingsView: View {

    @ObservedObject var router: SettingsRouter
    @ObservedObject var store: ShareStore
    @ObservedObject var manager: ConnectionManager
    let addDrive: () -> Void
    @ObservedObject var folders: FolderStore = .shared
    @ObservedObject var folderManager: FolderManager = .shared

    var body: some View {
        NavigationSplitView {
            List(selection: $router.page) {
                Section("Drives") {
                    ForEach(store.shares) { share in
                        SidebarDriveRow(share: share, state: manager.state(of: share))
                            .tag(SettingsPage.drive(share.id))
                    }
                    Button(action: addDrive) {
                        Label("Add a Drive…", systemImage: "plus")
                            .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.borderless)
                }
                Section("Folders") {
                    ForEach(folders.folders) { folder in
                        SidebarFolderRow(folder: folder, state: folderManager.state(of: folder))
                            .tag(SettingsPage.folder(folder.id))
                    }
                    Button(action: addFolder) {
                        Label("Add a Folder…", systemImage: "plus")
                            .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.borderless)
                    .help("A folder that opens from a different place at home, at work, or away")
                }
                Section("App") {
                    Label("General", systemImage: "gearshape")
                        .tag(SettingsPage.general)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            detail
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    @ViewBuilder
    private var detail: some View {
        switch router.page {
        case .drive(let id):
            if let share = store.shares.first(where: { $0.id == id }) {
                DriveDetailView(share: share, manager: manager)
                    .id(id)
            } else {
                placeholder
            }
        case .folder(let id):
            if let folder = folders.folders.first(where: { $0.id == id }) {
                FolderDetailView(folder: folder, manager: folderManager) {
                    router.page = nil
                }
                .id(id)
            } else {
                placeholder
            }
        case .general:
            GeneralSettingsView()
        case nil:
            placeholder
        }
    }

    private func addFolder() {
        let folder = LinkedFolder(name: "New Folder")
        folders.add(folder)
        router.page = .folder(folder.id)
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "externaldrive")
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text(store.shares.isEmpty ? "No drives yet." : "Choose a drive on the left.")
                .foregroundColor(.secondary)
            if store.shares.isEmpty {
                Button("Add a Drive…", action: addDrive)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SidebarDriveRow: View {
    let share: Share
    let state: DriveState

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color(nsColor: state.tint))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(share.displayName.isEmpty ? "Untitled" : share.displayName)
                    .lineLimit(1)
                Text(share.computerName)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct SidebarFolderRow: View {
    let folder: LinkedFolder
    let state: FolderState

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color(nsColor: state.tint))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.name.isEmpty ? "Untitled" : folder.name)
                    .lineLimit(1)
                Text(state.summary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}
