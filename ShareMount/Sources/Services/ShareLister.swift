import Foundation

enum ShareListError: Error, LocalizedError {
    /// smbutil reported an authentication problem; `detail` is its own words.
    case authRequired(detail: String?)
    case timedOut
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .authRequired: return "This computer needs a username and password."
        case .timedOut: return "The computer didn’t answer. It may be asleep or offline."
        case .failed(let message): return message
        }
    }
}

/// Lists the disk shares a server offers by running `smbutil view`.
/// macOS has no public API for this, and `smbutil` ships with every Mac.
/// A computer's drives, and whether the given username/password is what
/// signed in (false = macOS signed in its own way, or as a guest).
struct ShareListing {
    let shares: [String]
    let usedCredentials: Bool
}

enum ShareLister {

    /// List the drives; if the username/password is rejected, try once more
    /// with none (an existing Finder connection, Apple ID or guest access).
    /// Blocks on the network — call off the main thread.
    static func list(host: String, credentials: Credentials?) throws -> ShareListing {
        do {
            let shares = try listShares(host: host, credentials: credentials)
            NSLog("ShareMount: listed \(shares.count) drives on \(host)")
            return ShareListing(shares: shares, usedCredentials: credentials != nil)
        } catch let error as ShareListError {
            NSLog("ShareMount: listing drives on \(host) failed: \(error)")
            guard case .authRequired = error, credentials != nil,
                  let shares = try? listShares(host: host, credentials: nil)
            else { throw error }
            NSLog("ShareMount: listed \(shares.count) drives on \(host) with no username/password")
            return ShareListing(shares: shares, usedCredentials: false)
        }
    }

    /// Blocks on the network — call off the main thread.
    static func listShares(host: String, credentials: Credentials?) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/smbutil")
        // -N: never prompt for a password on the terminal (there isn't one).
        process.arguments = ["view", "-N", SMBShareList.smbutilURL(host: host, credentials: credentials)]
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + 20) == .timedOut {
            process.terminate()
            throw ShareListError.timedOut
        }

        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        var errors = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else {
            errors = SMBShareList.maskingPassword(in: errors, credentials: credentials)
            let message = errors.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = (errors + output).lowercased()
            if lower.contains("auth") || lower.contains("permission denied") || lower.contains("password") {
                throw ShareListError.authRequired(detail: message.isEmpty ? nil : message)
            }
            throw ShareListError.failed(message.isEmpty
                ? "Couldn’t list shares (smbutil exited with status \(process.terminationStatus))."
                : message)
        }
        return SMBShareList.diskShares(fromSmbutilOutput: output)
    }
}
