import Foundation

/// Where each whole element of a JSON list sits in a file, found without
/// decoding any of them. A list cut short, or damaged part of the way in,
/// still gives every element before the damage; and one element can be taken
/// out of a file while every other byte stays as it was.
struct JSONArrayScan {
    /// Whole elements, in order. Each range covers the element alone.
    let elements: [Range<Int>]
    /// Whether the list's closing bracket was found.
    let isClosed: Bool
    /// Whether the list ends properly, with nothing but space after it.
    let isWhole: Bool

    /// Nil when the data does not start as a list.
    init?(_ data: Data) {
        let found: (elements: [Range<Int>], isClosed: Bool, isWhole: Bool)? = data.withUnsafeBytes { raw in
            Self.scan(raw.bindMemory(to: UInt8.self))
        }
        guard let found else { return nil }
        elements = found.elements
        isClosed = found.isClosed
        isWhole = found.isWhole
    }

    /// The same list without the elements at `dropped`, every other element
    /// byte for byte as it was. Whatever follows the last whole element stays,
    /// so a cut list stays cut in the same place.
    func removing(_ dropped: Set<Int>, from data: Data) -> Data {
        guard !dropped.isEmpty, let first = elements.first, let last = elements.last else { return data }
        let start = data.startIndex
        var result = Data(data[start..<(start + first.lowerBound)])
        var wroteOne = false
        for (index, range) in elements.enumerated() where !dropped.contains(index) {
            if wroteOne { result.append(UInt8(ascii: ",")) }
            result.append(data[(start + range.lowerBound)..<(start + range.upperBound)])
            wroteOne = true
        }
        var tail = data[(start + last.upperBound)...]
        // Nothing left before it: the comma that joined the tail goes too.
        if !wroteOne, let comma = tail.firstIndex(where: { !Self.isSpace($0) }), tail[comma] == UInt8(ascii: ",") {
            tail = tail[(comma + 1)...]
        }
        result.append(tail)
        return result
    }

    /// Where the value of a top-level `key` starts, when the data is an object that reads that far.
    static func valueStart(of key: String, in data: Data) -> Int? {
        data.withUnsafeBytes { raw -> Int? in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 0
            func skipSpace() { while index < bytes.count, isSpace(bytes[index]) { index += 1 } }
            skipSpace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "{") else { return nil }
            index += 1
            while true {
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\""),
                      let keyEnd = endOfString(from: index, in: bytes) else { return nil }
                let isWanted = bytes[(index + 1)..<(keyEnd - 1)].elementsEqual(key.utf8)
                index = keyEnd
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return nil }
                index += 1
                skipSpace()
                guard index < bytes.count else { return nil }
                if isWanted { return index }
                guard let end = endOfValue(from: index, in: bytes) else { return nil }
                index = end
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ",") else { return nil }
                index += 1
            }
        }
    }

    /// The whole value of a top-level `key`; nil when it is not there or was cut.
    static func value(of key: String, in data: Data) -> Data? {
        guard let start = valueStart(of: key, in: data) else { return nil }
        let end = data.withUnsafeBytes { raw in endOfValue(from: start, in: raw.bindMemory(to: UInt8.self)) }
        return end.map { data.subdata(in: (data.startIndex + start)..<(data.startIndex + $0)) }
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }

    /// Past the closing quote, or nil when the text ends first.
    private static func endOfString(from open: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        var at = open + 1
        while at < bytes.count {
            if bytes[at] == UInt8(ascii: "\\") { at += 2; continue }
            if bytes[at] == UInt8(ascii: "\"") { return at + 1 }
            at += 1
        }
        return nil
    }

    /// Past the end of the value starting at `open`, or nil when it is cut.
    private static func endOfValue(from open: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        switch bytes[open] {
        case UInt8(ascii: "\""):
            return endOfString(from: open, in: bytes)
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var depth = 0, at = open
            while at < bytes.count {
                switch bytes[at] {
                case UInt8(ascii: "\""):
                    guard let next = endOfString(from: at, in: bytes) else { return nil }
                    at = next
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                    if depth == 0 { return at + 1 }
                default: break
                }
                at += 1
            }
            return nil
        default:
            var at = open
            while at < bytes.count, bytes[at] != UInt8(ascii: ","), bytes[at] != UInt8(ascii: "]"),
                  bytes[at] != UInt8(ascii: "}"), !isSpace(bytes[at]) { at += 1 }
            // A number that runs to the end may have been longer.
            return at > open && at < bytes.count ? at : nil
        }
    }

    private static func scan(_ bytes: UnsafeBufferPointer<UInt8>)
        -> (elements: [Range<Int>], isClosed: Bool, isWhole: Bool)? {
        let count = bytes.count
        var index = 0
        func skipSpace() { while index < count, isSpace(bytes[index]) { index += 1 } }
        skipSpace()
        guard index < count, bytes[index] == UInt8(ascii: "[") else { return nil }
        index += 1
        var found: [Range<Int>] = []
        skipSpace()
        if index < count, bytes[index] == UInt8(ascii: "]") {
            index += 1
            skipSpace()
            return (found, true, index == count)
        }
        while index < count {
            skipSpace()
            guard index < count, let end = endOfValue(from: index, in: bytes) else {
                return (found, false, false)
            }
            let element = index..<end
            index = end
            skipSpace()
            guard index < count else { found.append(element); return (found, false, false) }
            switch bytes[index] {
            case UInt8(ascii: ","):
                found.append(element)
                index += 1
            case UInt8(ascii: "]"):
                found.append(element)
                index += 1
                skipSpace()
                return (found, true, index == count)
            default:
                return (found, false, false)
            }
        }
        return (found, false, false)
    }
}

/// One list of a damaged file whose top level is an object, read record by
/// record: everything that still reads, up to where the file was cut.
struct SalvagedList<Record: Decodable> {
    var records: [Record] = []
    /// Records that did not read, with one more for whatever a cut took.
    var unreadable = 0

    /// An object without `key`, or not an object at all, gives an empty list.
    init(_ key: String, in data: Data, decoder: JSONDecoder = JSONDecoder()) {
        // No data is not a list either, so a missing key also counts one unreadable.
        let list = JSONArrayScan.valueStart(of: key, in: data).map { data.subdata(in: (data.startIndex + $0)..<data.endIndex) }
        self.init(list: list ?? Data(), decoder: decoder)
    }

    /// The list itself, with or without the rest of its file after it.
    init(list: Data, decoder: JSONDecoder = JSONDecoder()) {
        guard let scan = JSONArrayScan(list) else { unreadable = 1; return }
        for range in scan.elements {
            if let record = try? decoder.decode(Record.self, from: list.subdata(in: (list.startIndex + range.lowerBound)..<(list.startIndex + range.upperBound))) {
                records.append(record)
            } else {
                unreadable += 1
            }
        }
        if !scan.isClosed { unreadable += 1 }
    }
}

/// The version a damaged file states before the damage; nil when it does not get that far.
enum SavedVersion {
    static func read(_ key: String = "version", in data: Data) -> Int? {
        guard let start = JSONArrayScan.valueStart(of: key, in: data) else { return nil }
        let digits = data[(data.startIndex + start)...].prefix { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        return Int(String(decoding: digits, as: UTF8.self))
    }
}
