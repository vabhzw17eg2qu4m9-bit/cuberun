/// SbplProfile: deterministic SBPL text from a resolved [HarnessRuntime].
///
/// Semantics ported verbatim from the proven PoC launchers
/// (scripts/cube-pi.ts / cube-omp.ts in pi-vs-claude-code):
///
/// - `(version 1)` `(allow default)` `(allow network*)` — network is OPEN
///   at Layer 0 (deliberate, E1: SBPL remote filters take IP literals
///   only, LLM endpoints sit on rotating CDN IPs; per-task denies are the
///   inner cubes' job).
/// - writes deny-by-default (bare deny), allowed only for: project dir,
///   agent root, realpath($TMPDIR), extraWrite, extraWritePrefix
///   (issue #139 `(prefix ...)` — a path plus its string-prefix
///   siblings), /dev/null, /dev/fd.
/// - reads: curated denies over user-data roots (BOTH macOS spellings,
///   E2) with metadata re-allows so path resolution lives (a bare
///   `(deny file-read*)` makes the SBPL compiler ABORT — E1); system
///   dirs stay readable by design. The dot-dir read-denies (issue #214
///   AC14) ride LAST: `~/.cube-sandbox` and `<proj>/.cube-sandbox` are
///   read-denied by path, so no extraRead/HOME/rw grant exposes
///   the secret env dot-dir to the confined child — UNLESS a declared
///   grant covers the dot-dir path (owner ruling: covering grants
///   suppress the denies; see _dotDirDenyPaths).
/// - rules sorted by (path length, verb, kind, path) within each section,
///   writes section first — last-match-wins means more specific paths win.
/// - key10 = first 10 hex of md5(text): identical facts => identical text
///   => identical key (AC4); ANY grant change => different key.
library;

import 'dart:convert' as convert;

import 'package:crypto/crypto.dart';

import 'exceptions.dart';
import 'paths.dart' show containsForbiddenPathChar, renderValue;
import 'runtime.dart';
import 'service_grants.dart';

/// User-data roots denied for reads (both spellings emitted — E2).
const List<String> kReadDenyRoots = <String>[
  '/Users', // home dirs — all of them (secrets, dotfiles, Documents…)
  '/private/var', // system state, other users' tmp (/var <-> /private/var)
  '/Volumes', // external/mounted disks
  '/Network',
  '/home',
  '/net', // autofs mounts
];

/// Re-allows under the deny roots that the system needs to function.
/// /var/db/timezone (both spellings via the emit loop) is ICU/libc
/// tzset data: a static-init read that, when denied, sends some
/// runtimes (Bun/JIT — measured with claude 2.1.314) into a silent
/// 100%-CPU trap/handler retry loop BEFORE main (issue #139 bisect:
/// C spins, C+tz boots).
const List<String> kReadSystemReallows = <String>[
  '/private/var/db/dyld', // dyld shared cache — exec of system binaries
  '/private/var/run', // resolv.conf symlink target + mDNSResponder socket
  '/var/db/timezone', // tz database — ICU/libc tzset at static init
];

enum _Verb { allow, deny }

enum _Kind { bare, literal, prefix, subpath }

final class _Rule {
  const _Rule(this.verb, this.kind, this.path, {this.metadata = false});

  final _Verb verb;
  final _Kind kind;
  final String path;
  final bool metadata; // file-read-metadata instead of file-read*
}

/// Lexicographic sort key: bare rules first (length -1), then path length,
/// verb (deny < allow), kind (literal < prefix < subpath), finally path
/// text — last-match-wins means the most specific matching rule wins.
List<Comparable<Object?>> _sortKey(_Rule r) => <Comparable<Object?>>[
  r.kind == _Kind.bare ? -1 : r.path.length,
  r.verb == _Verb.deny ? 0 : 1,
  r.kind == _Kind.literal ? 0 : (r.kind == _Kind.prefix ? 1 : 2),
  r.path,
];

int _compare(_Rule a, _Rule b) {
  final ka = _sortKey(a);
  final kb = _sortKey(b);
  for (var i = 0; i < ka.length; i++) {
    final c = ka[i].compareTo(kb[i]);
    if (c != 0) return c;
  }
  return 0;
}

String _emit(_Rule r, String op) {
  _requireEmitSafePath(r.path);
  if (r.kind == _Kind.bare) {
    return '(${r.verb.name} ${r.metadata ? 'file-read-metadata' : op})';
  }
  final filter = r.kind == _Kind.literal
      ? '(literal "${r.path}")'
      : r.kind == _Kind.prefix
      ? '(prefix "${r.path}")'
      : '(subpath "${r.path}")';
  return '(${r.verb.name} ${r.metadata ? 'file-read-metadata' : op} $filter)';
}

