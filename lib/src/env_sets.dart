/// `--use-env` env-set selection (issue #214): reusable env sets selected
/// in the style of `--folders` (repeatable, comma-separated lists). ONE file
/// = one set; the set name is the file stem. A bare set name reads ONLY
/// `~/.cube-sandbox/env/<name>.yaml` (the trusted user dot-dir); a path item
/// is grant-checked at resolve time (a `pass:` under a write grant is
/// refused). Token-shape errors (empty element, trailing comma, bad charset)
/// are [UsageException] (exit 64); unknown set / missing file / bad file name
/// are [ConfigException] (exit 2). Files are read open-once (AC16) and the
/// realpath rides along for the trust verdict.
///
/// PATH items resolve against the launcher cwd (E2E-14): the as-typed path
/// becomes ABSOLUTE (lexically normalized, no symlink resolution — that is
/// the open-once realpath's job) BEFORE the trust verdict, so a relative
/// spelling like `./env-symlink.yaml` is seen next to the ABSOLUTE write
/// grants: a symlink under the cwd grant pointing out of it is refused by
/// its as-typed spelling. Error messages still name the ORIGINAL item.
library;

import 'dart:io' as io;

import 'exceptions.dart';
import 'open_once.dart';
import 'paths.dart';
import 'runtime.dart' show EnvSetOrigin, EnvSetSelection;
import 'service_profiles.dart' show parseEnvFile;

/// The set-name charset (a bare name or a path stem): `[a-z0-9][a-z0-9-]*`.
final RegExp kSetNamePattern = RegExp(r'^[a-z0-9][a-z0-9-]*$');

/// The user env-set directory (lexical spelling).
const String kEnvSetsDir = '~/.cube-sandbox/env';

/// Loads the selected `--use-env` sets from the raw flag tokens (each a
/// comma-separated list of set names and/or paths; occurrences accumulate).
/// Returns the selected sets, deduped by resolved file (the same file selected
/// twice — name + path spellings — is ONE set). [cwd] anchors RELATIVE path
/// items (E2E-14). Throws [UsageException] on a token-shape error (exit 64)
/// and [ConfigException] on an unknown set, a missing file or a bad file
/// name (exit 2).
List<EnvSetSelection> loadEnvSets(
  List<String> tokens, {
  required String home,
  required String cwd,
}) {
  final items = <String>[];
  for (final token in tokens) {
    for (final part in token.split(',')) {
      items.add(part);
    }
  }

  final envDir = expandTilde(kEnvSetsDir, home);
  final byRealPath = <String, EnvSetSelection>{};
  final nameToPaths = <String, List<String>>{};

  for (final item in items) {
    final resolved = _resolveEnvItem(
      item,
      home: home,
      envDir: envDir,
      cwd: cwd,
    );
    final file = io.File(resolved.path);
    if (!file.existsSync()) {
      throw ConfigException(
        '--use-env $item: env file not found: ${resolved.path}',
      );
    }
    final opened = openOnceText(resolved.path);
    final doc = parseEnvFile(opened.text, path: resolved.path);
    final selection = EnvSetSelection(
      setName: resolved.setName,
      path: resolved.path,
      realPath: opened.realPath,
      origin: resolved.origin,
      pass: doc.pass,
      inject: doc.inject,
    );
    // Dedup by the OPENED realpath: the same resolved file selected twice
    // (two spellings) is one set.
    final existing = byRealPath[opened.realPath];
    if (existing != null) continue;
    byRealPath[opened.realPath] = selection;
    nameToPaths.putIfAbsent(resolved.setName, () => []).add(resolved.path);
  }

  // Two DIFFERENT selected files with the same set name → exit 2 naming both.
  for (final entry in nameToPaths.entries) {
    if (entry.value.length > 1) {
      throw ConfigException(
        '--use-env: set name "${entry.key}" comes from two files: '
        '${entry.value.join(' and ')}',
      );
    }
  }

  // Sorted set-name order (the resolve chain is deterministic regardless of
  // argument order — EC10).
  final out = byRealPath.values.toList()
    ..sort((a, b) => a.setName.compareTo(b.setName));
  return out;
}

/// Resolves one `--use-env` item to a file path + set name + origin. A path
/// item (contains `/` or ends in `.yaml`) keeps its stem as the set name and
/// resolves against [cwd] (E2E-14 — the as-typed path becomes absolute);
/// a bare name reads `~/.cube-sandbox/env/<name>.yaml`. Token-shape errors
/// are [UsageException] (exit 64).
({String path, String setName, EnvSetOrigin origin}) _resolveEnvItem(
  String item, {
  required String home,
  required String envDir,
  required String cwd,
}) {
  if (item.isEmpty) {
    throw const UsageException(
      '--use-env: malformed item "" (expected a set name '
      '[a-z0-9][a-z0-9-]* or a .yaml path, comma-separated)',
    );
  }
  final isPath = item.contains('/') || item.endsWith('.yaml');
  if (isPath) {
    final expanded = expandTilde(item, home);
    if (!expanded.endsWith('.yaml')) {
      throw UsageException(
        '--use-env: malformed item ${_q(item)} (expected a set name '
        '[a-z0-9][a-z0-9-]* or a .yaml path, comma-separated)',
      );
    }
    final stem = expanded.split('/').last.replaceAll(RegExp(r'\.yaml$'), '');
    if (!kSetNamePattern.hasMatch(stem)) {
      throw ConfigException(
        '--use-env $item: file name stem ${_q(stem)} must match '
        '[a-z0-9][a-z0-9-]*',
      );
    }
    return (
      path: _resolveAgainstCwd(expanded, cwd),
      setName: stem,
      origin: EnvSetOrigin.path,
    );
  }
  if (!kSetNamePattern.hasMatch(item)) {
    throw UsageException(
      '--use-env: malformed item ${_q(item)} (expected a set name '
      '[a-z0-9][a-z0-9-]* or a .yaml path, comma-separated)',
    );
  }
  return (
    path: '$envDir/$item.yaml',
    setName: item,
    origin: EnvSetOrigin.envDir,
  );
}

/// Lexically resolves [path] against [cwd] (E2E-14): a relative path joins
/// onto [cwd], an absolute path keeps its segments; `.`/`..` are collapsed.
/// NO symlink resolution — that is the open-once realpath's job; this only
/// makes the as-typed spelling ABSOLUTE so the write-grant check sees it
/// next to the absolute grants (a symlink under the cwd grant pointing out
/// of it is then refused by its as-typed spelling).
String _resolveAgainstCwd(String path, String cwd) {
  final joined = path.startsWith('/') ? path : '$cwd/$path';
  final segments = <String>[];
  for (final s in joined.split('/')) {
    if (s.isEmpty || s == '.') continue;
    if (s == '..') {
      if (segments.isNotEmpty) {
        segments.removeLast();
        continue;
      }
      segments.add(s); // a climb at the root stays the root
    }
    segments.add(s);
  }
  return '/${segments.join('/')}';
}

String _q(String s) => "'$s'";
