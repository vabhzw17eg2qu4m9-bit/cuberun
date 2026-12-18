---
name: cube-sandbox-config
description: >
  Configure, author and validate cube-sandbox harness profiles — the strict
  YAML manifests (.cube-sandbox/<name>.yaml, ~/.cube-sandbox/<name>.yaml) that
  define kernel-confined launches of AI harnesses. Covers locating or
  creating a profile, validating it with cube-sandbox sbpl/show, launching
  with cube-sandbox launch, probing the boundary with cube-sandbox probe, adding
  --use-* service grants or per-run --folders folder groups
  (~/.cube-sandbox/folders.yaml), and the E10 blocklist (~/.ssh, ~/.gnupg,
  ~/Library/Keychains are ungrantable). Use when asked to sandbox a
  harness, add/change a cube-sandbox profile or its grants, or debug a
  profile that fails to parse or launch.
when_to_use: Creating, editing, validating or launching cube-sandbox profiles
  (.cube-sandbox/*.yaml) — scaffolding a new confined harness, adding folder
  grants or --use-* services, checking why a manifest is rejected, or
  verifying the sandbox boundary — never for running an already-good
  profile (just `cube-sandbox launch <name>`).
argument-hint: "[profile name or task, e.g. 'confine myagent with rw ~/.cache/myagent']"
allowed-tools:
  - read
  - write
  - edit
  - ls
  - bash
user-invocable: true
disable-model-invocation: false
---

# cube-sandbox profile configuration

You are configuring kernel-confinement profiles for `cube-sandbox`, the
sandbox-exec launcher. The manifest is the source of truth; the strict
parser is the law. Full reference: `docs/config.md` in the cube-sandbox repo.

## Hard rules

1. **Never invent keys.** Only: `apiVersion` (`cube-sandbox/v1`), `kind`
   (`Harness`), `metadata.name` (`^[a-z][a-z0-9-]*$`),
   `metadata.description`, and `spec.command` / `agentRoot` /
   `agentRootEnv` / `widenToDotParent` / `extraRead` / `extraWrite` /
   `env` (only `pass`/`inject`) / `network` (`open` only). An unknown key at ANY level is a hard
   `ConfigException` naming the YAML path (exit 2) — never ignored.
2. **Paths are absolute or `~/`-prefixed**, no `..` segments, no
   trailing `/`, no quotes/newlines. `command` is a string or argv
   list — there is no shell, so no quoting or `$VAR` expansion.
3. **Respect the E10 blocklist.** `~/.ssh`, `~/.gnupg`,
   `~/Library/Keychains` (+ `/private` spellings) cannot appear in
   `agentRoot`, `extraRead`, `extraWrite` or `--use-*`: manifest paths
   and `CUBE_SANDBOX_EXTRA_WRITE` are rejected outright (exit 2). Do not
   work around this; ssh remotes failing auth under confinement is the
   designed outcome.
4. **Validate after every edit.** `cube-sandbox sbpl` is the parse check.
   A broken manifest must be caught by you, not at launch time.
5. **Grants come from the user's request.** Add only the folders the
   user asked for; report exactly what you widened.
6. **The dot-dir is off-limits in-sandbox — unless a grant covers it.**
   `<proj>/.cube-sandbox` and `~/.cube-sandbox` are write- AND
   read-denied by path under
   confinement (issue #214 AC14 — last-match-wins path-based denies); a
   declared grant that covers the dot-dir (equals or ancestors it —
   manifest, `--use-*`, folders, env knob) SUPPRESSES the denies for that
   path (owner ruling: what the permissions say is what holds); a
   deeper-only grant does not cover the parent.
   `extraRead` or a HOME read grant does
   not expose an uncovered env dot-dir, though a hardlink alias or
   ancestor rename can route around a path-based deny — a documented
   limit). A confined
   git operation that
   changes TRACKED files under `<proj>/.cube-sandbox/`, or nested
   cube-sandbox staging, fails with EPERM by design — do such operations
   on the host, never inside the profile.

## Workflow

1. **Locate.** `cube-sandbox list` — presets (`claude`, `claude-desktop`,
   `fa`, `omp`, `pi`) plus
   project `.cube-sandbox/<name>.yaml` and user `~/.cube-sandbox/<name>.yaml`.
   Resolution precedence: `--yaml` (inline/stdin) > `--file` >
   project > user > preset. The filename stem is the profile id.
2. **Author.** Prefer scaffolding, then edit:
   ```sh
   cube-sandbox new <name> --command <cmd> --agent-root ~/.<name>
   ```
   It writes `.cube-sandbox/<name>.yaml` (refuses to overwrite) and
   round-trip-verifies the scaffold. Or write the manifest by hand from
   the schema in `docs/config.md` — then validate (step 3).
3. **Validate.**
   ```sh
   cube-sandbox sbpl <name>                          # parse + emit exact kernel profile
   cube-sandbox sbpl <name> --file <path>.yaml       # validate a file in place
   cube-sandbox sbpl <name> --folders <group,…>      # validate WITH the per-run selection
   cube-sandbox show <name>                          # resolved rw / ro / denied banner
   cube-sandbox show <name> --folders <group,…>      # dry-run the widened grants
   ```
   Parse errors name the YAML path (`<file>.spec.command: …`); fix the
   named key, re-run until `sbpl` prints a profile cleanly.
4. **Launch.**
   ```sh
   cube-sandbox launch <name>                  # profile's own command
   cube-sandbox launch <name> -- <cmd…>        # any command under the same boundary
   cube-sandbox launch --use-github <name>     # service grants BEFORE the profile
   cube-sandbox launch omp --resume <id>       # args AFTER the profile go to the harness
   ```
   Launch is spawn-and-exit for headless callers: cube-sandbox exits 0
   once the confined harness is running (exit = spawn status; 126 =
   fail-closed, nothing ran) and the harness keeps running confined on
   its own. From a TERMINAL the launcher instead exec's into the
   confined harness (issue #113): zero resident launcher, the harness
   IS the shell's foreground job, and its exit code and signal deaths
   surface natively — so TUIs keep raw mode (issue #81). `--wait`
   (before the profile) keeps the blocking parent shape verbatim as
   the opt-in (signal n ⇒ 128+n); `--spawn-exit` selects the same
   shape as the default in both worlds. Per-launch argv after the
   profile (`--session` uuids, `-e` args) never changes the staged
   profile key.
5. **Cache semantics (rebuild is automatic).** Launches stage
   `.cube-sandbox/cache/harness-<key10>.sb`; any manifest edit ⇒ a new
   key10 ⇒ the NEXT launch rebuilds and runs the current configuration —
   never a stale profile. Warnings you may see: `cache provenance
   refreshed` (the same key was re-staged from a changed source) and
   `same-stem profile shadowed` (another `<stem>.yaml` exists with
   DIFFERENT content — the `source :` banner line names the winner; edit
   the winning file or remove the stale copy). `cube-sandbox clean` wipes
   the project's staged cache — run it BETWEEN sessions (no launch-time
   GC: several keys may be live at once); the next launch re-stages.
6. **Probe.** `cube-sandbox probe <name>` self-checks the boundary FROM
   INSIDE the profile (writes outside grants denied, project rw works,
   network open). Exit `0` = confined and working; `1` = broken — do
   not hand back a profile that fails probe.
7. **Service grants.** Add `--use-github` (ro `~/.config/gh`,
   `~/.gitconfig`), `--use-gitlab` (ro `~/.config/glab`,
   `~/.gitconfig`, dedups), `--use-nvm` (ro `~/.nvm`), `--use-uv`
   (rw `~/.cache/uv`, `~/.local/share/uv`) at run time:
   `cube-sandbox launch --use-github <name>` (options precede the
   profile). Flags union + dedup; unknown
   ones fail loudly listing the catalog. Custom `--use-<name>` ids need
   NO code: define them in `~/.cube-sandbox/services.yaml` (strict
   schema, file:line errors; the built-in catalog wins on name
   collision; blocklisted reads honored + loud, blocklisted writes
   rejected) — dry-run with `cube-sandbox show <name> --use-<custom>`.
   The in-box manual `~/.cube-sandbox/AGENTS.md` documents the whole
   dot-dir; `cube-sandbox init --force` refreshes it. To make grants
   permanent for a profile, put the folders in `extraRead`/`extraWrite`
   instead.
8. **Folder groups (per-run).** ONE user-level file
   `~/.cube-sandbox/folders.yaml` holds NAMED `read:`/`write:` folder
   groups (`apiVersion: cube-sandbox/v1`, group names
   `[a-z0-9][a-z0-9-]*`). A run selects them explicitly:
   `cube-sandbox launch --folders projectA,projectB <name>`
   (repeatable, accumulates; also on `show`/`sbpl`/`probe` — dry-run
   the widened grants there first). The file is never read without the
   flag; unknown group or missing file is a loud exit 2; token-shape
   errors exit 64. Blocklist per direction (rule 3): a group's
   `write:` hitting a blocklisted root is rejected; a `read:` hit is
   honored with a loud ⚠ banner. The selection changes the staged
   profile key, so the next launch rebuilds.
9. **Env (default-deny).** The child's environment is default-deny: it
   receives only the pinned base set present on the host plus explicit
   grants — nothing else is forwarded. A profile may forward host
   variables with `spec.env.pass:` (`SANDBOX_NAME: HOST_NAME`; shorthand
   list accepted) and literals with `spec.env.inject:`. Reusable env sets
   live in `~/.cube-sandbox/env/` (one file = one set, set name = file
   stem; keys `apiVersion`/`description`/`pass`/`inject` only) and are
   selected with `--use-env` (repeatable, comma-separated set names or
   `.yaml` paths): `cube-sandbox launch --use-env anthropic <name>`. A
   project profile may NOT carry `pass:` — its keys arrive ONLY via
   `--use-env`; a path item's `pass:` is honored only OUTSIDE every write
   grant, while a set or `user` manifest inside the trusted
   `~/.cube-sandbox` dot-dir is honored even under a broad write grant
   (issue #214 invariant 7: the AC14 SBPL dot-dir denies — write- AND
   read-denies — are path-based and ride last under broad grants
   (kernel-pinned), so `extraRead`/HOME grants do not expose the env
   dot-dir; a realpath escaping the
   dot-dir is refused). The same trust rule covers `agentRootEnv` (issue #214 AC11): it
   is auto-passed ONLY from a trusted source (user dot-dir file, inline
   manifest) — a project profile's `agentRootEnv` is ignored with a
   names-only stderr note, and no `pass:`/`inject:` entry from any source
   may target its name (exit 2). Env names/values never touch the staged
   profile key.
   Recommended operator workflow (issue #214): scrub secret-shaped
   values OUT of the ambient/user environment yourself — the child env is
   never inherited, so secrets left there are dead weight. Declare the
   values sandboxed programs need ONLY in the env files cube-sandbox
   explicitly uses (`~/.cube-sandbox/env/*.yaml` via `--use-env`) or in a
   manifest `spec.env`: `inject:` literals for secrets that must come from
   env files, `pass:` only for host variables the operator intentionally
   leaves. A clean ambient env means the migration warning does not print
   (it fires only when a launch drops secret-shaped names).
   Known limit (`--wait`, issue #214): the blocking shape keeps the launcher
   resident, and its environ must carry the host variables `pass:` resolves;
   the `probe` verb likewise keeps the launcher resident while its
   diagnostic children run. On hosts where `sysctl(KERN_PROCARGS2)` returns
   the environ of a non-platform ancestor the confined child can read that
   launcher environ.
   The default shapes leave no resident launcher environ; a clean
   launcher env mitigates the limit — nothing secret-shaped remains
   resident to read. For an untrusted harness with a NOT-clean ambient
   env, launch without `--wait` or accept the limit.
   Known limits (issue #214, stated as limits — not promises): the kernel
   boundary does not isolate process environ between same-user processes
   — a confined child can read the environment of other non-platform
   processes of the same user (kernel-pinned between two confined
   children); `inject:` values are plain text on disk (host-side readers
   of the env file/manifest read the literal); secrets must NOT be in a
   project profile — project profiles are untrusted and the project dir
   is rw, so the confined child can read project files (the trust refusal
   stops `pass:`/`agentRootEnv` escalation, not readability).
10. **Report.** File touched, keys changed, grants added (rw vs ro),
   `sbpl` + `probe` results, and how to launch.
