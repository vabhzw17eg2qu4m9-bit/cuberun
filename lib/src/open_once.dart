/// Open-once file read (issue #214, invariant 7 / AC16): every manifest
/// and env file read BY PATH is opened exactly ONCE through a single
/// open(2) descriptor, and the trust verdict uses the real path of the
/// file whose bytes were parsed. A path swapped between check and read
/// cannot change the outcome.
///
/// Mechanism (the card's identity-compare alternative — the variadic
/// `fcntl(F_GETPATH)` is NOT callable through dart:ffi on macOS/arm64,
/// it crashes the process, verified empirically):
///
///   1. open(2) the as-typed path O_RDONLY — ONE descriptor pins the
///      inode for the whole read (dart:io never re-opens the path);
///   2. resolve the as-typed path to its FULL realpath — the verdict path;
///   3. identity-compare fstat(fd) against stat(realpath): when the two
///      (st_dev, st_ino) differ, the file changed under the open (a
///      symlink re-pointed mid-read) — retry the open a bounded number of
///      times, then fail closed;
///   4. read the bytes from THAT SAME descriptor and close it.
///
/// The as-typed label earns no trust — the verdict is the fully-resolved
/// realpath of the file whose bytes were parsed, pinned by the inode
/// identity check: verdict and content can never come from different
/// files.
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' as io;

import 'package:ffi/ffi.dart';

/// macOS struct stat field offsets (libSystem, arm64 + x86_64; the plain
/// `stat`/`fstat` symbols ARE the INODE64 ones on macOS): st_dev int32 at
/// offset 0, st_ino uint64 at offset 8. Pinned empirically against
/// `/usr/bin/stat -f '%d %i'` (test/unit/open_once_test.dart). The buffer
/// size is pinned empirically too: stat writes up to byte offset 143, so
/// 160 bytes carry margin — anything smaller overruns the heap.
const int _kStatStructSize = 160;
const int _kStatDevOffset = 0;
const int _kStatInoOffset = 8;

/// O_RDONLY (read-only; the open() mode vararg is unused for reads).
const int _kReadOnlyFlag = 0;

/// Bounded retries when the identity compare fails (a symlink re-pointed
/// between the open and the realpath resolve); then fail closed.
const int _kMaxIdentityAttempts = 5;

/// Read chunk size (64 KiB).
const int _kReadChunk = 64 * 1024;

/// One open-once read: the parsed text + the real path of the file whose
/// bytes were parsed (the trust verdict path).
typedef OpenedFile = ({String text, String realPath});

/// Reads [path] ONCE and returns the bytes plus the real path of the file
/// whose bytes were parsed. Throws [io.FileSystemException] when the path
/// cannot be opened, resolved or read, or when the opened inode does not
/// match the realpath after bounded retries (fail-closed; the swap-storm
/// test treats a transiently-absent path as such). The verdict path is the
/// kernel's fully-resolved target, never the as-typed spelling.
OpenedFile openOnceText(String path) {
  for (var attempt = 0; ; attempt++) {
    final opened = _openOnceAttempt(path);
    if (opened != null) return opened;
    if (attempt == _kMaxIdentityAttempts - 1) {
      throw io.FileSystemException(
        'open-once: the file identity changed across the open (a symlink '
        're-pointed mid-read); refusing to mix verdict and content',
        path,
      );
    }
  }
}

