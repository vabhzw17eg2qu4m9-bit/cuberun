/// HarnessRuntime: the resolved machine facts a profile is built from —
/// cwd, agent root (env override + dot-dir widening), realpath($TMPDIR),
/// env-knob grants, service grants, and the runtime prefixes of the
/// launch command itself (PATH lookup happens INSIDE the sandbox — E5).
library;

import 'dart:io' as io;

import 'exceptions.dart';
import 'env_grammar.dart';
import 'harness_manifest.dart';
import 'paths.dart';
import 'service_grants.dart';
import 'service_profiles.dart';

/// Filesystem probes the runtime resolver needs (injectable for UT).
abstract class RuntimeIO {
  /// Whether [path] exists and is executable (PATH lookup candidate).
  bool isExecutable(String path);

  /// The interpreter of a `#!` shebang first line, or null.
  String? shebangInterpreter(String path);

  /// Real path (symlinks resolved) or null when resolution fails.
  String? realpath(String path);
}

/// dart:io-backed default probes.
final class FsRuntimeIO implements RuntimeIO {
  /// Stateless - usable as const FsRuntimeIO().
  const FsRuntimeIO();

  @override
  bool isExecutable(String path) {
    final f = io.File(path);
    if (!f.existsSync()) return false;
    return (f.statSync().mode & 0x49) != 0; // any x bit (0o111 = 0x49)
  }

  @override
  String? shebangInterpreter(String path) {
    final f = io.File(path);
    if (!f.existsSync()) return null;
    final bytes = f.readAsBytesSync();
    if (bytes.length < 3 || bytes[0] != 0x23 || bytes[1] != 0x21) return null;
    var nl = bytes.indexOf(0x0a, 2);
    if (nl < 0) nl = bytes.length;
    final line = String.fromCharCodes(bytes.sublist(2, nl)).trim();
    if (line.isEmpty) return null;
    return line.split(RegExp(r'\s+')).first;
  }

  @override
  String? realpath(String path) {
    try {
      final resolved = io.File(path).resolveSymbolicLinksSync();
      // For directories File works too, but keep Directory for accuracy.
      return resolved;
    } catch (_) {
      try {
        return io.Directory(path).resolveSymbolicLinksSync();
      } catch (_) {
        return null;
      }
    }
  }
}

/// The resolved child-environment policy (issue #214): the default-deny
/// grant the confined child receives. `base` holds every pinned base key
/// PRESENT in the launcher's environ (host-absent keys omitted, EC9); the
/// `agentRootEnv` variable rides as its own reserved name (invariant 8);
/// `pass` is the SANDBOX_NAME: HOST_NAME mapping; `inject` the literals.
/// Nothing else in the launcher's environ is forwarded.
final class EnvPolicy {
  /// Creates a policy; empty maps = base-only / no pass/inject.
  const EnvPolicy({
    this.base = const {},
    this.agentRootEnv,
    this.pass = const {},
    this.inject = const {},
  });

  /// The pinned base-set keys present on the host (values verbatim).
  final Map<String, String> base;

  /// The `agentRootEnv` variable name auto-passed for a TRUSTED profile
  /// (invariant 8); null when absent or the source is untrusted.
  final String? agentRootEnv;

  /// Forwarded host variables, SANDBOX_NAME: HOST_NAME (winners).
  final Map<String, String> pass;

  /// Injected literal values, NAME: value (winners).
  final Map<String, String> inject;
}

/// Where a `--use-env` set was selected from (issue #214): a bare set name
/// reads ONLY `~/.cube-sandbox/env/<name>.yaml` — the trusted user dot-dir,
/// honored for `pass:` via its OPENED realpath inside the dot-dir EVEN under
/// a broad write grant (issue #214 invariant 7 alignment: the AC14 SBPL
/// dot-dir write-denies make in-sandbox tampering denied); a path item
/// is grant-checked (a `pass:` under a write grant is refused).
enum EnvSetOrigin {
  /// Bare set name under `~/.cube-sandbox/env/` — trusted via its opened
  /// realpath inside the user dot-dir (issue #214 invariant 7).
  envDir,

  /// A path item — `pass:` honored only outside every write grant.
  path,
}

/// One selected `--use-env` set (issue #214): the parsed env-file document
/// plus its selection provenance. Folded into the EnvPolicy by
/// `resolveRuntime` (sorted set-name order, earliest wins) and recorded in
/// the env stamp (names/paths only).
final class EnvSetSelection {
  /// Creates a selection.
  const EnvSetSelection({
    required this.setName,
    required this.path,
    this.realPath = '',
    this.origin = EnvSetOrigin.path,
    this.pass = const {},
    this.inject = const {},
  });

  /// The set name (the file stem).
  final String setName;

  /// The resolved file path: a bare name under `~/.cube-sandbox/env/`, or a
  /// PATH item resolved against the launcher cwd (absolute as-typed spelling,
  /// `~` expanded — E2E-14).
  final String path;

  /// The realpath of the OPENED env file (trust verdict path, issue #214
  /// invariant 7). Empty when unknown.
  final String realPath;

  /// Whether it came from the user env/ dir (trusted) or a path item.
  final EnvSetOrigin origin;

  /// Forwarded host variables, SANDBOX_NAME: HOST_NAME.
  final Map<String, String> pass;

  /// Injected literal values, NAME: value.
  final Map<String, String> inject;
}

/// The manifest's source KIND + opened paths, carried to `resolveRuntime`
/// for the trust boundary (issue #214 invariant 7). The trust class is
/// decided from the realpath of the opened file, never the lookup label:
/// preset/inline/TTY-stdin are trusted; `user` is trusted when its realpath
/// lies inside the user dot-dir — EVEN under a broad write grant (the AC14
/// SBPL dot-dir write-denies make in-sandbox tampering denied) — and is
/// refused when the realpath escapes the dot-dir; with empty dot-dir facts
/// the verdict falls back to the grant check; project/piped-stdin are not;
/// a `--file` path is grant-dependent (a `pass:` under a write grant is
/// refused inside the resolve).
enum ManifestSourceKind {
  preset,
  user,
  project,
  inlineYaml,
  ttyStdin,
  pipedStdin,
  file,
}

