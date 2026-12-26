"""Compile actual native assembly I/O and exercise real files and process death.

This test does not claim that iOS granted background execution on a locked device.
Run on the same macOS host as the native safety checks: python3 test/native/ios_native_assembly_test.py
"""
from pathlib import Path
import subprocess
import sys
import runpy
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def receipt_source():
    # UIKit scheduling is exercised separately. Compile the exact production
    # receipt and directory validator; substitute only documents + accepted sink.
    swift = (ROOT / "ios/Runner/DownloadNativeAssemblyRuntime.swift").read_text()
    start = swift.index("struct DownloadAssemblyReceipt {")
    end = swift.index("\n}", start) + len("\n}")
    validators_start = swift.index("  static func validID(")
    validators_end = swift.index("  private static func withHints", validators_start)
    return ("import Foundation\nimport CoreFoundation\n"
            "#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif\n"
            + swift[start:end] + "\nenum DownloadNativeAssemblyRuntime {\n"
            "static var documents: URL? { URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true) }\n"
            "static var acceptedCandidate: DownloadNativeAssemblyCandidate?\n"
            "static func accept(_ item: DownloadNativeAssemblyCandidate, then completion: @escaping () -> Void = {}) { acceptedCandidate = item; completion() }\n"
            + swift[validators_start:validators_end] + "}\n")


def entry_source():
    # Keep production runtime, real coordinator, actual I/O and parser intact.
    # Only the OS frameworks, fresh Documents location and defaults are isolated.
    os_doubles = runpy.run_path(str(ROOT / "test/native/ios_native_assembly_runtime_test.py"))["PREFIX"]
    os_doubles = os_doubles.split("struct DownloadNativeAssemblyCandidate")[0]
    runtime = (ROOT / "ios/Runner/DownloadNativeAssemblyRuntime.swift").read_text()
    runtime = runtime[runtime.index("struct DownloadAssemblyReceipt {"):].rsplit("#endif", 1)[0]
    runtime = runtime.replace("FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first", 'URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)')
    runtime = runtime.replace("UserDefaults.standard", "fixtureDefaults")
    return ("import Foundation\nimport CoreFoundation\n#if canImport(Darwin)\nimport Darwin\n#else\nimport Glibc\nimport FoundationNetworking\n#endif\n"
            + os_doubles + '\nlet fixtureDefaults = UserDefaults(suiteName: "aw.native.assembly.entry-" + UUID().uuidString)!\n'
            + "enum DownloadNativeWaitingQueue { static let nativePromotionAvailable = true }\n" + runtime)


