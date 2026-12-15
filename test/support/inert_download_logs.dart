import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// In-memory diagnostics only. Never read or export host files in these tests.
class FixtureLogFile implements File {
  FixtureLogFile(this.name, this.content);

  final String name;
  final List<int> content;
  int readCalls = 0;
  Completer<void>? readGate;
  bool failRead = false;

  @override
  String get path => '/fixture/log/$name';

  @override
  Uri get uri => Uri.file(path);

  @override
  Future<Uint8List> readAsBytes() async {
    readCalls++;
    if (readGate != null) await readGate!.future;
    if (failRead) throw StateError('fixture-read-error');
    return Uint8List.fromList(content);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FixtureLogDirectory implements Directory {
  final files = <File>[];
  int starts = 0;
  int listings = 0;
  bool failList = false;
  bool failNextOpen = false;
  String location = '/fixture/log';
  Completer<void>? openGate;

  Future<Directory> open() async {
    starts++;
    if (failNextOpen) {
      failNextOpen = false;
      throw StateError('fixture-open-error');
    }
    if (openGate != null) await openGate!.future;
    return this;
  }

  (int, int) get count => (starts, listings);

  @override
  String get path => location;

  @override
  Future<bool> exists() async => true;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    listings++;
    return failList
        ? Stream.error(const FileSystemException('fixture list failed'))
        : Stream.fromIterable(files);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FixtureExportPicker extends FilePickerPlatform {
  final completion = Completer<Uri?>();
  final requests = <(String, List<int>)>[];

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    void Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) {
    requests.add((fileName, bytes.toList()));
    return completion.future;
  }
}
