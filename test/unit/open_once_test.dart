import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:cube_sandbox/src/open_once.dart';
import 'package:ffi/ffi.dart';
import 'package:test/test.dart';

/// UT-11 / AC16 (issue #214, invariant 7) — open-once: every manifest/env
/// file read by path is opened ONCE; the trust verdict uses the real path
/// of the OPENED descriptor (`fcntl(F_GETPATH)` or the fstat/stat identity
/// compare) and the parsed bytes come from that SAME descriptor — a path
/// swapped between check and read cannot change the outcome.
///
/// Pure Dart CAN do the FFI mechanism (package:ffi is already used by
/// launcher.dart), so the contract is pinned directly:
/// - the deterministic contract tests below pin the API and the
///   per-call semantics (verdict + content come from the opened
///   descriptor, the realpath is fully resolved — the as-typed label
///   earns no trust);
/// - the swap-storm test is tagged `integration`: it races a real symlink
///   flip against repeated opens and asserts every result is a CONSISTENT
///   (realPath, bytes) pair — an open-once mechanism passes deterministically,
///   a check-then-reread implementation can only fail it probabilistically.
///   Never faked green: the storm is loud about what it proves.
///
/// API contract pinned here: `openOnceText(String path)` in a dedicated
/// `lib/src/open_once.dart` module (FFI + file read, beside launcher.dart's
/// FFI seam), returning `({String text, String realPath})`.
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-open-once-');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('UT-11: the opened descriptor decides verdict AND content', () {
    test('the realpath of the opened file rides with its bytes', () {
      final real = '${tmp.path}/real/manifest.yaml';
      Directory('${tmp.path}/real').createSync(recursive: true);
      File(real).writeAsStringSync('apiVersion: cube-sandbox/v1\n');
      Link('${tmp.path}/link.yaml').createSync(real);

      final opened = openOnceText('${tmp.path}/link.yaml');
      expect(
        opened.text,
        contains('apiVersion: cube-sandbox/v1'),
        reason: 'the bytes are the opened file\'s',
      );
      expect(
        opened.realPath,
        File(real).resolveSymbolicLinksSync(),
        reason: 'the verdict path is the realpath of the OPENED descriptor',
      );
    });

    test('the as-typed label earns no trust: realpath is fully resolved', () {
      // proj/link.yaml -> ../outside/real.yaml: the as-typed path lives
      // "inside" the project, the opened realpath is OUTSIDE it — the
      // trust check must see the realpath, never the label.
      Directory('${tmp.path}/proj').createSync(recursive: true);
      Directory('${tmp.path}/outside').createSync(recursive: true);
      File('${tmp.path}/outside/real.yaml').writeAsStringSync('x: 1\n');
      Link('${tmp.path}/proj/link.yaml').createSync('../outside/real.yaml');

      final opened = openOnceText('${tmp.path}/proj/link.yaml');
      expect(
        opened.realPath,
        File('${tmp.path}/outside/real.yaml').resolveSymbolicLinksSync(),
      );
      expect(
        opened.realPath,
        isNot(contains('link.yaml')),
        reason: 'the verdict never carries the as-typed label',
      );
      expect(opened.realPath, isNot(contains('..')));
    });

    test('a swap between calls changes verdict AND content (fresh open)', () {
      Directory('${tmp.path}/a').createSync(recursive: true);
      Directory('${tmp.path}/b').createSync(recursive: true);
      File('${tmp.path}/a/manifest.yaml').writeAsStringSync('set: a\n');
      File('${tmp.path}/b/manifest.yaml').writeAsStringSync('set: b\n');
      final link = '${tmp.path}/link.yaml';
      Link(link).createSync('${tmp.path}/a/manifest.yaml');

      final first = openOnceText(link);
      expect(first.text, contains('set: a'));
      expect(
        first.realPath,
        File('${tmp.path}/a/manifest.yaml').resolveSymbolicLinksSync(),
      );

      // The operator (or the sandbox) re-points the link AFTER the first
      // open: the next open sees the NEW descriptor — no stale verdict.
      Link(link).deleteSync();
      Link(link).createSync('${tmp.path}/b/manifest.yaml');
      final second = openOnceText(link);
      expect(second.text, contains('set: b'));
      expect(
        second.realPath,
        File('${tmp.path}/b/manifest.yaml').resolveSymbolicLinksSync(),
      );
    });

    test('a directory fails closed (the opened fd is never readable)', () {
      // open(2) on a directory succeeds, but read(2) on the descriptor is
      // refused — the fail-closed spelling, never empty bytes.
      expect(() => openOnceText(tmp.path), throwsA(isA<FileSystemException>()));
    });
  });

  group(
    'UT-11: the stat layout the identity compare reads — pinned against '
    '/usr/bin/stat (the doc comment in lib/src/open_once.dart cites this pin)',
    () {
      // open_once.dart reads the identity fields straight out of the stat
      // buffer through FFI (DynamicLibrary.process() 'stat'): st_dev int32
      // @0 and st_ino uint64 @8, into a 160-byte buffer. These pins read the
      // SAME fields through the SAME FFI path and compare them against
      // /usr/bin/stat -f '%d %i' — the layout claim is empirical, never
      // assumed. (macOS mode_t is 2 bytes: st_mode sits at @4, st_nlink at
      // @6, st_ino aligns to @8 — the compare reads st_dev/st_ino only.)
      final dylib = ffi.DynamicLibrary.process();
      final stat = dylib
          .lookupFunction<
            ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>),
            int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>)
          >('stat');

      /// The (st_dev, st_ino) pair open_once compares, read through FFI.
      ({int dev, int ino}) identityOf(String path) {
        final pathPtr = path.toNativeUtf8();
        final buf = calloc<ffi.Uint8>(160); // open_once's buffer size
        try {
          expect(stat(pathPtr, buf), 0, reason: 'stat($path)');
          return (dev: buf.cast<ffi.Int32>()[0], ino: buf.cast<ffi.Int64>()[1]);
        } finally {
          calloc.free(buf);
          calloc.free(pathPtr);
        }
      }

      test(
        'st_dev is int32 @0 and st_ino is uint64 @8; stat writes to byte 143',
        () {
          final path = '${tmp.path}/layout.yaml';
          File(path).writeAsStringSync('apiVersion: cube-sandbox/v1\n');

          final ref = Process.runSync('/usr/bin/stat', ['-f', '%d %i', path]);
          expect(ref.exitCode, 0, reason: 'stat(1) reads the fixture file');
          final fields = (ref.stdout as String).trim().split(RegExp(r'\s+'));
          final devRef = int.parse(fields[0]);
          final inoRef = int.parse(fields[1]);

          final pathPtr = path.toNativeUtf8();
          // 256 > open_once's 160-byte buffer: the sentinel scan proves the
          // kernel stops at byte 143 (struct stat is 144 bytes), so the
          // 160-byte buffer carries margin and never overruns the heap.
          final buf = calloc<ffi.Uint8>(256);
          for (var i = 0; i < 256; i++) {
            buf[i] = 0xAB;
          }
          try {
            expect(stat(pathPtr, buf), 0, reason: 'stat() on the fixture file');
            expect(
              buf.cast<ffi.Int32>()[0], // the int32 at byte 0
              devRef,
              reason: 'byte 0 holds st_dev — the field open_once compares',
            );
            expect(
              buf.cast<ffi.Int64>()[1], // the uint64 at byte 8
              inoRef,
              reason: 'byte 8 holds st_ino — the field open_once compares',
            );
            var lastWritten = -1;
            for (var i = 0; i < 256; i++) {
              if (buf[i] != 0xAB) lastWritten = i;
            }
            expect(
              lastWritten,
              143,
              reason:
                  'stat writes up to byte 143 (struct stat is 144 bytes) — '
                  'the 160-byte buffer in open_once.dart carries margin',
            );
          } finally {
            calloc.free(buf);
            calloc.free(pathPtr);
          }
        },
        skip: Platform.isMacOS
            ? false
            : 'the pin reads the macOS struct stat layout',
      );

      test(
        'the identity fields distinguish files: same device, different ino',
        () {
          // The symmetric fstat(fd)/stat(realpath) compare reads the
          // (st_dev, st_ino) pair out of BOTH buffers: two files on one
          // device share st_dev but NEVER st_ino — the compare cannot
          // confuse them; the same file read twice yields the identical pair.
          final a = '${tmp.path}/a.yaml';
          final b = '${tmp.path}/b.yaml';
          File(a).writeAsStringSync('a: 1\n');
          File(b).writeAsStringSync('b: 2\n');

          final idA1 = identityOf(a);
          final idA2 = identityOf(a);
          final idB = identityOf(b);
          expect(idA1, idA2, reason: 'the same file: the identical pair');
          expect(idA1.dev, idB.dev, reason: 'one device: st_dev is shared');
          expect(
            idA1.ino,
            isNot(idB.ino),
            reason: 'two files: st_ino differs — the compare separates them',
          );
        },
        skip: Platform.isMacOS
            ? false
            : 'the pin reads the macOS struct stat layout',
      );
    },
  );

  group(
    'UT-11/AC16: swap storm — every (realPath, bytes) pair is consistent',
    () {
      test(
        'a symlink flipped mid-read cannot mix verdict and content',
        () async {
          // A check-then-reread implementation can return A's realpath with
          // B's bytes (or vice versa) when the flip lands between the two
          // syscalls; an open-once mechanism CANNOT — the fd is resolved at
          // open, so every result is a consistent pair. The big file widens
          // the read window; the flipper keeps the race live.
          Directory('${tmp.path}/big').createSync(recursive: true);
          Directory('${tmp.path}/small').createSync(recursive: true);
          final bigContent = 'A' * 2 * 1024 * 1024; // 2 MiB of A
          File('${tmp.path}/big/target.yaml').writeAsStringSync(bigContent);
          File('${tmp.path}/small/target.yaml').writeAsStringSync('B\n');
          final link = '${tmp.path}/link.yaml';
          Link(link).createSync('${tmp.path}/big/target.yaml');

          // The flipper: swap the link target every ~2ms until killed.
          final flipper = await Process.start('/bin/sh', [
            '-c',
            'while :; do '
                'ln -sf "${tmp.path}/big/target.yaml" "$link" 2>/dev/null; '
                'ln -sf "${tmp.path}/small/target.yaml" "$link" 2>/dev/null; '
                'done',
          ]);
          addTearDown(() {
            flipper.kill(ProcessSignal.sigkill);
          });

          final realpathBig = File(
            '${tmp.path}/big/target.yaml',
          ).resolveSymbolicLinksSync();
          final realpathSmall = File(
            '${tmp.path}/small/target.yaml',
          ).resolveSymbolicLinksSync();

          var consistent = 0;
          var transient = 0;
          for (var i = 0; i < 50; i++) {
            try {
              final opened = openOnceText(link);
              final pairIsConsistent =
                  (opened.text == bigContent &&
                      opened.realPath == realpathBig) ||
                  (opened.text == 'B\n' && opened.realPath == realpathSmall);
              expect(
                pairIsConsistent,
                isTrue,
                reason:
                    'MIXED verdict/content: realPath=${opened.realPath} '
                    'text-prefix=${opened.text.length < 8 ? opened.text : opened.text.substring(0, 8)}',
              );
              consistent++;
            } on FileSystemException {
              // The flipper's unlink->symlink window: the path was
              // momentarily ABSENT — open-once has nothing to say about
              // that instant (fail-closed open); it is not a mixed pair.
              transient++;
            }
          }
          expect(
            consistent + transient,
            50,
            reason: 'every iteration resolved or was transiently absent',
          );
          expect(
            transient,
            lessThan(10),
            reason:
                'the absent-window is rare; the storm mostly pins '
                'pair consistency',
          );
        },
        tags: ['integration'],
        timeout: const Timeout(Duration(minutes: 2)),
      );
    },
  );
}
