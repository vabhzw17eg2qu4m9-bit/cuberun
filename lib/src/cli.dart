/// cube-sandbox CLI: `launch` · `list` · `show` · `sbpl` · `new` · `probe`.
///
/// Exit codes: 0 ok — for launch: headless spawn success (the confined
/// harness is running and outlives cube-sandbox, #53); from a tty the
/// launcher execs into the harness (#113), so the harness's own code
/// surfaces natively · 1 probe failure · 2 config error · 64 usage ·
/// 126 fail-closed backend/spawn/exec ·
/// `launch --wait`: the harness's own code (signal n => 128+n).
library;

import 'dart:io' as io;

import 'exceptions.dart';
import 'agents_md.dart';
import 'banner.dart';
import 'cache_policy.dart';
import 'env_sets.dart';
import 'folder_groups.dart';
import 'launch_argv.dart';
import 'launcher.dart';
import 'paths.dart';
import 'preflight.dart';
import 'probe.dart';
import 'resolver.dart';
import 'runtime.dart';
import 'scaffold.dart';
import 'sbpl.dart';
import 'service_grants.dart';
import 'service_profiles.dart';
import 'stage.dart';

/// cube-sandbox version (kept in one place for `--version` and CI smoke).
const String kCubeSandboxVersion = '0.9.0';

