import SwiftUI
import UniformTypeIdentifiers

struct PreferencesView: View {

    // Edit a working copy; commit to the store on every change.
    @State private var shares: [Share] = ShareStore.shared.shares
    @State private var selection: Share.ID?
    @State private var launchAtLogin: Bool = LoginItem.isEnabled
    @State private var showBrowser = false
    @State private var isDropTargeted = false
    @State private var dropMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                shareList.frame(minWidth: 180)
                detail.frame(minWidth: 280)
            }
            Divider()
            footer
        }
        .frame(minWidth: 520, minHeight: 360)
        .overlay(dropHighlight)
        .sheet(isPresented: $showBrowser) { NetworkBrowserView() }
        .onDrop(of: [.fileURL, .url], isTargeted: $isDropTargeted, perform: handleDrop)
        // Keep the working copy in step with shares added elsewhere
        // (e.g. dropped on the menu bar icon while this window is open).
        .onReceive(ShareStore.shared.$shares) { latest in
            if latest != shares { shares = latest }
        }
    }

    // MARK: Drag & drop

    @ViewBuilder
    private var dropHighlight: some View {
        if isDropTargeted {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .background(Color.accentColor.opacity(0.08))
                .overlay(Text("Drop a network folder to add it").font(.headline))
                .padding(4)
                .allowsHitTesting(false)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let wanted = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !wanted.isEmpty else { return false }

        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in wanted {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let outcomes = ShareImporter.importDropped(urls)
            for outcome in outcomes {
                switch outcome {
                case .added(let s), .duplicate(let s): selection = s.id
                case .unsupported: break
                }
            }
            let problems = outcomes.filter { if case .unsupported = $0 { return true } else { return false } }
            dropMessage = problems.isEmpty ? nil : ShareImporter.message(for: problems)
        }
        return true
    }

    // MARK: List

    private var shareList: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(shares) { share in
                    Text(share.displayName.isEmpty ? "Untitled" : share.displayName)
                        .tag(share.id)
                }
            }
            HStack(spacing: 2) {
                Button(action: addShare) { Image(systemName: "plus") }
                Button(action: removeSelected) { Image(systemName: "minus") }
                    .disabled(selection == nil)
                Spacer()
                Button { showBrowser = true } label: {
                    Label("Browse Network…", systemImage: "network")
                }
            }
            .buttonStyle(.borderless)
            .padding(6)
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let index = selectedIndex {
            Form {
                TextField("Display name", text: Binding(
                    get: { shares[index].displayName },
                    set: { shares[index].displayName = $0; persist() }))

                TextField("Network location", text: Binding(
                    get: { shares[index].location },
                    set: { shares[index].location = $0; persist() }))

                Text("Example: smb://192.168.1.10/Media — or drag a mounted network folder onto this window.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding()
        } else {
            Text("Select a share, click + to add one, or drag a mounted network folder here.")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if let dropMessage {
                Text(dropMessage).font(.caption).foregroundColor(.red)
            }
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { newValue in
                    LoginItem.setEnabled(newValue)
                    let actual = LoginItem.isEnabled
                    if actual != newValue { launchAtLogin = actual }   // revert on failure
                }
            Spacer()
        }
        .padding()
    }

    // MARK: Mutations

    private var selectedIndex: Int? {
        guard let selection else { return nil }
        return shares.firstIndex { $0.id == selection }
    }

    private func addShare() {
        let new = Share(displayName: "New Share", location: "")
        shares.append(new)
        selection = new.id
        persist()
    }

    private func removeSelected() {
        guard let index = selectedIndex else { return }
        shares.remove(at: index)
        selection = nil
        persist()
    }

    private func persist() {
        ShareStore.shared.replaceAll(shares)
    }
}
