import CryptoKit
import Foundation
import GelKit

/// Keeps two programs from editing one project at the same time: each reads it, changes it and writes it back while it holds the
/// lock, so neither loses the other's work. The lock is on a file outside the project, because saving can swap the project's folder
/// for a new one. The system lets go of it when the program ends, however it ends.
///
/// Held by the command line and by the MCP tools that work on files. GelScribe's own window doesn't take it, so whoever holds it
/// still compares the project on disk with what was read before writing.
public final class ProjectLock {
    /// How long an edit waits for the ones before it.
    public static let patience: TimeInterval = 30

    private let fd: Int32
    private init(fd: Int32) { self.fd = fd }
    deinit { release() }
    private var released = false
    public func release() {
        if !released { released = true; close(fd) }
    }

    /// Waits for the lock of the project at `url` (which may not exist yet). Nil when this Mac offers no place for the lock file:
    /// the edit can go on, with the comparison before writing as its only guard.
    public static func hold(_ url: URL, wait: TimeInterval = patience) throws -> ProjectLock? {
        // one name for one project: links followed, and capitals and accents compared as the disk does
        let key = PathRules.resolved(url.standardizedFileURL).path.precomposedStringWithCanonicalMapping.lowercased()
        let name = "gelscribe-lock-" + SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let giveUp = Date().addingTimeInterval(wait)
        for folder in folders {
            let path = folder.appendingPathComponent(name).path
            var fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { continue }
            while true {
                if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                    // the system may have cleared the file away while we waited: then the lock is on a file nobody else will open
                    var held = stat(), there = stat()
                    if fstat(fd, &held) == 0, stat(path, &there) == 0, held.st_ino == there.st_ino { return ProjectLock(fd: fd) }
                    close(fd)
                    fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
                    guard fd >= 0 else { break }
                    continue
                }
                guard errno == EWOULDBLOCK || errno == EINTR else { close(fd); break }
                guard Date() < giveUp else {
                    close(fd)
                    throw GelServiceError("Another edit of \(url.lastPathComponent) is still running after \(Int(wait)) seconds, so this one was not made. Try again when it has finished.")
                }
                usleep(20_000)
            }
        }
        return nil
    }

    /// The user's temporary folder as the system names it (the same for every program, whatever TMPDIR says), else this program's.
    private static var folders: [URL] {
        var out: [URL] = []
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 {
            out.append(URL(fileURLWithPath: String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), isDirectory: true))
        }
        return out + [FileManager.default.temporaryDirectory]
    }
}
