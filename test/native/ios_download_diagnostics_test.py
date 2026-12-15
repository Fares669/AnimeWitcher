"""Check the retired native journal cannot be enabled or perform I/O."""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
queue = (root / "ios/Runner/DownloadNativeWaitingQueue.swift").read_text()
source = queue[queue.index("enum DownloadNativeDiagnosticLog"):queue.index("import ObjectiveC")]
for token in ("UserDefaults", "FileHandle", "FileManager", "DispatchQueue", "queue.sync", "lastProgress", "recordLocked"):
    assert token not in source, f"Retired journal still contains {token}"
assert "static func configure(_ value: Bool) {}" in source
assert "static func recordSessionConfiguration(_ session: URLSession) {}" in source
if shutil.which("swiftc"):
    with tempfile.TemporaryDirectory(prefix="ios-no-download-log-") as directory:
        swift = Path(directory) / "main.swift"
        swift.write_text("import Foundation\n#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif\n" + source + '''
DownloadNativeDiagnosticLog.configure(true)
DownloadNativeDiagnosticLog.record("retired")
DownloadNativeDiagnosticLog.recordPluginProgress(
  taskId: "test", parentTaskId: nil, attemptGeneration: 1,
  progress: 0.5, inForeground: true
)
DownloadNativeDiagnosticLog.clearPluginProgress(taskId: "test", attemptGeneration: 1)
DownloadNativeDiagnosticLog.recordSessionConfiguration(URLSession.shared)
''')
        binary = Path(directory) / "checks"
        subprocess.run(["swiftc", str(swift), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True, cwd=directory)
        assert not (Path(directory) / "log").exists()
print("PASS: native download log is inert")
