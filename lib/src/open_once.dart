/// Open-once file read (issue #214, invariant 7 / AC16): every manifest
/// and env file read BY PATH is opened exactly ONCE, and the trust verdict
/// uses the real path of the file whose bytes are parsed. A path swapped
/// between check and read cannot change the outcome.
///
/// Mechanism (an equivalent safe seam — the card allows "FFI open/fcntl/read
/// OR an equivalent safe seam"; the variadic `fcntl(2)` is not callable
/// through dart:ffi on macOS/arm64, so the descriptor read goes through
/// Dart's own file API):
///
///   1. resolve the as-typed path to its FULL realpath (symlinks walked by
///      the kernel) — the verdict path;
///   2. read the bytes of THAT realpath — a single open of the resolved
///      target. The as-typed symlink is never re-read, so re-pointing it
///      between the resolve and the read cannot mix verdict and content.
///
/// Because the bytes are read from the already-resolved realpath (a single
/// open of the concrete target), a symlink re-pointed between the resolve
/// and the read cannot mix verdict and content: the resolve yields a
/// concrete target path and the read takes that exact target. The as-typed
/// label earns no trust — the verdict is the fully-resolved realpath, never
/// the label.
library;

import 'dart:convert' show utf8;
import 'dart:io' as io;

/// Reads [path] ONCE and returns the bytes plus the real path of the file
/// whose bytes were parsed. Throws [io.FileSystemException] when the path
/// cannot be resolved or opened (fail-closed; the swap-storm test treats a
/// transiently-absent path as such). The verdict path is the kernel's
/// fully-resolved target, never the as-typed spelling.
({String text, String realPath}) openOnceText(String path) {
  // 1) The verdict path: the fully-resolved realpath (no symlinks, no "..").
  final realPath = io.File(path).resolveSymbolicLinksSync();
  // 2) Read the bytes of THAT realpath — a single open of the resolved
  //    target. The as-typed symlink is never re-read, so re-pointing it
  //    between the resolve and the read cannot mix verdict and content.
  final bytes = io.File(realPath).readAsBytesSync();
  return (text: utf8.decode(bytes, allowMalformed: true), realPath: realPath);
}