const String _usage =
    '''
cube-sandbox $kCubeSandboxVersion — kernel-confined launcher for AI harnesses

Usage:
  cube-sandbox launch [options] <profile> [args…] [-- <command…>]
      Launch a command (default: the profile's own) inside the Layer-0
      kernel profile. Terminal control (issue #113): with a tty on
      stdin the launcher REPLACES ITSELF with the confined harness —
      zero resident launcher; the harness IS the shell's foreground
      job; its exit code and signal deaths surface natively
      (signal n => 128+n via the shell). Headless callers keep
      spawn-and-exit (issue #53): once the confined harness is running,
      cube-sandbox exits 0 (the exit code is the spawn status, not the
      harness's). --wait keeps the blocking parent shape everywhere:
      the launcher holds the foreground for the harness's lifetime and
      forwards its exit code (signal n => 128+n). --spawn-exit is exec
      from a terminal / spawn-and-exit when headless — kept for CLI
      compatibility; it can no longer leave a resident launcher. The
      two are mutually exclusive. The harness always gets the caller's
      stdio, the foreground pgrp and no detach — identical spawn flags
      on every launch path (fresh build, cache hit, rebuild). Options
      (--file/--yaml/--use-*/--folders/--use-env) precede the profile;
      everything AFTER it is the harness's argv, forwarded verbatim
      (order preserved) and never affects the staged profile key.
      Service grants: --use-github, --use-gitlab, --use-nvm, --use-uv
      (built-in; custom ids load from ~/.cube-sandbox/services.yaml).
      Folder groups: --folders <group[,group...]> widens this run with
      named groups from ~/.cube-sandbox/folders.yaml (repeatable,
      accumulates; unknown group or missing file is a config error).
      Env (default-deny): --use-env <name|path[,…]> forwards host
      variables into the confined child — the child receives ONLY the
      pinned base set, the explicitly passed variables and the config
      injects; every other launcher variable is not forwarded (see Env
      below).
      --yaml passes the manifest inline ('-' reads stdin); --yaml +
      --file together is an error. `-- <command…>` overrides the
      harness command.
  cube-sandbox list
      Enumerate profiles: presets + project .cube-sandbox/ + user ~/.cube-sandbox/.
  cube-sandbox init [--force]
      Ensure ~/.cube-sandbox/AGENTS.md — the agent manual for this
      dot-dir (write-if-missing; a differing existing file is never
      overwritten, only reported). --force replaces it explicitly.
  cube-sandbox show <profile> [--file <f> | --yaml <text|->] [--use-<service>]...
      [--folders <group,...>]
      Show resolved grants (rw / ro / denied banner).
  cube-sandbox sbpl <profile> [--file <f> | --yaml <text|->] [--use-<service>]...
      [--folders <group,...>]
      Print the exact deterministic kernel profile text.
  cube-sandbox new <name> --command <cmd> --agent-root <path>
      Scaffold .cube-sandbox/<name>.yaml (strict round-trip verified).
  cube-sandbox clean
      Delete <cwd>/.cube-sandbox/cache/ — every staged
      harness-<key10>.sb (+ its .src provenance stamp). Run BETWEEN
      sessions: different --use-* sets legitimately keep several keys
      live at once; the next launch re-stages whatever it needs.
  cube-sandbox probe <profile> [--file <f> | --yaml <text|->] [--use-<service>]...
      [--folders <group,...>]
      Self-check confinement FROM INSIDE the profile; exit 0/1.

Folder groups:
  --folders <group[,group...]>   layer named read/write folder-grant
                       groups from ~/.cube-sandbox/folders.yaml over
                       this run's profile (launch/show/sbpl/probe;
                       repeatable, accumulates; the file is never read
                       without the flag)

Env (default-deny forwarding):
  The confined child's environment is DEFAULT-DENY: it receives ONLY the
  pinned base set (PATH/HOME/TMPDIR/PWD/USER/LOGNAME/SHELL/LANG/LC_*/TZ/
  TERM/COLORTERM/TERMINFO/TERMINFO_DIRS, present-on-host only), the
  explicitly passed variables, and the config injects — every other
  launcher variable is not forwarded. Nothing is inherited; no flag re-enables
  full inheritance.
  --use-env <name|path[,name|path…]>  forward host variables via a reusable
                       env set. Repeatable; each occurrence takes ONE
                       comma-separated token of set names and/or .yaml paths.
                       A bare name reads ONLY ~/.cube-sandbox/env/<name>.yaml;
                       a path item is honored only OUTSIDE every write grant
                       (a pass: under a write grant is refused). One file =
                       one set; the set name is the file stem. `pass:` maps
                       SANDBOX_NAME: HOST_NAME; `inject:` sets NAME: literal.
                       Source chain (earliest wins): --use-env (sorted set
                       name) > services.yaml > manifest. The winner is FINAL —
                       an absent host variable means the name does not exist.
                       A project profile may NOT carry pass: (secrets arrive
                       only via --use-env). launch/show/sbpl/probe parse and
                       resolve it identically; show/sbpl/probe list the
                       resolved key names with sources (names only, never
                       values). init rejects it.

Env knobs:
  CUBE_SANDBOX_EXTRA_READ   colon-separated read-only grants (~ ok)
  CUBE_SANDBOX_EXTRA_WRITE  colon-separated read-write grants (~ ok;
                       ~/.ssh / ~/.gnupg / ~/Library/Keychains NEVER)
  CUBE_SANDBOX_SPAWN_LOG    path: launch appends one JSON line per
                       spawn (backend/argv/mode/wait) — diagnostics for
                       terminal-control issues; a bad path never fails
                       a launch

Exit codes: 0 ok (headless launch: spawn success — the harness
outlives us) · 1 probe failed · 2 config error · 64 usage ·
126 fail-closed (backend missing/rejecting/exec) ·
tty launch: the harness's own code, surfaced natively
(signal n => 128+n via the shell) ·
--wait: the harness's own code (signal n => 128+n).''';

/// Parses [args], runs the verb, returns the process exit code.
Future<int> runCli(
  List<String> args, {
  void Function(String)? stdoutSink,
}) async {
  void out(String s) => (stdoutSink ?? io.stdout.writeln)(s);
  void err(String s) => io.stderr.writeln(s);

  if (args.isEmpty || args.contains('-h') || args.contains('--help')) {
    err(_usage);
    return args.isEmpty ? 64 : 0;
  }
  if (args.contains('--version')) {
    out('cube-sandbox $kCubeSandboxVersion');
    return 0;
  }

  final verb = args.first;
  final rest = args.sublist(1);
  try {
    switch (verb) {
      case 'launch':
        return await _cmdLaunch(rest, err);
      case 'list':
        return _cmdList(out);
      case 'init':
        return _cmdInit(rest, out, err);
      case 'show':
        return await _cmdShow(rest, out, err);
      case 'sbpl':
        return await _cmdSbpl(rest, out, err);
      case 'new':
        return _cmdNew(rest, out, err);
      case 'clean':
        return _cmdClean(out);
      case 'probe':
        return await _cmdProbe(rest, out, err);
      default:
        err('cube-sandbox: unknown verb "$verb" (see --help)');
        return 64;
    }
  } on ConfigException catch (e) {
    err('cube-sandbox: $e');
    return 2;
  } on UsageException catch (e) {
    err('cube-sandbox: $e');
    return 64;
  } on io.FileSystemException catch (e) {
    err('cube-sandbox: filesystem error: ${e.message} (${e.path ?? ''})');
    return 2;
  }
}

