import SwiftUI

/// Sheet for finding SMB servers on the network, listing their shares, and
/// adding them to ShareMount.
struct NetworkBrowserView: View {

    @Environment(\.dismiss) private var dismiss
    @StateObject private var discovery = NetworkDiscovery()

    @State private var listSelection: String?       // hostname picked in the list
    @State private var currentHost: String?         // host whose shares are shown
    @State private var manualHost = ""
    @State private var shares: [String] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var needsCredentials = false
    @State private var username = ""
    @State private var password = ""
    @State private var addedKeys: Set<String> = []  // "host/share" added this session

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                hostColumn.frame(minWidth: 190, maxWidth: 260)
                shareColumn.frame(minWidth: 280)
            }
            Divider()
            HStack {
                if discovery.isSearching { ProgressView().controlSize(.small) }
                Text(discovery.isSearching ? "Searching the network…" : "")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(10)
        }
        .frame(width: 580, height: 400)
        .onAppear { discovery.start() }
        .onDisappear { discovery.stop() }
        .onChange(of: listSelection) { newValue in
            if let newValue { select(host: newValue) }
        }
    }

    // MARK: Hosts

    private var hostColumn: some View {
        VStack(spacing: 0) {
            List(selection: $listSelection) {
                ForEach(discovery.hosts) { host in
                    Label(host.name, systemImage: "server.rack").tag(host.hostname)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("Not listed? Enter an address:").font(.caption).foregroundColor(.secondary)
                HStack {
                    TextField("192.168.1.10", text: $manualHost)
                        .onSubmit(connectManual)
                    Button("Browse", action: connectManual)
                        .disabled(manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(8)
        }
    }

    // MARK: Shares

    @ViewBuilder
    private var shareColumn: some View {
        if let host = currentHost {
            VStack(alignment: .leading, spacing: 0) {
                Text(host).font(.headline).padding([.top, .horizontal], 10).padding(.bottom, 6)
                if isLoading {
                    centered { ProgressView("Looking for shares…") }
                } else if needsCredentials {
                    credentialsForm(host: host)
                } else if let errorMessage {
                    centered { Text(errorMessage).foregroundColor(.red).multilineTextAlignment(.center).padding() }
                } else if shares.isEmpty {
                    centered { Text("No shares found.").foregroundColor(.secondary) }
                } else {
                    List(shares, id: \.self) { name in
                        HStack {
                            Image(systemName: "externaldrive")
                            Text(name)
                            Spacer()
                            if addedKeys.contains(key(host, name)) {
                                Label("Added", systemImage: "checkmark").foregroundColor(.secondary)
                            } else {
                                Button("Add") { add(share: name, host: host) }
                            }
                        }
                    }
                }
            }
        } else {
            centered { Text("Choose a server to see its shares.").foregroundColor(.secondary) }
        }
    }

    private func credentialsForm(host: String) -> some View {
        Form {
            Text("“\(host)” needs a username and password to list its shares.")
                .font(.caption).foregroundColor(.secondary)
            TextField("Username", text: $username)
            SecureField("Password", text: $password)
            HStack {
                Spacer()
                Button("Continue") {
                    load(host: host, credentials: Credentials(username: username, password: password))
                }
                .disabled(username.isEmpty)
                .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding()
    }

    private func centered<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Actions

    private func connectManual() {
        let host = manualHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        listSelection = nil
        select(host: host)
    }

    private func select(host: String) {
        currentHost = host
        needsCredentials = false
        username = KeychainStore.load(server: host)?.username ?? ""
        password = ""
        load(host: host, credentials: nil)
    }

    /// nil credentials → saved Keychain login if there is one, otherwise guest.
    private func load(host: String, credentials: Credentials?) {
        isLoading = true
        errorMessage = nil
        needsCredentials = false
        shares = []

        DispatchQueue.global(qos: .userInitiated).async {
            let creds = credentials ?? KeychainStore.load(server: host)
            let result = Result { try ShareLister.list(host: host, credentials: creds) }
            DispatchQueue.main.async {
                guard currentHost == host else { return }   // user moved on
                isLoading = false
                switch result {
                case .success(let names):
                    shares = names
                case .failure(let error):
                    switch error as? ShareListError {
                    case .authRequired?:
                        needsCredentials = true
                    case .invalidHost?:
                        errorMessage = "“\(host)” isn’t a valid server address."
                    case .failed(let message)?:
                        errorMessage = message
                    case nil:
                        errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private func add(share name: String, host: String) {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let new = Share(displayName: name, location: "smb://\(host)/\(encoded)")
        ShareStore.shared.add(new)   // no-op if it's already configured
        addedKeys.insert(key(host, name))
    }

    private func key(_ host: String, _ share: String) -> String { "\(host)/\(share)" }
}
