import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

// The timer runs on the caller isolate while the production SHA-256 + exact
// duplicate comparison runs on its own isolate. All writes are correct bytes
// of the adjacent range and leave the target extent untouched.
class DisjointStageWriter {
  DisjointStageWriter(this.file, this.offset, this.bytes);
  final File file;
  final int offset;
  final Uint8List bytes;
  Timer? _timer;
  RandomAccessFile? _handle;
  int writes = 0, writtenPrefix = 0;
  void start() {
    _handle = file.openSync(mode: FileMode.append);
    void write() {
      const chunk = 4096;
      final pos = (writes * chunk) % bytes.length;
      final end = (pos + chunk).clamp(0, bytes.length);
      _handle!.setPositionSync(offset + pos);
      _handle!.writeFromSync(bytes, pos, end);
      if (end > writtenPrefix) writtenPrefix = end;
      writes++;
    }

    write();
    _timer = Timer.periodic(const Duration(milliseconds: 1), (_) => write());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _handle?.closeSync();
    _handle = null;
  }
}