// ---------------------------------------------------------------------------
// shared option scanning: --file <f> | --use-<x> | -- (command passthrough)
// ---------------------------------------------------------------------------

final class _Opts {
  _Opts(
    this.positional,
    this.file,
    this.yaml,
    this.services,
    this.folders,
    this.command,
    this.flags,
    this.useEnv,
  );

  final List<String> positional;
  String? file;

  /// `--yaml` value: manifest TEXT, or `-` (read stdin to EOF).
  String? yaml;
  Set<String> services = <String>{};

  /// `--folders` value tokens (raw, comma lists; occurrences accumulate).
  List<String> folders;
  List<String> command; // after `--` (empty = profile default)
  Map<String, String> flags; // --flag value / --bool

  /// `--use-env` value tokens (raw, comma lists; occurrences accumulate —
  /// issue #214). Registered BEFORE the `--use-` prefix branch so the
  /// reserved service name `env` is never swallowed as a service id.
  List<String> useEnv;
}

/// Scans verb args: positional words, `--file <f>`, `--yaml <text|->`,
/// `--use-<x>…`, `--key <value>` pairs, bare boolean [boolFlags] (stored
/// in the flags map with an empty value), and everything after a bare
/// `--`.
_Opts _scanOpts(
  List<String> args,
  Set<String> valueFlags, {
  Set<String> boolFlags = const {},
}) {
  final positional = <String>[];
  final flags = <String, String>{};
  String? file;
  String? yaml;
  final services = <String>{};
  final folders = <String>[];
  final useEnv = <String>[];
  var command = <String>[];
  var i = 0;
  for (; i < args.length; i++) {
    final a = args[i];
    if (a == '--') {
      command = args.sublist(i + 1);
      break;
    }
    // --use-env is registered BEFORE the --use- prefix branch (issue #214
    // AC9): the service name `env` is reserved, so a `--use-env` flag must
    // never be swallowed as service id `env`. One comma-separated token per
    // occurrence, accumulating like --folders.
    if (a == '--use-env') {
      if (i + 1 >= args.length) {
        throw const ConfigException(
          '--use-env: requires a set name or .yaml path argument',
        );
      }
      useEnv.add(args[++i]);
      continue;
    }
    if (a.startsWith('--use-')) {
      services.add(a.substring(6));
      continue;
    }
    if (a == '--file') {
      if (i + 1 >= args.length) {
        throw const ConfigException('--file: requires a path argument');
      }
      file = args[++i];
      continue;
    }
    if (a == '--yaml') {
      if (i + 1 >= args.length) {
        throw const ConfigException(
          '--yaml: requires a manifest (yaml text, or - for stdin)',
        );
      }
      yaml = args[++i];
      continue;
    }
    if (a == '--folders') {
      // Repeatable, accumulates (issue #101): never last-wins.
      if (i + 1 >= args.length) {
        throw const ConfigException('--folders: requires a group argument');
      }
      folders.add(args[++i]);
      continue;
    }
    if (a.startsWith('--') && boolFlags.contains(a.substring(2))) {
      flags[a.substring(2)] = ''; // boolean flag: presence marker
      continue;
    }
    if (a.startsWith('--') && valueFlags.contains(a.substring(2))) {
      if (i + 1 >= args.length) {
        throw ConfigException('$a: requires a value');
      }
      flags[a.substring(2)] = args[++i];
      continue;
    }
    if (a.startsWith('--')) {
      throw ConfigException('unknown option "$a"');
    }
    positional.add(a);
  }
  return _Opts(
    positional,
    file,
    yaml,
    services,
    folders,
    command,
    flags,
    useEnv,
  );
}