/// Every rule path rides inside a quoted SBPL literal: a `"` or a backslash
/// would CLOSE or ESCAPE the literal and inject arbitrary rules into the
/// profile text (a backslash escapes the closing quote — SBPL string parsing
/// breaks: `(subpath "/a\")` is "Error reading string", exit 65 — N3). Manifest
/// paths are sanitized at parse time (E4), but the dot-dir REALPATHS come
/// from the filesystem: a folder named
/// `x"))(allow file-write*)(deny file-write* (subpath "/q` under a
/// symlinked `.cube-sandbox` would otherwise ride verbatim and hand the
/// child a bare write-allow (PR #229 defect 4). ONE forbidden-character
/// policy as [containsForbiddenPathChar] (paths.dart) — quote, backslash and
/// every control character; fail closed — refuse to emit.
void _requireEmitSafePath(String path) {
  if (containsForbiddenPathChar(path)) {
    throw ConfigException(
      'sbpl: refusing to emit — a profile path contains a forbidden '
      'character (quote/backslash/control): ${renderValue(path)}',
    );
  }
}

/// The emitted profile: deterministic text + its content key.
final class SbplProfile {
  /// Creates a profile result.
  const SbplProfile({required this.text, required this.key10});

  /// Full SBPL document text.
  final String text;

  /// First 10 hex chars of md5(text) — the content-address key.
  final String key10;
}

/// Writes: bare deny first, then explicit allows — /dev/null, /dev/fd,
/// project dir, agent root, realpath($TMPDIR), subpath extras, and the
/// issue-#139 prefix grants.
List<_Rule> _writeRules(HarnessRuntime runtime) => <_Rule>[
  const _Rule(_Verb.deny, _Kind.bare, ''),
  const _Rule(_Verb.allow, _Kind.literal, '/dev/null'),
  const _Rule(_Verb.allow, _Kind.subpath, '/dev/fd'),
  _Rule(_Verb.allow, _Kind.subpath, runtime.projDir),
  _Rule(_Verb.allow, _Kind.subpath, runtime.agentRoot),
  _Rule(_Verb.allow, _Kind.subpath, runtime.tmp),
  for (final p in runtime.extraWrite) _Rule(_Verb.allow, _Kind.subpath, p),
  // Prefix grants emit BOTH macOS spellings (E2): /tmp, /var and /Users
  // resolve under /private for the kernel, and a single-spelling prefix
  // silently misses the resolved path (issue #139 /tmp/claude-<uid>).
  for (final p in runtime.extraWritePrefix)
    for (final sp in bothSpellingsOf(p)) _Rule(_Verb.allow, _Kind.prefix, sp),
];

/// Read denies over the curated user-data roots, both spellings, with
/// the metadata re-allows that keep path resolution alive (E1/E2).
List<_Rule> _readDenyRules() {
  final reads = <_Rule>[];
  for (final root in kReadDenyRoots) {
    for (final p in bothSpellingsOf(root)) {
      reads.add(_Rule(_Verb.deny, _Kind.subpath, p));
      // lstat of each path component (realpath) must keep working —
      // DATA reads stay denied (E2: metadata-only under deny roots).
      reads.add(_Rule(_Verb.allow, _Kind.subpath, p, metadata: true));
    }
  }
  return reads;
}

/// Read re-allows: system roots, runtime dirs, every read grant — and
/// every rw grant (writes imply reads). Prefix grants read with the
/// SAME string-prefix scope as their write (issue #139).
List<_Rule> _readGrantRules(HarnessRuntime runtime) {
  final reallow = <String>[
    ...kReadSystemReallows,
    runtime.projDir,
    runtime.agentRoot,
    runtime.tmp,
    ...runtime.runtimeDirs,
    ...runtime.extraRead,
    ...runtime.extraWrite, // rw grants read too
  ];
  final reads = <_Rule>[];
  final seen = <String>{};
  void add(String root, _Kind kind) {
    for (final p in bothSpellingsOf(root)) {
      if (seen.add(p)) reads.add(_Rule(_Verb.allow, kind, p));
    }
  }

  for (final root in reallow) {
    add(root, _Kind.subpath);
  }
  for (final p in runtime.extraWritePrefix) {
    add(p, _Kind.prefix);
  }
  return reads;
}

