// Durable staging for queued attachments (PR #168's "a send is a local
// write"): the bytes of every pending://-referenced attachment persist on
// device, keyed by uploadId, so the delivery escort can re-derive its
// transfers after a retry, a relaunch, or a tapped "retry" — the command in
// the doc names the ref; the stash holds the bytes it points at.
//
// Lives under DocDisk's directory so sign-out hygiene (wipeAll) covers it.
// After a host acknowledgement, keep a receipt before discarding the bytes.

import CryptoKit
import Foundation

enum UploadStash {
    static let pendingRefPrefix = "pending://"

    static var directory: URL {
        let base = DocDisk.directory.appendingPathComponent("uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// The persisted ref (uploads.rs PENDING_REF_PREFIX): the ORIGINAL file
    /// name rides the ref; both ends sanitize at resolution.
    static func pendingRef(uploadId: String, name: String) -> String {
        "\(pendingRefPrefix)\(uploadId)/\(name)"
    }

    /// Parse a pending ref back into (uploadId, fileName).
    static func parseRef(_ ref: String) -> (uploadId: String, name: String)? {
        guard ref.hasPrefix(pendingRefPrefix) else { return nil }
        let body = ref.dropFirst(pendingRefPrefix.count)
        guard let slash = body.firstIndex(of: "/") else { return nil }
        let id = String(body[..<slash])
        let name = String(body[body.index(after: slash)...])
        guard !id.isEmpty, !name.isEmpty else { return nil }
        return (id, name)
    }

    private static func url(uploadId: String) -> URL {
        let safe = uploadId.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return directory.appendingPathComponent("\(safe).bin")
    }

    /// Single-write helper for fixtures. Composer sends use `Batch` so they
    /// don't publish if any write fails.
    @discardableResult
    static func save(uploadId: String, data: Data) -> Bool {
        do {
            try PerfFileWriter.write(data, to: url(uploadId: uploadId), kind: .attachments)
            return true
        } catch {
            return false
        }
    }

    /// Owns only the files newly written by this attempt. Never replace an
    /// earlier send's bytes, even if an upload ID was accidentally reused.
    @MainActor
    struct Batch {
        let transfers: [AttachmentTransfer]

        init(_ transfers: [AttachmentTransfer]) throws {
            var staged: [String] = []
            do {
                for transfer in transfers {
                    let target = url(uploadId: transfer.uploadId)
                    do {
                        _ = try FileManager.default.attributesOfItem(atPath: target.path)
                        throw CocoaError(.fileWriteFileExists)
                    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                        try PerfFileWriter.write(transfer.data, to: target, kind: .attachments)
                        staged.append(transfer.uploadId)
                    }
                }
            } catch {
                for id in staged { delete(uploadId: id) }
                throw error
            }
            self.transfers = transfers
        }

        func rollback() {
            for transfer in transfers { delete(uploadId: transfer.uploadId) }
        }
    }

    private static func receiptURL(host: String, ref: String) -> URL {
        // The digest includes the original name as well as the upload ID;
        // a commit on another host or for another name is not evidence.
        let key = Data("\(host.utf8.count):\(host)\(ref)".utf8)
        let digest = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).receipt")
    }

    static func recordCommit(host: String, ref: String) throws {
        try PerfFileWriter.write(Data([1]), to: receiptURL(host: host, ref: ref), kind: .attachments)
    }

    static func hasCommit(host: String, ref: String) -> Bool {
        FileManager.default.fileExists(atPath: receiptURL(host: host, ref: ref).path)
    }

    static func hasBytes(uploadId: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url(uploadId: uploadId).path) else {
            return false
        }
        return attrs[.type] as? FileAttributeType == .typeRegular
    }

    static func load(uploadId: String) -> Data? {
        try? Data(contentsOf: url(uploadId: uploadId))
    }

    static func delete(uploadId: String) {
        try? FileManager.default.removeItem(at: url(uploadId: uploadId))
    }

    /// Drop entries older than the command TTL — their commands have expired,
    /// so no escort will ever want the bytes again.
    static func sweep(ttlMs: Int64 = commandDefaultTtlMs) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date(timeIntervalSinceNow: -Double(ttlMs) / 1000)
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: file)
            }
        }
    }
}