Future<
  ({
    ResolvedHarness resolved,
    HarnessRuntime runtime,
    List<String> cacheWarnings,
    String? folderStamp,
    String? serviceStamp,
    String? envStamp,
  })
>
_resolveForRun(_Opts opts, String verb) async {
  if (opts.positional.isEmpty) {
    throw ConfigException('$verb <profile>: profile name required');
  }
  var yaml = opts.yaml;
  var usedStdin = false;
  var stdinHasTerminal = false;
  if (yaml == '-') {
    // Issue #214 D8: the TTY fact is taken BEFORE stdin is read — a piped
    // manifest is an untrusted file (no `pass:`), an interactive terminal
    // may carry it.
    stdinHasTerminal = io.stdin.hasTerminal;
    yaml = await readManifestStdin();
    usedStdin = true;
  }
  final cwd = io.Directory.current.path;
  final home = io.Platform.environment['HOME'] ?? '/';
  // PR #229 defect 1: `--file` goes through the SAME lexical absolutization
  // as --use-env path items (E2E-14, paths.dart): the trust check compares
  // the as-typed spelling next to the ABSOLUTE write grants, so a relative
  // spelling like `./agent.yaml` — a symlink under the cwd grant pointing
  // out of it — can never sneak past the check.
  final file = opts.file == null ? null : lexicalAbsolutize(opts.file!, cwd);
  final resolved = HarnessResolver(
    cwd: cwd,
    home: home,
  ).resolve(opts.positional.first, file: file, yaml: yaml);

  // Env sets (issue #214): selected per run; the flag unused => the env/
  // dir is NEVER read (the lazy contract, mirrored from --folders). PATH
  // items resolve against the cwd (E2E-14: the as-typed spelling must be
  // absolute for the write-grant trust check).
  final envSets = opts.useEnv.isEmpty
      ? const <EnvSetSelection>[]
      : loadEnvSets(opts.useEnv, home: home, cwd: cwd);

  // Service profiles (issue #204): services.yaml is read ONLY when a
  // non-built-in --use-* id is named — built-in-only runs never touch
  // it (the folder-groups lazy contract, mirrored). The catalog wins on
  // collision; unknown ids fail closed listing everything that exists.
  final builtIn = serviceCatalogIds.toSet();
  final needsConfig = opts.services.any((s) => !builtIn.contains(s));
  final profiles = needsConfig ? loadServiceProfiles(home: home) : null;
  final selectedProfiles = selectServiceProfiles(profiles, opts.services);
  final serviceStamp = selectedProfiles.isEmpty
      ? null
      : serviceProfilesStamp(selectedProfiles);

  // Folder groups (issue #101): selected per run, layered over whichever
  // profile resolved. Flag unused => the file is NEVER read.
  final selection = parseFolderSelection(opts.folders);
  SelectedFolderGroups? folders;
  if (selection.isNotEmpty) {
    final doc = loadFolderGroups(home: home);
    if (doc == null) {
      throw ConfigException(
        '--folders: groups file not found: '
        '${expandTilde(kFolderGroupsPath, home)}',
      );
    }
    folders = resolveFolderGroups(doc, selection, home: home);
  }
  final runtime = resolveRuntime(
    resolved.spec,
    services: opts.services,
    cwd: cwd,
    home: home,
    folderRead: folders?.read ?? const [],
    folderWrite: folders?.write ?? const [],
    serviceProfiles: profiles,
    envSets: envSets,
    manifestSource: _manifestSourceInfo(resolved, usedStdin, stdinHasTerminal),
    // withGrants is the extension seam: the layer's loudness rides along.
  ).withGrants(warnings: folders?.warnings ?? const []);
  // Issue #69 loudness: a DIFFERING same-stem copy in another chain
  // location is named — an edited manifest can never be silently ignored.
  final cacheWarnings = shadowWarnings(
    resolved,
    projectDir: '$cwd/.cube-sandbox',
    userDir: '$home/.cube-sandbox',
  );
  // Issue #214 AC8: the env stamp records pass/inject KEY names + winners
  // + selected set names/paths — values never. Empty selection => no stamp.
  final envStampText = envStamp(
    pass: runtime.envPolicy.pass,
    inject: runtime.envPolicy.inject,
    sets: runtime.envVisibility.sets,
  );
  return (
    resolved: resolved,
    runtime: runtime,
    cacheWarnings: cacheWarnings,
    folderStamp: folders == null ? null : folderGroupsStamp(folders.groups),
    serviceStamp: serviceStamp,
    envStamp: envStampText.isEmpty ? null : envStampText,
  );
}

