import XCTest

final class LinkedFolderTests: XCTestCase {

    private let unraid = FolderSource(label: "Work",
        location: "smb://tower.local/Theory Printing and Graphics/Clients")

    func testShareAndSubpath() {
        XCTAssertEqual(unraid.share?.host, "tower.local")
        XCTAssertEqual(unraid.share?.shareName, "Theory Printing and Graphics")
        XCTAssertEqual(unraid.subpath, ["Clients"])

        let deep = FolderSource(label: "Home", location: "halderman-imac.local/5TB/Theory/Clients")
        XCTAssertEqual(deep.share?.shareName, "5TB")
        XCTAssertEqual(deep.subpath, ["Theory", "Clients"])

        let whole = FolderSource(label: "", location: "smb://nas/Media")
        XCTAssertEqual(whole.subpath, [])
        XCTAssertNil(FolderSource(label: "", location: "smb://").share)
    }

    func testLocalPathFindsMountedShare() {
        let mounts: [(from: String, path: String)] = [
            ("/dev/disk3s1", "/"),
            ("//joey@tower.local/Theory%20Printing%20and%20Graphics", "/Volumes/Theory Printing and Graphics"),
        ]
        XCTAssertEqual(unraid.localPath(in: mounts), "/Volumes/Theory Printing and Graphics/Clients")
        XCTAssertEqual(unraid.mountPoint(in: mounts), "/Volumes/Theory Printing and Graphics")

        let tailscale = FolderSource(label: "Tailscale",
            location: "smb://tower.tail1234.ts.net/Theory Printing and Graphics/Clients")
        XCTAssertNil(tailscale.localPath(in: mounts), "a different host is a different place")
    }

    func testLocationForChosenFolder() {
        let mounts: [(from: String, path: String, fsType: String)] = [
            ("/dev/disk3s1", "/", "apfs"),
            ("//joey@Halderman-iMac.local/5TB", "/Volumes/5TB", "smbfs"),
        ]
        XCTAssertEqual(FolderSource.location(forFolderAt: "/Volumes/5TB/Theory Printing/Clients", mounts: mounts),
                       "smb://halderman-imac.local/5TB/Theory%20Printing/Clients")
        XCTAssertEqual(FolderSource.location(forFolderAt: "/Volumes/5TB", mounts: mounts),
                       "smb://halderman-imac.local/5TB")
        XCTAssertNil(FolderSource.location(forFolderAt: "/Users/joey/Desktop", mounts: mounts))

        // And it round-trips back to the same folder.
        let source = FolderSource(label: "",
            location: FolderSource.location(forFolderAt: "/Volumes/5TB/Theory Printing/Clients", mounts: mounts)!)
        XCTAssertEqual(source.localPath(in: mounts.map { ($0.from, $0.path) }),
                       "/Volumes/5TB/Theory Printing/Clients")
    }

    func testLabels() {
        XCTAssertEqual(FolderSource.suggestedLabel(for: "smb://tower.tail1234.ts.net/Share/Clients"), "Tailscale")
        XCTAssertEqual(FolderSource.suggestedLabel(for: "smb://halderman-imac.local/5TB/Clients"), "Halderman Imac")
        XCTAssertEqual(FolderSource(label: " ", location: "smb://100.70.2.9/Share").displayLabel, "Tailscale")
        XCTAssertEqual(unraid.displayLabel, "Work")
    }

    func testHomePlaceBorrowsDriveTailscaleAddress() {
        let home = FolderSource(label: "Home",
            location: "smb://halderman-imac.local/5%20TB/Theory%20Print/Theory%20Printing%20&%20Graphics/Clients")
        let drive = Share(displayName: "5 TB", location: "smb://halderman-imac.local/5 TB",
                          awayHost: "halderman-imac.tailc4d436.ts.net")
        let share = home.share(using: [drive])
        XCTAssertEqual(share?.allHosts, ["halderman-imac.local", "halderman-imac.tailc4d436.ts.net"])
        XCTAssertEqual(share?.shareName, "5 TB")

        // The drive mounted over Tailscale counts as Home's share being open.
        let mounts = [(from: "//joey@halderman-imac.tailc4d436.ts.net/5%20TB", path: "/Volumes/5 TB")]
        XCTAssertNil(home.localPath(in: mounts))
        XCTAssertEqual(home.localPath(in: mounts, share: share),
                       "/Volumes/5 TB/Theory Print/Theory Printing & Graphics/Clients")

        // A drive on another share lends nothing.
        let other = Share(displayName: "X", location: "smb://halderman-imac.local/Other", awayHost: "x.ts.net")
        XCTAssertEqual(home.share(using: [other])?.allHosts, ["halderman-imac.local"])
    }

    func testLinkName() {
        XCTAssertEqual(LinkedFolder(name: "Clients").linkName, "Clients")
        XCTAssertEqual(LinkedFolder(name: "A/B:C").linkName, "A-B-C")
        XCTAssertEqual(LinkedFolder(name: "  ").linkName, "Untitled Folder")
        XCTAssertEqual(LinkedFolder(name: ".hidden").linkName, "Untitled Folder")
    }
}
