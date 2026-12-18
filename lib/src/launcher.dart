/// Launcher: `sandbox-exec -f <profile> <command…>` in one of three
/// shapes (issue #113): `exec` — cube-sandbox replaces its own image via
/// execvp(2), so ZERO launcher processes stay resident: the harness IS
/// the shell's foreground job and its exit code / signal deaths surface
/// natively; `spawnExit` — #53 headless spawn-and-exit: exit 0 once the
/// confined child is running (the harness outlives us; the kernel keeps
/// the boundary); `wait` — #81 blocking parent that holds the foreground
/// and forwards the child exit: code verbatim, signal n => 128 + n
/// (POSIX). Every shape is fail-closed 126 when nothing ran. [launchShape]
/// is the policy; [spawnLogLine] the observability seam
/// (`CUBE_SANDBOX_SPAWN_LOG`).
library;

import 'dart:convert' show jsonEncode;
import 'dart:ffi' as ffi;
import 'dart:io' as io;

import 'package:ffi/ffi.dart';

import 'runtime.dart' show EnvPolicy;

/// Maps a dart child exit code to the launcher's POSIX exit: dart reports
/// signal deaths as NEGATIVE exit codes; `-9` (SIGKILL) becomes 137.
int mapChildExit(int exitCode) => exitCode < 0 ? 128 - exitCode : exitCode;

/// Issue #113 — how [launchConfined] relates to the confined child:
/// `exec` replaces the launcher image (no resident parent at all),
/// `spawnExit` returns at spawn (#53), `wait` blocks for the child (#81).
enum LaunchShape { exec, spawnExit, wait }

/// Issue #113 launch-shape policy. A caller with a terminal on stdin gets
/// the exec shape: cube-sandbox execs into the backend, so the harness is
/// the shell's own foreground job — its exit code and signal deaths
/// surface natively, and there is no resident launcher to orphan it (the
/// #81 raw-mode EIO hazard is unconstructible). Headless callers keep #53
/// spawn-and-exit byte-identical. `--wait` forces the blocking parent
/// shape everywhere. `--spawn-exit` survives for CLI compatibility only:
/// exec already leaves nothing resident from a tty, and the headless
/// default IS spawn-and-exit — the flag can no longer change the shape.
LaunchShape launchShape({
  required bool waitFlag,
  required bool spawnExitFlag,
  required bool stdinHasTerminal,
}) {
  if (waitFlag) return LaunchShape.wait;
  return stdinHasTerminal ? LaunchShape.exec : LaunchShape.spawnExit;
}

/// Issue #81 C1(c)/(h) — one JSON line describing the spawn, exactly as
/// the child sees it. Appended to `$CUBE_SANDBOX_SPAWN_LOG` by
/// [launchConfined] so launch-path equivalence (IT-1) and field
/// instrumentation never rely on source shape. Pure and deterministic.
/// [wait] is true only for the blocking shape; exec and spawn-and-exit
/// both record false — argv is identical across ALL shapes (#113).
String spawnLogLine({
  required String backend,
  required String profilePath,
  required List<String> command,
  required bool wait,
}) => jsonEncode({
  'backend': backend,
  'argv': ['-f', profilePath, ...command],
  'mode': 'inheritStdio',
  'wait': wait,
});

/// Builds the FULL child environment map from (hostEnv, policy): the base
/// set ⊎ the `agentRootEnv` variable (when set on the host) ⊎ the mapped
/// `pass` (only when the host variable exists — D4) ⊎ `inject` (replaces).
/// Default-deny by construction: no host key outside the policy survives.
/// The spawn shapes hand this map to Process.start with
/// includeParentEnvironment: false; the exec shape turns it into an envp.
Map<String, String> buildChildEnv({
  required Map<String?, String?> hostEnv,
  required EnvPolicy policy,
}) {
  final out = <String, String>{...policy.base};
  final agentRootEnv = policy.agentRootEnv;
  if (agentRootEnv != null) {
    final v = hostEnv[agentRootEnv];
    if (v != null) out[agentRootEnv] = v; // auto-pass, verbatim (AC11)
  }
  for (final e in policy.pass.entries) {
    final v = hostEnv[e.value];
    // D4: an absent host variable => the name does NOT exist, never empty.
    if (v != null) out[e.key] = v;
  }
  out.addAll(policy.inject); // inject replaces (EC13)
  return out;
}