/// The manifest's source kind + opened paths for the trust boundary
/// (issue #214 invariant 7): a preset/user/inline/TTY-stdin source is
/// trusted; a project/piped-stdin source is not; a `--file` path is
/// grant-dependent (checked inside the resolve against the write grants).
ManifestSourceInfo _manifestSourceInfo(
  ResolvedHarness resolved,
  bool usedStdin,
  bool stdinHasTerminal,
) {
  if (usedStdin) {
    return ManifestSourceInfo(
      kind: stdinHasTerminal
          ? ManifestSourceKind.ttyStdin
          : ManifestSourceKind.pipedStdin,
    );
  }
  return switch (resolved.source) {
    HarnessSource.preset => const ManifestSourceInfo(
      kind: ManifestSourceKind.preset,
    ),
    HarnessSource.user => ManifestSourceInfo(
      kind: ManifestSourceKind.user,
      path: resolved.path,
      realPath: resolved.realPath ?? '',
    ),
    HarnessSource.project => ManifestSourceInfo(
      kind: ManifestSourceKind.project,
      path: resolved.path,
      realPath: resolved.realPath ?? '',
    ),
    HarnessSource.file => ManifestSourceInfo(
      kind: ManifestSourceKind.file,
      path: resolved.path,
      realPath: resolved.realPath ?? '',
    ),
    HarnessSource.yaml => const ManifestSourceInfo(
      kind: ManifestSourceKind.inlineYaml,
    ),
  };
}

/// The part-2 env listing (AC7): resolved child-env KEY names with source
/// attribution (base / agent-root / pass / inject), requested-but-absent
/// entries, and the dropped secret-shaped names. NAMES only — never values.
/// `show` always lists the dropped names (also when `pass:` is configured).
List<String> envListingLines(
  HarnessRuntime runtime,
  Map<String?, String?> hostEnv,
) {
  final lines = <String>[];
  final base = runtime.envPolicy.base.keys.toList()..sort();
  if (base.isNotEmpty) {
    lines.add('   env    : base    ${base.join(' ')}');
  }
  final agentRootEnv = runtime.envPolicy.agentRootEnv;
  if (agentRootEnv != null) {
    lines.add('            agent-root $agentRootEnv (auto-passed)');
  }
  final pass = runtime.envPolicy.pass.keys.toList()..sort();
  for (final name in pass) {
    final src = runtime.envVisibility.passSources[name];
    lines.add('            pass    $name${src == null ? '' : ' ($src)'}');
  }
  final inject = runtime.envPolicy.inject.keys.toList()..sort();
  for (final name in inject) {
    final src = runtime.envVisibility.injectSources[name];
    lines.add('            inject  $name${src == null ? '' : ' ($src)'}');
  }
  for (final entry in runtime.envVisibility.absent.entries) {
    lines.add(
      '            absent  ${entry.key} <- ${entry.value} — requested but '
      'absent on the host',
    );
  }
  final forwarded = <String>{...base, ...pass, ...inject};
  if (agentRootEnv != null) forwarded.add(agentRootEnv);
  final dropped = [
    for (final n in secretShapedEnvNames(hostEnv))
      if (!forwarded.contains(n)) n,
  ];
  if (dropped.isNotEmpty) {
    lines.add(
      '            dropped ${dropped.join(' ')} '
      '(secret-shaped names, not passed)',
    );
  }
  return lines;
}

void _printWarnings(HarnessRuntime rt, void Function(String) err) {
  for (final w in rt.warnings) {
    err('⚠  $w');
  }
}

