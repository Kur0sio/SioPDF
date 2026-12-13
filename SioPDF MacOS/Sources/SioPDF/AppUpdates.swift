import AppKit
import CryptoKit
import Foundation

private let releaseBase = URL(string: "https://github.com/Kur0sio/SioPDF/releases/")!
private let publicUpdateKey = "hcHReVqheSMqFR78QGFF7KwRS2MpaI9ndvMwOvzPdqU"

private struct UpdateEnvelope: Decodable {
    let payload: Data
    let signature: Data
}

private struct UpdateRelease: Decodable {
    let tag: String
    let targets: [String: UpdateAsset]
}

private struct UpdateAsset: Decodable {
    let version: String
    let file: String
    let size: Int
    let sha256: String
}

private struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

private func requireSuccess(_ response: URLResponse) throws {
    guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
        throw UpdateError("The release file could not be downloaded.")
    }
}

private func releaseVersion(_ value: String) -> [Int]? {
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
        return nil
    }
    let numbers = parts.compactMap { Int($0) }
    return numbers.count == 3 ? numbers : nil
}

@MainActor
final class AppUpdates {
    private var busy = false
    private var readyToInstall = false
    private var staged: (folder: URL, bundle: URL)?
    private let files = FileManager.default

    func checkOnLaunch() {
        guard Bundle.main.bundleIdentifier == "app.foliopdf.desktop" else { return }
        let defaults = UserDefaults.standard
        let last = defaults.double(forKey: "lastFolioUpdateCheck")
        guard Date().timeIntervalSince1970 - last > 86_400 else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: "lastFolioUpdateCheck")
        check(manually: false)
    }

    func check(manually: Bool) {
        guard !busy else { return }
        guard let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let current = releaseVersion(installed) else {
            if manually { show("Updates are available in the packaged version of SioPDF.") }
            return
        }
        busy = true
        Task {
            defer { busy = false }
            var accepted = false
            do {
                guard let (tag, asset) = try await latest(),
                      let offered = releaseVersion(asset.version),
                      current.lexicographicallyPrecedes(offered) else {
                    if manually { show("SioPDF is up to date.", detail: "Installed version \(installed).") }
                    return
                }
                let prompt = NSAlert()
                prompt.messageText = "SioPDF \(asset.version) is available"
                prompt.informativeText = "Install the update and reopen SioPDF."
                prompt.addButton(withTitle: "Install Update")
                prompt.addButton(withTitle: "Later")
                guard prompt.runModal() == .alertFirstButtonReturn else { return }
                accepted = true
                guard canRestart() else { return }
                try await prepare(tag: tag, asset: asset)
                guard canRestart() else { removeStaged(); return }
                readyToInstall = true
                NSApp.terminate(nil)
            } catch {
                removeStaged()
                if manually || accepted { show("SioPDF couldn’t check or install the update.", detail: error.localizedDescription) }
            }
        }
    }

    private func latest() async throws -> (String, UpdateAsset)? {
        let request = URLRequest(url: releaseBase.appendingPathComponent("latest/download/siopdf-updates.json"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            throw UpdateError("The update feed is not published yet.")
        }
        try requireSuccess(response)
        guard data.count <= 32_768 else { throw UpdateError("The update manifest is too large.") }
        let envelope = try JSONDecoder().decode(UpdateEnvelope.self, from: data)
        let publicKey = Data(base64Encoded: publicUpdateKey.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + "=")!
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        guard key.isValidSignature(envelope.signature, for: envelope.payload) else {
            throw UpdateError("The update signature could not be verified.")
        }
        let release = try JSONDecoder().decode(UpdateRelease.self, from: envelope.payload)
        guard let asset = release.targets["macos"] else { return nil }
        guard release.tag == "v" + asset.version, releaseVersion(asset.version) != nil,
              asset.file == "SioPDF-macOS.zip", (1...200_000_000).contains(asset.size),
              asset.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw UpdateError("The signed macOS update record is invalid.")
        }
        return (release.tag, asset)
    }

    private func prepare(tag: String, asset: UpdateAsset) async throws {
        let current = Bundle.main.bundleURL
        let parent = current.deletingLastPathComponent()
        guard current.pathExtension == "app",
              !current.path.contains("/AppTranslocation/"),
              files.isWritableFile(atPath: parent.path) else {
            throw UpdateError("Move SioPDF to an Applications folder you can write to, then check again.")
        }
        let folder = parent.appendingPathComponent(".SioPDF-update-" + UUID().uuidString, isDirectory: true)
        let extracted = folder.appendingPathComponent("SioPDF.app", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        staged = (folder, extracted)
        let assetURL = releaseBase.appendingPathComponent("download").appendingPathComponent(tag)
            .appendingPathComponent(asset.file)
        let (download, response) = try await URLSession.shared.download(from: assetURL)
        try requireSuccess(response)
        let archive = folder.appendingPathComponent(asset.file)
        try files.moveItem(at: download, to: archive)
        let contents = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard contents.count == asset.size, SHA256.hash(data: contents).map({ String(format: "%02x", $0) }).joined() == asset.sha256 else {
            throw UpdateError("The downloaded archive did not match the signed update.")
        }

        try await Task.detached(priority: .utility) {
            try Self.run("/usr/bin/ditto", ["-x", "-k", "--norsrc", "--noextattr", archive.path, folder.path])
            guard let next = Bundle(url: extracted), next.bundleIdentifier == "app.foliopdf.desktop",
                  next.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == asset.version else {
                throw UpdateError("The archive does not contain the expected SioPDF version.")
            }
            try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", extracted.path])
        }.value
    }

    nonisolated private static func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("The downloaded SioPDF bundle could not be prepared.")
        }
    }

    private func canRestart() -> Bool {
        let documents = NSDocumentController.shared.documents
        for case let document as FolioDocument in documents { document.reader?.finishTextEdit() }
        guard !documents.contains(where: \.isDocumentEdited) else {
            show("Save your open PDFs first.", detail: "Then check for updates again to install the new version.")
            return false
        }
        return true
    }

    private func removeStaged() {
        if let staged { try? files.removeItem(at: staged.folder) }
        staged = nil
    }

    func installAfterTermination() {
        guard readyToInstall, let staged else { removeStaged(); return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", """
            pid="$1"; current="$2"; incoming="$3"; stage="$4"
            count=0
            while kill -0 "$pid" 2>/dev/null; do
                [ "$count" -lt 180 ] || exit 1
                sleep 1
                count=$((count+1))
            done
            # Specify the application bundle so Launch Services does not choose another copy.
            reopen() { /usr/bin/open -n -a "$current"; }
            backup="$stage/Previous.app"
            if /bin/mv "$current" "$backup"; then
                if /bin/mv "$incoming" "$current"; then
                    if reopen; then
                        /bin/rm -rf "$stage"
                        exit 0
                    fi
                    /bin/mv "$current" "$incoming" || exit 1
                fi
                /bin/mv "$backup" "$current" || exit 1
            fi
            reopen
            /usr/bin/osascript -e 'display alert "SioPDF could not install the update."'
            """, "siopdf-updater", String(ProcessInfo.processInfo.processIdentifier),
            Bundle.main.bundlePath, staged.bundle.path, staged.folder.path]
        do { try process.run() }
        catch { show("Couldn’t start the SioPDF installer.", detail: error.localizedDescription); removeStaged() }
    }

    private func show(_ message: String, detail: String? = nil) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail ?? ""
        alert.runModal()
    }
}