/// Source kinds trusted BEFORE any grant check (issue #214 invariant 7):
/// operator-authored sources (preset/user/inline/TTY-stdin). `file` is
/// grant-dependent (see [_manifestTrusted]); project/piped-stdin never are.
const Set<ManifestSourceKind> _trustedManifestKinds = <ManifestSourceKind>{
  ManifestSourceKind.preset,
  ManifestSourceKind.user,
  ManifestSourceKind.inlineYaml,
  ManifestSourceKind.ttyStdin,
};

/// One opened manifest's source identity (kind + as-typed path + realpath),
/// the transport for the trust verdict `resolveRuntime` makes (issue #214
/// invariant 7): the verdict never trusts the lookup label, only the kind
/// and the realpath of the opened file.
final class ManifestSourceInfo {
  /// Creates the info; [kind] is the source kind, [path]/[realPath] the
  /// opened manifest's as-typed path and realpath (file sources).
  const ManifestSourceInfo({required this.kind, this.path, this.realPath = ''});

  /// The source kind (drives the trust verdict).
  final ManifestSourceKind kind;

  /// The as-typed manifest path (file/project/user sources); null inline.
  final String? path;

  /// The realpath of the opened manifest (trust verdict path).
  final String realPath;

  /// Whether `pass:`/`agentRootEnv` may be honored from this source kind
  /// BEFORE any grant check (preset/user/inline/tty-stdin yes; the rest no).
  /// The `user` kind is only the FIRST gate: the verdict inside the resolve
  /// still requires the opened realpath to lie inside the user dot-dir —
  /// trusted even under a broad write grant (AC14 SBPL dot-dir write-denies);
  /// with empty dot-dir facts it falls back to the grant check (issue #214
  /// P1).
  bool get trustedByKind => _trustedManifestKinds.contains(kind);
}

/// Per-name source attribution + requested-but-absent entries for the
/// part-2 env listing (AC7). Names only — never values.
final class EnvVisibility {
  /// Creates the visibility facts; empty maps = nothing to attribute.
  const EnvVisibility({
    this.passSources = const {},
    this.injectSources = const {},
    this.absent = const {},
    this.sets = const [],
  });

  /// pass sandbox name -> winning source label.
  final Map<String, String> passSources;

  /// inject key -> winning source label.
  final Map<String, String> injectSources;

  /// pass sandbox name -> HOST name that is requested but absent on the host.
  final Map<String, String> absent;

  /// The selected env sets (names/paths), in sorted set-name order.
  final List<EnvSetSelection> sets;
}

/// Fully-resolved facts the SBPL emitter consumes. Everything here is
/// absolute, expanded, and deterministic given (manifest, machine facts).
final class HarnessRuntime {
  /// Creates a resolved runtime.
  const HarnessRuntime({
    required this.projDir,
    required this.agentRoot,
    required this.tmp,
    this.extraRead = const [],
    this.extraWrite = const [],
    this.extraWritePrefix = const [],
    this.runtimeDirs = const [],
    this.services = const {},
    this.envPolicy = const EnvPolicy(),
    this.envVisibility = const EnvVisibility(),
    this.userDotDir = '',
    this.userDotDirReal = '',
    this.projDotDir = '',
    this.projDotDirReal = '',
    this.agentRootEnvIgnored,
    this.warnings = const [],
  });

  /// Project directory (cwd at launch) — read-write.
  final String projDir;

  /// Effective agent state root (env override + widening applied).
  final String agentRoot;

  /// realpath($TMPDIR) — the /private spelling the kernel sees (E2).
  final String tmp;

  /// Read-only grants: manifest extraRead + service read + env knob.
  final List<String> extraRead;

  /// Read-write grants: manifest extraWrite + service write + env knob.
  final List<String> extraWrite;

  /// Read-write PREFIX grants (issue #139): manifest extraWritePrefix,
  /// emitted as SBPL `(prefix ...)` — the path plus its string-prefix
  /// siblings. Manifest-only: services, folder groups and env knobs
  /// grant exact roots, never prefixes.
  final List<String> extraWritePrefix;

  /// Runtime prefixes of the launch command + its shebang interpreter
  /// (E5 — the dir holding the command must be readable or nothing
  /// starts; the parent covers `<prefix>/lib` module trees).
  final List<String> runtimeDirs;

  /// The `--use-*` flag set folded into this runtime (banners/keying).
  final Set<String> services;

  /// The resolved default-deny child-environment policy (issue #214).
  /// Carried on the runtime; `withGrants` copies it. Never an emit input
  /// (key10 never depends on env — invariant 4).
  final EnvPolicy envPolicy;

  /// Per-name source attribution + absent entries for the part-2 listing.
  final EnvVisibility envVisibility;

  /// As-typed `~/.cube-sandbox` (the trusted user dot-dir) — a dot-dir
  /// write-deny fact (AC14). Empty in bare test fixtures; resolve fills it.
  final String userDotDir;

  /// realpath of the user dot-dir (the trust/realpath deny spelling).
  final String userDotDirReal;

  /// As-typed `<proj>/.cube-sandbox` — a dot-dir write-deny fact (AC14).
  final String projDotDir;

  /// realpath of the project dot-dir.
  final String projDotDirReal;

  /// The `agentRootEnv` name IGNORED because the profile source is
  /// untrusted (project/piped-stdin/file-under-grant): the CLI prints a
  /// names-only stderr note when the variable is set on the host.
  final String? agentRootEnvIgnored;

  /// Non-fatal operator acknowledgements (e.g. blocklisted EXTRA_READ).
  final List<String> warnings;

  /// Returns a copy with [extraRead]/[extraWrite] extended (deduped) and
  /// [warnings] appended (deduped) — used by probe variants and to fold
  /// the folder-groups layer's loudness into the runtime (issue #101).
  HarnessRuntime withGrants({
    List<String>? read,
    List<String>? write,
    List<String> warnings = const [],
  }) {
    List<String> merge(List<String> base, List<String> add) {
      final merged = <String>[...base];
      for (final p in add) {
        if (!merged.contains(p)) merged.add(p);
      }
      return merged;
    }

    return HarnessRuntime(
      projDir: projDir,
      agentRoot: agentRoot,
      tmp: tmp,
      extraRead: read == null ? extraRead : merge(extraRead, read),
      extraWrite: write == null ? extraWrite : merge(extraWrite, write),
      extraWritePrefix: extraWritePrefix,
      runtimeDirs: runtimeDirs,
      services: services,
      envPolicy: envPolicy,
      envVisibility: envVisibility,
      userDotDir: userDotDir,
      userDotDirReal: userDotDirReal,
      projDotDir: projDotDir,
      projDotDirReal: projDotDirReal,
      agentRootEnvIgnored: agentRootEnvIgnored,
      warnings: merge(this.warnings, warnings),
    );
  }
}