// ---------------------------------------------------------------------------
// verbs
// ---------------------------------------------------------------------------

Future<int> _cmdLaunch(List<String> args, void Function(String) err) async {
  final split = splitLaunchArgv(args);
  // `--wait` and `--spawn-exit` are launch-only; strict verbs stay
  // strict. splitLaunchArgv keeps everything after the profile OUT of
  // here — a `--wait` there is the harness's argv, forwarded verbatim.
  final opts = _scanOpts(
    split.args,
    const {},
    boolFlags: const {'wait', 'spawn-exit'},
  );
  final waitFlag = opts.flags.containsKey('wait');
  final spawnExitFlag = opts.flags.containsKey('spawn-exit');
  if (waitFlag && spawnExitFlag) {
    throw const ConfigException(
      '--wait and --spawn-exit are mutually exclusive',
    );
  }
  final r = await _resolveForRun(opts, 'launch');
  final resolved = r.resolved;
  final runtime = r.runtime;
  final hostEnv = io.Platform.environment;

  // Issue #214 AC12: the preflight child receives ONLY the base set — no
  // secret-shaped key reaches even the trivial probe child.
  final check = await preflightBackend(environment: runtime.envPolicy.base);
  if (!check.ok || check.backendPath == null) {
    err(
      'cube-sandbox: kernel backend unavailable: ${check.detail} '
      '(fail closed; nothing ran)',
    );
    return 126;
  }
  final backendPath = check.backendPath!;

  final profile = emitProfile(runtime);
  final profilePath =
      '${projectCacheDir(runtime.projDir)}/harness-${profile.key10}.sb';
  final previous = stageWithProvenance(
    cacheDir: projectCacheDir(runtime.projDir),
    profile: profile,
    resolved: resolved,
    folderStamp: r.folderStamp,
    serviceStamp: r.serviceStamp,
    envStamp: r.envStamp,
  );
  if (previous != null) {
    // Issue #69: same key10, changed source — the cache was re-tied.
    err(
      '⚠  cache provenance refreshed for harness-${profile.key10}.sb '
      '(was staged from: ${previous.detail})',
    );
  }

  final command = opts.command.isNotEmpty
      ? opts.command
      : resolved.spec.command;
  if (command.isEmpty) {
    err('cube-sandbox: empty command after --');
    return 126;
  }

  // Issue #214 AC11: an UNTRUSTED profile source ignores `agentRootEnv` —
  // print ONE names-only line when the variable is set on the host.
  final ignoredAgentRootEnv = runtime.agentRootEnvIgnored;
  if (ignoredAgentRootEnv != null && hostEnv[ignoredAgentRootEnv] != null) {
    err(
      'cube-sandbox: agentRootEnv $ignoredAgentRootEnv ignored — the '
      'profile source is untrusted (move the profile to ~/.cube-sandbox/ '
      'to use it)',
    );
  }

  // Issue #214 AC15/D9: the migration warning — printed ONLY when the
  // launch has NO `pass:` entry from any source AND secret-shaped names are
  // dropped. Names only (sorted), never values; before the banner.
  final forwardedNames = <String>{
    ...runtime.envPolicy.base.keys,
    ...runtime.envPolicy.pass.keys,
    ...runtime.envPolicy.inject.keys,
  };
  if (runtime.envPolicy.agentRootEnv != null) {
    forwardedNames.add(runtime.envPolicy.agentRootEnv!);
  }
  final warningNames = migrationWarningNames(
    hostEnv: hostEnv,
    anyPassEntry: runtime.envPolicy.pass.isNotEmpty,
    forwardedNames: forwardedNames,
  );
  if (warningNames.isNotEmpty) {
    err(
      'cube-sandbox: not passed to the sandbox (secret-shaped names): '
      '${warningNames.join(', ')}',
    );
    err('pass them with an env file: --use-env <name>');
  }

  _banner(
    resolved,
    runtime,
    profile.key10,
    profilePath,
    err,
    warnings: r.cacheWarnings,
  );
  // Issue #214 default-deny: the FULL child environment is the policy-built
  // map — every launch shape hands it to the backend (execve envp / Process.start
  // with includeParentEnvironment: false). No inherited launcher key survives.
  final childEnv = buildChildEnv(hostEnv: hostEnv, policy: runtime.envPolicy);
  return launchConfined(
    profilePath: profilePath,
    command: [...command, ...split.tail],
    // Issue #113: a tty caller execs into the harness — zero resident
    // launcher, the harness IS the foreground job; headless callers keep
    // #53 spawn-and-exit; --wait forces the blocking parent shape.
    shape: launchShape(
      waitFlag: waitFlag,
      spawnExitFlag: spawnExitFlag,
      stdinHasTerminal: io.stdin.hasTerminal,
    ),
    // Issue #214 AC13: execve on the ABSOLUTE backend path preflight
    // resolved (execve does no PATH search).
    backend: backendPath,
    onFailClosed: err,
    spawnLogPath: io.Platform.environment['CUBE_SANDBOX_SPAWN_LOG'],
    environment: childEnv,
  );
}

