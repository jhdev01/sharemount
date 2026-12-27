import Foundation

/// A folder that can come from more than one place, e.g. "Clients" from the
/// iMac's 5 TB drive at home, from the Unraid server at work, and from the
/// same server over Tailscale anywhere else. ShareMount uses the first place
/// in `sources` it can reach and keeps a link (see `FolderManager`) that
/// always opens that copy.
struct LinkedFolder: Codable, Identifiable, Equatable {
    var id: UUID
    /// Name of the link in the ShareMount Folders folder, e.g. "Clients".
    var name: String
    /// Places to get it from, best first.
    var sources: [FolderSource]

    init(id: UUID = UUID(), name: String, sources: [FolderSource] = []) {
        self.id = id
        self.name = name
        self.sources = sources
    }

    /// The name used for the link on disk: no slashes or colons, never empty.
    var linkName: String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? "Untitled Folder" : cleaned
    }
}

/// One place a `LinkedFolder` can come from: a folder inside an SMB share,
/// e.g. "smb://tower.local/Theory Printing and Graphics/Clients".
struct FolderSource: Codable, Identifiable, Equatable {
    var id: UUID
    /// Shown in the menu, e.g. "Home", "Work", "Tailscale".
    var label: String
    /// Same forms a drive's location accepts, plus the folder path inside the share.
    var location: String

    init(id: UUID = UUID(), label: String, location: String) {
        self.id = id
        self.label = label
        self.location = location
    }

    /// The label, or one made from the address when it's blank.
    var displayLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? Self.suggestedLabel(for: location) : trimmed
    }

    /// The share this folder lives on, as a drive (for mounting and matching mounts).
    var share: Share? {
        let full = Share(displayName: label, location: location, autoConnect: false, awayHost: "")
        guard let url = full.url, let host = url.host, !host.isEmpty,
              let shareName = full.shareName,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        components.percentEncodedPath = "/" + (shareName.addingPercentEncoding(
            withAllowedCharacters: Self.componentAllowed) ?? shareName)
        guard let shareURL = components.url else { return nil }
        return Share(displayName: label, location: shareURL.absoluteString,
                     autoConnect: false, awayHost: "")
    }

    var host: String? { share?.host }

    /// The share, plus the away address (e.g. Tailscale) of a drive set up
    /// for the same share on the same computer, so a Home place on the iMac
    /// is also reachable over Tailscale and matches the drive's mount.
    func share(using drives: [Share]) -> Share? {
        guard var share, let host = share.host, let name = share.shareName else { return nil }
        if let drive = drives.first(where: { $0.refersTo(host: host, shareName: name) && $0.activeAwayHost != nil }) {
            share.awayHost = drive.activeAwayHost
            if share.serverName == nil { share.serverName = drive.serverName }
        }
        return share
    }

    /// Folders below the share, decoded, e.g. ["Clients"]. Empty = the whole share.
    var subpath: [String] {
        let full = Share(displayName: label, location: location, awayHost: "")
        guard let path = full.url?.path else { return [] }
        return Array(path.split(separator: "/").dropFirst().map(String.init))
    }

    /// The folder's path on this Mac, given the mounted volumes as
    /// (device, mountpoint) pairs, or nil if its share isn't mounted.
    func localPath(in mounts: [(from: String, path: String)], share: Share? = nil) -> String? {
        mountPoint(in: mounts, share: share).map { ([$0] + subpath).joined(separator: "/") }
    }

    /// Where this place's share is mounted (through any of `share`'s
    /// addresses, default: this place's own), or nil.
    func mountPoint(in mounts: [(from: String, path: String)], share: Share? = nil) -> String? {
        guard let share = share ?? self.share else { return nil }
        return mounts.first { mount in
            MountSource(mntFromName: mount.from).map { $0.matches(share) } ?? false
        }?.path
    }

    /// Location for a folder on a mounted SMB share (e.g. one picked with
    /// Choose…): `smb://host/share/sub/folder`. Any username in the device
    /// name is dropped. Nil if the path isn't on an SMB share.
    static func location(forFolderAt path: String,
                         mounts: [(from: String, path: String, fsType: String)]) -> String? {
        let owner = mounts
            .filter { $0.fsType == "smbfs" && (path == $0.path || path.hasPrefix($0.path + "/")) }
            .max { $0.path.count < $1.path.count }
        guard let owner, let source = MountSource(mntFromName: owner.from) else { return nil }
        let rest = path.dropFirst(owner.path.count).split(separator: "/").map(String.init)
        let encoded = ([source.shareName] + rest).map {
            $0.addingPercentEncoding(withAllowedCharacters: componentAllowed) ?? $0
        }
        return "smb://\(source.host)/" + encoded.joined(separator: "/")
    }

    /// A label to suggest for a new place: "Tailscale" for Tailscale
    /// addresses, else the computer's name.
    static func suggestedLabel(for location: String) -> String {
        let share = Share(displayName: "", location: location, awayHost: "")
        guard let host = share.host else { return "" }
        if Share.awayRouteName(for: host) == "Tailscale" { return "Tailscale" }
        return share.computerName
    }

    private static let componentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/;")
        return set
    }()
}
