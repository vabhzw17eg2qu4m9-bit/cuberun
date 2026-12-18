# AGENTS.md

cube-sandbox agent rules. Full detail: `docs/security/AGENT_SECURITY_CHECKLIST.md`. Owner explicit signal required for merge/push `main`/tag/release.

**Process:** repro defect before fix; one writer/cwd or worktree, ≤4 agents; hard-timeout probes, kill `claude`/`sandbox-exec`/`expect` orphans; loud skips only; assign issue, keep `in progress`, comment decisions.

**Rules:**
R1 tool-read files closed to child: profiles/env/`services.yaml`/folder-groups/`.sb`/`.src`; deny r+w as-typed+realpath (`~/.cube-sandbox`, `--file`, `--use-env <path>`).
R2 child env allow-list: base+trusted `agentRootEnv`+`pass:`+`inject:`; explicit env, `includeParentEnvironment: false`, `execve` envp, no inherit default.
R3 denies last; grants sorted, never after.
R4 emitter rejects `"`/newline/NUL in all profile paths.
R5 project-controlled untrusted: profiles/symlinks/folder names/tracked files/cwd name; no `pass:`/`agentRootEnv`, no secret grants.
R6 trust opened realpath; absolute before check; open once; as-typed+real.
R7 fail closed; null≠trusted; absolute backend.
R8 no secret values in output/errors/show/sbpl/probe/banner/stamp/spawn-log/profile; names only.
R9 kernel claim needs kernel test+positive control, else "not proven".
R10 security tests assert `Operation not permitted`, fail if rule removed, no silent skip; mutation-test rules.
R11 docs state limits; no "impossible/invisible/can never"; limits: non-platform same-user env readable, `inject:` plaintext on disk, no secrets in project profile.

**Channels (negative test or documented limit):** `extraRead`/`extraWrite`/`extraWritePrefix`, HOME/TMPDIR/project/agentRoot; dot-dir r+w; symlink/hardlink/rename/missing-dir; source trust project/user/`--file`/stdin/inline; relative/`..`/symlink-out/open-once; env shapes exec/spawn/`--wait`/probe/preflight; `sysctl`/`ps`; artifact leaks.

**Pre-commit (`lib/`):** format-check; analyze; non-integration 0 failed/0 skipped; CRAP max<threshold, no N/A; `grep Process.start|run lib/` explicit env+`includeParentEnvironment: false`; `grep readAsString lib/`: manifest/env reads open-once; dot-dir config bare reads documented; `sbpl` preset/`extraWrite: ~`/project `extraRead: ~/.cube-sandbox` → `tail -12` denies last; profile-text input test with `"`; new source/flag PR: can child read/write? can project set?; mutate rule→unit fails; fixture-string scan 0 matches.

**Pre-merge:** integration real macOS, no security skip; kernel proof no `LEAK`; review items closed/limited; issue/docs agree; CI green exact head; clean review+audit; owner signal.

**Docs same change:** README, docs/config, GOAL, SKILL, `agents_md.dart`, `_usage`, docs-contract pins; no inherited-env claims.