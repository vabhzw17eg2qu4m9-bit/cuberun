# AGENTS.md

cube-sandbox agent rules. Full detail: `docs/security/AGENT_SECURITY_CHECKLIST.md`. Owner explicit signal required for merge/push `main`/tag/release.

**Process:** repro defect before fix; one writer/cwd or worktree, ≤4 agents; hard-timeout probes, kill `claude`/`sandbox-exec`/`expect` orphans; loud skips only; assign issue, keep `in progress`, comment decisions.

**Checks:** every `lib/`/`bin/` change runs the consolidated 1–163 checks in `docs/security/AGENT_SECURITY_CHECKLIST.md`; current failures are merge blockers.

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

**Pre-commit (`lib/`/`bin/`):** gates 137–144 (format/analyze/non-integration 0 failed+0 skipped/CRAP max<threshold+0 N/A/integration 0 security skips/kernel proof no LEAK/hook wired/CI exact head); checks 1–13 child env (3 explicit env as code, 4 null refused); 49–55 profile text (forbidden chars+control chars, denies last, absolute paths, no `/`/`~`/`/Users` grants); 130–136 tests (guard mutation, `Operation not permitted`+positive control, reachable arms, loud skips, sibling tests, no bad interpolation, limit pins); fixture-string scan 0 matches.

**Pre-merge:** 141 integration real macOS 0 security skips; 142 kernel proof no unexpected LEAK (known limits documented/pinned/owner-ruled); 144 CI green exact head; 145–149 docs (no forbidden overclaim words, pinned limits on all surfaces, code/issue agreement, unproven marked, open channels documented); 133 loud skips only; owner explicit signal.

**Docs same change:** README, docs/config, GOAL, SKILL, `agents_md.dart`, `_usage`, docs-contract pins; no inherited-env claims.