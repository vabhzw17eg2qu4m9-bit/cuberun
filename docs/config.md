# Configuration reference

Everything `cube-sandbox` knows is in one place: a **harness manifest** — a
strict YAML document naming one AI harness launch and the folder grants
of its Layer-0 kernel profile. The same parser reads built-in presets,
project files, user files and scaffolds; there is no second, looser
dialect to drift out of sync.

Source of truth: `lib/src/harness_manifest.dart` (schema), `lib/src/paths.dart`
(path sanitation), `lib/src/resolver.dart` (precedence), `lib/src/runtime.dart`
(grant resolution), `lib/src/service_grants.dart` (`--use-*` catalog),
`lib/src/folder_groups.dart` (`--folders` groups file + selection).

## File locations & resolution precedence

Given `cube-sandbox <verb> <name>`, the profile resolves through a fixed
precedence chain — first hit wins:

1. `--yaml '<text>'` / `--yaml -` (inline text, or stdin read to EOF) — highest
2. `--file <path>`
3. `<cwd>/.cube-sandbox/<name>.yaml` (project)
4. `~/.cube-sandbox/<name>.yaml` (user)
5. built-in preset: `fa` (`~/.fah`), `omp` (`~/.omp`), `pi` (`~/.pi`, widened)

Notes:

- For file sources the **filename stem is the profile id**:
  `.cube-sandbox/acme.yaml` is `cube-sandbox launch acme` even if its
  `metadata.name` says something else — what `cube-sandbox list` shows is
  what launches. `--yaml` has no filename: the profile name keys on
  `metadata.name`. The positional `<name>` is still typed for all
  sources (it names the profile in banners and diagnostics).
- `--yaml` and `--file` are mutually exclusive — giving both fails
  closed: `--yaml and --file: give one, not both` (exit 2), never
  silent precedence. `--yaml -` with empty stdin is likewise a config
  error, and parse errors on inline text name the source
  `<inline yaml>` (no filename exists to point at).
- Precedence chooses WHICH manifest resolves; `--folders` LAYERS extra
  grants over whichever profile resolved (issue #101). The two are
  orthogonal — `--folders` composes with `--file` / `--yaml`, never
  conflicts.
- A total miss fails loudly, listing every location searched and the
  preset ids:
  `profile 'x' not found — looked: --file (none), <cwd>/.cube-sandbox/x.yaml, ~/.cube-sandbox/x.yaml, presets(claude, claude-desktop, fa, omp, pi)`.
- `cube-sandbox list` enumerates presets + project + user files with source
  labels; a file that does not parse lists as
  `<parse error — run to see diagnostic>` and fails loudly when launched.
- Built-in presets are manifest TEXT parsed by the same strict parser —
  zero preset/user drift.

## Launch argv: options precede the profile

`cube-sandbox launch [options] <profile> [args…] [-- <command…>]` — the
positional split is the contract. Every cube-sandbox option (`--file`,
`--yaml`, `--use-*`, `--folders`, `--wait`, `--spawn-exit`) MUST precede
the profile; **everything
after the profile is the harness's argv**, forwarded verbatim (order
preserved, no interpretation — `launch omp --resume <id>` resumes). A
`--file x` typed after the profile is the HARNESS's argument, not
cube-sandbox's. `-- <command…>` keeps its override role: it replaces
the harness command (the tail still appends after it). The boundary
never changes: the emitted SBPL profile is byte-identical with and
without a tail, and `--wait` exit codes propagate unchanged. `show` /
`sbpl` / `probe` / `new` / `list` stay strict: trailing options still
error.

### Exec (tty) / spawn-and-exit (headless) / terminal control (issues #113, #81)

`launch` is spawn-and-exit for HEADLESS callers: resolve → preflight →
stage → banner → spawn `sandbox-exec -f <sb> <command…>` → **exit 0**.
The launcher's exit is the spawn status: `0` once the confined harness
is running, `126` fail-closed (nothing ran unconfined). The harness's
own exit code is neither observed nor waited on. Nothing after spawn
depends on the launcher: confinement is kernel-enforced on the harness
process itself, its inherited stdio fds stay open, the terminal's
Ctrl-C reaches it directly, and the orphaned process reparents to
launchd.

