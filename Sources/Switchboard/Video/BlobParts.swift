import Foundation

/// Which bytes of a file are here: stretches apart from each other, in order.
struct ByteSpans: Equatable {
    private(set) var spans: [Range<Int64>] = []

    mutating func insert(_ r: Range<Int64>) {
        guard !r.isEmpty else { return }
        var from = r.lowerBound, to = r.upperBound
        var out: [Range<Int64>] = []
        var after: [Range<Int64>] = []
        for s in spans {
            if s.upperBound < from { out.append(s) } else if s.lowerBound > to { after.append(s) } else {
                from = min(from, s.lowerBound); to = max(to, s.upperBound)
            }
        }
        spans = out + [from..<to] + after
    }

    mutating func clear() { spans = [] }

    /// The first byte at or after `at` that isn't here.
    func missing(_ at: Int64) -> Int64 { spans.first { $0.contains(at) }?.upperBound ?? at }
    /// The next one that is (nil: none).
    func next(_ at: Int64) -> Int64? {
        for s in spans where s.upperBound > at { return max(at, s.lowerBound) }
        return nil
    }
    var count: Int64 { spans.reduce(0) { $0 + Int64($1.count) } }

    /// The stretches as fractions of the whole (one under 1%, such as a file's index, left out).
    func fractions(of total: Int64) -> [ClosedRange<Double>] {
        guard total > 0 else { return [] }
        return spans.filter { Int64($0.count) >= total / 100 }
            .map { Double($0.lowerBound) / Double(total)...min(1, Double($0.upperBound) / Double(total)) }
    }
}

/// A blob on its way into the cache, readable meanwhile: `<path>.part`, or `<path>.sparse` while it
/// has gaps (a download only ever goes on from a file without one). Any thread.
final class BlobParts: @unchecked Sendable {
    let path: URL
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var here = ByteSpans()
    private var _total: Int64?
    private var _readTo: Int64 = 0
    private var sparse = false
    /// The file is this download's (not ended, nor given to the next one).
    private var open_ = false
    private var ended = false
    private var players = 0
    private var waits: [ObjectIdentifier: (at: Int64, turn: Int)] = [:]
    private var turns = 0
    private var changed: [ObjectIdentifier: @Sendable () -> Void] = [:]
    /// A reader began to wait for bytes that aren't here.
    var onWanted: (@Sendable () -> Void)?

    init(path: URL) { self.path = path }
    deinit {
        if open_ { trim() }
        if fd >= 0 { close(fd) }
    }

    private var partFile: URL { path.appendingPathExtension("part") }
    private var sparseFile: URL { path.appendingPathExtension("sparse") }
    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    // MARK: The download's side

    func start() -> Bool {
        locked {
            unlink(sparseFile.path)  // (the app ended in the middle of one: what it holds isn't known)
            fd = open(partFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return false }
            open_ = true
            here.insert(0..<max(0, lseek(fd, 0, SEEK_END)))
            return true
        }
    }

    /// Nothing of it is here any more.
    func restart() { locked { here.clear(); if open_ { ftruncate(fd, 0) } } }