int _cmdList(void Function(String) out) {
  final cwd = io.Directory.current.path;
  final home = io.Platform.environment['HOME'] ?? '/';
  for (final l in HarnessResolver(cwd: cwd, home: home).list()) {
    final desc = l.description == null ? '' : ' — ${l.description}';
    out('${l.stem.padRight(10)} ${l.source.label}$desc');
  }
  return 0;
}

/// `init [--force]`: ensure `~/.cube-sandbox/AGENTS.md` (issue #204) —
/// write-if-missing; a differing existing file is reported, never
/// overwritten; `--force` is the only overwrite seam.
int _cmdInit(
  List<String> args,
  void Function(String) out,
  void Function(String) err,
) {
  final opts = _scanOpts(args, const {}, boolFlags: const {'force'});
  if (opts.positional.isNotEmpty ||
      opts.file != null ||
      opts.yaml != null ||
      opts.services.isNotEmpty ||
      opts.folders.isNotEmpty ||
      opts.useEnv.isNotEmpty) {
    throw const ConfigException('init: no arguments expected (--force only)');
  }
  final home = io.Platform.environment['HOME'] ?? '/';
  return initAgentsMd(
    home: home,
    force: opts.flags.containsKey('force'),
    out: out,
    err: err,
  );
}

Future<int> _cmdShow(
  List<String> args,
  void Function(String) out,
  void Function(String) err,
) async {
  final opts = _scanOpts(args, const {});
  final r = await _resolveForRun(opts, 'show');
  final runtime = r.runtime;
  final profile = emitProfile(runtime);
  _banner(
    r.resolved,
    runtime,
    profile.key10,
    null,
    out,
    warnings: r.cacheWarnings,
  );
  // Issue #214 AC7: the resolved child-env key listing (names only) —
  // `show` always lists the dropped secret-shaped names, even when `pass:`
  // is configured.
  for (final line in envListingLines(runtime, io.Platform.environment)) {
    out(line);
  }
  return 0;
}

Future<int> _cmdSbpl(
  List<String> args,
  void Function(String) out,
  void Function(String) err,
) async {
  final opts = _scanOpts(args, const {});
  final r = await _resolveForRun(opts, 'sbpl');
  _printWarnings(r.runtime, err);
  for (final w in r.cacheWarnings) {
    err('⚠  $w');
  }
  // Issue #214 AC7: the env listing rides STDERR — stdout stays EXACTLY
  // the profile text (byte-identical to the staged file).
  for (final line in envListingLines(r.runtime, io.Platform.environment)) {
    err(line);
  }
  io.stdout.write(emitProfile(r.runtime).text);
  return 0;
}

int _cmdNew(
  List<String> args,
  void Function(String) out,
  void Function(String) err,
) {
  final opts = _scanOpts(args, const {'command', 'agent-root'});
  if (opts.positional.length != 1) {
    throw const ConfigException('new <name>: exactly one name required');
  }
  final command = opts.flags['command'];
  final agentRoot = opts.flags['agent-root'];
  if (command == null || agentRoot == null) {
    throw const ConfigException(
      'new: --command <cmd> and --agent-root <path> are required',
    );
  }
  final cwd = io.Directory.current.path;
  final path = scaffoldProfile(
    name: opts.positional.first,
    command: command,
    agentRoot: agentRoot,
    projectDir: cwd,
  );
  out('scaffolded $path (strict round-trip verified)');
  return 0;
}

