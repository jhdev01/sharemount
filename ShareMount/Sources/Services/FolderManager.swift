import AppKit
import Combine
import Network

/// What a linked folder is doing right now.
enum FolderState: Equatable {
    /// Its link opens `path`, from the place called `label`.
    case using(label: String, path: String)
    case checking
    /// A place it could use turned down the saved password (or has none).
    case needsPassword(sourceID: FolderSource.ID, message: String)
    /// None of its places can be used right now.
    case unavailable(String)
    /// No places set up yet.
    case empty

    var tint: NSColor {
        switch self {
        case .using: return .systemGreen
        case .checking: return .systemBlue
        case .needsPassword: return .systemRed
        case .unavailable: return .systemOrange
        case .empty: return .secondaryLabelColor
        }
    }

    var summary: String {
        switch self {
        case .using(let label, _): return label.isEmpty ? "Connected" : "Using \(label)"
        case .checking: return "Checking…"
        case .needsPassword(_, let message): return message
        case .unavailable(let message): return message
        case .empty: return "No places set up yet"
        }
    }
}

/// Keeps every `LinkedFolder` pointed at the best place it can reach. For
/// each folder it walks the places in order, uses the first one whose
/// computer answers (connecting its share if needed), and points the
/// folder's link in ~/ShareMount Folders at it. Checks at launch, when the
/// network changes, after wake, and every minute, so moving between home,
/// work and elsewhere switches the links on its own.
final class FolderManager: ObservableObject {

    static let shared = FolderManager()

    /// Where the links live. Add this folder to the Finder sidebar.
    static let linksFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("ShareMount Folders", isDirectory: true)

    @Published private(set) var states: [LinkedFolder.ID: FolderState] = [:]

