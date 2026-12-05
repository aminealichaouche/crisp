import AppKit
import os
import Security

/// App Signing: Crisp's own code-signing identity, "Crisp Code Signing", made on this Mac by
/// scripts/crisp-signing.sh (shipped in the app's Resources). Signed with it, Crisp keeps one designated
/// requirement from build to build, so macOS keeps its Accessibility permission (the brightness keys).
/// Ad hoc, every build is a new app to macOS, and the permission has to be given again.
@MainActor
final class CodeSigningService: ObservableObject {
    static let shared = CodeSigningService()
    static let identityName = "Crisp Code Signing"

    /// The identity's SHA-1, nil when it is not set up.
    @Published private(set) var identity: String?
    /// This copy of Crisp carries the identity's signature.
    @Published private(set) var appSigned = false
    /// What it is doing now, in words.
    @Published private(set) var busy: String?
    /// The last failure, in words.
    @Published var note: String?
    @Published private(set) var checked = false

    private init() {}

    private static let log = Logger(subsystem: "com.crisp.app", category: "signing")

    private var script: URL? { Bundle.main.url(forResource: "crisp-signing", withExtension: "sh") }

    /// Needs the script in the bundle (a `make app` / `make install` build) and a real location:
    /// a copy macOS runs translocated from Downloads or a disk image would be signed in a temporary place.
    /// Looked up on disk, not in Bundle's cache: a copy replaced or removed while Crisp was open
    /// still "had" the script, and Set Up failed with No such file or directory.
    var isAvailable: Bool {
        guard let script, FileManager.default.fileExists(atPath: script.path) else { return false }
        return !Bundle.main.bundlePath.contains("/AppTranslocation/")
    }

    /// The executable's file number when Crisp started, to notice the copy on disk changing under it.
    private let executableAtLaunch = CodeSigningService.executableFileNumber()

    nonisolated private static func executableFileNumber() -> Int? {
        guard let path = Bundle.main.executablePath,
              let number = (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? NSNumber
        else { return nil }
        return number.intValue
    }

    /// The copy on disk is no longer the one running: removed, or replaced (a new copy dragged into
    /// Applications) while Crisp was open. Signing reads the copy on disk, so what it says would be
    /// about another app; quitting and reopening runs the copy that is there.
    var copyChangedOnDisk: Bool {
        guard let atLaunch = executableAtLaunch else { return false }
        return Self.executableFileNumber() != atLaunch
    }

    /// Signed with a Crisp Code Signing identity this Mac lacks: a copy signed on the Mac that built
    /// it (a disk image someone made). macOS keeps the permission across that Mac's updates, while
    /// setting up here would re-sign with a new identity and lose the permission at every update.
    var signedElsewhere: Bool { appSigned && checked && identity == nil }

    func refresh() {
        let signer = Self.currentSigner()
        appSigned = signer == Self.identityName
        Self.log.notice("signed by \(signer ?? "none (ad hoc)", privacy: .public), bundle \(Bundle.main.bundlePath, privacy: .public)\(self.copyChangedOnDisk ? ", replaced or removed on disk since launch" : "", privacy: .public)")
        guard let script else {
            Self.log.notice("no crisp-signing.sh in the bundle")
            checked = true
            return
        }
        Task {
            let (code, out) = await Self.run(script, ["status"])
            identity = code == 0 && !out.isEmpty ? out : nil
            Self.log.notice("identity status exit \(code, privacy: .public): \(out.isEmpty ? "(no output)" : out, privacy: .public)")
            checked = true
        }
    }

    /// Makes the identity (once), signs this copy of Crisp with it, and relaunches it: macOS
    /// judges permissions by the signature a process started with. `resumeWelcomeAt` reopens the
    /// welcome on that page after the relaunch.
    func setUp(resumeWelcomeAt page: Int? = nil) {
        guard let script, busy == nil else { return }
        note = nil
        busy = String(localized: "Setting up… macOS may ask for your login password once: choose Always Allow")
        let app = Bundle.main.bundlePath
        Task {
            let (setupCode, setupOut) = await Self.run(script, ["setup"])
            guard setupCode == 0 else { fail(String(localized: "Couldn't set up signing"), setupOut); return }
            busy = String(localized: "Signing Crisp…")
            let (signCode, signOut) = await Self.run(script, ["sign", app])
            guard signCode == 0 else { fail(String(localized: "Couldn't sign Crisp"), signOut); return }
            busy = String(localized: "Signed. Restarting Crisp…")
            if let page { UserDefaults.standard.set(page, forKey: WelcomeWindowController.resumeKey) }
            try? await Task.sleep(nanoseconds: 700_000_000)
            Self.relaunch()
        }
    }

    /// Deletes the identity: builds are signed ad hoc again. This copy keeps its signature until replaced.
    func remove() {
        guard let script, busy == nil else { return }
        busy = String(localized: "Removing…")
        Task {
            let (code, out) = await Self.run(script, ["remove"])
            busy = nil
            if code != 0 { note = String(localized: "Couldn't remove it: \(Self.lastLine(out))") }
            refresh()
        }
    }

    private func fail(_ what: String, _ output: String) {
        busy = nil
        note = "\(what): \(Self.lastLine(output))"
        refresh()
    }

    /// The common name of the certificate this bundle is signed with; nil when ad hoc or unsigned.
    nonisolated static func currentSigner() -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        return SecCertificateCopySubjectSummary(leaf) as String?
    }

    /// Opens this bundle again a moment after quitting, so the new signature is the one that runs.
    private static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }

    private static func lastLine(_ output: String) -> String {
        output.split(separator: "\n").last.map(String.init) ?? output
    }

    /// The script's exit code and output, run off the main thread.
    nonisolated private static func run(_ script: URL, _ arguments: [String]) async -> (Int32, String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                process.arguments = [script.path] + arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do { try process.run() } catch {
                    continuation.resume(returning: (-1, error.localizedDescription))
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let text = (String(bytes: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: (process.terminationStatus, text))
            }
        }
    }
}