**From a terminal (stdin is a tty) the default is exec (issue #113)**:
`launch` replaces itself with the confined harness (`sandbox-exec →
harness`) — **zero resident launcher processes, the harness IS the
shell's foreground job** — and its exit code and signal deaths (n ⇒
`128 + n` via the shell) surface natively. `--wait` (before the
profile) keeps the blocking parent shape verbatim as the opt-in —
spawn + wait, forwarding the harness's code (signal n ⇒ `128 + n`).
`--spawn-exit` is accepted and selects the same shape as the default
(tty: exec; headless: spawn-and-exit); the two flags are mutually
exclusive (exit 2). **Automation note (vs v0.3.1):** tty-attached
automation that needs fire-and-forget for a NON-interactive command
should run launch with stdin redirected from /dev/null (headless
shape); from a terminal, `--spawn-exit` now execs (works — pre-#113
it handed the tty back to the shell's job control immediately, i.e.
the v0.3.1 raw-mode hazard #81 fixed, and the harness died with
`setRawMode EIO`). In every mode, on every launch path (fresh build,
cache hit, rebuild), the spawn is identical: inherited stdio, no
detach, no new session — and under `--wait` the harness's SIGINT
death is what surfaces, because the launcher ignores its own copy
while waiting (an explicit SIGINT to the launcher pid is ignored
until the harness exits). The profile itself never
names tty devices or denies ioctls (byte-level audit tests pin this);
raw mode needs zero grants. `CUBE_SANDBOX_SPAWN_LOG` (below) records
each spawn so equivalence is observable, not assumed.

## Manifest schema

```yaml
apiVersion: cube-sandbox/v1        # required, exactly "cube-sandbox/v1"
kind: Harness                 # required, exactly "Harness"
metadata:                     # required map
  name: myagent               # required, ^[a-z][a-z0-9-]*$
  description: "…"            # optional string, shown by `cube-sandbox list`
spec:                         # required map
  command: myagent            # required — string OR argv list (below)
  agentRoot: ~/.myagent       # required state root (rw)
  agentRootEnv: MYAGENT_DIR   # optional env var overriding agentRoot
  widenToDotParent: true      # optional bool (default false)
  extraRead:                  # optional list of read-only grants
    - ~/.gitconfig
  extraWrite:                 # optional list of read-write grants
    - ~/.cache/myagent
  extraWritePrefix:           # optional list of read-write prefix grants
    - ~/.claude.json          # covers the file + its ~/.claude.json* siblings
  env:                        # optional default-deny env forwarding (#214)
    pass:                     # SANDBOX_NAME: HOST_NAME (map or shorthand list)
      API_KEY: ANTHROPIC_API_KEY
    inject:                   # NAME: literal value
      SCRATCH_HOST: localhost
  network: open               # optional; "open" is the only value in v1
```

### Every key, exactly