/// Parent prefix of a bin dir: `<prefix>/bin` -> `<prefix>` (module trees
/// under `<prefix>/lib` stay readable); other dirs unchanged.
String runtimePrefix(String binDir) {
  final parts = binDir.split('/');
  if (parts.isNotEmpty && parts.last == 'bin') {
    return parts.length <= 2
        ? '/'
        : parts.sublist(0, parts.length - 1).join('/');
  }
  return binDir;
}

/// Resolves a [HarnessSpec] + `--use-*` services + machine facts into a
/// [HarnessRuntime].
///
/// [folderRead]/[folderWrite] are the selected folder groups' grants
/// (issue #101, pre-sanitized + blocklist-checked by folder_groups.dart);
/// they merge between the service grants and the env knobs.
/// [serviceProfiles] is the parsed `~/.cube-sandbox/services.yaml`
/// (issue #204) — loaded by the caller only when a non-built-in
/// `--use-*` id is named; the catalog wins on collision.
/// [envSets] are the selected `--use-env` sets (issue #214), folded into
/// the EnvPolicy in sorted set-name order (earliest wins). [manifestSource]
/// carries the manifest's source kind + opened paths for the trust
/// boundary (issue #214 invariant 7); null means a trusted default (UT).
///
/// Throws [ConfigException] when a DECLARATIVE source (manifest paths,
/// service catalog, services.yaml write, EXTRA_WRITE env knob,
/// folder-group write) touches an ungrantable root (E10), or when the
/// trust boundary refuses a `pass:` (project/piped-stdin/file-under-grant),
/// a `pass`⊗`inject` collision, or an `agentRootEnv`-reserved name.
/// The operator escape hatches are the human-typed `CUBE_SANDBOX_EXTRA_READ`
/// env knob and a blocklisted folder-group / services.yaml `read:` — both
/// honored, never silent (loud ⚠ banner via `warnings`).
HarnessRuntime resolveRuntime(
  HarnessSpec spec, {
  required Set<String> services,
  String? cwd,
  String? home,
  Map<String?, String?>? env,
  RuntimeIO fs = const FsRuntimeIO(),
  List<String> folderRead = const [],
  List<String> folderWrite = const [],
  ServiceProfilesDoc? serviceProfiles,
  List<EnvSetSelection> envSets = const [],
  ManifestSourceInfo? manifestSource,
}) {
  final cwdResolved = cwd ?? io.Directory.current.path;
  final homeResolved = home ?? io.Platform.environment['HOME'] ?? '/';
  final envResolved = env ?? io.Platform.environment;
  return _resolve(
    spec,
    services: services,
    cwd: cwdResolved,
    home: homeResolved,
    env: envResolved,
    io: fs,
    folderRead: folderRead,
    folderWrite: folderWrite,
    serviceProfiles: serviceProfiles,
    envSets: envSets,
    manifestSource: manifestSource,
  );
}

// ---------------------------------------------------------------------------
// internals (kept in one place, testable via the public signature)
// ---------------------------------------------------------------------------