/// A declared grant COVERS a path when the grant path (either macOS
/// spelling) equals it, is an ancestor of it (`P` under `G/`), or is a
/// string prefix of it (prefix grants). Declared grants = every resolved
/// grant list: extraRead + extraWrite + extraWritePrefix — manifest,
/// `--use-*` services, folder groups and env knobs all merge into these.
bool _declaredGrantCovers(String p, HarnessRuntime runtime) {
  bool covers(String g) {
    for (final gs in bothSpellingsOf(g)) {
      if (p == gs || p.startsWith('$gs/')) return true;
    }
    return false;
  }

  for (final g in runtime.extraRead) {
    if (covers(g)) return true;
  }
  for (final g in runtime.extraWrite) {
    if (covers(g)) return true;
  }
  for (final g in runtime.extraWritePrefix) {
    for (final gs in bothSpellingsOf(g)) {
      if (p.startsWith(gs)) return true;
    }
  }
  return false;
}

/// Dot-dir deny paths (issue #214 AC14): as-typed AND realpath of
/// `~/.cube-sandbox` and `<proj>/.cube-sandbox`, each expanded to its
/// `/` and `/private` spellings (bothSpellingsOf), deduped. A MISSING
/// directory still contributes its as-typed path (the child cannot create
/// it). Empty facts yield nothing (bare test fixtures).
///
/// Owner ruling: a dot-dir path COVERED by a declared grant (manifest,
/// `--use-*` service, folder group, env knob — anything merged into
/// extraRead/extraWrite/extraWritePrefix) has its carve-out denies
/// SUPPRESSED for that path: what the permissions say is what holds, no
/// exceptions. Deeper-only grants (`~/.cube-sandbox/env`) do NOT cover
/// the parent dot-dir — the parent deny stays.
List<String> _dotDirDenyPaths(HarnessRuntime runtime) {
  final paths = <String>{
    if (runtime.userDotDir.isNotEmpty) runtime.userDotDir,
    if (runtime.userDotDirReal.isNotEmpty) runtime.userDotDirReal,
    if (runtime.projDotDir.isNotEmpty) runtime.projDotDir,
    if (runtime.projDotDirReal.isNotEmpty) runtime.projDotDirReal,
  };
  final spelled = <String>{};
  for (final p in paths) {
    for (final sp in bothSpellingsOf(p)) {
      if (_declaredGrantCovers(sp, runtime)) continue;
      spelled.add(sp);
    }
  }
  return spelled.toList()..sort();
}

/// Dot-dir denies (issue #214 AC14) — `(deny file-read*` AND
/// `(deny file-write*` (subpath, both spellings, deduped, sorted among
/// themselves); the verb is chosen at emit time. The WRITE-denies protect
/// the trusted user dot-dir under a BROAD parent grant (`extraWrite: ~`),
/// a SAME-LENGTH grant and DEEPER grants (`~/.cube-sandbox/env`), and
/// close the staged-`.sb` swap vector. The READ-denies close the
/// secret-dot-dir READ leak: `extraRead: ~/.cube-sandbox`,
/// `extraWrite: ~` (rw grants read too) or any HOME read grant must NOT
/// expose the env dot-dir to the confined child — the launcher reads env
/// files host-side before staging, so the child needs no dot-dir reads.
List<_Rule> _dotDirDenyRules(HarnessRuntime runtime) => _dotDirDenyPaths(
  runtime,
).map((p) => _Rule(_Verb.deny, _Kind.subpath, p)).toList()..sort(_compare);

/// Emits the deterministic SBPL profile for [runtime].
SbplProfile emitProfile(HarnessRuntime runtime) {
  final lines = <String>['(version 1)', '(allow default)', '(allow network*)'];

  final writes = _writeRules(runtime)..sort(_compare);
  final reads = [..._readDenyRules(), ..._readGrantRules(runtime)]
    ..sort(_compare);
  for (final r in writes) {
    lines.add(_emit(r, 'file-write*'));
  }
  for (final r in reads) {
    lines.add(_emit(r, 'file-read*'));
  }
  // Dot-dir read-denies (AC14): appended OUTSIDE the general read sort as
  // the LAST read rules. Seatbelt is last-match-wins and _sortKey sorts by
  // ascending path length — a same-length or longer read allow (extraRead,
  // rw grants, HOME grants) emitted AFTER a sorted-in deny would WIN, so
  // these ride last (sorted among themselves).
  for (final r in _dotDirDenyRules(runtime)) {
    lines.add(_emit(r, 'file-read*'));
  }
  // Dot-dir write-denies (AC14): likewise appended OUTSIDE the general rule
  // sort as the LAST write rules, unchanged from the write-deny emission.
  for (final r in _dotDirDenyRules(runtime)) {
    lines.add(_emit(r, 'file-write*'));
  }

  final text = '${lines.join('\n')}\n';
  final key10 = md5
      .convert(convert.utf8.encode(text))
      .toString()
      .substring(0, 10);
  return SbplProfile(text: text, key10: key10);
}
