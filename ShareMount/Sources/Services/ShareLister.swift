import Foundation

enum ShareListError: Error {
    case invalidHost
    case authRequired
    case failed(String)
}

/// Lists the disk shares a server offers, using the system `smbutil view`.
/// (NetFS has no public share-enumeration API.)
enum ShareLister {

    /// Blocking — call off the main thread. Pass nil credentials for guest access.
    static func list(host: String, credentials: Credentials?) throws -> [String] {
        // The host ends up in an argument, so only allow hostname/IP characters.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_:[]")
        guard !host.isEmpty, host.unicodeScalars.allSatisfy(allowed.contains) else {
            throw ShareListError.invalidHost
        }

        var args = ["view", "-N"]   // -N: never prompt on the terminal
        if let credentials, !credentials.username.isEmpty {
            // Note: smbutil only accepts the password in its argument list, so it's
            // briefly visible to other processes of the same user while it runs.
            let user = credentials.username.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? ""
            let pass = credentials.password.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? ""
            args.append("//\(user):\(pass)@\(host)")
        } else {
            args.append("-G")
            args.append("//\(host)")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/smbutil")
        process.arguments = args
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        do { try process.run() } catch { throw ShareListError.failed(error.localizedDescription) }

        // Don't hang forever on an unreachable server.
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watchdog)

        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        let stdout = String(decoding: outData, as: UTF8.self)
        let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

        guard process.terminationStatus == 0 else {
            let lower = stderr.lowercased()
            if lower.contains("authentication") || lower.contains("permission denied") || lower.contains("not permitted") {
                throw ShareListError.authRequired
            }
            throw ShareListError.failed(stderr.isEmpty ? "Could not reach “\(host)”." : stderr)
        }
        return parse(stdout)
    }

    /// Parses `smbutil view` output, keeping visible disk shares only:
    ///
    ///     Share        Type    Comments
    ///     -------------------------------
    ///     Media        Disk
    ///     IPC$         Pipe    IPC Service
    static func parse(_ output: String) -> [String] {
        var names: [String] = []
        for line in output.split(separator: "\n") {
            guard let range = line.range(of: #"\s{2,}Disk\b"#, options: .regularExpression) else { continue }
            let name = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !name.hasSuffix("$") { names.append(name) }
        }
        return names
    }
}
