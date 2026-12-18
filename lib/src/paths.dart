/// Shared path helpers: tilde expansion and manifest-path sanitation.
///
/// Sanitation is the E4 seam: every path that can end up inside an SBPL
/// literal goes through [sanitizeManifestPath] FIRST — quotes, backslashes,
/// control characters and `..` climbs are impossible-by-construction, never
/// escaped at emit.
library;

import 'exceptions.dart';

/// Expands a leading `~` to [home] (`~` alone, or `~/rest`). Anything else
/// is returned unchanged.
String expandTilde(String path, String home) {
  if (path == '~') return home;
  if (path.startsWith('~/')) return '$home${path.substring(1)}';
  return path;
}

/// Renders a yaml value for error messages: strings quoted, others bare.
String renderValue(Object? v) => v is String ? '"$v"' : '$v';

/// Lexically resolves [path] against [cwd] (E2E-14): a relative path joins
/// onto [cwd], an absolute path keeps its segments; `.`/`..` are collapsed.
/// NO symlink resolution — that is the open-once realpath's job; this only
/// makes the as-typed spelling ABSOLUTE so the write-grant check sees it
/// next to the absolute grants (a symlink under the cwd grant pointing out
/// of it is then refused by its as-typed spelling).
///
/// Every collapsed segment is consumed EXACTLY ONCE, and a `..` climb at
/// the root is a NO-OP: `/..` IS `/` (POSIX). Keeping a literal `..`
/// segment would corrupt the spelling — the kernel still resolves the
/// climb to the real location, but the grant check (a string comparison
/// next to the absolute grants) misses it (PR #229 defect 2: `--use-env`
/// items with extra `..` climbs went around the trust check through
/// exactly that — first via a DOUBLED root `..`, then via a surviving
/// one). Shared by `--use-env` path items and `--file` (one spelling per
/// concept). The segment-collapse itself is shared with [normalizeLexicalPath]
/// (one spelling per concept).
String lexicalAbsolutize(String path, String cwd) {
  final joined = path.startsWith('/') ? path : '$cwd/$path';
  return '/${_collapseSegments(joined).join('/')}';
}

/// The shared segment-collapse: empty and `.` segments are dropped, each
/// `..` pops exactly one preceding segment (a climb at the root is a NO-OP:
/// `/..` IS `/`). Used by [lexicalAbsolutize] and [normalizeLexicalPath].
List<String> _collapseSegments(String joined) {
  final segments = <String>[];
  for (final s in joined.split('/')) {
    if (s.isEmpty || s == '.') continue;
    if (s == '..') {
      if (segments.isNotEmpty) segments.removeLast();
      continue;
    }
    segments.add(s);
  }
  return segments;
}

void _requireNonEmpty(String p, String where) {
  if (p.trim().isEmpty) {
    throw ConfigException('$where: must be a non-empty path');
  }
}

/// The characters that may NEVER ride inside an SBPL quoted literal, in
/// ONE policy shared by [sanitizeManifestPath] (manifest/declarative paths)
/// and the emitter (filesystem-derived dot-dir realpaths):
/// - `"` closes the literal early (rule injection);
/// - `\` escapes the closing quote — SBPL string parsing BREAKS on it
///   (`(subpath "/a\")` => sandbox-exec "Error reading string", exit 65;
///   a crafted continuation yields "unbound variable"), so a backslash
///   emits an unparseable or mis-parsed profile (issue: N3 — the kernel
///   effect is a broken/mis-parsed profile, NOT a proven rule injection;
///   refused here so the launcher never emits it);
/// - every C0 control character and DEL (NUL, CR, LF, …) — NUL truncates
///   the C string the kernel reads, CR/LF split the literal.
/// Fail closed at BOTH seams (parse + emit) so a bad path never reaches the
/// profile text.
bool containsForbiddenPathChar(String p) {
  if (p.contains('"') || p.contains('\\')) return true;
  for (var i = 0; i < p.length; i++) {
    final c = p.codeUnitAt(i);
    if (c <= 0x1f || c == 0x7f) return true;
  }
  return false;
}

void _requireNoForbiddenChars(String p, String where) {
  if (containsForbiddenPathChar(p)) {
    throw ConfigException(
      '$where: forbidden character (quote/backslash/control) in '
      '${renderValue(p)}',
    );
  }
}

void _requireRooted(String p, String where) {
  final tildeOk = p == '~' || p.startsWith('~/');
  if (!p.startsWith('/') && !tildeOk) {
    throw ConfigException(
      '$where: must be absolute or ~/-prefixed, got ${renderValue(p)}',
    );
  }
}

void _requireNoDotDotSegments(String p, String where) {
  for (final segment in p.split('/')) {
    if (segment == '..') {
      throw ConfigException(
        '$where: ".." climbs are not allowed in ${renderValue(p)}',
      );
    }
  }
}

void _requireNoTrailingSlash(String p, String where) {
  if (p.length > 1 && p.endsWith('/')) {
    throw ConfigException(
      '$where: trailing "/" not allowed in ${renderValue(p)}',
    );
  }
}

/// Validates a declarative path (manifest `agentRoot`, `extraRead`,
/// `extraWrite`, service grants): non-empty, absolute or `~/`-prefixed,
/// no quote/backslash/control character ([containsForbiddenPathChar]), no
/// `.`/`..` segments, no trailing `/`.
///
/// Returns the path unchanged (lexical — expansion happens at runtime
/// resolve). Throws [ConfigException] naming [where] on any violation.
String sanitizeManifestPath(Object? value, String where) {
  if (value is! String) {
    throw ConfigException(
      '$where: must be a path string, got ${value.runtimeType}',
    );
  }
  final p = value;
  _requireNonEmpty(p, where);
  _requireNoForbiddenChars(p, where);
  _requireRooted(p, where);
  _requireNoDotDotSegments(p, where);
  _requireNoTrailingSlash(p, where);
  return p;
}

/// Splits a colon-separated env-knob value (`CUBE_SANDBOX_EXTRA_READ` /
/// `CUBE_SANDBOX_EXTRA_WRITE`): trims, drops empties, expands `~` against
/// [home], then lexically NORMALIZES each item (collapse `//`, `.`/`..`
/// climbs, trailing `/` — issue N4) so a grant typed `kw/`, `//kw` or
/// `x/../kw` still takes in `kw` at the trust compare. A RELATIVE item is
/// returned unchanged (it cannot match an absolute file path anyway).
/// Returns `[]` for null/empty.
List<String> parseEnvPathList(String? value, String home) {
  if (value == null || value.trim().isEmpty) return const [];
  return value
      .split(':')
      .map((s) => normalizeLexicalPath(expandTilde(s.trim(), home)))
      .where((s) => s.isNotEmpty)
      .toList();
}

/// Lexically normalizes an ABSOLUTE path for trust comparison: collapses
/// `//`, `.` and `..` segments and a trailing `/` — the SAME segment rules
/// as [lexicalAbsolutize], but WITHOUT joining onto a cwd (the grant/item
/// is already absolute). A relative path is returned unchanged. NO symlink
/// resolution — that is the open-once realpath's job; this only makes the
/// grant spelling canonical so the subpath/prefix compare sees `kw/`,
/// `//kw` and `x/../kw` as `kw` (issue N4).
String normalizeLexicalPath(String path) {
  if (!path.startsWith('/')) return path;
  return '/${_collapseSegments(path).join('/')}';
}
