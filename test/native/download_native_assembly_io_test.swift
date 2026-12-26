// Actual production stage I/O on real files. This is not a URLSession/device test.
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private typealias IO = DownloadNativeAssemblyIO
private enum FixtureError: Error { case assertion(String) }
private func require(_ value: @autoclosure () throws -> Bool, _ why: String) throws {
  guard try value() else { throw FixtureError.assertion(why) }
}
private func mustReject(_ reason: String, _ operation: () throws -> Void) throws {
  do { try operation() } catch { return }
  throw FixtureError.assertion("unexpected acceptance: \(reason)")
}
private let abc = Data("abc".utf8), tail = Data("WXYZ".utf8)
private let abcDigest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
private let tailDigest = "21e32f5321cad49ab4cf78ba5ed231e0f36d0c78d34108fda1be939f33fba149"

@main
private enum StageIOChecks {
  static func main() throws {
    let mode = CommandLine.arguments[1]
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
    let fm = FileManager.default
    let parts = root.appendingPathComponent("video.mp4.parts", isDirectory: true)
    let source = parts.appendingPathComponent("0.part")
    let second = parts.appendingPathComponent("1.part")
    let stage = parts.appendingPathComponent(".native-assembly.stage")
    try fm.createDirectory(at: parts, withIntermediateDirectories: true)
    if mode == "basic" {
      let owner = try IO.createStage(at: stage, root: root)
      try abc.write(to: source); try tail.write(to: second)
      func pack(_ url: URL, _ offset: Int64, _ length: Int64) throws -> String {
        try IO.pack(source: url, store: stage, owner: owner, offset: offset, length: length, total: 7, root: root)
      }
      try require(try pack(second, 3, 4) == tailDigest, "out-of-order tail digest")
      try require(try IO.verify(store: stage, owner: owner, offset: 3, length: 4, digest: tailDigest, root: root), "tail verified before prefix")
      try require(try pack(source, 0, 3) == abcDigest, "first chunk digest")
      try require(try pack(second, 3, 4) == tailDigest, "duplicate copy is byte-idempotent")
      let complete = abc + tail
      try require(try Data(contentsOf: stage) == complete, "exact seven bytes")
      try require(try !IO.verify(store: stage, owner: owner, offset: 0, length: 3, digest: tailDigest, root: root), "wrong digest rejected")
      try mustReject("short source") { _ = try pack(source, 0, 4) }
      try mustReject("off-end extent") { _ = try pack(second, 4, 4) }
      try mustReject("overflow") { _ = try pack(source, Int64.max, 3) }
      try mustReject("direct stage reuse") { _ = try IO.createStage(at: stage, root: root) }
      try require(try Data(contentsOf: stage) == complete, "failed operations preserve prior bytes")
      try require(try Data(contentsOf: source) == abc && Data(contentsOf: second) == tail, "sources preserved")
      print("PASS: out of order, exact digest/bytes, duplicates, malformed range, owned stage")
      return
    }
    if mode == "ownership" {
      let owner = try IO.createStage(at: stage, root: root)
      try abc.write(to: source)
      let link = parts.appendingPathComponent("2.part")
      try fm.createSymbolicLink(at: link, withDestinationURL: source)
      try mustReject("symlink used as source") {
        _ = try IO.pack(source: link, store: stage, owner: owner, offset: 0, length: 3, total: 3, root: root)
      }
      // Preserve the original inode; make a different file of identical size at its old path.
      let moved = parts.appendingPathComponent("retired.stage")
      try fm.moveItem(at: stage, to: moved)
      try tail.write(to: stage)
      try mustReject("replaced stage identity") {
        _ = try IO.pack(source: source, store: stage, owner: owner, offset: 0, length: 3, total: 3, root: root)
      }
      try require(try Data(contentsOf: stage) == tail && Data(contentsOf: source) == abc, "replacement and original untouched")
      print("PASS: stale stage identity and symlink source rejected without deletion")
      return
    }
    if mode == "callback" {
      let owner = try IO.createStage(at: stage, root: root)
      let tmp = root.appendingPathComponent("urlsession-fixture.tmp")
      try abc.write(to: tmp)
      try mustReject("short callback artifact") { _ = try IO.pinCallbackFile(at: tmp, expectedLength: 4) }
      let pinned = try IO.pinCallbackFile(at: tmp, expectedLength: 3)
      try fm.moveItem(at: tmp, to: source)
      let evidence = try IO.qualify(pinned, numberedSource: source, root: root)
      try require(try IO.pack(source: source, store: stage, owner: owner, offset: 0, length: 3, total: 3, requiredSource: evidence, root: root) == abcDigest, "accepted post-delegate move of exact file")
      // A replacement with the same length and bytes is still a different native owner.
      try fm.moveItem(at: source, to: second); try abc.write(to: source)
      try mustReject("stale pinned callback") { _ = try IO.qualify(pinned, numberedSource: source, root: root) }
      try mustReject("stale journal source proof") {
        _ = try IO.pack(source: source, store: stage, owner: owner, offset: 0, length: 3, total: 3, requiredSource: evidence, root: root)
      }
      try require(try Data(contentsOf: source) == abc && Data(contentsOf: second) == abc, "rejected callback retained both files")
      print("PASS: pre-delegate pin, post-delegate move, stale callback rejected even with byte-identical replacements")
      return
    }
    let ticket = root.appendingPathComponent("fixture-owner.json")
    let large = Data(repeating: 0x5a, count: 1_200_000)
    if mode == "kill" {
      let owner = try IO.createStage(at: stage, root: root)
      try JSONEncoder().encode(owner).write(to: ticket, options: .atomic)
      try large.write(to: source)
      _ = try IO.pack(source: source, store: stage, owner: owner, offset: 0, length: Int64(large.count), total: Int64(large.count), root: root, continueIf: {
        // Observe an actual written byte, not merely a preallocated file length. Exit
        // without unwinding, as if the OS killed this process before it got its receipt.
        guard let reader = try? FileHandle(forReadingFrom: stage) else { return true }
        defer { try? reader.close() }
        if (try? reader.read(upToCount: 1))?.first == 0x5a { _exit(86) }
        return true
      })
      throw FixtureError.assertion("worker never exposed an interruptible point after copying bytes")
    }
    try require(mode == "recover", "unknown fixture mode")
    let owner = try JSONDecoder().decode(IO.StoreIdentity.self, from: Data(contentsOf: ticket))
    try require(try Data(contentsOf: source) == large, "kill retained entire source")
    try mustReject("expired before retry") {
      _ = try IO.pack(source: source, store: stage, owner: owner, offset: 0, length: Int64(large.count), total: Int64(large.count), root: root, continueIf: { false })
    }
    let digest = try IO.pack(source: source, store: stage, owner: owner, offset: 0, length: Int64(large.count), total: Int64(large.count), root: root)
    try require(try IO.verify(store: stage, owner: owner, offset: 0, length: Int64(large.count), digest: digest, root: root), "retry passes readback verification")
    try require(try Data(contentsOf: stage) == large && Data(contentsOf: source) == large, "restart byte exact; original retained")
    print("PASS: abrupt process exit, expired retry, new process with persisted owner rewrites/verifies real bytes")
  }
}
