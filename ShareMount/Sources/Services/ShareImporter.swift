import Foundation

/// Turns things dropped on the app (a mounted network folder from Finder, or
/// an `smb://` link) into configured shares.
enum ShareImporter {

    enum Outcome {
        case added(Share)
        case duplicate(Share)       // already configured
        case unsupported(URL)       // not a folder on an SMB share
    }

    static func importDropped(_ urls: [URL]) -> [Outcome] {
        urls.map { url in
            guard let share = makeShare(from: url) else { return .unsupported(url) }
            if let existing = existingShare(matching: share) { return .duplicate(existing) }
            ShareStore.shared.add([share])
            return .added(share)
        }
    }

    /// A configured share that points at the same host and share name.
    private static func existingShare(matching share: Share) -> Share? {
        guard let host = share.host, let name = share.shareName else { return nil }
        return ShareStore.shared.shares.first { $0.refersTo(host: host, shareName: name) }
    }

    private static func makeShare(from url: URL) -> Share? {
        let location: String
        if url.isFileURL {
            guard let smb = MountManager.smbLocation(forFolder: url) else { return nil }
            location = smb
        } else if url.scheme?.lowercased() == "smb" {
            location = url.absoluteString
        } else {
            return nil
        }

        var share = Share(displayName: "", location: location)
        guard share.host != nil, let name = share.shareName else { return nil }
        share.displayName = name.removingPercentEncoding ?? name
        return share
    }

    /// One-line summary for alerts / status feedback.
    static func message(for outcomes: [Outcome]) -> String {
        outcomes.map { outcome in
            switch outcome {
            case .added(let s):       return "Added “\(s.displayName)”."
            case .duplicate(let s):   return "“\(s.displayName)” is already in your shares."
            case .unsupported(let u): return "“\(u.lastPathComponent)” isn’t a folder on a mounted SMB share. Connect to the share first, then drag its folder in."
            }
        }.joined(separator: "\n")
    }
}
