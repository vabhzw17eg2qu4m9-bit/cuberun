# cube-sandbox

[![CI](https://github.com/vabhzw17eg2qu4m9-bit/cuberun/actions/workflows/ci.yml/badge.svg)](https://github.com/vabhzw17eg2qu4m9-bit/cuberun/actions/workflows/ci.yml)
[![release](https://img.shields.io/github/v/release/vabhzw17eg2qu4m9-bit/cuberun)](https://github.com/vabhzw17eg2qu4m9-bit/cuberun/releases/latest)
![tests](.badges/tests.svg)
![coverage](.badges/coverage.svg)
![crap4dart](.badges/crap4dart.svg)

**Every launch of a supported AI harness on this machine (pi / omp / fa)
becomes kernel-confined by default.**

One compiled Dart binary, `cube-sandbox <harness>`, wraps the harness's entire
process tree in a Layer-0 `sandbox-exec` profile resolved from a strict
yaml manifest — builtin tools, spawned shells, MCP servers, everything
the harness ever does is born inside the kernel boundary. Extensions
cannot do this (they load after the agent starts); the launcher is the
only seam that confines everything.

```
cube-sandbox launch pi                     # launch pi confined — tty: exec (zero resident
                                           # launcher, the harness IS the foreground job);
                                           # headless: spawn-and-exit (#53)
cube-sandbox launch --wait pi              # spawn + wait — keep the blocking parent,
                                           # forward the harness's exit code
cube-sandbox launch --spawn-exit pi        # same shape as the default — exec on a tty,
                                           # spawn-and-exit headless
cube-sandbox launch --use-github pi        # + gh config/git identity (read-only)
cube-sandbox launch omp --resume <id>      # args after the profile go to the harness
cube-sandbox launch fa -- git status       # confine an arbitrary command
cube-sandbox list                       # presets + project + user profiles
cube-sandbox show pi                    # rw/ro/denied banner
cube-sandbox sbpl pi                    # exact deterministic profile text
cube-sandbox new myh --command myh --agent-root ~/.myh
cube-sandbox probe pi                   # self-checks FROM INSIDE the profile
cube-sandbox clean                      # wipe <cwd>/.cube-sandbox/cache (run between sessions)
```

## Confinement model (Layer 0)

- **Writes deny-by-default** — allowed only for: the project dir, the
  harness state root, `realpath($TMPDIR)`, `CUBE_SANDBOX_EXTRA_WRITE`
  and folder groups (`--folders`) write grants, `/dev/null`, `/dev/fd`.
- **Dot-dir carve-out (issue #214 AC14)** — the project dir is rw, but
  `<proj>/.cube-sandbox` and `~/.cube-sandbox` are write- AND
  read-DENIED by path: the deny rules ride LAST (Seatbelt is
  last-match-wins) on both the as-typed path and its realpath, in both
  macOS spellings — the carve-out holds for any dot-dir path NOT covered
  by a declared grant. **Owner ruling: a declared grant (manifest,
  `--use-*` service, folder group, env knob) that covers a dot-dir path
  (equals it or is its ancestor) SUPPRESSES that path's denies — what the
  permissions say is what holds, no exceptions.** A deeper-only grant
  (`~/.cube-sandbox/env`) does not cover the parent — the parent deny
  stays, and a symlink swap is denied too. These are
  PATH-based denies: under the path model an uncovered dot-dir is not
  exposed by any `extraRead`, HOME read grant or rw grant (the env files
  are read host-side
  before staging, so the child needs no dot-dir reads) — but a hardlink
  alias or an ancestor rename can route around a path-based deny; that is
  a documented limit, not a closed channel (docs/config.md, "Dot-dir
  carve-out limits"). The launcher stages the cache on the
  HOST, outside the boundary.
- **Reads of user data denied** — curated deny roots (`/Users`,
  `/private/var`, `/Volumes`, `/Network`, `/home`, `/net`, BOTH macOS
  spellings) with metadata re-allows so path resolution lives; system
  dirs stay readable (a blanket `(deny file-read*)` makes the SBPL
  compiler abort — that is a platform fact, not a choice).
- **Network open at Layer 0** — deliberate: SBPL remote filters accept
  IP literals only while LLM endpoints sit on rotating CDN IPs.
  Per-task denies are the inner cubes' job (two-layer model).
- **Fail-closed** — missing/rejecting backend means the command does NOT
  run unconfined: exit 126 + diagnostic.
- **Exec (tty) / spawn-and-exit (headless)** — from a terminal (issue
  #113), `launch` exec's into the confined harness (`sandbox-exec →
  harness`): cube-sandbox replaces itself — **zero resident launcher
  processes, the harness IS the shell's foreground job** — and its
  exit code and signal deaths (n ⇒ 128+n via the shell) surface
  natively. For headless callers, `launch` exits 0 once the confined
  harness is running (spawn-and-exit, #53 verbatim; the exit code is
  the spawn status, not the harness's). `--wait` keeps the blocking
  parent shape verbatim as the opt-in: spawn + wait, forwarding the
  harness's code. **Automation note (vs v0.3.1):** tty-attached
  automation that needs fire-and-forget for a NON-interactive command
  should run launch with stdin redirected from /dev/null (headless
  shape); from a terminal, `--spawn-exit` now execs (works —
  previously the harness died with `setRawMode EIO` because the shell
  reclaimed the tty).
- **Terminal inheritance on every launch path** — the spawn is
  byte-identical whether the profile was freshly staged, cache-hit, or
  rebuilt after an edit: caller's stdio, no detach, no new session, no
  re-parenting. The profile itself never names tty devices and never
  denies raw-mode ioctls — `(allow default)` covers them, and the
  byte-level audit tests pin that. Equivalence is asserted by tests
  (`CUBE_SANDBOX_SPAWN_LOG` records each spawn) and the manual repro
  below, not assumed from source shape.
- **Signal faithfulness** — on a tty launch (exec), the harness IS the
  foreground job: a signal death n surfaces natively through the shell
  (`128 + n`), and Ctrl-C reaches the harness directly. Under `--wait`
  (spawn + wait), a child killed by signal n makes the launcher exit
  `128 + n`; a Ctrl-C on a real terminal reaches the harness, and the
  launcher ignores its own copy of the SIGINT so the harness's death —
  not cube-sandbox's — is what surfaces. The same hold covers headless
  `--wait`: an explicit SIGINT to the launcher pid itself is ignored
  until the harness exits (deliberate E6 tradeoff); the harness still
  receives its own signals untouched.
- **Grants, never gates** — cube-sandbox never inspects, allows or forbids
  commands; the kernel folder boundary is the only gate.

## Profiles

```yaml
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: pi
spec:
  command: pi              # string or argv list
  agentRoot: ~/.pi/agent   # state root (rw)
  agentRootEnv: PI_CODING_AGENT_DIR
  widenToDotParent: true   # ~/.pi/agent -> ~/.pi
  extraRead: []            # read-only grants
  extraWrite: []           # read-write grants
  extraWritePrefix: []     # read-write prefix grants (file + its siblings)
  network: open            # v1: open only
```

Strict parse: any unknown key at any level fails naming the YAML path.
Resolution: `--file` > `<cwd>/.cube-sandbox/<name>.yaml` > `~/.cube-sandbox/` >
preset. Built-in presets: `claude` (`~/.claude`, `CLAUDE_CONFIG_DIR`
override, `(prefix ~/.claude.json)` covering the config file plus its
atomic-write siblings, plus `(prefix /tmp/claude)` for the per-uid
staging dir it mkdirs at startup), `claude-desktop`
(Claude.app argv with `--no-sandbox`, `~/Library/Application Support/Claude`,
logs + caches), `fa` (`~/.fah`), `omp` (`~/.omp`), `pi` (`~/.pi`,
widened) — parsed by the same parser as user files.

## Profile cache (rebuild, provenance, clean)

Every launch re-resolves the manifest and re-emits the profile; staged
files are content-addressed (`key10` = first 10 hex of md5 of the profile
text), so **any change to the resolved configuration ⇒ a different key10 ⇒
the next launch runs the current configuration** — a stale `.sb` is not
picked when the source that produced it changed (the key is the profile
text's own md5).

**What the key sees (rebuilds) vs never sees (no rebuild):** key10 is a
pure function of the emitted profile — the manifest spec fields, the
`--use-*` service flags (built-in and `services.yaml` selections), the
`CUBE_SANDBOX_EXTRA_READ` / `_WRITE` env
knobs, the selected folder groups (names + their resolved entries), and
`realpath($TMPDIR)`. Env VALUES never enter the profile text — `key10`
is independent of env: env rides the launch, not the key. The `.src`
stamp is different: its env component records the pass/inject KEY names
(with their winning HOST names) and the selected env-set names + file
paths — names, never values — so an env selection change is
provenance-visible even under a fixed key. Alternating `--use-env` sets
flips the `.src` stamp on every launch (accepted churn, like alternating
`--folders`/`--use-*`; the `.sb` itself never changes).
Per-launch volatile argv — `--session`
uuids, `-e` extension args, anything after the profile name — rides the
harness's argv verbatim and **never changes the key**: identical config +
different session id ⇒ same `key10`, no rewrite, no warning.

Each staged `harness-<key10>.sb` keeps a `.src` provenance stamp beside it (a
fingerprint of the resolved source document); if the same key is ever
re-staged from a changed source, launch says so loudly:

```
⚠  cache provenance refreshed for harness-<key10>.sb (was staged from: …)
```

If the same profile stem exists in more than one resolution location
(project `.cube-sandbox/` and user `~/.cube-sandbox/`) with **differing**
content, `launch`/`show`/`sbpl` print a shadow warning naming the losing
copy — the banner `source :` line always names the file that actually
launches. Identical copies are not noise.

`cube-sandbox clean` deletes `<cwd>/.cube-sandbox/cache/` (every staged
profile + stamp). **Run it between sessions**: different `--use-*` sets
legitimately keep several keys live at once, so there is deliberately no
launch-time GC — the next launch simply re-stages what it needs. An
unreadable or corrupt cache file is rebuilt in place (atomic rename),
never crashes the launch and never lets the harness run unconfined
(fail-closed 126 is the floor).

## Service grants (`--use-*`)

Services GRANT FOLDERS; they never forbid commands — a confined `gh` or
`glab` simply cannot reach anything outside the union of grants.

- `--use-github` — ro `~/.config/gh`, `~/.gitconfig`
- `--use-gitlab` — ro `~/.config/glab`, `~/.gitconfig` (dedups)
- `--use-nvm` — ro `~/.nvm` (any installed node works)
- `--use-uv` — rw `~/.cache/uv`, `~/.local/share/uv` (uv-managed Python)

Unknown `--use-x` fails closed listing the catalog. **Never grantable**:
`~/.ssh`, `~/.gnupg`, `~/Library/Keychains` — rejected from every
declarative source (asserted by REG byte-scans). The operator escape hatches are the human-typed
`CUBE_SANDBOX_EXTRA_READ` env knob and a blocklisted folder-group
`read:` — both honored, never silent (loud ⚠ banner).

### Custom service profiles (`services.yaml`)

New `--use-<name>` ids need no code or rebuild: define them in
`~/.cube-sandbox/services.yaml` (issue #204) and use them immediately —
pure data, like `<name>.yaml` profiles:

```yaml
# ~/.cube-sandbox/services.yaml
apiVersion: cube-sandbox/v1
services:
  scratch:
    description: rw scratch for data jobs
    read: [~/shared/notes]        # ro grants
    write: [~/work/scratch]       # rw grants
    env:                          # inject-only overlay for the child
      SCRATCH_HOST: localhost
```

```sh
cube-sandbox show pi --use-scratch        # dry-run: banner shows the grants
cube-sandbox launch --use-scratch pi      # use it
```

Strict schema (unknown key, bad name, unsafe path, non-scalar env value
⇒ exit 2 naming the file AND line); names match `[a-z0-9][a-z0-9-]*`;
env names match `[A-Za-z_][A-Za-z0-9_]*` with scalar values (a service
`env:` is inject-only — it adds literals, it never forwards host
variables; see Env forwarding below). **The
built-in catalog wins on name collision** — an entry named `github` is
ignored. Custom and built-in flags union (grants stay additive-only),
ride the same merge stage (manifest → services → folder groups → env
knobs), and change the emitted profile ⇒ a new `key10` ⇒ the next launch
rebuilds (the `.src` stamp names the selected profiles; env VALUES never
enter the profile text or stamps). The file is read only when a run
names a non-built-in `--use-*` id. A blocklisted `write:` is rejected;
a blocklisted `read:` is honored, never silent.

The generated agent manual `~/.cube-sandbox/AGENTS.md` documents this
dot-dir end to end (layout, profiles, services.yaml, folders.yaml,
safety). `cube-sandbox init [--force]` (re)writes it: write-if-missing
by default; `--force` is the only overwrite seam; any verb that resolves
the user dot-dir ensures it exists.

**Git remotes under confinement**: **https** remotes work for public
repos as-is; **private** https remotes need `--use-github` so the gh
token and `~/.gitconfig` are readable — without it a private clone fails
with the remote's auth error (the desired failure mode, E11). **ssh**
remotes deliberately fail: `~/.ssh` is ungrantable (E10 — key material
stays out of every profile by construction), so a confined
`git@github.com:…` remote is a loud auth failure, never a silent grant.

**Known limit (issue #214 AC14/EC12)**: a confined git operation that
changes TRACKED files under `<proj>/.cube-sandbox/` (e.g. a checkout
rewriting a tracked dot-dir file) fails with EPERM — the path-based
dot-dir deny wins over the run's grants — and nested cube-sandbox staging (a launcher run
from inside a confined sandbox) fails with EPERM as well. The operator
does such operations on the host, never inside the profile.

## Folder groups (`--folders`)

One user-level file of NAMED read/write folder-grant groups; each run
explicitly selects the groups it needs. The master manifest is never
edited, grants stay additive-only, and the file is never read without
the flag:

```yaml
# ~/.cube-sandbox/folders.yaml
apiVersion: cube-sandbox/v1
groups:
  projectA:
    write: [~/work/projectA]
  projectB:
    write: [~/work/projectB, /Volumes/data/projB]
    read: [~/Library/Caches/big-model]
```

```sh
cube-sandbox launch --use-github --folders projectB pi   # one group
cube-sandbox launch --folders projectA,projectB pi       # many groups, unioned
cube-sandbox show --folders projectB pi                  # dry-run: banner shows the widened grants
```

The schema is strict (unknown key, bad group name, unsafe path ⇒ exit 2
naming file + YAML path); group names match `[a-z0-9][a-z0-9-]*`; each
group carries optional `read:` / `write:` lists of absolute or
`~/`-rooted paths. The flag is repeatable and comma lists accumulate;
selections union per direction and merge into the profile
manifest → `--use-*` services → folder groups → env knobs (first
occurrence wins). Any selected entry changes the emitted text ⇒ new
`key10` ⇒ the next launch rebuilds (and the `.src` provenance stamp
names the selected groups). Blocklist per direction: a `write:` touching
`~/.ssh` / `~/.gnupg` / `~/Library/Keychains` is rejected (exit 2); a
`read:` hit is honored, never silent — a loud ⚠ banner warning prints on
every launch. Available on `launch` / `show` / `sbpl` / `probe`.

## Env forwarding (default-deny, issue #214)

The confined child's environment is default-deny: it receives ONLY the
pinned base set present on the host (`PATH`, `HOME`, `TMPDIR`, `PWD`,
`USER`, `LOGNAME`, `SHELL`, `LANG`/`LC_*`, `TZ`, `TERM`, `COLORTERM`,
`TERMINFO`, `TERMINFO_DIRS` — an absent base key is omitted, never
synthesized), the explicitly passed variables, and config-declared
injects — every other launcher variable is not forwarded, and no flag
re-enables full inheritance.

`pass:` maps `SANDBOX_NAME: HOST_NAME` (rename or identity; shorthand
`pass: [FOO]` accepted); `inject:` sets literal values. A HOST variable
absent on the host means the sandbox name does not exist in the child —
never an empty string. `inject:` may set `TZ`/`TERM`/`COLORTERM`/`LANG`/
`LC_*` (replacing the host value); other base keys are rejected (exit 2).

```yaml
spec:
  env:
    pass:                      # SANDBOX_NAME: HOST_NAME
      API_KEY: ANTHROPIC_API_KEY
    inject:                    # NAME: literal value
      SCRATCH_HOST: localhost
```

Reusable env sets live in `~/.cube-sandbox/env/` — one file = one set,
the set name is the file stem — selected with `--use-env` (repeatable,
comma-separated set names or `.yaml` paths). Trust (issue #214
invariant 7): the USER DOT-DIR is trusted for `pass:` — a bare set name
(and any `user` manifest) is honored when its OPENED realpath lies
inside `~/.cube-sandbox`, EVEN under a broad write grant, because the
AC14 SBPL dot-dir denies are path-based and ride last under broad grants
(kernel-pinned by the e2e suite) — and the same rules deny READS, so
`extraRead` and HOME grants do not expose the env files to the confined
child (hardlink-alias / ancestor-rename limits aside, docs/config.md);
the dot-dir is NOT grant-checked like PATH items, and a realpath that
escapes the dot-dir (a symlink out) is still refused (exit 2). A path
item may carry `pass:` only OUTSIDE every write grant, and a project
profile may NOT carry `pass:` at all — its keys arrive ONLY via
`--use-env`):

```yaml
# ~/.cube-sandbox/env/anthropic.yaml
apiVersion: cube-sandbox/v1
pass:
  API_KEY: ANTHROPIC_API_KEY   # SANDBOX_NAME: HOST_NAME
inject:
  SCRATCH_HOST: localhost      # NAME: literal value
```

```sh
cube-sandbox launch --use-env anthropic pi   # child: base set + API_KEY + SCRATCH_HOST
```

Collision chain for one sandbox name (earliest wins, sorted set-name
order — argument order never matters): `--use-env` > `services.yaml` >
manifest; the winner is FINAL (an absent host variable means the name
does not exist, no fall-back). Env names and values never enter the
profile text or `key10`, and all three launch shapes produce the
identical child environment.

**Recommended operator workflow (issue #214)**: scrub secret-shaped
values OUT of the ambient/user environment yourself — the child env is
never inherited, so secrets left there are dead weight. Declare the
values sandboxed programs need ONLY in the env files cube-sandbox
explicitly uses (`~/.cube-sandbox/env/*.yaml`, selected with `--use-env`
by name or path) or in a manifest `spec.env`. Secrets that must come
from env files use `inject:` literals; keep `pass:` for host variables
the operator intentionally leaves in place. When the ambient env is
clean of secret-shaped names, the migration warning does not print (it
fires only when a launch drops secret-shaped names).

**Known limit (`--wait`, issue #214)**: the blocking `--wait` shape keeps
the launcher RESIDENT for the whole run, and that launcher environ must
carry the host variables the `pass:` mechanism resolves. The `probe` verb
keeps the launcher resident too while its diagnostic children run, so the
same limit applies there. On hosts where
`sysctl(KERN_PROCARGS2)` returns the environ of a non-platform ancestor,
the confined child can read that resident launcher environ — i.e. the host
variables it passes. The default shapes leave nothing resident to read:
headless launch is gone at spawn, and from a terminal the exec shape
replaces the launcher image. A clean launcher env mitigates this limit —
nothing secret-shaped remains resident to read — but if the ambient env
is NOT clean, still avoid `--wait` for an untrusted harness; the child's
OWN environment is default-deny on every shape.

**Known limits (issue #214, stated as limits — not promises)**:

- **Same-user env read** — the kernel boundary does not isolate process
  environ between same-user processes: a confined child can read the
  environment of other non-platform processes of the same user
  (`sysctl(KERN_PROCARGS2)`; kernel-pinned between two confined children
  by E2E-13c — a resident `--wait` launcher is one such target; platform
  processes like launchd refuse the read). A clean ambient env mitigates
  this; for an untrusted harness still launch without `--wait`.
- **`inject:` values are plain text on disk** — an `inject:` literal
  lives as text in the env file or manifest. The dot-dir carve-out keeps
  the CONFINED child away from the user dot-dir UNLESS a declared grant
  covers the dot-dir (owner ruling: covered path denies are suppressed),
  but anything that can read that file on the HOST reads the literal
  too.
- **Secrets must NOT be in a project profile** — a project profile is
  untrusted (no `pass:`, no `agentRootEnv`) and the project dir is rw:
  the confined child can read project files, and the trust refusal stops
  `pass:`/`agentRootEnv` escalation, not readability. Project keys arrive
  ONLY via `--use-env`.

**`agentRootEnv` trust (issue #214 AC11)**: the variable is auto-passed
ONLY from trusted sources — built-in presets, user dot-dir files, inline
`--yaml` and TTY stdin. From a project profile, piped stdin, or a
`--file` lying under a write grant it is IGNORED (the state root stays
the manifest `agentRoot`) and launch prints ONE names-only stderr note.
The name is RESERVED: no `pass:`/`inject:` entry from any source may
target it (exit 2).

## Env knobs

- `CUBE_SANDBOX_EXTRA_READ` — colon-separated read-only grants (`~` ok)
- `CUBE_SANDBOX_EXTRA_WRITE` — colon-separated read-write grants; blocklisted
  paths are rejected outright
- `CUBE_SANDBOX_SPAWN_LOG` — path; each `launch` appends one JSON line
  describing the spawn (`backend` / `argv` / `mode` / `wait`). Diagnostics
  for terminal-control issues: every launch path must produce an identical
  record for identical arguments. A broken path never fails a launch.

## Interactive TUIs & terminal control (issues #81, #113)

TUI harnesses need raw-mode terminal input (`tcsetattr` on the tty). The
launcher's contract, enforced on **every** launch path (fresh build,
cache hit, rebuild-after-edit; exec, spawn-and-exit and `--wait`):

1. **Inherited stdio** — the harness gets the caller's stdin/stdout/stderr
   (`ProcessStartMode.inheritStdio`, no detach, no new session, no
   re-parenting). Asserted by IT tests via `CUBE_SANDBOX_SPAWN_LOG`.
2. **Foreground continuity** — from a terminal, the exec shape (issue
   #113) makes the harness itself the shell's foreground job — zero
   resident launcher — so the shell's job control never hands the tty
   away from under the harness. Headless callers keep spawn-and-exit
   (#53): the parent leaves immediately, the kernel keeps the boundary.
3. **No tty rules in the profile** — the emitted SBPL never names
   `/dev/tty*`, never denies ioctls; raw mode needs **zero** grants, and
   grant-widening for terminal trouble would only weaken confinement.

**Manual repro / verification (needs a real terminal — CI has no tty):**
in a terminal, run the reporter's scenario in all three states and confirm
the TUI (or `stty raw -echo`) works each time:

```
cube-sandbox clean                                                  # state 1: cold cache
CUBE_SANDBOX_SPAWN_LOG=/tmp/spawn.jsonl cube-sandbox launch <profile> \
  -e extensions/pi-pi.ts --session 01a0be35-369a-76ea-9cde-c4b2d48cc79c
CUBE_SANDBOX_SPAWN_LOG=/tmp/spawn.jsonl cube-sandbox launch <profile> \
  -e extensions/pi-pi.ts --session 01a0be35-369a-76ea-9cde-c4b2d48cc79c
                                                                    # state 2: cache-hit, IDENTICAL args
cube-sandbox launch <profile> --session <different-uuid>            # C2: same profile key, no warning
# edit the manifest (e.g. widen extraWrite), then relaunch          # state 3: rebuild
cat /tmp/spawn.jsonl                                                # states 1+2: byte-identical records
```

Expected: the harness reaches its TUI with no `setRawMode EIO`; state 2
shows the same `profile <key10>` as state 1 and no warnings; state 3
rebundles under a new key only if a pinned emit input changed; the spawn
log records byte-identical spawns for identical arguments. If raw mode
still fails, capture the spawn log plus `ps -o pid,ppid,pgid,tpgid,stat,tt
-p <harness-pid>` — a background/orphaned state (`tpgid != pgid`) points
at the outer environment (SSH without pty, nested sandbox, wrapper), not
at the profile.

## Exit codes

`0` ok — for `launch` headless, spawn success: the confined harness is
running and outlives the launcher (spawn-and-exit) · from a terminal
(exec: cube-sandbox has replaced itself with the harness) or under
`launch --wait`, the harness's own code (signal n ⇒ 128+n — natively
via the shell when exec'd, forwarded by the launcher under `--wait`) ·
`1` probe failure · `2` config error · `64` usage · `126` fail-closed
(backend missing/rejecting).

## Docs & agent skill

- Full manifest reference (schema, precedence, grants, E10): [docs/config.md](docs/config.md)
- Agent skill — author, validate, launch and probe profiles: [skills/cube-sandbox-config/SKILL.md](skills/cube-sandbox-config/SKILL.md)
- Install: `cp -r skills/cube-sandbox-config ~/.pi/agent/skills/` (same for `~/.omp/agent/skills/`)

## Development

```sh
just test          # UT + IT + REG (no kernel sandbox needed)
just integration   # E2E: probe battery, git/gh matrices, harness suites
just build         # single static binary
```

CI (`.github/workflows/ci.yml`, macos-15 arm64): `analyze` / `test` /
`integration` / `build` — a red `integration` or `build` blocks merge
even when `test` is green. Harness suites skip with an explicit reason
when provider env is absent — skipped and failed are different colors.

## Install

macOS (Apple Silicon), one line:

```sh
curl -fsSL https://github.com/vabhzw17eg2qu4m9-bit/cuberun/releases/latest/download/install.sh | sh
```

Pinned version (`0.2.0` form also accepted):

```sh
curl -fsSL https://github.com/vabhzw17eg2qu4m9-bit/cuberun/releases/latest/download/install.sh | sh -s -- v0.2.0
```

| Env | Default | Purpose |
| --- | --- | --- |
| `CUBE_SANDBOX_INSTALL_DIR` | `~/.cube-sandbox` | install root (binary at `bin/cube-sandbox`) |
| `CUBE_SANDBOX_VERSION` | latest release | version to install |
| `CUBE_SANDBOX_GITHUB_TOKEN` | unset | optional auth (rate limits / private forks) |
| `CUBE_SANDBOX_DOWNLOAD_BASE` | GitHub Releases | artifact root override (mirrors / tests) |

After installing, the installer runs `cube-sandbox init` so
`~/.cube-sandbox/AGENTS.md` — the generated agent manual for the
dot-dir — exists from the first minute (write-if-missing; never
overwrites a user-owned copy; `cube-sandbox init --force` refreshes).

From source: `just build && cp build/cube-sandbox-macos-arm64 ~/.local/bin/cube-sandbox`
(human/CI action; the agent's own dev cube denies `~/.local/bin`).