/// The PURE envp builder (UT-3): given (hostEnv, EnvPolicy) the exact
/// `KEY=VALUE` list for execve — `base ⊎ agentRootEnv ⊎ mapped(pass) ⊎
/// inject`, nothing else. Entry ORDER is not semantically meaningful
/// (POSIX envp; IT-ENV-1/AC4 compare SORTED child env).
List<String> buildEnvp({
  required Map<String?, String?> hostEnv,
  required EnvPolicy policy,
}) {
  final env = buildChildEnv(hostEnv: hostEnv, policy: policy);
  return [for (final e in env.entries) '${e.key}=${e.value}'];
}

/// Runs the confined child with inherited stdio; NEVER throws. `exec`
/// replaces this image with the backend via execve(2) on the ABSOLUTE
/// backend path preflight resolved, with an EXPLICIT envp (issue #214
/// AC13): the child environ IS the constructed list — no residue by
/// construction, no setenv/unsetenv mutation of the VM's environ. Any
/// execve failure is fail-closed 126 (nothing ran). `spawnExit` returns the
/// SPAWN status: 0 once the confined child is running, 126 when the spawn
/// itself failed. `wait` blocks and returns the child's mapped exit code
/// instead, ignoring SIGINT so the harness's own signal death (GOAL E6:
/// 130) is what surfaces — never cube-sandbox's. [backend] names the kernel
/// backend executable (the preflight-resolved ABSOLUTE path in production);
/// [spawnLogPath] optionally receives one JSON spawn record per launch
/// (issue #81, `CUBE_SANDBOX_SPAWN_LOG`). [environment] IS the full child
/// environment (issue #214 default-deny): the spawn shapes pass it with
/// includeParentEnvironment: false, the exec shape builds the envp from it.
/// A null [environment] keeps the legacy inherit-only seam (tests).
Future<int> launchConfined({
  required String profilePath,
  required List<String> command,
  required LaunchShape shape,
  String backend = 'sandbox-exec',
  void Function(String line)? onFailClosed,
  String? spawnLogPath,
  Map<String, String>? environment,
}) async {
  if (shape == LaunchShape.exec) {
    // Dart buffers stderr — the banner must be OUT before this process
    // becomes sandbox-exec, or it dies with the replaced image (#113).
    await io.stderr.flush();
    _logSpawn(spawnLogPath, backend, profilePath, command, false);
    final envp = _envpFrom(environment);
    final errno = _execBackend(backend, profilePath, command, envp);
    // execve returned => the image was never replaced; nothing ran.
    onFailClosed?.call('exec failed: $errno (fail closed; nothing ran)');
    return 126;
  }
  final io.Process proc;
  try {
    proc = await io.Process.start(
      backend,
      ['-f', profilePath, ...command],
      mode: io.ProcessStartMode.inheritStdio,
      // Issue #214 invariant 6: a supplied environment map IS the child
      // environ — includeParentEnvironment: false, so no inherited launcher
      // key survives (default-deny). A null map keeps the inherit-only seam.
      environment: environment,
      includeParentEnvironment: environment == null,
    );
  } on io.ProcessException catch (e) {
    onFailClosed?.call(
      'kernel backend unavailable: ${e.message} (fail closed; nothing ran)',
    );
    return 126;
  }
  final wait = shape == LaunchShape.wait;
  _logSpawn(spawnLogPath, backend, profilePath, command, wait);
  if (!wait) return 0; // spawn status only — the harness is on its own
  // GOAL E6: on a real terminal the SIGINT goes to the whole foreground
  // pgrp — us included. The launcher must NOT die of its own signal: it
  // ignores SIGINT, lets the harness handle it, and maps the harness's
  // death (130 for SIGINT) as the exit. Watching suppresses the default
  // terminate; the child still gets the signal untouched. (The exec
  // shape needs none of this: there is no launcher left to kill.)
  final sigint = io.ProcessSignal.sigint.watch().listen((_) {});
  try {
    return mapChildExit(await proc.exitCode);
  } finally {
    await sigint.cancel();
  }
}

