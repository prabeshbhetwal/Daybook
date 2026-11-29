import Foundation

/// `leisure.json` beside `sessions.json`: watching or listening outside a session, each finished run written
/// once. Its own file, so nothing that reads the session archive counts it. The data folder's backups carry
/// it. A file that cannot be read is set aside as the other stores do, and one a newer Daybook wrote is left
/// exactly as it is.
final class LeisureStore {
    static let fileName = "leisure.json"

    private struct File: Codable {
        var version = 1
        var blocks: [LeisureBlock]
    }
    private struct Stamp: Decodable { let version: Int? }

    private let url: URL
    private(set) var blocks: [LeisureBlock] = []
    /// Why nothing is written. While set, the file on disk may be the only copy of what it holds.
    private(set) var failure: String?

    init(directory: URL, now: Date = Date()) {
        url = directory.appendingPathComponent(Self.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            failure = "Leisure couldn't be read. \(error.localizedDescription.endingInFullStop) Its file was kept."
            Diagnostics.log("leisure.json could not be read; kept read-only: \(error)")
            return
        }
        do {
            if let version = (try? JSONDecoder().decode(Stamp.self, from: data))?.version, version != 1 {
                failure = "Leisure was written by a newer version of Daybook. Its file was kept."
                return
            }
            // A block that could not have been written (backwards, endless) is dropped, not drawn.
            let read = try JSONDecoder().decode(File.self, from: data).blocks
            blocks = read.filter { $0.end > $0.start && $0.end.timeIntervalSince($0.start) <= 86_400 }
                .sorted { $0.start < $1.start }
            if blocks.count < read.count { Diagnostics.log("leisure.json: \(read.count - blocks.count) impossible blocks dropped") }
        } catch {
            if UnreadableFile.setAside(url, prefix: "leisure-corrupt-", pathExtension: "json", at: now) == nil {
                failure = "Leisure couldn't be read. \(error.localizedDescription.endingInFullStop) Its file was kept."
            }
            Diagnostics.log("leisure.json unreadable: \(error)")
        }
    }

    /// Adds the blocks that overlap none already kept. Nil when saved or nothing was new, else why not.
    @discardableResult
    func add(_ found: [LeisureBlock]) -> String? {
        let fresh = found.filter { !overlapsExisting($0) }
        guard !fresh.isEmpty else { return nil }
        if let failure { return failure }
        let next: [LeisureBlock]
        if let last = blocks.last, fresh.count == 1, fresh[0].start >= last.start {
            next = blocks + fresh
        } else {
            next = (blocks + fresh).sorted { $0.start < $1.start }
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(File(blocks: next)).write(to: url, options: .atomic)
            blocks = next
            return nil
        } catch {
            return "Leisure couldn't be saved. \(error.localizedDescription.endingInFullStop)"
        }
    }

    private func overlapsExisting(_ block: LeisureBlock) -> Bool {
        guard !blocks.isEmpty else { return false }
        // `blocks` is sorted by `start`; binary search to the first block starting >= block.start.
        var low = 0, high = blocks.count
        while low < high {
            let mid = (low + high) / 2
            if blocks[mid].start < block.start { low = mid + 1 } else { high = mid }
        }
        if low < blocks.count, blocks[low].start < block.end && block.start < blocks[low].end { return true }
        // Check predecessors whose start < block.start; scan backwards until a block cannot reach block.start
        // (max valid block length is 86_400s).
        var idx = low - 1
        while idx >= 0 {
            if blocks[idx].end > block.start { return true }
            if block.start.timeIntervalSince(blocks[idx].start) > 86_400 { break }
            idx -= 1
        }
        return false
    }
}