HarnessRuntime _resolve(
  HarnessSpec spec, {
  required Set<String> services,
  required String cwd,
  required String home,
  required Map<String?, String?> env,
  required RuntimeIO io,
  List<String> folderRead = const [],
  List<String> folderWrite = const [],
  ServiceProfilesDoc? serviceProfiles,
  List<EnvSetSelection> envSets = const [],
  ManifestSourceInfo? manifestSource,
}) {
  final tmp = _resolveTmp(env, io);
  // Trust-independent base agent root (no env override) for the manifest
  // file-under-grant trust check — the override only applies to a TRUSTED
  // source, so it cannot decide trust.
  final baseAgentRoot = expandTilde(spec.agentRoot, home);
  // PR #229 defect 3: the trust check uses the FINAL agent folder —
  // dot-parent widening applied — because the widening is what the kernel
  // actually grants rw; a profile sitting inside its own widened grant
  // (~/.foo/m.yaml for agentRoot ~/.foo/agent + widenToDotParent) is
  // under a write grant of this run and may not carry `pass:`. The
  // agentRootEnv override NEVER decides trust: it only rides a trusted
  // source's root, and trust is decided here from the manifest alone.
  final trustAgentRoot = spec.widenToDotParent
      ? widenToDotParent(baseAgentRoot)
      : baseAgentRoot;

  // --- declarative grants (manifest) + ungrantable check (E10).
  final manifestRead = [for (final p in spec.extraRead) expandTilde(p, home)];
  final manifestWrite = [for (final p in spec.extraWrite) expandTilde(p, home)];
  final manifestWritePrefix = [
    for (final p in spec.extraWritePrefix) expandTilde(p, home),
  ];
  final violations = ungrantableViolations([
    baseAgentRoot,
    ...manifestRead,
    ...manifestWrite,
  ], home);
  // A prefix grant is ungrantable when it lands ON an E10 root or would
  // string-prefix-COVER one (~/.ss takes in ~/.ssh) — stricter check.
  final prefixViolations = ungrantablePrefixViolations(
    manifestWritePrefix,
    home,
  );
  if (violations.isNotEmpty || prefixViolations.isNotEmpty) {
    throw ConfigException(
      'ungrantable path(s) from manifest "${spec.name}": '
      '${[...violations, ...prefixViolations].join(', ')} — ~/.ssh, '
      '~/.gnupg and ~/Library/Keychains are never grantable (E10)',
    );
  }

  // --- service grants (fail-closed on unknown; catalog order for text
  //     determinism regardless of flag order — E9; config profiles ride
  //     the SAME stage so merge order stays manifest -> services ->
  //     folder groups -> env knobs, issue #204).
  final grants = resolveServiceGrants(
    services,
    home: home,
    profiles: serviceProfiles,
  );
  final grantViolations = ungrantableViolations(grants.write, home);
  if (grantViolations.isNotEmpty) {
    // Impossible for the shipped catalog; services.yaml writes already
    // threw in resolveServiceGrants — a bug, not a config issue.
    throw ConfigException(
      'service catalog regression: ungrantable path(s) '
      '${grantViolations.join(', ')} (E10)',
    );
  }

  // --- env knobs: CUBE_SANDBOX_EXTRA_WRITE never blocklisted; EXTRA_READ is
  //     the operator escape hatch — honored but never silent.
  final knobs = _resolveEnvKnobs(env, home: home);

  // --- trust boundary (issue #214 invariant 7). The write grants are known
  //     only here; the manifest's source kind + opened realpath decide
  //     whether `pass:`/`agentRootEnv` may be honored.
  // N1: the agentRootEnv override root IS a write grant of this run whenever
  //     the override would be honored (a trusted source). It rides the trust
  //     grant set so the override cannot place a `--file` manifest under the
  //     run's OWN rw grant while it still carries `pass:` — the override can
  //     only TIGHTEN trust (a file under it is untrusted), never rescue nor
  //     decide it (the verdict still comes from the manifest kind/realpath).
  final candidateOverrideRoot = _candidateAgentRootEnvOverride(spec, home, env);
  final trustWrite = _mergeDistinct([
    [cwd, trustAgentRoot, tmp],
    if (candidateOverrideRoot != null) [candidateOverrideRoot],
    manifestWrite,
    grants.write,
    folderWrite,
    knobs.write,
  ]);
  // The user dot-dir facts (both spellings) drive the realpath trust
  // verdicts for `user` manifests and `env/` env sets (issue #214 P1):
  // the lookup label earns no trust — the verdict is the OPENED realpath.
  final userDotDirPath = expandTilde('~/.cube-sandbox', home);
  final userDotDirRealPath = io.realpath(userDotDirPath) ?? '';
  final trusted = _manifestTrusted(
    manifestSource,
    trustWrite,
    manifestWritePrefix,
    userDotDirRealPath,
  );
  _refuseUntrustedManifestPass(spec, manifestSource, trusted);

  // --- agent root: the env override is honored ONLY for a trusted source.
  final agentRoot = _resolveAgentRootPath(
    spec,
    home: home,
    env: env,
    honored: trusted,
  );
  final agentRootEnvIgnored = !trusted && spec.agentRootEnv != null
      ? spec.agentRootEnv
      : null;

  // E10 covers the FINAL agent root too: an agentRootEnv override on a
  // TRUSTED source may not point INTO an ungrantable home root (~/.ssh) —
  // the manifest-stage check above only sees the manifest agentRoot.
  final agentRootViolations = ungrantableViolations([agentRoot], home);
  if (agentRootViolations.isNotEmpty) {
    throw ConfigException(
      'agentRoot resolves into ungrantable path(s): '
      '${agentRootViolations.join(', ')} — ~/.ssh, ~/.gnupg and '
      '~/Library/Keychains are never grantable (E10)',
    );
  }

  // --- fold the default-deny EnvPolicy (issue #214).
  final fold = _foldEnvPolicy(
    spec: spec,
    env: env,
    serviceProfiles: serviceProfiles,
    services: services,
    envSets: envSets,
    manifestSource: manifestSource,
    trusted: trusted,
    writeGrants: _mergeDistinct([
      [cwd, agentRoot, tmp],
      manifestWrite,
      grants.write,
      folderWrite,
      knobs.write,
    ]),
    writePrefixes: manifestWritePrefix,
    userDotDirReal: userDotDirRealPath,
  );

  return HarnessRuntime(
    projDir: cwd,
    agentRoot: agentRoot,
    tmp: tmp,
    // Merge order pinned (issue #101 AC5): manifest -> services ->
    // folder groups -> env knobs, first occurrence wins.
    extraRead: _mergeDistinct([
      manifestRead,
      grants.read,
      folderRead,
      knobs.read,
    ]),
    extraWrite: _mergeDistinct([
      manifestWrite,
      grants.write,
      folderWrite,
      knobs.write,
    ]),
    extraWritePrefix: manifestWritePrefix,
    runtimeDirs: _runtimeDirsFor(spec.command, cwd: cwd, env: env, io: io),
    services: Set.of(services),
    envPolicy: fold.policy,
    envVisibility: fold.visibility,
    userDotDir: userDotDirPath,
    userDotDirReal: userDotDirRealPath,
    projDotDir: '$cwd/.cube-sandbox',
    projDotDirReal: io.realpath('$cwd/.cube-sandbox') ?? '',
    agentRootEnvIgnored: agentRootEnvIgnored,
    warnings: List.unmodifiable([...grants.warnings, ...knobs.warnings]),
  );
}

/// Whether the manifest's `pass:`/`agentRootEnv` may be honored: a
/// preset/inline/TTY-stdin source always may; a `user` source may when its
/// OPENED realpath lies inside the user dot-dir — trusted EVEN under a
/// broad write grant, because the AC14 SBPL dot-dir write-denies make
/// in-sandbox tampering denied (issue #214 P1 alignment with
/// invariant 7); an escaped realpath is refused; with empty dot-dir facts
/// the verdict falls back to the grant check; a `--file` path may only when
/// its as-typed path AND realpath lie outside every write grant; a
/// project/piped-stdin source never may.
bool _manifestTrusted(
  ManifestSourceInfo? src,
  List<String> writeGrants,
  List<String> writePrefixes,
  String userDotDirReal,
) {
  if (src == null) return true; // default trusted (UT / bare fixtures)
  if (src.kind == ManifestSourceKind.file) {
    return !_fileUnderAnyWriteGrant(src, writeGrants, writePrefixes);
  }
  if (src.kind == ManifestSourceKind.user) {
    return _userManifestTrusted(
      src,
      writeGrants,
      writePrefixes,
      userDotDirReal,
    );
  }
  return src.trustedByKind; // preset/inline/tty yes; project/piped no
}

