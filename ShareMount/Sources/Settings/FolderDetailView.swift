import SwiftUI
import AppKit

/// One linked folder's page in Settings: its name and its places, best first.
struct FolderDetailView: View {

    let folder: LinkedFolder
    @ObservedObject var manager: FolderManager
    let removed: () -> Void

    @State private var name: String
    @State private var confirmingRemove = false

    init(folder: LinkedFolder, manager: FolderManager, removed: @escaping () -> Void) {
        self.folder = folder
        _manager = ObservedObject(wrappedValue: manager)
        self.removed = removed
        _name = State(initialValue: folder.name)
    }

    private var state: FolderState { manager.state(of: folder) }
    private var store: FolderStore { .shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                Card {
                    HStack(spacing: 12) {
                        Text("Name").frame(width: 90, alignment: .leading).foregroundColor(.secondary)
                        TextField("Name", text: $name)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .onChange(of: name) { newName in
                                store.mutate(folder.id) { $0.name = newName }
                            }
                    }
                    .padding(12)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Places").font(.headline)
                    Text("ShareMount uses the first place on this list it can reach. Put the closest first, for example home, then work, then Tailscale for everywhere else.")
                        .font(.callout).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Card {
                    if folder.sources.isEmpty {
                        Text("No places yet. Add one below.")
                            .foregroundColor(.secondary)
                            .padding(12)
                    }
                    ForEach(Array(folder.sources.enumerated()), id: \.element.id) { index, source in
                        if index > 0 { Divider() }
                        SourceRow(folderID: folder.id, source: source, index: index,
                                  count: folder.sources.count, inUse: isInUse(source))
                    }
                    Divider()
                    HStack {
                        Button {
                            choosePlace()
                        } label: {
                            Label("Add a Place from Finder…", systemImage: "folder.badge.plus")
                        }
                        Button("Type an Address") {
                            store.mutate(folder.id) {
                                $0.sources.append(FolderSource(label: "", location: "smb://"))
                            }
                        }
                        Spacer()
                    }
                    .buttonStyle(.borderless)
                    .padding(12)
                }

                Card {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "sidebar.left").foregroundColor(.secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Open it from Finder").font(.headline)
                            Text("“\(folder.linkName)” is in the ShareMount Folders folder in your home folder and always opens the place in use. Drag ShareMount Folders to the Finder sidebar once to keep it one click away.")
                                .font(.callout).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Show in Finder") { manager.revealLinksFolder() }
                    }
                    .padding(12)
                }

                HStack {
                    Spacer()
                    Button("Remove Folder…") { confirmingRemove = true }
                        .buttonStyle(.borderless)
                        .foregroundColor(Color(nsColor: .systemRed))
                }
            }
            .padding(24)
        }
        .confirmationDialog("Remove “\(folder.name)”?", isPresented: $confirmingRemove) {
            Button("Remove Folder", role: .destructive) {
                store.remove(folder.id)
                removed()
            }
        } message: {
            Text("Its shortcut in ShareMount Folders is removed. Nothing on your drives or servers is deleted.")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 13)
                .fill(Color(nsColor: state.tint).opacity(0.15))
                .frame(width: 52, height: 52)
                .overlay(Image(systemName: "folder")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundColor(Color(nsColor: state.tint)))
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.name.isEmpty ? "Untitled" : folder.name)
                    .font(.system(size: 20, weight: .bold))
                    .lineLimit(1)
                Text(state.summary)
                    .font(.callout)
                    .foregroundColor(Color(nsColor: state.tint))
            }
            Spacer()
            switch state {
            case .using:
                Button("Open") { manager.open(folder) }
            case .needsPassword:
                Button("Sign In…") { manager.signIn(folder) }.buttonStyle(.borderedProminent)
            default:
                Button("Check Now") { manager.checkNow() }
            }
        }
    }

    private func isInUse(_ source: FolderSource) -> Bool {
        guard case .using(_, let path) = state else { return false }
        let mounts = MountManager.mountedVolumes().map { ($0.from, $0.path) }
        return source.localPath(in: mounts) == path
    }

    /// Pick a folder on a connected share; its address becomes a new place.
    private func choosePlace() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        panel.message = "Choose the folder on a connected network drive."
        panel.prompt = "Add Place"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let mounts = MountManager.mountedVolumes().map { ($0.from, $0.path, $0.fsType) }
        guard let location = FolderSource.location(forFolderAt: path, mounts: mounts) else {
            ConnectionManager.alert("That folder isn’t on a network drive",
                                    "Choose a folder on a drive that’s connected over the network, or use Type an Address.")
            return
        }
        store.mutate(folder.id) {
            $0.sources.append(FolderSource(label: FolderSource.suggestedLabel(for: location),
                                           location: location))
            if $0.name.isEmpty || $0.name == "New Folder" { $0.name = url.lastPathComponent }
        }
        if name.isEmpty || name == "New Folder" { name = url.lastPathComponent }
    }
}

/// One place: its label, address, and buttons to reorder or remove it.
private struct SourceRow: View {
    let folderID: LinkedFolder.ID
    let source: FolderSource
    let index: Int
    let count: Int
    let inUse: Bool

    @State private var label: String
    @State private var location: String

    init(folderID: LinkedFolder.ID, source: FolderSource, index: Int, count: Int, inUse: Bool) {
        self.folderID = folderID
        self.source = source
        self.index = index
        self.count = count
        self.inUse = inUse
        _label = State(initialValue: source.label)
        _location = State(initialValue: source.location)
    }

    private var store: FolderStore { .shared }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(index + 1).")
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: 22, alignment: .trailing)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Label, e.g. Home", text: $label)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 180)
                        .onChange(of: label) { new in edit { $0.label = new } }
                    if inUse {
                        Text("In use")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(Color(nsColor: .systemGreen))
                    }
                }
                TextField("smb://server/Share/Folder", text: $location)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { commitLocation() }
                    .onChange(of: location) { _ in commitLocation() }
                if source.share == nil {
                    Text("Enter an address like smb://server/Share/Folder.")
                        .font(.caption).foregroundColor(Color(nsColor: .systemOrange))
                }
            }
            VStack(spacing: 2) {
                Button { move(by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0)
                    .help("Try this place earlier")
                Button { move(by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == count - 1)
                    .help("Try this place later")
            }
            .buttonStyle(.borderless)
            Button {
                store.mutate(folderID) { $0.sources.removeAll { $0.id == source.id } }
            } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Remove this place")
                .padding(.top, 4)
        }
        .padding(12)
    }

    private func commitLocation() {
        let new = location
        edit { $0.location = new }
    }

    private func edit(_ change: (inout FolderSource) -> Void) {
        store.mutate(folderID) { folder in
            guard let i = folder.sources.firstIndex(where: { $0.id == source.id }) else { return }
            change(&folder.sources[i])
        }
    }

    private func move(by offset: Int) {
        store.mutate(folderID) { folder in
            guard let i = folder.sources.firstIndex(where: { $0.id == source.id }) else { return }
            let j = i + offset
            guard folder.sources.indices.contains(j) else { return }
            folder.sources.swapAt(i, j)
        }
    }
}