/// One open attempt: null when the fstat(fd)/stat(realpath) identity
/// compare fails (the caller retries), [io.FileSystemException] when the
/// path cannot be opened, resolved or read (fail-closed).
OpenedFile? _openOnceAttempt(String path) {
  final dylib = ffi.DynamicLibrary.process();
  final open = dylib
      .lookupFunction<
        ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Int32),
        int Function(ffi.Pointer<Utf8>, int)
      >('open');
  final fstat = dylib
      .lookupFunction<
        ffi.Int32 Function(ffi.Int32, ffi.Pointer<ffi.Uint8>),
        int Function(int, ffi.Pointer<ffi.Uint8>)
      >('fstat');
  final stat = dylib
      .lookupFunction<
        ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>),
        int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>)
      >('stat');
  final read = dylib
      .lookupFunction<
        ffi.Int64 Function(ffi.Int32, ffi.Pointer<ffi.Uint8>, ffi.Int64),
        int Function(int, ffi.Pointer<ffi.Uint8>, int)
      >('read');
  final close = dylib
      .lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
        'close',
      );

  // 1) ONE open of the as-typed path: the descriptor pins the inode.
  final pathPtr = path.toNativeUtf8();
  final fd = open(pathPtr, _kReadOnlyFlag);
  if (fd < 0) {
    calloc.free(pathPtr);
    throw io.FileSystemException('cannot open the file', path);
  }
  try {
    // 2) The verdict path: the fully-resolved realpath (no symlinks, no
    //    ".."). The as-typed symlink is never re-read for the bytes.
    final realPath = io.File(path).resolveSymbolicLinksSync();
    // 3) Identity compare: fstat(fd) vs stat(realpath) — same (st_dev,
    //    st_ino) or the file changed under the open (fail-closed retry).
    if (!_sameInode(fstat, stat, fd, realPath)) return null;
    // 4) The bytes come from THAT SAME descriptor.
    return (
      text: utf8.decode(_readAll(read, fd, path), allowMalformed: true),
      realPath: realPath,
    );
  } finally {
    close(fd);
    calloc.free(pathPtr);
  }
}

/// Whether fstat(fd) and stat(realPath) report the same (st_dev, st_ino):
/// the opened descriptor and the verdict path are the SAME file. Throws
/// [io.FileSystemException] when either stat fails (fail-closed).
bool _sameInode(
  int Function(int, ffi.Pointer<ffi.Uint8>) fstat,
  int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>) stat,
  int fd,
  String realPath,
) {
  final stFd = calloc<ffi.Uint8>(_kStatStructSize);
  final stPath = calloc<ffi.Uint8>(_kStatStructSize);
  final pathPtr = realPath.toNativeUtf8();
  try {
    if (fstat(fd, stFd) != 0) {
      throw io.FileSystemException(
        'cannot stat the opened descriptor',
        realPath,
      );
    }
    if (stat(pathPtr, stPath) != 0) {
      throw io.FileSystemException('cannot stat the realpath', realPath);
    }
    return _devOf(stFd) == _devOf(stPath) && _inoOf(stFd) == _inoOf(stPath);
  } finally {
    calloc.free(stFd);
    calloc.free(stPath);
    calloc.free(pathPtr);
  }
}

/// st_dev (int32 at offset 0) of a stat buffer.
int _devOf(ffi.Pointer<ffi.Uint8> st) =>
    st.cast<ffi.Int32>()[_kStatDevOffset ~/ 4];

/// st_ino (uint64 at offset 8) of a stat buffer.
int _inoOf(ffi.Pointer<ffi.Uint8> st) =>
    st.cast<ffi.Int64>()[_kStatInoOffset ~/ 8];

/// Reads the opened descriptor to EOF (64 KiB chunks). A negative read
/// result (e.g. a directory fd) throws [io.FileSystemException] — the
/// fail-closed spelling of "not a readable file".
List<int> _readAll(
  int Function(int, ffi.Pointer<ffi.Uint8>, int) read,
  int fd,
  String path,
) {
  final buf = calloc<ffi.Uint8>(_kReadChunk);
  final out = <int>[];
  try {
    while (true) {
      final n = read(fd, buf, _kReadChunk);
      if (n < 0) {
        throw io.FileSystemException('cannot read the opened file', path);
      }
      if (n == 0) break;
      out.addAll(buf.asTypedList(n));
    }
  } finally {
    calloc.free(buf);
  }
  return out;
}