/// The `user` verdict (issue #214 P1 alignment with invariant 7): the
/// OPENED realpath decides — inside the trusted user dot-dir the source is
/// honored for `pass:` EVEN under a broad write grant, because the AC14
/// SBPL dot-dir write-denies make in-sandbox tampering denied; an
/// escaped realpath (a symlink out of the dot-dir) is refused. When the
/// dot-dir facts are empty (bare fixtures — the dot-dir realpath is
/// unknown) the verdict falls back to the grant check alone.
bool _userManifestTrusted(
  ManifestSourceInfo src,
  List<String> writeGrants,
  List<String> writePrefixes,
  String userDotDirReal,
) {
  if (userDotDirReal.isEmpty) {
    // Facts empty: the grant check alone decides (either spelling).
    return !_isUnderAnyWriteGrant(
      src.path ?? '',
      src.realPath,
      writeGrants,
      writePrefixes,
    );
  }
  return _isUnderPath(userDotDirReal, src.realPath);
}

/// Grant-dependent `--file` verdict: untrusted when the as-typed path OR
/// the realpath lies under a write grant (either spelling) — a symlink out
/// of the grant is refused.
bool _fileUnderAnyWriteGrant(
  ManifestSourceInfo src,
  List<String> writeGrants,
  List<String> writePrefixes,
) {
  return _isUnderAnyWriteGrant(
    src.path ?? '',
    src.realPath,
    writeGrants,
    writePrefixes,
  );
}

/// Whether either spelling of [path] or [realPath] lies under a write
/// grant (a symlink out of the grant is refused).
bool _isUnderAnyWriteGrant(
  String path,
  String realPath,
  List<String> writeGrants,
  List<String> writePrefixes,
) {
  return _isUnderWriteGrant(path, writeGrants, writePrefixes) ||
      _isUnderWriteGrant(realPath, writeGrants, writePrefixes);
}

/// Whether [path] lies at or under [root] — both macOS spellings of each
/// side are checked (a `/var` vs `/private/var` mismatch must not flip
/// the verdict).
bool _isUnderPath(String root, String path) {
  if (path.isEmpty) return false;
  return bothSpellingsOf(
    root,
  ).any((r) => bothSpellingsOf(path).any((p) => _isUnderSubpath(p, r)));
}

/// Refuses a `pass:` in an untrusted manifest source, naming the source:
/// a project profile (D5/B9), a piped-stdin manifest (D8/B11), a `user`
/// source whose realpath escapes the trusted dot-dir (or, with empty
/// dot-dir facts, sits under a write grant — issue #214 P1), or a `--file`
/// under a write grant.
void _refuseUntrustedManifestPass(
  HarnessSpec spec,
  ManifestSourceInfo? src,
  bool trusted,
) {
  if (trusted || !spec.env.hasPass || src == null) return;
  throw _untrustedPassException(src);
}

/// The refusal for an untrusted source, naming the file: a project profile
/// (D5/B9), a piped-stdin manifest (D8/B11), a `user` manifest whose
/// realpath escapes the trusted dot-dir (or, with empty dot-dir facts,
/// sits under a write grant — issue #214 P1), or a `--file` under a write
/// grant (invariant 7).
ConfigException _untrustedPassException(ManifestSourceInfo src) {
  if (src.kind == ManifestSourceKind.project) {
    return ConfigException(
      '${src.path}.spec.env.pass: not allowed in a project profile (the '
      'project directory is writable from the sandbox); pass the variables '
      'with --use-env <name>',
    );
  }
  if (src.kind == ManifestSourceKind.pipedStdin) {
    return ConfigException(
      '--yaml -: spec.env.pass refused — stdin is not a terminal (a piped '
      'manifest is an untrusted file)',
    );
  }
  if (src.kind == ManifestSourceKind.user) {
    final named = src.path ?? src.realPath;
    final resolved = src.realPath.isEmpty ? '(unresolved)' : src.realPath;
    return ConfigException(
      '$named: spec.env.pass refused — the opened manifest resolves to '
      '$resolved, outside the trusted ~/.cube-sandbox dot-dir or under a '
      'write grant of this run; keep user manifests in ~/.cube-sandbox/',
    );
  }
  // file under a write grant
  final grant = src.path ?? src.realPath;
  return ConfigException(
    '--file $grant: spec.env.pass refused — $grant is under a write grant of '
    'this run; keep the manifest outside every write grant, e.g. '
    '~/.cube-sandbox/',
  );
}

/// The basename of [path] (the last `/`-segment), or null when empty — the
/// concise source label for env attribution (errors name the file, the
/// listing names the set).
String? _baseName(String? path) {
  if (path == null || path.isEmpty) return null;
  return _lastSlashSegment(path);
}

/// The last `/`-segment of a non-empty [path] (the whole path when it
/// contains no `/`).
String _lastSlashSegment(String path) {
  final i = path.lastIndexOf('/');
  return i >= 0 ? path.substring(i + 1) : path;
}

/// Whether [path] (as typed, both macOS spellings) lies under a write
/// grant: equal to or under a subpath grant, or string-prefix-matching a
/// prefix grant. Both spellings of the grant are checked too (conservative).
bool _isUnderWriteGrant(
  String path,
  List<String> writeGrants,
  List<String> writePrefixes,
) {
  if (path.isEmpty) return false;
  return bothSpellingsOf(path).any(
    (spelling) => _matchesAnyWriteGrant(spelling, writeGrants, writePrefixes),
  );
}

/// One spelling of [path] against both grant lists: equal to or under a
/// subpath grant, or string-prefix-matching a prefix grant. N4: each grant
/// root is lexically NORMALIZED first ([normalizeLexicalPath] — a grant typed
/// `kw/`, `//kw` or `x/../kw` must still take in `kw`), and the compare is
/// CASE-INSENSITIVE (APFS is case-insensitive — a grant typed `KW` must still
/// take in a file under `kw`). Normalization/case-folding only ever WIDENS
/// what a grant covers, so the verdict stays fail-closed (more `pass:`
/// refusals, never fewer); the dot-dir trust check keeps its case-sensitive
/// compare (both sides are canonical realpaths there).
bool _matchesAnyWriteGrant(
  String spelling,
  List<String> writeGrants,
  List<String> writePrefixes,
) {
  final s = _stripDataVolume(spelling).toLowerCase();
  return writeGrants.any(
        (g) => bothSpellingsOf(
          _stripDataVolume(normalizeLexicalPath(g)),
        ).any((gs) => _ciIsUnderSubpath(s, gs)),
      ) ||
      writePrefixes.any(
        (g) => bothSpellingsOf(
          _stripDataVolume(normalizeLexicalPath(g)),
        ).any((gs) => s.startsWith(_stripDataVolume(gs).toLowerCase())),
      );
}