    /// Places whose password was turned down: skipped until Sign In.
    private var authFailed: [FolderSource.ID: String] = [:]
    /// Just typed in Sign In, tried once on the next check.
    private var typedCredentials: [FolderSource.ID: Credentials] = [:]
    /// Mountpoints this class connected (so it may disconnect them again).
    private var mountedHere: Set<String> = []
    private var checking = false
    private var checkAgain = false
    private var pending: DispatchWorkItem?
    private var timer: Timer?
    private var storeObserver: AnyCancellable?
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "ShareMount.folders", qos: .userInitiated)

    private init() {}

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            self?.schedule(after: 3)
        }
        monitor.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.schedule(after: 5)
        }
        timer = Timer.scheduledTimer(withTimeInterval: ConnectionManager.retryInterval, repeats: true) { [weak self] _ in
            self?.check()
        }
        storeObserver = FolderStore.shared.$folders
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.schedule(after: 2) }
        check()
    }

    func state(of folder: LinkedFolder) -> FolderState {
        states[folder.id] ?? (folder.sources.isEmpty ? .empty : .checking)
    }

    private func schedule(after seconds: TimeInterval) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Checking

    /// Re-pick the place for every folder and update the links. Main thread.
    func check() {
        guard !checking else { checkAgain = true; return }
        checking = true
        let folders = FolderStore.shared.folders
        let failed = authFailed
        let typed = typedCredentials
        typedCredentials = [:]
        let drives = ShareStore.shared.shares

        queue.async {
            var results: [LinkedFolder.ID: Pick] = [:]
            for folder in folders {
                results[folder.id] = Self.pick(for: folder, drives: drives, authFailed: failed, typed: typed)
            }
            DispatchQueue.main.async {
                self.apply(results, folders: folders)
                self.checking = false
                if self.checkAgain {
                    self.checkAgain = false
                    self.check()
                }
            }
        }
    }

    private struct Pick {
        var state: FolderState
        /// Set when this check connected a share: its mountpoint.
        var newMount: String?
        var newAuthFailures: [FolderSource.ID: String] = [:]
        /// Credentials that worked and should be saved, by host.
        var workedCredentials: (Credentials, [String])?
    }

    /// Choose the place for one folder. Runs on the background queue.
    /// `drives` lends each place the away address (Tailscale) of a drive on
    /// the same share, so e.g. Home on the iMac also works over Tailscale.
    private static func pick(for folder: LinkedFolder,
                             drives: [Share],
                             authFailed: [FolderSource.ID: String],
                             typed: [FolderSource.ID: Credentials]) -> Pick {
        guard !folder.sources.isEmpty else { return Pick(state: .empty) }
        var passwordProblem: (FolderSource.ID, String)?
        var lastProblem: String?
        var newAuthFailures: [FolderSource.ID: String] = [:]
        var workedCredentials: (Credentials, [String])?

        for source in folder.sources {
            guard let share = source.share(using: drives), share.host != nil else { continue }

            // Only places that answer count, so a password problem from a
            // place you're away from (e.g. Home) is never shown instead of
            // the place you could use.
            let reachable = share.allHosts.filter { Reachability.canConnect(to: $0) }
            guard !reachable.isEmpty else { continue }

            // Already connected (by ShareMount, a drive, or Finder)?
            if let path = source.localPath(in: currentMounts(), share: share) {
                if folderExists(path) {
                    var pick = Pick(state: .using(label: source.displayLabel, path: path),
                                    newAuthFailures: newAuthFailures)
                    pick.workedCredentials = workedCredentials
                    return pick
                }
                lastProblem = "“\(source.subpath.joined(separator: "/"))” isn’t on \(source.displayLabel)"
                continue
            }

            if let message = authFailed[source.id], typed[source.id] == nil {
                if passwordProblem == nil { passwordProblem = (source.id, message) }
                continue
            }

            let explicit = typed[source.id]
            let credentials = explicit
                ?? share.allHosts.lazy.compactMap { KeychainStore.load(server: $0) }.first
                ?? savedCredentials(for: folder, drives: drives)
            var mounted = false
            var refused = false
            for host in reachable {
                let target = host == share.host ? share : (share.awayShare ?? share)
                var usedSystemSignIn = false
                do {
                    try mount(target, credentials: credentials, usedSystemSignIn: &usedSystemSignIn)
                } catch MountError.authRequired {
                    NSLog("ShareMount: folder \(folder.name): \(host) turned down the sign-in")
                    refused = true
                    break
                } catch {
                    NSLog("ShareMount: folder \(folder.name): \(host) failed: \(error)")
                    lastProblem = error.localizedDescription
                    continue
                }
                NSLog("ShareMount: folder \(folder.name) connected \(host)/\(share.shareName ?? "?")")
                if let explicit, !usedSystemSignIn {
                    // Save under every address of this place, so it's found
                    // whichever way it's reached next time.
                    workedCredentials = (explicit, Array(Set(share.allHosts + [host])))
                }
                mounted = true
                break
            }
            if refused {
                let message = "Password needed for \(source.displayLabel)"
                newAuthFailures[source.id] = message
                if passwordProblem == nil { passwordProblem = (source.id, message) }
                continue
            }
            guard mounted else { continue }

            let mounts = currentMounts()
            guard let mountPoint = source.mountPoint(in: mounts, share: share),
                  let path = source.localPath(in: mounts, share: share) else { continue }
            guard folderExists(path) else {
                lastProblem = "“\(source.subpath.joined(separator: "/"))” isn’t on \(source.displayLabel)"
                continue
            }
            var pick = Pick(state: .using(label: source.displayLabel, path: path),
                            newMount: mountPoint, newAuthFailures: newAuthFailures)
            pick.workedCredentials = workedCredentials
            return pick
        }

        var pick: Pick
        if let problem = passwordProblem {
            pick = Pick(state: .needsPassword(sourceID: problem.0, message: problem.1),
                        newAuthFailures: newAuthFailures)
        } else {
            pick = Pick(state: .unavailable(lastProblem ?? "None of its places can be reached right now"),
                        newAuthFailures: newAuthFailures)
        }
        pick.workedCredentials = workedCredentials
        return pick
    }

    /// Mount, and if a saved password is turned down, let macOS sign in its
    /// own way (as drives do).
    private static func mount(_ share: Share, credentials: Credentials?,
                              usedSystemSignIn: inout Bool) throws {
        do {
            try MountManager.mount(share, credentials: credentials)
        } catch MountError.authRequired where credentials != nil {
            try MountManager.mount(share, credentials: nil)
            usedSystemSignIn = true
        }
    }

    /// Else a password saved for another of the folder's places: often the
    /// same server under another address (work vs. Tailscale).
    private static func savedCredentials(for folder: LinkedFolder, drives: [Share]) -> Credentials? {
        for source in folder.sources {
            for host in source.share(using: drives)?.allHosts ?? [] {
                if let saved = KeychainStore.load(server: host) { return saved }
            }
        }
        return nil
    }

    private static func currentMounts() -> [(from: String, path: String)] {
        MountManager.mountedVolumes().map { ($0.from, $0.path) }
    }

    private static func folderExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func apply(_ picks: [LinkedFolder.ID: Pick], folders: [LinkedFolder]) {
        var newStates: [LinkedFolder.ID: FolderState] = [:]
        for folder in folders {
            guard let pick = picks[folder.id] else { continue }
            newStates[folder.id] = pick.state
            for (id, message) in pick.newAuthFailures { authFailed[id] = message }
            if let mount = pick.newMount { mountedHere.insert(mount) }
            if let worked = pick.workedCredentials {
                for host in worked.1 { KeychainStore.save(worked.0, server: host) }
            }
            if case .using(_, let path) = pick.state {
                updateLink(named: folder.linkName, to: path)
            }
        }
        if newStates != states { states = newStates }
        removeOldLinks(keeping: Set(folders.map(\.linkName)))
        releaseUnusedMounts(inUse: newStates.values)
    }

    /// Disconnect shares ShareMount connected only for a folder that has
    /// since moved to another place, so a dead connection doesn't linger.
    /// Shares that are also drives are left to the drive's own settings.
    private func releaseUnusedMounts(inUse states: Dictionary<LinkedFolder.ID, FolderState>.Values) {
        let used = states.compactMap { state -> String? in
            if case .using(_, let path) = state { return path }
            return nil
        }
        let driveMounts = Set(ShareStore.shared.shares.compactMap { MountManager.mountPoint(for: $0) })
        for mount in mountedHere {
            let stillUsed = used.contains { $0 == mount || $0.hasPrefix(mount + "/") }
            guard !stillUsed else { continue }
            mountedHere.remove(mount)
            guard !driveMounts.contains(mount) else { continue }
            queue.async {
                // A gentle unmount fails if a file on it is open: then leave it,
                // unless the connection is already dead.
                if Darwin.unmount(mount, 0) != 0, !Reachability.mountResponds(at: mount) {
                    _ = Darwin.unmount(mount, MNT_FORCE)
                }
                NSLog("ShareMount: released folder share \(mount)")
            }
        }
    }

    // MARK: Links

    /// Point ~/ShareMount Folders/<name> at `path`, replacing it in one step
    /// so it's never missing. Never touches anything that isn't a link.
    private func updateLink(named name: String, to path: String) {
        let fm = FileManager.default
        let link = Self.linksFolder.appendingPathComponent(name)
        try? fm.createDirectory(at: Self.linksFolder, withIntermediateDirectories: true)
        if let current = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            if current == path { return }
        } else if fm.fileExists(atPath: link.path) {
            NSLog("ShareMount: \(link.path) is a real file or folder; not replacing it")
            return
        }
        let temp = Self.linksFolder.appendingPathComponent(".\(name).\(UUID().uuidString)")
        do {
            try fm.createSymbolicLink(atPath: temp.path, withDestinationPath: path)
            guard rename(temp.path, link.path) == 0 else {
                try? fm.removeItem(at: temp)
                return
            }
            NSLog("ShareMount: \(name) → \(path)")
        } catch {
            NSLog("ShareMount: couldn’t link \(name): \(error)")
        }
    }

    /// Remove links for folders that were removed or renamed.
    private func removeOldLinks(keeping names: Set<String>) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: Self.linksFolder.path) else { return }
        for item in items where !names.contains(item) && !item.hasPrefix(".") {
            let path = Self.linksFolder.appendingPathComponent(item).path
            if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
                try? fm.removeItem(atPath: path)
            }
        }
    }

    // MARK: Actions

    /// Ask for the password of the place that needs one, then check again.
    func signIn(_ folder: LinkedFolder) {
        guard case .needsPassword(let id, _) = state(of: folder),
              let source = folder.sources.first(where: { $0.id == id }),
              let share = source.share else { return }
        let hosts = source.share(using: ShareStore.shared.shares)?.allHosts ?? []
        let saved = hosts.lazy.compactMap { KeychainStore.load(server: $0) }.first
        guard let credentials = CredentialPrompt.ask(for: share, prefillUser: saved?.username ?? "")
        else { return }
        authFailed[id] = nil
        typedCredentials[id] = credentials
        check()
    }

    /// Forget password problems and check every folder now.
    func checkNow() {
        authFailed = [:]
        check()
    }

    func open(_ folder: LinkedFolder) {
        let link = Self.linksFolder.appendingPathComponent(folder.linkName)
        if case .using(_, let path) = state(of: folder) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        } else if FileManager.default.fileExists(atPath: link.path) {
            NSWorkspace.shared.open(link)
        }
    }

    func revealLinksFolder() {
        try? FileManager.default.createDirectory(at: Self.linksFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.linksFolder)
    }
}