def main():
    with tempfile.TemporaryDirectory(prefix="aw-native-assembly-") as temporary:
        scratch = Path(temporary).resolve()
        binary = scratch / "assembly-io-checks"
        subprocess.run([
            "swiftc", "-parse-as-library", str(ROOT / "ios/Runner/DownloadNativeAssemblyIO.swift"),
            str(ROOT / "test/native/download_native_assembly_io_test.swift"), "-o", str(binary),
        ], check=True, timeout=120)
        for mode, directory, expected in (
            ("basic", "basic", 0), ("ownership", "ownership", 0), ("callback", "callback", 0),
            ("kill", "restart", 86), ("recover", "restart", 0),
        ):
            path = scratch / directory
            path.mkdir(exist_ok=True)
            result = subprocess.run([str(binary), mode, str(path)], timeout=30)
            if result.returncode != expected:
                raise AssertionError(f"{mode}: expected exit {expected}, got {result.returncode}")

        coordinator = scratch / "assembly-coordinator-checks"
        subprocess.run([
            "swiftc", "-parse-as-library", str(ROOT / "ios/Runner/DownloadNativeAssemblyIO.swift"),
            str(ROOT / "ios/Runner/DownloadNativeAssemblyCoordinator.swift"),
            str(ROOT / "test/native/download_native_assembly_coordinator_test.swift"), "-o", str(coordinator),
        ], check=True, timeout=120)
        incremental = scratch / "incremental-assembly-checks"
        subprocess.run(["swiftc", "-parse-as-library", str(ROOT / "ios/Runner/DownloadNativeAssemblyIO.swift"),
                        str(ROOT / "ios/Runner/DownloadNativeAssemblyCoordinator.swift"),
                        str(ROOT / "test/native/download_incremental_native_assembly_test.swift"), "-o", str(incremental)],
                       check=True, timeout=120)
        for mode, directory, expected in (("before-ack", "incremental-restart", 86),
                                          ("after-ack", "incremental-restart", 0), ("dart-before-ack", "incremental-dart-restart", 86), ("dart-after-ack", "incremental-dart-restart", 0), ("tamper", "incremental-tamper", 0),
                                          ("conflict", "incremental-conflict", 0), ("foreign", "incremental-foreign", 0), ("private", "incremental-private", 0), ("adoption", "incremental-adoption", 0), ("pending-adoption", "incremental-pending", 0), ("empty-fallback", "incremental-empty", 0),
                                          ("ctime-committed", "ctime-committed", 0),
                                          ("ctime-large", "ctime-large", 0),
                                          ("ctime-before-restart", "ctime-restart", 86),
                                          ("ctime-after-restart", "ctime-restart", 0),
                                          ("ctime-pending", "ctime-pending", 0),
                                          ("ctime-source-corrupt", "ctime-source-corrupt", 0),
                                          ("ctime-inode-changed", "ctime-inode-changed", 0),
                                          ("ctime-mtime-changed", "ctime-mtime-changed", 0),
                                          ("ctime-stage-corrupt", "ctime-stage-corrupt", 0),
                                          ("ctime-stage-owner", "ctime-stage-owner", 0),
                                          ("ctime-stage-extent", "ctime-stage-extent", 0),
                                          ("ctime-stage-oversized", "ctime-stage-oversized", 0),
                                          ("ctime-cancelled", "ctime-cancelled", 0),
                                          ("ctime-source-during-hash", "ctime-source-during-hash", 0),
                                          ("ctime-stage-during-hash", "ctime-stage-during-hash", 0),
                                          *((mode, mode, 0) for mode in (
                                              "strict-large", "strict-equal", "strict-absent", "strict-pending",
                                              "strict-dart-bound", "strict-substitute", "strict-mtime", "strict-attempt",
                                              "strict-no-digest", "strict-cancel", "strict-source-corrupt", "strict-stage-corrupt",
                                              "strict-both-corrupt", "strict-source-during-verify", "strict-stage-during-verify"))):
            path = scratch / directory
            path.mkdir(exist_ok=True)
            result = subprocess.run([str(incremental), mode, str(path)], timeout=30)
            if result.returncode != expected:
                raise AssertionError(f"{mode}: expected {expected}, got {result.returncode}")

        pending = scratch / "pending-transport-checks"
        subprocess.run(["swiftc", "-parse-as-library", str(ROOT / "ios/Runner/DownloadNativeAssemblyIO.swift"),
                        str(ROOT / "ios/Runner/DownloadNativeAssemblyCoordinator.swift"),
                        str(ROOT / "test/native/download_pending_transport_assembly_test.swift"), "-o", str(pending)],
                       check=True, timeout=120)
        for mode, folder, code in (
                *((m, m, 0) for m in ("normal", "native-drain", "cancel-during-copy", "corrupt",
                                        "corrupt-native-drain", "substitute", "mtime", "old-attempt",
                                        "damaged-peer", "pre-admission-change", "over-cap", "stopped",
                                        "change-during-copy", "drift-inside-call", "equal")),
                ("before-death", "pending-death", 86), ("after-death", "pending-death", 0)):
            path = scratch / ("transport-" + folder)
            path.mkdir(exist_ok=True)
            result = subprocess.run([str(pending), mode, str(path)], timeout=30)
            if result.returncode != code:
                raise AssertionError(f"pending {mode}: expected {code}, got {result.returncode}")

        snapshots = scratch / "large-snapshot-checks"
        subprocess.run(["swiftc", "-parse-as-library", "-D", "AW_NATIVE_APFS_TESTING",
                        str(ROOT / "ios/Runner/DownloadNativeAssemblyIO.swift"),
                        str(ROOT / "ios/Runner/DownloadNativeAssemblyCoordinator.swift"),
                        str(ROOT / "test/native/download_large_snapshot_assembly_test.swift"), "-o", str(snapshots)],
                       check=True, timeout=120)
        for mode, folder, code in (
            *((m, m, 0) for m in ("normal", "ctime", "source-tamper", "clone-tamper",
                                  "stage-tamper", "missing-proof", "unsupported", "cancel",
                                  "preexisting-target", "replacement", "substitute", "foreign-stage",
                                  "ctime-during-block", "budget-expiry", "typed-resumed-receipt",
                                  "typed-receipt-legacy", "typed-receipt-full", "typed-receipt-missing")),
            ("before-death", "restart", 86), ("after-death", "restart", 0)):
            path = scratch / ("snapshot-" + folder)
            path.mkdir(exist_ok=True)
            result = subprocess.run([str(snapshots), mode, str(path)], timeout=60)
            if result.returncode != code:
                raise AssertionError(f"snapshot {mode}: expected {code}, got {result.returncode}")

        for mode, directory in (("staggered-v2-before-claim", "staggered-v2-before-claim"), ("parallel-plans", "parallel-plans"), ("capacity", "capacity"), ("tail", "resume"), ("finish", "resume"), ("attempt", "attempt"), ("conflict", "conflict"), ("tamper", "tamper"), ("interleaved-damage", "interleaved-damage")):
            path = scratch / directory
            path.mkdir(exist_ok=True)
            subprocess.run([str(coordinator), mode, str(path)], check=True, timeout=30)

        path = scratch / "pending-crash"
        path.mkdir()
        crashed = subprocess.run([str(coordinator), "kill-pending", str(path)], timeout=30)
        if crashed.returncode != 86:
            raise AssertionError(f"pending crash did not reach mid-write checkpoint: {crashed.returncode}")
        subprocess.run([str(coordinator), "finish-pending", str(path)], check=True, timeout=30)
        # The production accepted() uses the application home as its outer
        # trust root. On macOS CI isolate synthetic files in a uniquely named
        # fixture directory underneath the runner's home, not its real Documents.
        with tempfile.TemporaryDirectory(prefix="aw-native-receipt-", dir=Path.home()) as fixture_docs:
            receipt = scratch / "Receipt.swift"
            receipt.write_text(receipt_source())
            binary = scratch / "receipt-checks"
            subprocess.run([
                "swiftc", "-parse-as-library", str(ROOT / "ios/Runner/DownloadCallbackCompatibility.swift"),
                str(ROOT / "ios/Runner/DownloadNativeAssemblyIO.swift"),
                str(ROOT / "ios/Runner/DownloadNativeAssemblyCoordinator.swift"), str(receipt),
                str(ROOT / "test/native/download_native_assembly_receipt_test.swift"), "-o", str(binary),
            ], check=True, timeout=120)
            subprocess.run([str(binary), fixture_docs], check=True, timeout=30)

            entry = scratch / "Entry.swift"
            entry.write_text(entry_source())
            binary = scratch / "entry-checks"
            subprocess.run([
                "swiftc", "-parse-as-library", str(ROOT / "ios/Runner/DownloadCallbackCompatibility.swift"),
                str(ROOT / "ios/Runner/DownloadNativeAssemblyIO.swift"),
                str(ROOT / "ios/Runner/DownloadNativeAssemblyCoordinator.swift"), str(entry),
                str(ROOT / "test/native/download_native_assembly_entry_test.swift"), "-o", str(binary),
            ], check=True, timeout=120)
            subprocess.run([str(binary), str(Path(fixture_docs) / "entry-documents")], check=True, timeout=30)

    subprocess.run([sys.executable, str(ROOT / "test/native/ios_native_assembly_runtime_test.py")], check=True, timeout=180)


if __name__ == "__main__":
    main()