/// macOS firmlink alias: `/System/Volumes/Data/X` IS `/X`. Stripping the
/// alias from BOTH sides of the trust compare only WIDENS what a grant
/// covers (fail-closed: more `pass:` refusals, never fewer). The match is
/// CASE-INSENSITIVE (APFS is case-insensitive): a grant typed in lowercase
/// must not slip the alias past the strip (PR #229 review blocker).
String _stripDataVolume(String p) {
  const alias = '/system/volumes/data';
  final lower = p.toLowerCase();
  if (lower == alias) return '/';
  if (lower.startsWith('$alias/')) return p.substring(alias.length);
  return p;
}

/// Equal to the grant or under it as a subpath (`$grant/...`). A grant on
/// `/` covers EVERY path (the root grant is real, not a spelling quirk).
bool _isUnderSubpath(String spelling, String grant) {
  if (grant == '/') return true;
  return spelling == grant || spelling.startsWith('$grant/');
}

/// Case-insensitive subpath match (APFS-consistent): the lowercased
/// [lowerSpelling] is at or under the lowercased [grant]. A grant on `/`
/// covers every path.
bool _ciIsUnderSubpath(String lowerSpelling, String grant) {
  final g = grant.toLowerCase();
  if (g == '/') return true;
  return lowerSpelling == g || lowerSpelling.startsWith('$g/');
}

/// The folded EnvPolicy + visibility for the part-2 listing. Source chain
/// (issue #214 invariant 5): `--use-env` (sorted set name, earliest wins) >
/// services.yaml (sorted profile order) > manifest. The winner is FINAL —
/// an absent host variable means the name does not exist, no fall-back.
({EnvPolicy policy, EnvVisibility visibility}) _foldEnvPolicy({
  required HarnessSpec spec,
  required Map<String?, String?> env,
  required ServiceProfilesDoc? serviceProfiles,
  required Set<String> services,
  required List<EnvSetSelection> envSets,
  required ManifestSourceInfo? manifestSource,
  required bool trusted,
  required List<String> writeGrants,
  required List<String> writePrefixes,
  required String userDotDirReal,
}) {
  final manifestLabel = _baseName(manifestSource?.path) ?? spec.name;

  // Dedup the selected sets by resolved path, sorted by set name (earliest
  // wins). The loader already dedups; this is the resolve-time safety net.
  final sets = _dedupeEnvSets(envSets);

  // Env-set PATH items under a write grant may not declare `pass:` (B10);
  // `inject:` stays allowed. The user env/ dir (envDir origin) is trusted
  // via its opened realpath inside the dot-dir, EVEN under a broad write
  // grant (issue #214 P1 alignment — AC14 SBPL dot-dir write-denies).
  _refuseSetPassUnderWriteGrant(
    sets,
    writeGrants,
    writePrefixes,
    userDotDirReal,
  );

  // pass fold (highest priority first): env sets, then manifest.
  final pass = _foldNames([
    for (final s in sets) (map: s.pass, label: _baseName(s.path) ?? s.setName),
    (map: spec.env.pass, label: manifestLabel),
  ]);

  // inject fold: env sets, then services.yaml (sorted profile order), then
  // manifest.
  final inject = _foldNames([
    for (final s in sets)
      (map: s.inject, label: _baseName(s.path) ?? s.setName),
    ..._serviceInjectInputs(serviceProfiles, services),
    (map: spec.env.inject, label: manifestLabel),
  ]);

  // pass target ⊗ inject key on one sandbox name, any sources (EC3): the
  // single-file pair already failed at parse time; this catches cross-source.
  _refusePassInjectClash(pass, inject);

  // The agentRootEnv name is RESERVED: no pass/inject entry from any source
  // may target it (invariant 8 derived rule).
  _refuseAgentRootEnvTarget(spec.agentRootEnv, pass, inject);

  // The base set is host-relative (EC9): present base keys only.
  final base = _baseSetFromHostEnv(env);

  // requested-but-absent: a pass winner whose host variable is absent.
  final absent = _absentHostNames(pass.map, env);

  return (
    policy: EnvPolicy(
      base: base,
      agentRootEnv: trusted ? spec.agentRootEnv : null,
      pass: pass.map,
      inject: inject.map,
    ),
    visibility: EnvVisibility(
      passSources: pass.sources,
      injectSources: inject.sources,
      absent: absent,
      sets: sets,
    ),
  );
}

/// One (map, source label) fold input, earliest source first.
typedef _FoldInput = ({Map<String, String> map, String label});

/// One folded name map + its per-name source labels (env attribution).
final class _FoldedNames {
  const _FoldedNames(this.map, this.sources);

  /// The folded NAME -> value entries (earliest source wins).
  final Map<String, String> map;

  /// NAME -> winning source label.
  final Map<String, String> sources;
}

/// Selected sets deduped by resolved path, sorted by set name (earliest
/// wins). The loader already dedups; this is the resolve-time safety net.
List<EnvSetSelection> _dedupeEnvSets(List<EnvSetSelection> envSets) {
  final sorted = [...envSets]..sort((a, b) => a.setName.compareTo(b.setName));
  final seenPath = <String>{};
  return [
    for (final s in sorted)
      if (seenPath.add(s.path)) s,
  ];
}

/// B10: an env-set PATH item under a write grant may not declare `pass:`
/// (`inject:` stays allowed). The user env/ dir (envDir origin) is trusted
/// via its OPENED realpath (issue #214 P1 alignment with invariant 7):
/// inside the user dot-dir the set is honored EVEN under a broad write
/// grant — the AC14 SBPL dot-dir write-denies make in-sandbox tampering
/// denied; an escaped realpath is refused.
void _refuseSetPassUnderWriteGrant(
  List<EnvSetSelection> sets,
  List<String> writeGrants,
  List<String> writePrefixes,
  String userDotDirReal,
) {
  for (final s in sets) {
    final refusal = _setPassRefusal(
      s,
      writeGrants,
      writePrefixes,
      userDotDirReal,
    );
    if (refusal != null) {
      throw ConfigException('--use-env ${s.path}: pass: refused — $refusal');
    }
  }
}