Future<int> _cmdProbe(
  List<String> args,
  void Function(String) out,
  void Function(String) err,
) async {
  final opts = _scanOpts(args, const {});
  final r = await _resolveForRun(opts, 'probe');
  final runtime = r.runtime;

  // Issue #214 AC12: the preflight child receives ONLY the base set.
  final check = await preflightBackend(environment: runtime.envPolicy.base);
  if (!check.ok || check.backendPath == null) {
    err(
      'cube-sandbox: kernel backend unavailable: ${check.detail} '
      '(fail closed; nothing ran)',
    );
    return 126;
  }
  final backendPath = check.backendPath!;

  final profile = emitProfile(runtime);
  final previous = stageWithProvenance(
    cacheDir: projectCacheDir(runtime.projDir),
    profile: profile,
    resolved: r.resolved,
    folderStamp: r.folderStamp,
    serviceStamp: r.serviceStamp,
    envStamp: r.envStamp,
  );
  if (previous != null) {
    // Issue #69: same warning contract as launch — the probe re-tied the
    // cache to a changed source; never silent.
    err(
      '⚠  cache provenance refreshed for harness-${profile.key10}.sb '
      '(was staged from: ${previous.detail})',
    );
  }
  final profilePath =
      '${projectCacheDir(runtime.projDir)}/harness-${profile.key10}.sb';
  for (final w in r.cacheWarnings) {
    err('⚠  $w');
  }
  // Issue #214 AC7: the env listing rides STDERR, then the usual ok/FAIL
  // lines on stdout.
  for (final line in envListingLines(runtime, io.Platform.environment)) {
    err(line);
  }
  final home = io.Platform.environment['HOME'] ?? '/';
  // Issue #214 AC12: the probe's confined children are filtered launches —
  // the SAME EnvPolicy env as a launch, on the ABSOLUTE backend path.
  final childEnv = buildChildEnv(
    hostEnv: io.Platform.environment,
    policy: runtime.envPolicy,
  );
  final report = await probeHarness(
    runtime: runtime,
    profilePath: profilePath,
    home: home,
    backend: backendPath,
    environment: childEnv,
  );
  for (final c in report.checks) {
    if (c.ok) {
      out('  ok  ${c.name}');
    } else {
      out('FAIL  ${c.name}${c.info.isEmpty ? '' : ' — ${c.info}'}');
    }
  }
  out(
    '\nprobe: ${report.checks.length - report.failed} passed, '
    '${report.failed} failed',
  );
  return report.allPassed ? 0 : 1;
}

void _banner(
  ResolvedHarness resolved,
  HarnessRuntime runtime,
  String key10,
  String? profilePath,
  void Function(String) sink, {
  Iterable<String> warnings = const [],
}) {
  for (final line in bannerLines(
    resolved: resolved,
    runtime: runtime,
    key10: key10,
    profilePath: profilePath,
    warnings: warnings,
  )) {
    sink(line);
  }
}

/// `clean`: wipe `<cwd>/.cube-sandbox/cache/` — every staged profile and
/// its provenance stamp (issue #69 AC3). Run between sessions: distinct
/// `--use-*` sets legitimately keep several keys live at once, so there
/// is deliberately no launch-time GC; the next launch re-stages freely.
int _cmdClean(void Function(String) out) {
  final dir = io.Directory('${io.Directory.current.path}/.cube-sandbox/cache');
  if (!dir.existsSync()) {
    out('nothing to clean (${dir.path} does not exist)');
    return 0;
  }
  final staged = dir
      .listSync()
      .whereType<io.File>()
      .where((e) => RegExp(r'harness-[0-9a-f]{10}\.sb$').hasMatch(e.path))
      .length;
  dir.deleteSync(recursive: true);
  out(
    'cleaned $staged staged profile(s) from ${dir.path} '
    '(run between sessions; the next launch re-stages)',
  );
  return 0;
}