/// The envp list for execve from [environment]: the `KEY=VALUE` entries of
/// the map, or the caller's own environ when the map is null (the legacy
/// inherit-only test seam — production always supplies the full map).
List<String> _envpFrom(Map<String, String>? environment) {
  final env = environment ?? io.Platform.environment;
  return [for (final e in env.entries) '${e.key}=${e.value}'];
}

/// execve(2) the backend in THIS process (issue #214 AC13):
/// `sandbox-exec -f <profile> <command...>` with an EXPLICIT envp.
/// execve does NO PATH search — [backend] must be the ABSOLUTE path
/// preflight resolved. The child environ IS [envp] (no residue by
/// construction). Returns the errno
/// if — and only if — the exec failed; on success it NEVER returns.
int _execBackend(
  String backend,
  String profilePath,
  List<String> command,
  List<String> envp,
) {
  final dylib = ffi.DynamicLibrary.process();
  final execve = dylib
      .lookupFunction<
        ffi.Int32 Function(
          ffi.Pointer<Utf8>,
          ffi.Pointer<ffi.Pointer<Utf8>>,
          ffi.Pointer<ffi.Pointer<Utf8>>,
        ),
        int Function(
          ffi.Pointer<Utf8>,
          ffi.Pointer<ffi.Pointer<Utf8>>,
          ffi.Pointer<ffi.Pointer<Utf8>>,
        )
      >('execve');

  // argv[0] is the image's own name by exec convention; the test seam
  // may point [backend] at an arbitrary path while argv[0] stays the
  // production name — mirroring Process.start's argv, minus the path.
  final args = ['sandbox-exec', '-f', profilePath, ...command];
  final argv = calloc<ffi.Pointer<Utf8>>(args.length + 1);
  final ownedArgv = <ffi.Pointer<Utf8>>[];
  for (var i = 0; i < args.length; i++) {
    final s = args[i].toNativeUtf8();
    ownedArgv.add(s);
    argv[i] = s;
  }
  argv[args.length] = ffi.nullptr;

  final envArgv = calloc<ffi.Pointer<Utf8>>(envp.length + 1);
  final ownedEnvp = <ffi.Pointer<Utf8>>[];
  for (var i = 0; i < envp.length; i++) {
    final s = envp[i].toNativeUtf8();
    ownedEnvp.add(s);
    envArgv[i] = s;
  }
  envArgv[envp.length] = ffi.nullptr;

  final exePath = backend.toNativeUtf8();
  execve(exePath, argv, envArgv);
  // Only a failed exec ever reaches this line (execve returns -1; the
  // reason is in errno) — free what we built, then fail closed.
  final errno = _errno(dylib);
  malloc.free(exePath);
  for (final s in ownedArgv) {
    malloc.free(s);
  }
  for (final s in ownedEnvp) {
    malloc.free(s);
  }
  calloc.free(argv);
  calloc.free(envArgv);
  return errno;
}

/// macOS errno facility: `__error()` returns a pointer to the per-thread
/// errno (libc has no lookup-able `errno` symbol). -1 when the platform
/// offers no such symbol — the launch still fails closed, just without
/// the numeric detail.
int _errno(ffi.DynamicLibrary dylib) {
  try {
    final error = dylib
        .lookupFunction<
          ffi.Pointer<ffi.Int32> Function(),
          ffi.Pointer<ffi.Int32> Function()
        >('__error');
    return error().value;
  } on ArgumentError {
    return -1;
  }
}

/// Best-effort spawn record (issue #81): appends one line to [path] when
/// non-empty. A broken log path must never break a launch.
void _logSpawn(
  String? path,
  String backend,
  String profilePath,
  List<String> cmd,
  bool wait,
) {
  if (path == null || path.isEmpty) return;
  try {
    io.File(path).writeAsStringSync(
      '${spawnLogLine(backend: backend, profilePath: profilePath, command: cmd, wait: wait)}\n',
      mode: io.FileMode.append,
      flush: true,
    );
  } on io.FileSystemException {
    // Field instrumentation is diagnostic only — never fail-closed here.
  }
}