/// The B10/P1 refusal reason for a set declaring `pass:`, or null when
/// the pass may be honored. The verdict depends on the ORIGIN:
/// - envDir origin with dot-dir facts present: the OPENED realpath decides
///   alone — inside the trusted user dot-dir the pass is honored EVEN under
///   a broad write grant (issue #214 invariant 7 alignment: the AC14 SBPL
///   dot-dir write-denies make in-sandbox tampering denied); an escaped
///   realpath (a symlink out of the dot-dir) is refused.
/// - PATH origin (and envDir with empty dot-dir facts — bare fixtures): the
///   grant check decides — either spelling under a write grant is refused;
///   `inject:` stays allowed.
String? _setPassRefusal(
  EnvSetSelection s,
  List<String> writeGrants,
  List<String> writePrefixes,
  String userDotDirReal,
) {
  if (s.pass.isEmpty) return null;
  if (s.origin == EnvSetOrigin.envDir && userDotDirReal.isNotEmpty) {
    return _isUnderPath(userDotDirReal, s.realPath)
        ? null
        : '${s.path} opens to ${s.realPath}, outside the trusted '
              '~/.cube-sandbox/env dot-dir; keep env sets in '
              '~/.cube-sandbox/env/';
  }
  if (_isUnderAnyWriteGrant(s.path, s.realPath, writeGrants, writePrefixes)) {
    return '${s.path} is under a write grant of this run; keep the file '
        'outside every write grant, e.g. ~/.cube-sandbox/env/';
  }
  return null;
}

/// First-wins fold of (map, label) inputs: each entry keeps its FIRST
/// source's value and label.
_FoldedNames _foldNames(List<_FoldInput> inputs) {
  final map = <String, String>{};
  final sources = <String, String>{};
  for (final input in inputs) {
    for (final e in input.map.entries) {
      if (!map.containsKey(e.key)) {
        map[e.key] = e.value;
        sources[e.key] = input.label;
      }
    }
  }
  return _FoldedNames(map, sources);
}

/// services.yaml `env:` overlays as fold inputs (sorted profile order).
/// Issue #214 P2: iterate the SELECTED profiles — the same selection the
/// `.src` stamp folds ([selectServiceProfiles], catalog-shadowed ids
/// skipped) — so a services.yaml entry shadowed by the built-in catalog
/// cannot inject into the child env.
List<_FoldInput> _serviceInjectInputs(
  ServiceProfilesDoc? serviceProfiles,
  Set<String> services,
) {
  if (serviceProfiles == null) return const [];
  return [
    for (final p in selectServiceProfiles(serviceProfiles, services))
      if (p.env.isNotEmpty) (map: p.env, label: 'services:${p.name}'),
  ];
}

/// EC3: a pass target and an inject key on one sandbox name, from ANY
/// sources — the single-file pair already failed at parse time; this
/// catches the cross-source collision.
void _refusePassInjectClash(_FoldedNames pass, _FoldedNames inject) {
  for (final name in pass.map.keys) {
    if (inject.map.containsKey(name)) {
      throw ConfigException(
        'env name $name: pass (${pass.sources[name]}) and inject '
        '(${inject.sources[name]}) target one sandbox name',
      );
    }
  }
}

/// Invariant 8 derived rule: the agentRootEnv name is RESERVED — no
/// pass/inject entry from any source may target it.
void _refuseAgentRootEnvTarget(
  String? agentRootEnv,
  _FoldedNames pass,
  _FoldedNames inject,
) {
  if (agentRootEnv == null) return;
  if (pass.map.containsKey(agentRootEnv) ||
      inject.map.containsKey(agentRootEnv)) {
    throw ConfigException(
      'env name $agentRootEnv: agentRootEnv is reserved — no pass:/inject: '
      'entry may target it',
    );
  }
}

/// The base set is host-relative (EC9): present base keys only, plus the
/// `LC_*` prefix rule.
Map<String, String> _baseSetFromHostEnv(Map<String?, String?> env) {
  final base = <String, String>{};
  for (final k in kBaseEnvNames) {
    final v = env[k];
    if (v != null) base[k] = v;
  }
  for (final e in env.entries) {
    final k = e.key;
    if (k != null && k.startsWith('LC_') && e.value != null) base[k] = e.value!;
  }
  return base;
}

/// requested-but-absent: a pass winner whose host variable is absent.
Map<String, String> _absentHostNames(
  Map<String, String> pass,
  Map<String?, String?> env,
) {
  final absent = <String, String>{};
  for (final e in pass.entries) {
    if (env[e.value] == null) absent[e.key] = e.value;
  }
  return absent;
}

/// The secret-shaped NAME heuristic (AC15, case-insensitive): contains
/// KEY/TOKEN/SECRET/PASSWORD/CREDENTIAL, or ends in `_PAT`, or is
/// `SSH_AUTH_SOCK`. Names only, sorted — never values.
bool _isSecretShaped(String name) {
  final upper = name.toUpperCase();
  if (upper.contains('KEY') ||
      upper.contains('TOKEN') ||
      upper.contains('SECRET') ||
      upper.contains('PASSWORD') ||
      upper.contains('CREDENTIAL')) {
    return true;
  }
  if (upper.endsWith('_PAT')) return true;
  return name == 'SSH_AUTH_SOCK';
}

/// Secret-shaped variable NAMES in [env], sorted (AC15). Best-effort: the
/// documented false positives (KEYCHAIN_*, MONKEY_*) and misses (*_AUTH,
/// DATABASE_URL) are pinned behavior; the ABSENCE of a name guarantees
/// nothing.
List<String> secretShapedEnvNames(Map<String?, String?> env) {
  final names = <String>[];
  for (final e in env.entries) {
    final k = e.key;
    if (k != null && _isSecretShaped(k)) names.add(k);
  }
  names.sort();
  return names;
}

/// The migration-warning names (AC15/D9): the secret-shaped names the
/// filter DROPPED — printed ONLY when the launch has no `pass:` entry from
/// any source ([anyPassEntry]) and at least one secret-shaped name is
/// dropped. [forwardedNames] are the child-env key names (a forwarded
/// secret-shaped name is not "dropped"). Names only, sorted.
List<String> migrationWarningNames({
  required Map<String?, String?> hostEnv,
  required bool anyPassEntry,
  required Set<String> forwardedNames,
}) {
  if (anyPassEntry) return const [];
  return [
    for (final n in secretShapedEnvNames(hostEnv))
      if (!forwardedNames.contains(n)) n,
  ];
}

