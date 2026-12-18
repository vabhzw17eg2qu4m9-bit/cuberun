# AGENTS.md

cube-sandbox agent rules. Full detail: `docs/security/AGENT_SECURITY_CHECKLIST.md`. Owner explicit signal required for merge/push `main`/tag/release.

**Process:** repro defect before fix; one writer/cwd or worktree, ≤4 agents; hard-timeout probes, kill `claude`/`sandbox-exec`/`expect` orphans; loud skips only; assign issue, keep `in progress`, comment decisions.

**Release:** ONLY via `just release <tag> "<notes>"` (one command: build + dist + all 3 assets + curl self-check). Bump the version first (`pubspec.yaml` + `kCubeSandboxVersion` in `lib/src/cli.dart`). NEVER `gh release create` by hand without assets — an asset-less release 404s the installer URL (`/releases/latest/download/install.sh`; v0.10.0 incident).

**Checks:** every `lib/`/`bin/` change runs the A–R tables + additions in `docs/security/AGENT_SECURITY_CHECKLIST.md`; current failures are merge blockers.

**Rules:**
R1 tool-read files closed to child: profiles/env/`services.yaml`/folder-groups/`.sb`/`.src`; deny r+w as-typed+realpath (`~/.cube-sandbox`, `--file`, `--use-env <path>`).
R2 child env allow-list: base+trusted `agentRootEnv`+`pass:`+`inject:`; explicit env, `includeParentEnvironment: false`, `execve` envp, no inherit default.
R3 denies last; grants sorted, never after.
R4 emitter rejects `"`, `\`, newline, CR, NUL in all profile paths; D2 mutation pins.
R5 project-controlled untrusted: profiles/symlinks/folder names/tracked files/cwd name; no `pass:`/`agentRootEnv`, no secret grants.
R6 trust opened realpath; absolute before check; open once; as-typed+real.
R7 fail closed; null≠trusted; absolute backend.
R8 no secret values in output/errors/show/sbpl/probe/banner/stamp/spawn-log/profile; names only.
R9 kernel claim needs kernel test+positive control, else "not proven".
R10 security tests assert `Operation not permitted`, fail if rule removed, no silent skip; mutation-test rules.
R11 docs state limits; no "impossible/invisible/can never"; limits: non-platform same-user env readable, `inject:` plaintext on disk, no secrets in project profile.

**Channels (negative test or documented limit):** `extraRead`/`extraWrite`/`extraWritePrefix`, HOME/TMPDIR/project/agentRoot; dot-dir r+w; symlink/hardlink/rename/missing-dir; source trust project/user/`--file`/stdin/inline; relative/`..`/symlink-out/open-once; env shapes exec/spawn/`--wait`/probe/preflight; `sysctl`/`ps`; artifact leaks.

**Pre-commit (`lib/`/`bin/`):** J1 format; J2 analyze; J3 non-integration 0 failed/0 skipped; J4 CRAP max<threshold, 0 N/A; J7 hook wired (`core.hooksPath`) and fails when tool absent; A3 `Process.start/run/runSync` explicit env + `includeParentEnvironment: false` as code; A4 null environment refused; D1/D2 forbidden chars + mutation pins; D3 `sbpl | tail` denies last; I1 guard mutation fails; I6 no test string interpolation; fixture-string scan 0 matches.

**Pre-merge:** J5 integration real macOS, 0 security skips; J6 kernel proof no unexpected `LEAK` (known inherent limits documented/pinned and owner-ruled); J8 CI green exact head; K1 no forbidden overclaim words; K2 pinned limits documented on all surfaces; K3 docs agree with code; K4 unproven kernel statements marked; I4 loud skips only; owner explicit signal.

**Docs same change:** README, docs/config, GOAL, SKILL, `agents_md.dart`, `_usage`, docs-contract pins; no inherited-env claims.