    func write(_ bytes: Data, at: Int64) -> Bool {
        let ok = locked { () -> Bool in
            guard open_ else { return false }
            if !sparse && at > here.missing(0) {
                guard rename(partFile.path, sparseFile.path) == 0 else { return false }
                sparse = true
            }
            let whole = bytes.withUnsafeBytes { b -> Bool in
                var done = 0
                while done < b.count {
                    let n = pwrite(fd, b.baseAddress! + done, b.count - done, off_t(at) + off_t(done))
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return false }
                    done += n
                }
                return true
            }
            guard whole else { return false }
            here.insert(at..<at + Int64(bytes.count))
            return true
        }
        if ok { tell() }
        return ok
    }

    func setTotal(_ t: Int64) {
        guard t >= 0, locked({ () -> Bool in defer { _total = t }; return _total != t }) else { return }
        tell()
    }

    /// The file as it is on disk now (to check it against its hash).
    var file: URL { locked { sparse ? sparseFile : partFile } }

    /// All of it is here: the file gets its name (what reads it reads on).
    func finish() -> Bool {
        locked {
            guard open_, rename((sparse ? sparseFile : partFile).path, path.path) == 0 else { return false }
            open_ = false
            return true
        }
    }

    /// The rest won't come: cut to its first unbroken part, once no player reads past a gap.
    func putAside() {
        locked {
            ended = true
            if open_ && !(sparse && players > 0) { trim() }
        }
    }

    /// Ended, with a player still on it (its file isn't tidied yet).
    var kept: Bool { locked { open_ } }

    /// The same at once: another download of it begins.
    func giveWay() {
        locked {
            guard open_ else { return }
            guard sparse, players > 0 else { return trim() }
            open_ = false
            // (the player has the file open still: the next download gets a copy of its start)
            let first = here.missing(0)
            unlink(partFile.path)
            if first > 0, FileManager.default.createFile(atPath: partFile.path, contents: nil, attributes: [.posixPermissions: 0o600]),
               let out = try? FileHandle(forWritingTo: partFile) {
                var at: Int64 = 0
                while at < first, let d = pull(at, Int(min(first - at, 1 << 20))), (try? out.write(contentsOf: d)) != nil { at += Int64(d.count) }
                try? out.close()
            }
            unlink(sparseFile.path)
        }
    }

    private func trim() {
        open_ = false
        let first = here.missing(0)
        here.clear()
        if first > 0 { here.insert(0..<first) }
        if first == 0 { unlink(partFile.path); unlink(sparseFile.path); return }
        ftruncate(fd, off_t(first))
        if sparse { unlink(partFile.path); rename(sparseFile.path, partFile.path); sparse = false }
    }

    // MARK: What is here

    /// nil until the server said.
    var total: Int64? { locked { _total } }
    var received: Int64 { locked { here.count } }
    var fractions: [ClosedRange<Double>] { locked { here.fractions(of: _total ?? 0) } }
    var complete: Bool { locked { _total.map { here.missing(0) >= $0 } ?? false } }
    func missing(from at: Int64) -> Int64 { locked { here.missing(at) } }
    func next(from at: Int64) -> Int64? { locked { here.next(at) } }
    /// Where the reader that began to wait last is stuck (nil: none waits).
    var wantedAt: Int64? {
        locked { waits.values.filter { here.missing($0.at) == $0.at }.max { $0.turn < $1.turn }?.at }
    }
    /// Where a player last read to.
    var readTo: Int64 { locked { players > 0 ? _readTo : 0 } }

    // MARK: A player's side

    /// `heard` is called (on any thread) when more is here.
    func attach(_ who: AnyObject, heard: @escaping @Sendable () -> Void) {
        locked { players += 1; changed[ObjectIdentifier(who)] = heard }
    }

    func detach(_ who: AnyObject) {
        locked {
            guard changed.removeValue(forKey: ObjectIdentifier(who)) != nil else { return }
            players -= 1
            if ended && open_ && players == 0 { trim() }
        }
    }

    /// The bytes at `at`, at most `max` of them; nil when they aren't here.
    func read(at: Int64, max: Int) -> Data? {
        locked {
            let n = Swift.min(Int64(max), here.missing(at) - at)
            guard n > 0, let d = pull(at, Int(n)) else { return nil }
            _readTo = at + Int64(d.count)
            return d
        }
    }

    private func pull(_ at: Int64, _ n: Int) -> Data? {
        var d = Data(count: n)
        let got = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, n, off_t(at)) }
        guard got > 0 else { return nil }
        return got == n ? d : d.prefix(got)
    }

    /// `key` waits for the byte at `at` (its place counts from when it began to wait there).
    func wait(_ key: AnyObject, at: Int64) {
        let new = locked { () -> Bool in
            if waits[ObjectIdentifier(key)]?.at == at { return false }
            turns += 1
            waits[ObjectIdentifier(key)] = (at, turns)
            return true
        }
        if new { onWanted?() }
    }

    func unwait(_ key: AnyObject) { locked { _ = waits.removeValue(forKey: ObjectIdentifier(key)) } }

    private func tell() { for f in locked({ Array(changed.values) }) { f() } }
}