/// Env-knob grants (`CUBE_SANDBOX_EXTRA_WRITE` / `CUBE_SANDBOX_EXTRA_READ`) plus the
/// resulting operator warnings.
({List<String> read, List<String> write, List<String> warnings})
_resolveEnvKnobs(Map<String?, String?> env, {required String home}) {
  final warnings = <String>[];
  final envWrite = parseEnvPathList(env['CUBE_SANDBOX_EXTRA_WRITE'], home);
  final writeViolations = ungrantableViolations(envWrite, home);
  if (writeViolations.isNotEmpty) {
    throw ConfigException(
      'CUBE_SANDBOX_EXTRA_WRITE carries ungrantable path(s) '
      '${writeViolations.join(', ')} — writes to ~/.ssh, ~/.gnupg or '
      '~/Library/Keychains are never grantable (E10)',
    );
  }
  final envRead = parseEnvPathList(env['CUBE_SANDBOX_EXTRA_READ'], home);
  for (final v in ungrantableViolations(envRead, home)) {
    warnings.add(
      'CUBE_SANDBOX_EXTRA_READ carries blocklisted path $v — operator override '
      'honored, NEVER silent (E10)',
    );
  }
  return (read: envRead, write: envWrite, warnings: warnings);
}

/// The agentRootEnv override root as this run WOULD grant it when the
/// override is honored — computed exactly like [_resolveAgentRootPath]'s
/// honored branch (expand + sanitize + widen), INDEPENDENT of the trust
/// verdict. N1: riding it in the trust grant set means the override cannot
/// move a `--file` manifest under the run's rw grant while it keeps `pass:`;
/// it can only tighten trust, never rescue. An invalid override value yields
/// null here (the honored path still throws a loud exit 2 at resolve), so a
/// trusted source's malformed override is never silently skipped.
String? _candidateAgentRootEnvOverride(
  HarnessSpec spec,
  String home,
  Map<String?, String?> env,
) {
  final envName = spec.agentRootEnv;
  if (envName == null) return null;
  final v = env[envName];
  if (v == null || v.trim().isEmpty) return null;
  try {
    final expanded = sanitizeManifestPath(
      expandTilde(v.trim(), home),
      'env($envName)',
    );
    return spec.widenToDotParent ? widenToDotParent(expanded) : expanded;
  } on ConfigException {
    return null;
  }
}

/// Agent root: manifest value (or `agentRootEnv` override when honored —
/// issue #214 invariant 8: an UNTRUSTED source ignores the override, the
/// root stays the manifest `agentRoot`), then one dot-dir widening when
/// `widenToDotParent` is set.
String _resolveAgentRootPath(
  HarnessSpec spec, {
  required String home,
  required Map<String?, String?> env,
  required bool honored,
}) {
  var agentRoot = expandTilde(spec.agentRoot, home);
  final envName = spec.agentRootEnv;
  if (honored && envName != null) {
    final v = env[envName];
    if (v != null && v.trim().isNotEmpty) {
      agentRoot = sanitizeManifestPath(
        expandTilde(v.trim(), home),
        'env($envName)',
      );
    }
  }
  if (spec.widenToDotParent) agentRoot = widenToDotParent(agentRoot);
  return agentRoot;
}

/// `$TMPDIR`: realpath to the /private spelling the kernel sees (E2);
/// unset/empty falls back to `/tmp`.
String _resolveTmp(Map<String?, String?> env, RuntimeIO io) {
  final tmpRaw = env['TMPDIR'] != null && env['TMPDIR']!.trim().isNotEmpty
      ? env['TMPDIR']!
      : '/tmp';
  return io.realpath(tmpRaw) ?? tmpRaw;
}

/// Ordered dedup across grant lists — first occurrence wins (manifest,
/// then service grants, then env knobs).
List<String> _mergeDistinct(List<List<String>> lists) {
  final out = <String>[];
  for (final l in lists) {
    for (final p in l) {
      if (!out.contains(p)) out.add(p);
    }
  }
  return out;
}

/// `~/.pi/agent` -> `~/.pi`: widen when the PARENT is a dot-dir
/// (skills/themes/keybindings live next to agent state). Applied once.
String widenToDotParent(String path) {
  final parts = path.split('/');
  if (parts.length < 2) return path;
  final parent = parts.sublist(0, parts.length - 1).join('/');
  final parentName = parts[parts.length - 2];
  if (parentName.startsWith('.') && parentName.length > 1) return parent;
  return path;
}

List<String> _runtimeDirsFor(
  List<String> command, {
  required String cwd,
  required Map<String?, String?> env,
  required RuntimeIO io,
}) {
  final dirs = <String>[];
  void addPrefix(String dir) {
    final prefix = runtimePrefix(dir);
    if (!dirs.contains(prefix)) dirs.add(prefix);
  }

  String? findCommandDir(String argv0) {
    if (argv0.contains('/')) {
      final abs = argv0.startsWith('/') ? argv0 : '$cwd/$argv0';
      return io.isExecutable(abs) ? _dirname(abs) : null;
    }
    final path = env['PATH'] ?? '';
    for (final dir in path.split(':')) {
      if (dir.trim().isEmpty) continue;
      final candidate = dir.startsWith('/')
          ? '$dir/$argv0'
          : '$cwd/$dir/$argv0';
      if (io.isExecutable(candidate)) return _dirname(candidate);
    }
    return null;
  }

  final argv0 = command.first;
  final dir = findCommandDir(argv0);
  if (dir != null) {
    addPrefix(dir);
    final exe = argv0.contains('/')
        ? (argv0.startsWith('/') ? argv0 : '$cwd/$argv0')
        : '$dir/$argv0';
    // shebang interpreter (e.g. node for pi) + one more level (rare).
    var interp = io.shebangInterpreter(exe);
    var level = 0;
    while (interp != null && level < 2) {
      final interpDir = findCommandDir(interp);
      if (interpDir == null) break;
      addPrefix(interpDir);
      interp = io.shebangInterpreter(
        interp.contains('/') ? interp : '$interpDir/$interp',
      );
      level++;
    }
  }
  return dirs;
}

String _dirname(String p) {
  final i = p.lastIndexOf('/');
  if (i <= 0) return '/';
  return p.substring(0, i);
}