| key | type | required | rules |
| --- | --- | --- | --- |
| `apiVersion` | string | yes | exactly `cube-sandbox/v1` |
| `kind` | string | yes | exactly `Harness` |
| `metadata` | map | yes | only keys `name`, `description` |
| `metadata.name` | string | yes | must match `^[a-z][a-z0-9-]*$` |
| `metadata.description` | string | no | free text; `cube-sandbox list` shows it |
| `spec` | map | yes | only keys listed below |
| `spec.command` | string or list | yes | string → argv `[string]` (must be non-empty). List = argv, exec'd directly — **no shell**, no quoting/interpolation; each entry a non-empty string without NUL; list may not be empty. At launch, the command-line tail (args after the profile) appends AFTER this argv — a string command becomes `[string]` first |
| `spec.agentRoot` | path string | yes | non-empty; absolute or `~/`-prefixed (bare `~` ok); no `"`/newline/CR/NUL; **no `..` segments**; no trailing `/`. Stored lexically, `~` expands at resolve |
| `spec.agentRootEnv` | string | no | env var name `^[A-Za-z_][A-Za-z0-9_]*$`. When set **non-empty** at launch it overrides `agentRoot` (the value is tilde-expanded and sanitized the same way) — honored ONLY from a trusted source (preset, user dot-dir file, inline `--yaml`, TTY stdin); from a project, piped-stdin or under-write-grant `--file` source it is IGNORED (names-only stderr note, `agentRoot` stays the manifest value; issue #214 AC11). The name is RESERVED: no `pass:`/`inject:` entry from any source may target it (exit 2) |
| `spec.widenToDotParent` | bool | no | default `false`. Widens a dot-dir root one level: `~/.pi/agent` → `~/.pi` (skills/themes live next to agent state). Applied once, after any env override |
| `spec.extraRead` | list of paths | no | read-only grants; every entry sanitized like `agentRoot` |
| `spec.extraWrite` | list of paths | no | read-write grants; same sanitation |
| `spec.extraWritePrefix` | list of paths | no | read-write PREFIX grants (issue #139): each entry emits the native SBPL `(prefix ...)` filter — the path itself AND every path sharing its string prefix (e.g. `~/.claude.json` covers the exact file plus the `.claude.json.tmp.<rand>`/`.lock`/`.backup` siblings an atomic writer creates). Same sanitation as `extraWrite`, and the E10 blocklist additionally rejects a prefix that would COVER an ungrantable root (`~/.ss` would take in `~/.ssh`). A prefix grant reads too, with the same scope |
| `spec.env` | map | no | default-deny env forwarding (issue #214): only keys `pass` and `inject`. `pass:` maps `SANDBOX_NAME: HOST_NAME` (identity when equal; shorthand list `pass: [FOO]` ≡ `FOO: FOO`; list or map, never mixed; duplicates exit 2). `inject:` maps `NAME: scalar`. Names match `^[A-Za-z_][A-Za-z0-9_]*$` on both sides; a base key may not appear in `pass:` on either side (exit 2); `inject:` may set `TZ`/`TERM`/`COLORTERM`/`LANG`/`LC_*` but never `PATH`/`HOME`/`TMPDIR`/`PWD`/`USER`/`LOGNAME`/`SHELL`/`TERMINFO`/`TERMINFO_DIRS`. `pass:` in a PROJECT-sourced profile is refused (exit 2) — project profiles get keys only via `--use-env` |
| `spec.network` | string | no | only `open` in v1 (also the default when omitted). SBPL remote filters accept IP literals only while LLM endpoints sit on rotating CDN IPs; per-task network denies are the inner cubes' job, not Layer 0's |

**Strict parsing:** an unknown key at ANY level — top, `metadata`, or
`spec` — is an error naming the YAML path, with the sorted allow-list:

```
<path>.spec.extraread: unknown key (allowed: [agentRoot, agentRootEnv, command, env, extraRead, extraWrite, extraWritePrefix, network, widenToDotParent])
```

Every schema violation (wrong `apiVersion`/`kind`, bad name, unknown
key, missing/empty command, relative or unsafe `agentRoot`,
non-list `extraRead`, `network: filtered`…) throws `ConfigException`
naming the YAML path: printed to stderr, exit 2. Nothing is silently
ignored — a typo fails closed naming the YAML path; it does not degrade
to "no grant" or "no confinement".

### Path sanitation (any declarative path)

`agentRoot`, `extraRead[]`, `extraWrite[]`, `extraWritePrefix[]` all go
through the same sanitation. Rejected, with the YAML path in the message:

- empty / whitespace-only, or not a string
- not absolute and not `~/`-prefixed (relative paths: `must be absolute or ~/-prefixed`)
- contains `"` newline CR or NUL (`forbidden character`)
- any `..` segment (`".." climbs are not allowed`)
- trailing `/` (`trailing "/" not allowed`)

## What the resolved profile grants

The manifest is declarative; the profile is built from resolved machine
facts at launch:

- **rw** — the project dir (cwd) — with the `.cube-sandbox` dot-dir
  carve-out (below) · the agent root (after env override +
  widening) · `realpath($TMPDIR)` (falls back to `/tmp`) · every
  `extraWrite` / service / env-knob write grant · every `extraWritePrefix`
  grant as a native SBPL `(prefix ...)` filter (issue #139) · `/dev/null`
  · `/dev/fd`.
- **ro** — system dirs (TLS trust store included) · **runtime dirs** of
  the launch command itself: each `PATH` dir, plus the parent prefix of
  a `<prefix>/bin` interpreter dir (module trees under `<prefix>/lib`
  stay readable) · every `extraRead` / service / env-knob read grant.
- **denied** — `/Users`, `/private/var`, `/Volumes`, `/Network`,
  `/home`, `/net` (both macOS spellings) outside the grants above;
  path *metadata* stays allowed so `realpath` works, *data* reads do
  not. All writes outside rw. **Network open** (deliberate, Layer 0).
- **Dot-dir carve-out (issue #214 AC14)** — `<proj>/.cube-sandbox` and
  `~/.cube-sandbox` are write- AND read-denied by path: the deny
  rules are emitted LAST (Seatbelt is last-match-wins) on the as-typed
  path AND its realpath, in both macOS spellings, deduped. **Owner
  ruling: a declared grant (manifest `extraRead`/`extraWrite`/
  `extraWritePrefix`, any `--use-*` service, folder group, env knob)
  that COVERS a dot-dir path — equals it or is its ancestor —
  SUPPRESSES that path's carve-out denies: what the permissions say is
  what holds, no exceptions.** A deeper-only grant (`~/.cube-sandbox/env`)
  does NOT cover the parent — the parent deny stays; a
  symlink dot-dir swap is denied too, and a MISSING dot-dir still gets
  the as-typed rule (the child cannot create it). For an UNCOVERED
  dot-dir these
  denies defeat `extraRead`, HOME read grants and rw grants (the env files
  are read host-side before staging, so the child needs no dot-dir reads) —
  but they are PATH-based: a hardlink alias or an ancestor rename routes
  around them (the "Dot-dir carve-out limits" section directly below).
  This protects the trusted user dot-dir and
  closes the staged-`.sb` swap vector; the launcher itself stages the
  cache on the host, outside the boundary.
- Grants merge **manifest → `--use-*` services → folder groups
  (`--folders`) → env knobs**, first occurrence wins (dedup).
- Deterministic: same (manifest, machine facts, `--use-*` set) ⇒
  byte-identical profile text and the same `key10` content id; any
  grant change ⇒ different `key10`.

### Dot-dir carve-out limits: path-based denies (hardlinks, renames)

The carve-out denies are **path-based** SBPL rules: they match the path
name being accessed, never the inode behind it. Two vectors slip past
them — both are inherent limits of the path-based sandbox, verified
against the kernel (PR #229 kernel-proof T1/T2/T3), NOT design
guarantees:

- **Hardlinks (read and write).** A hardlink to a dot-dir file created
  OUTSIDE the sandbox gives that file a second path name inside an
  allowed grant; the deny rules do not match the new spelling, so the
  confined child can read/write the dot-dir content through the link.
  A SYMLINK does NOT bypass the carve-out — the kernel resolves it into
  the dot-dir, where the denies hit. A hardlink PRE-CREATED BY THE
  CONFINED CHILD is refused: `link(2)` from a denied source is
  `Operation not permitted` under the profile (pinned by the
  `child-side hardlink refused` test below). SBPL has no inode-identity
  filter, so within the current path-based design the alias read/write
  through a host-side link is not denied.
- **Renaming an ancestor directory.** When the project sits under a
  write grant (e.g. `extraWrite: ~/work`), the child can rename the
  project dir itself; the dot-dir then lives under a NEW path name
  outside the deny subpaths and inside the grant, and is readable and
  writable there. Renaming the dot-dir ITSELF is refused (the kernel
  checks the write on the rename's source path), so the vector is
  exactly the ancestor rename. Closing it would require either
  revoking the parent dir's write (which removes the grant itself) or a
  component-wide deny rule family (new SBPL rule family, cross-version
  support unverified) — a redesign-level decision, not a patch.

The behavior is pinned loudly by
`test/e2e/dotdir_alias_limits_e2e_test.dart` (current behavior: the
alias access SUCCEEDS — the pin fails if the limit ever changes,
forcing the pin and this section to be updated together).

**Case-variant spelling (a CLOSED channel, not a limit).** The denies are
string-based, but on a case-INSENSITIVE volume (APFS default) the kernel
matches the variant spelling `.CUBE-SANDBOX` to the real dot-dir too: the
confined child is refused the case-variant write AND read on BOTH dot-dirs
under a `~` grant, with `Operation not permitted` (kernel-verified; pinned
by the `case-variant dot-dir spelling` test with a case-sensitivity guard
that skips loudly on a case-sensitive volume, where the variant is a
different directory). A case-variant NON-dot-dir name under the same
grant stays writable — the deny is specific to the dot-dir spelling.

## Profile cache: keys, provenance, clean

Launch stages the emitted profile at
`<cwd>/.cube-sandbox/cache/harness-<key10>.sb` (`key10` = first 10 hex of
md5 of the profile text) with an atomic rename; identical content is never
rewritten (mtime-stable). Invalidation is source-driven and unskippable:

- **Any change to the resolved configuration** — every manifest field
  (`command`, `agentRoot`, `agentRootEnv` override, `widenToDotParent`,
  `extraRead`, `extraWrite`, `extraWritePrefix`), any `--use-*` service
  flag, the selected
  `--folders` groups (a different selection or an edited entry), the
  `CUBE_SANDBOX_EXTRA_READ`/`_WRITE` env knobs, even a moved `$TMPDIR` —
  changes the emitted text ⇒ **new key10 ⇒ the next launch stages and runs
  the fresh profile**. No launch ever runs a profile that predates its
  source.
- **Volatile per-launch argv never touches the key** (issue #81 C2):
  `--session` uuids, `-e` extension args, anything after the profile —
  it all rides the harness argv verbatim. Identical config + different
  session id ⇒ same `key10`, same staged file, no rewrite, no warning.
- **Provenance stamps**: each staged profile has a sibling
  `harness-<key10>.src` recording which source document built it
  (`sha256(label · path · raw text)  label (path)`). If the same key is
  re-staged from a changed source (e.g. a comment/`description`-only edit
  that does not move the key), launch warns:
  `⚠ cache provenance refreshed for harness-<key10>.sb (was staged from: …)`.
  The stamp also folds the selected folder groups, the selected
  services.yaml profiles, and the ENV component (issue #214 AC8): the
  pass/inject KEY names with their winning HOST names, and the selected
  env-set names + file paths — VALUES never enter the stamp (secret-free
  byte-scan contract) and `key10` never depends on env. Accepted churn:
  alternating `--use-env` sets (or editing a manifest `inject:` value —
  the fingerprint hashes the raw manifest text) flips the stamp every
  launch under a fixed key10, like alternating `--folders`/`--use-*`; the
  staged `.sb` itself never changes.
- **Same-stem shadows are loud**: a profile with the same stem in more
  than one chain location (project `.cube-sandbox/`, user
  `~/.cube-sandbox/`) with differing content triggers a warning naming the
  shadowed (losing) copy on every `launch`/`show`/`sbpl`; the banner
  `source :` line always names the winner. Resolution precedence itself is
  unchanged — drift is made visible, not re-ordered.
- **Corruption is fail-closed, never fatal**: garbage content under a live
  key is rewritten on the next launch; an unreadable file (permissions) is
  rebuilt the same way. If staging itself fails, the launch refuses
  (fail-closed) — the harness never runs without its profile.

`cube-sandbox clean` deletes `<cwd>/.cube-sandbox/cache/` — every staged
profile and stamp. **Run it between sessions.** There is deliberately no
launch-time GC: different `--use-*` flag sets legitimately keep several
keys live at once, and a running session executes its staged `.sb` from
disk for the whole session — a deleted cache dir does not affect an
already-running harness (the profile is read at spawn), and the next
launch re-stages whatever it needs.

## Service grants (`--use-*`)

Services GRANT FOLDERS; they never inspect, allow or forbid commands —
a confined `gh`, `glab` or `npm` simply cannot reach anything outside
the union of its grants. Flags append to the resolved profile before
the SBPL emit; multiple flags union and dedup, and flag order never
changes the output.

| flag | grants (shipped catalog) | why |
| --- | --- | --- |
| `--use-github` | ro `~/.config/gh`, `~/.gitconfig` | gh token (hosts.yml, no Keychain) + git identity |
| `--use-gitlab` | ro `~/.config/glab`, `~/.gitconfig` | glab config; `~/.gitconfig` dedups with `--use-github` |
| `--use-nvm` | ro `~/.nvm` | any installed node under `~/.nvm/versions/node/<v>` works |
| `--use-uv` | rw `~/.cache/uv`, `~/.local/share/uv` | uv cache + managed pythons (`python/`) & tools (`tools/`); config and `~/.local/bin` deliberately not granted |

- Unknown service fails closed and loud, listing what exists (built-in
  catalog, discovered `services.yaml` entries, and the AGENTS.md
  pointer) — never a silent ignore.
- Git under confinement: https public remotes work as-is; private
  https remotes need `--use-github`; ssh remotes deliberately fail —
  `~/.ssh` is ungrantable (below), so the failure is a loud auth error,
  never a silent grant. **Known limit (issue #214 AC14/EC12):** a
  confined git operation that changes TRACKED files under
  `<proj>/.cube-sandbox/` fails with EPERM — the path-based dot-dir
  denies (write- and read-) win over the run's grants — and nested cube-sandbox staging (a launcher run from
  inside a confined sandbox) fails with EPERM as well; the operator does
  such operations on the host.

### Custom service profiles (`services.yaml`, issue #204)

`~/.cube-sandbox/services.yaml` extends `--use-*` with data-defined
grants — no rebuild, no code change. Schema (strict; every violation is
an exit-2 error naming the file AND line):

```yaml
apiVersion: cube-sandbox/v1
services:
  <name>:                 # [a-z0-9][a-z0-9-]*
    description: optional one-liner
    read: [~/ro/path]     # absolute or ~/ paths, sanitized like manifests
    write: [~/rw/path]
    env:                  # NAME (env-name charset) -> scalar value,
      SCRATCH_HOST: localhost   # inject-only overlay for the confined child
```

Semantics:

- the file is loaded ONLY when a run names a non-built-in `--use-*` id;
  built-in-only runs never read it (the folder-groups lazy contract);
- the built-in catalog WINS on name collision — a `github` entry is
  ignored; everything else unions with the built-in flags (E9: flag
  order never changes the result; env keys merge first-occurrence-wins
  in sorted-profile order);
- grants ride the SAME merge stage as `--use-*`: manifest → services →
  folder groups → env knobs, first occurrence wins;
- E10 per direction: a profile `write:` hitting an ungrantable root is
  rejected (exit 2, naming the file); a profile `read:` hit is honored
  with a loud `⚠ services.yaml carries blocklisted read path …` banner;
- selected profiles change the emitted profile ⇒ new `key10` ⇒ the next
  launch rebuilds; the `.src` provenance stamp names the profiles and
  their env KEYS (values never — the stamp stays secret-free);
- the env overlay reaches the confined child on every launch shape
  (issue #214): the spawn shapes pass the constructed environment map to
  `Process.start` with `includeParentEnvironment: false`, and the tty exec
  shape `execve`s the preflight-resolved ABSOLUTE backend path with an
  explicit envp — the child environ IS the constructed list, with no
  mutation and no inheritance (execve failure is fail-closed 126).

The generated agent manual `~/.cube-sandbox/AGENTS.md` documents the
whole dot-dir (layout, profiles, services.yaml, folders.yaml, safety).
`cube-sandbox init [--force]` (re)writes it — write-if-missing by
default, `--force` is the only overwrite seam — and any verb that
resolves the user dot-dir ensures it exists (issue #204).

## Folder groups (`--folders`)

ONE user-level file of NAMED read/write folder-grant groups,
`~/.cube-sandbox/folders.yaml`, selected per run via
`--folders <group[,group...]>` on `launch` / `show` / `sbpl` / `probe`.
The flag is REPEATABLE and comma lists accumulate; selections union per
direction. The file is never read without the flag — file presence
alone grants nothing.

```yaml
# ~/.cube-sandbox/folders.yaml
apiVersion: cube-sandbox/v1     # required, exactly "cube-sandbox/v1"
groups:                         # required map (may be empty)
  projectA:
    write: [~/work/projectA]    # optional list; absolute or ~/ paths
  projectB:
    write: [~/work/projectB, /Volumes/data/projB]
    read: [~/Library/Caches/big-model]
```

| key | rules |
| --- | --- |
| `apiVersion` | exactly `cube-sandbox/v1` |
| `groups` | map of group name → `{read:, write:}`; absent/empty = valid no-op |
| group name | `[a-z0-9][a-z0-9-]*` (mirrors the preset-name discipline) |
| `read:` / `write:` | optional lists of rooted or `~/` path strings; sanitized like `extraRead` (no `..`, no quotes/newlines, no trailing `/`), `~` expanded against home |

Strict parsing, manifest discipline: unknown key at ANY level, wrong
type, bad group name, or manifest-only keys (`command`, `agentRoot`, …)
in the groups file → `ConfigException` naming the file and the YAML
path (exit 2). Token shape errors are usage errors (exit 64): an empty
element, trailing comma or whitespace in a name. A well-shaped but
unknown group is a config error naming the group AND the file; the flag
with a missing file names the path.

Semantics: additive-only — the deny skeleton is byte-identical with and
without a selection. Grants merge manifest → `--use-*` services →
folder groups → env knobs, first occurrence wins. The `.src` provenance
stamp records the selected group names + resolved entries, so a changed
selection (or a renamed group with identical entries) is loud.

```sh
cube-sandbox show --folders projectB pi    # dry-run: the banner shows the widened grants
cube-sandbox sbpl --folders projectB pi    # exact widened profile text
cube-sandbox launch --folders projectA,projectB pi
```

## Environment forwarding (default-deny, issue #214)

The confined child's environment is DEFAULT-DENY: it receives ONLY the
pinned base set present on the launcher's environ (`PATH`, `HOME`,
`TMPDIR`, `PWD`, `USER`, `LOGNAME`, `SHELL`, `LANG` + every `LC_*`, `TZ`,
`TERM`, `COLORTERM`, `TERMINFO`, `TERMINFO_DIRS` — a base key absent on
the host is OMITTED, never synthesized), the explicitly passed
variables, and config-declared injects. Every other launcher variable is
not forwarded to the child; no flag re-enables full inheritance. The base set
is secret-free, and env names/values never touch the profile text or
`key10` — env rides the launch, not the cache key.

One shared grammar across all sources (manifest `spec.env`, env files,
services.yaml `env:`):

- `pass:` maps `SANDBOX_NAME: HOST_NAME` — rename or identity. Shorthand
  `pass: [FOO]` ≡ `FOO: FOO`; a list OR a map, never mixed; a duplicate
  sandbox name is exit 2 naming file and line. A base key may not appear
  on either side (exit 2).
- `inject:` maps `NAME: literal value`. It MAY set
  `TZ`/`TERM`/`COLORTERM`/`LANG`/`LC_*` (the value REPLACES the host
  one) and may NOT name `PATH`/`HOME`/`TMPDIR`/`PWD`/`USER`/`LOGNAME`/
  `SHELL`/`TERMINFO`/`TERMINFO_DIRS` (exit 2).
- An absent HOST variable means the sandbox name does NOT exist in the
  child (`printenv NAME` → exit 1) — never an empty string; a host
  variable set to `""` is forwarded as empty. `pass`⊗`inject` on one
  sandbox name (any sources) is exit 2.

### Env files (`--use-env`)

Reusable sets in `~/.cube-sandbox/env/` — one file = one set, the set
name is the file stem:

```yaml
# ~/.cube-sandbox/env/anthropic.yaml     (set name: anthropic)
apiVersion: cube-sandbox/v1              # required, exactly "cube-sandbox/v1"
description: Anthropic key               # optional
pass:
  API_KEY: ANTHROPIC_API_KEY             # SANDBOX_NAME: HOST_NAME
inject:
  SCRATCH_HOST: localhost                # NAME: literal value
```

`--use-env` is repeatable; each occurrence consumes exactly ONE
comma-separated token of set names and/or `.yaml` paths (no `NAME=VALUE`,
no mapping syntax on the command line). A bare name reads ONLY
`~/.cube-sandbox/env/<name>.yaml`; a path item's stem must match the
set-name charset. Token-shape errors → exit 64; unknown set / missing
file / bad stem → exit 2 naming the argument. `launch`/`show`/`sbpl`/
`probe` parse and resolve identically; `init` rejects the flag.

Trust boundary: `inject:` is allowed from any source. The USER
DOT-DIR is trusted for `pass:` (issue #214 invariant 7 alignment): a
bare `~/.cube-sandbox/env/<name>.yaml` set or a `user` manifest is
honored when its OPENED realpath lies inside `~/.cube-sandbox` —
the honoring itself is host-side and unaffected by sandbox denies; the
AC14 SBPL dot-dir denies keep the confined child away from the env files
under a broad write grant ONLY while no declared grant covers the
dot-dir (owner ruling: a covering grant suppresses the denies and
exposes it to the child — kernel-pinned by the e2e
suite); the
dot-dir is NOT grant-checked like PATH items, and a realpath that escapes
the dot-dir (a symlink out) is refused (exit 2 naming the file). A `pass:` from a PATH item is
honored ONLY outside every write grant of the run (checked on the
as-typed path AND the realpath — exit 2 naming the path otherwise). A
PROJECT-sourced profile may NOT carry `pass:` (exit 2) — project
profiles receive keys ONLY via `--use-env`. Inline `--yaml` and TTY
stdin are trusted sources; piped stdin and a `--file` under any write
grant are not. The same trust verdict governs `agentRootEnv` (issue #214
AC11): the variable is auto-passed ONLY from a trusted source; for
project, piped-stdin and under-write-grant `--file` sources it is
IGNORED (the state root stays the manifest `agentRoot`) with ONE
names-only stderr note. The `agentRootEnv` name is RESERVED: no
`pass:`/`inject:` entry from any source may target it (exit 2).

Precedence for one sandbox name: `--use-env` (sorted set name — argument
order never matters) > `services.yaml` (sorted profile order) >
manifest; the winner is FINAL — an absent host variable means the name
does not exist, with no fall-back. `services.yaml` contributes `inject`
only (its `pass:` is a second tier).

### Recommended operator workflow (issue #214)

Scrub secret-shaped values OUT of the ambient/user environment yourself
— the child env is never inherited, so secrets left there are dead
weight, and no flag re-enables inheritance. Declare the values sandboxed
programs need ONLY in the env files cube-sandbox explicitly uses
(`~/.cube-sandbox/env/*.yaml`, selected with `--use-env` by set name or
`.yaml` path) or in a manifest `spec.env`. Secrets that must come from
env files use `inject:` literals; keep `pass:` for host variables the
operator intentionally leaves in place — there is no ambient
inheritance. When the ambient env is clean of secret-shaped names, the
migration warning does not print (it fires only when a launch drops
secret-shaped names).

Delivery: the child environ IS the constructed envp on every shape —
spawn shapes via `Process.start` with `includeParentEnvironment: false`,
the tty exec shape via `execve` on the absolute backend path with an
explicit envp. There is no inheritance path and no residue; an execve
failure is fail-closed 126.

**Known limit (`--wait`, issue #214)**: the blocking shape keeps the
launcher resident for the whole run, and the launcher environ must carry
the host variables `pass:` resolves. The `probe` verb likewise keeps the
launcher resident while its diagnostic children run, so the same limit
applies there. On hosts where
`sysctl(KERN_PROCARGS2)` returns the environ of a non-platform ancestor,
the confined child can read that resident launcher environ — the host
variables it passes. The default shapes have no resident launcher to read:
headless launch is gone at spawn, the tty exec shape replaces the launcher
image. A clean launcher env mitigates this limit — nothing secret-shaped
remains resident to read — but if the ambient env is NOT clean, still
avoid `--wait` for an untrusted harness; the child's own environment
stays default-deny on every shape.

### Same-user env read (inherent limit, issue #214)

The kernel boundary does not isolate process environ between same-user
processes: a confined child can read the environment of other
non-platform processes of the same user via
`sysctl(KERN_PROCARGS2)`. This is kernel-pinned between two confined
children by E2E-13c in the default-deny e2e suite (the pin asserts the
channel is OPEN; a future kernel change fails the pin loudly and updates
this section together). A resident `--wait`/`probe` launcher is one such
target — the `--wait` limit above is the ancestor variant of it; platform
processes (launchd) refuse the read. The child's OWN environment stays
default-deny on every shape — this limit is about reading OTHER
processes' environ, not about the child's own env.

### `inject:` is plain text on disk; project profiles carry no secrets

- `inject:` values are plain text on disk: an `inject:` literal lives as
  text in the env file or manifest. The dot-dir carve-out keeps the
  confined child away from the user dot-dir unless a declared grant
  covers the dot-dir (owner ruling: covered path denies are suppressed),
  and anything that can read that file on the HOST reads the literal too.
- Secrets must NOT be in a project profile: a project profile is
  untrusted (no `pass:`, no `agentRootEnv`) and the project dir is rw —
  the confined child can read project files. The trust refusal stops
  `pass:`/`agentRootEnv` escalation from an untrusted source; it does not
  make that source's bytes unreadable. Project keys arrive ONLY via
  `--use-env`.

## Env knobs

Colon-separated path lists, `~` expanded, empty entries dropped:

- `CUBE_SANDBOX_EXTRA_READ` — appended as read-only grants.
- `CUBE_SANDBOX_EXTRA_WRITE` — appended as read-write grants.
- `CUBE_SANDBOX_SPAWN_LOG` — path (issue #81): each `launch` appends one
  JSON line `{"backend","argv","mode","wait"}` describing the confined
  spawn. Launch-path equivalence is provable from the log: identical
  arguments ⇒ byte-identical records, whatever the cache state was. A
  broken path is diagnostic-only and never fails a launch.

**Ungrantable roots (E10):** `~/.ssh`, `~/.gnupg`,
`~/Library/Keychains` (+ their `/private` spellings) — no manifest
path, service grant, `--folders` group or `CUBE_SANDBOX_EXTRA_WRITE`
may ever touch them:

| source | write-direction violation | read-direction violation |
| --- | --- | --- |
| manifest paths / `agentRoot` | `ungrantable path(s) from manifest "name": …` (exit 2, launch refused) | same (direction-agnostic) |
| `--use-*` service catalog | the shipped catalog carries no such path (regression → exit 2) | same |
| `services.yaml` profile | `services.yaml carries ungrantable write path(s) …` (exit 2, launch refused) | honored + loud `⚠ services.yaml carries blocklisted read path …` banner, every launch |
| `--folders` group | `--folders carries ungrantable write path(s) …` (exit 2, launch refused) | honored + loud `⚠ --folders carries blocklisted read path …` banner, every launch |
| `CUBE_SANDBOX_EXTRA_WRITE` | hard error, launch refused (exit 2) | n/a |
| `CUBE_SANDBOX_EXTRA_READ` | n/a | the operator escape hatch: honored, but never silent — a loud `⚠ CUBE_SANDBOX_EXTRA_READ carries blocklisted path … operator override honored, NEVER silent (E10)` banner prints on every launch |

## Scaffold & validation workflow

```sh
cube-sandbox new myagent --command myagent --agent-root ~/.myagent
# → .cube-sandbox/<name>.yaml, refuse-if-exists, round-trip parse-verified
#   (--command/--agent-root fail the same schema; name must match ^[a-z][a-z0-9-]*$)

cube-sandbox sbpl myagent               # exact kernel profile text — also THE parse check
cube-sandbox sbpl myagent --file p.yaml # validate a file without installing it
cube-sandbox show myagent               # resolved grants: rw / ro / denied banner
cube-sandbox probe myagent              # self-checks FROM INSIDE the profile; exit 0/1
cube-sandbox launch myagent                # launch (profile's own command) — tty: exec; headless: spawn-and-exit
cube-sandbox launch --wait myagent         # spawn + wait; forward the harness exit code
cube-sandbox launch myagent -- git status  # or any command under the same boundary
```

Exit codes: `0` ok — for `launch` headless, spawn success (the confined
harness is running and outlives the launcher; from a terminal the
launcher has exec'd, so the harness's own code surfaces directly) ·
`1` probe failure · `2` config error (`ConfigException` diagnostics) ·
`64` usage · `126` fail-closed (backend missing/rejecting — the command
never runs unconfined) · under `launch --wait`, the harness's own code
(signal n ⇒ `128 + n`).

## Examples

### 1. Minimal, pi-shaped (string command)

```yaml
# .cube-sandbox/pilike.yaml
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: pilike
  description: pi coding agent (state root ~/.pi)
spec:
  command: pi
  agentRoot: ~/.pi/agent
  agentRootEnv: PI_CODING_AGENT_DIR   # PI_CODING_AGENT_DIR=... overrides the root
  widenToDotParent: true              # ~/.pi/agent -> ~/.pi (skills live next to state)
  network: open
```

### 2. Custom harness with grants (argv command)

```yaml
# .cube-sandbox/myagent.yaml — launch: cube-sandbox launch --use-github myagent
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: myagent
  description: custom agent, node-based, with gh read access
spec:
  command:                # argv list — exec'd directly, no shell
    - node
    - /opt/tools/myagent/cli.js
    - --verbose
  agentRoot: ~/.myagent   # state root (rw)
  extraRead:              # read-only
    - ~/.gitconfig        # git identity (or just use --use-github)
  extraWrite:             # read-write
    - ~/.cache/myagent    # tool cache survives restarts
  network: open
```

### 3. One-shot wrapper (confine an arbitrary command)

```yaml
# .cube-sandbox/oneshot.yaml — launch: cube-sandbox launch oneshot -- claude -p "hi"
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: oneshot
  description: headless wrapper; the real command comes after --
spec:
  command: claude         # default when run without --
  agentRoot: ~/.claude
  extraRead:
    - ~/.npm              # npx-spawned MCP servers resolve
  network: open
```

Validate any of these before committing them:

```sh
cube-sandbox sbpl pilike --file .cube-sandbox/pilike.yaml   # parse + emit, no side effects
cube-sandbox probe pilike                              # boundary self-check
```
