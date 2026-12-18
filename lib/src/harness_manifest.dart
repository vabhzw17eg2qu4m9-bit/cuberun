/// The harness manifest (`HarnessSpec`): a strict yaml document naming one
/// AI harness launch and the folder grants of its Layer-0 kernel profile.
///
/// ```yaml
/// apiVersion: cube-sandbox/v1     # required, exactly 'cube-sandbox/v1'
/// kind: Harness              # required, exactly 'Harness'
/// metadata:
///   name: pi                 # required, ^[a-z][a-z0-9-]*$
///   description: "…"         # optional
/// spec:
///   command: pi              # required: string or argv list
///   agentRoot: ~/.pi         # required: absolute or ~/ (no "..", quotes…)
///   agentRootEnv: PI_…       # optional: env var overriding agentRoot
///   widenToDotParent: true   # optional: ~/.pi/agent -> ~/.pi
///   extraRead:  [...]        # optional: read-only grants
///   extraWrite: [...]        # optional: read-write grants
///   extraWritePrefix: [...]  # optional: read-write prefix grants
///   network: open            # optional: 'open' only in v1
/// ```
///
/// Parsing is STRICT: any schema problem (wrong apiVersion/kind, bad name,
/// unknown key at ANY level, missing/empty command, relative or unsafe
/// agentRoot, non-list extraRead…) throws [ConfigException] naming the
/// YAML path (AC1). The same parser consumes presets and user files —
/// no drift (AC2).
library;

import 'package:yaml/yaml.dart';

import 'exceptions.dart';
import 'env_grammar.dart';
import 'manifest_schema.dart';
import 'paths.dart';

final RegExp _namePattern = RegExp(r'^[a-z][a-z0-9-]*$');
final RegExp _envNamePattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

/// Network stance of a Layer-0 profile. v1 ships `open` only: SBPL
/// remote filters accept IP literals, not hostnames, while LLM endpoints
/// sit on rotating CDN IPs (E1). Per-task denies are the inner cubes' job.
enum HarnessNetwork {
  /// `(allow network*)` — the deliberate Layer-0 default.
  open;

  /// Parses the `spec.network:` label, throwing [ConfigException] on
  /// anything but `open` in v1.
  static HarnessNetwork parse(Object? node, String where) => switch (node) {
    null => open,
    'open' => open,
    _ => throw ConfigException(
      '$where: must be "open" in v1, got ${renderValue(node)}',
    ),
  };
}

/// A parsed `spec.env` block: the forwarded host variables (`pass`,
/// SANDBOX_NAME: HOST_NAME) and the injected literals (`inject`). Empty by
/// default — default-deny means a manifest that says nothing gets the base
/// set and nothing else.
final class SpecEnv {
  /// Creates an env block; empty maps = no pass/inject.
  const SpecEnv({this.pass = const {}, this.inject = const {}});

  /// Forwarded host variables, SANDBOX_NAME: HOST_NAME.
  final Map<String, String> pass;

  /// Injected literal values, NAME: value.
  final Map<String, String> inject;

  /// Whether any `pass:` entry exists (the D9 migration-warning gate).
  bool get hasPass => pass.isNotEmpty;
}

/// A parsed harness manifest (identity + launch command + folder grants).
final class HarnessSpec {
  /// Creates a spec; defaults mirror the yaml schema.
  const HarnessSpec({
    required this.name,
    required this.command,
    required this.agentRoot,
    this.description,
    this.agentRootEnv,
    this.widenToDotParent = false,
    this.extraRead = const [],
    this.extraWrite = const [],
    this.extraWritePrefix = const [],
    this.network = HarnessNetwork.open,
    this.env = const SpecEnv(),
  });

  /// Harness name, `^[a-z][a-z0-9-]*$` (enforced at parse).
  final String name;

  /// Optional human-readable description (shown by `cube-sandbox list`).
  final String? description;

  /// Launch argv; `spec.command` as a string becomes `[command]`.
  final List<String> command;

  /// Default state root, `~`-lexical as written (expanded at resolve).
  final String agentRoot;

  /// Env var that, when set non-empty, overrides [agentRoot] at resolve.
  final String? agentRootEnv;

  /// Widen a dot-dir root: `~/.pi/agent` -> `~/.pi` (skills/themes live
  /// next to agent state).
  final bool widenToDotParent;

  /// Extra read-only grants (lexical, `~` allowed).
  final List<String> extraRead;

  /// Extra read-write grants (lexical, `~` allowed).
  final List<String> extraWrite;

  /// Extra read-write PREFIX grants (issue #139): the SBPL `(prefix ...)`
  /// filter — the path AND every lexical string-prefix sibling (e.g.
  /// `~/.claude.json` covers the exact file plus `.claude.json.tmp.<rand>`,
  /// `.lock`, `.backup`). Same sanitation as [extraWrite].
  final List<String> extraWritePrefix;

  /// Network stance (open only in v1).
  final HarnessNetwork network;

  /// The `spec.env` block (default-deny pass/inject). Carried through the
  /// rekey path and `toYamlText()` or it is silently dropped (E8).
  final SpecEnv env;

  /// Parses manifest yaml TEXT (used by presets, resolver and scaffold
  /// round-trips). [sourcePath] names the document in error messages. A
  /// duplicate YAML key ANYWHERE in the document fails as [ConfigException]
  /// in `<source>:<line>: invalid yaml:` form (exit 2) — never the bare
  /// YamlException crash (exit 255).
  static HarnessSpec fromYamlText(
    String text, {
    String sourcePath = 'manifest',
  }) {
    final Object? node;
    try {
      node = loadYaml(text);
    } on YamlException catch (e) {
      throw ConfigException(
        '$sourcePath:${(e.span?.start.line ?? 0) + 1}: invalid yaml: ${e.message}',
      );
    }
    return HarnessSpec.fromYaml(node, sourcePath: sourcePath);
  }

  /// Parses an already-loaded yaml node.
  factory HarnessSpec.fromYaml(Object? node, {String sourcePath = 'manifest'}) {
    if (node is! YamlMap) {
      throw ConfigException(
        '$sourcePath: must be a yaml map, got ${node.runtimeType}',
      );
    }
    _checkKeys(node, const {
      kApiVersionKey,
      'kind',
      'metadata',
      'spec',
    }, sourcePath);

    final api = node[kApiVersionKey];
    if (api == null) {
      throw ConfigException(
        '$sourcePath.$kApiVersionKey: required (expected "$kManifestApiVersion")',
      );
    }
    if (api is! String || api != kManifestApiVersion) {
      throw ConfigException(
        '$sourcePath.$kApiVersionKey: must be "$kManifestApiVersion", got ${renderValue(api)}',
      );
    }

    final kind = node['kind'];
    if (kind == null) {
      throw ConfigException('$sourcePath.kind: required (expected "Harness")');
    }
    if (kind is! String || kind != 'Harness') {
      throw ConfigException(
        '$sourcePath.kind: must be "Harness", got ${renderValue(kind)}',
      );
    }

    final metadata = node['metadata'];
    if (metadata is! YamlMap) {
      throw ConfigException(
        '$sourcePath.metadata: must be a yaml map, got ${metadata.runtimeType}',
      );
    }
    _checkKeys(metadata, const {'name', 'description'}, '$sourcePath.metadata');
    final name = metadata['name'];
    if (name is! String || !_namePattern.hasMatch(name)) {
      throw ConfigException(
        '$sourcePath.metadata.name: must match ^[a-z][a-z0-9-]*\$, '
        'got ${renderValue(name)}',
      );
    }
    final description = metadata['description'];
    if (description != null && description is! String) {
      throw ConfigException(
        '$sourcePath.metadata.description: must be a string, '
        'got ${description.runtimeType}',
      );
    }

    final spec = node['spec'];
    if (spec is! YamlMap) {
      throw ConfigException(
        '$sourcePath.spec: must be a yaml map, got ${spec.runtimeType}',
      );
    }
    _checkKeys(spec, const {
      'command',
      'agentRoot',
      'agentRootEnv',
      'widenToDotParent',
      'extraRead',
      'extraWrite',
      'extraWritePrefix',
      'network',
      'env',
    }, '$sourcePath.spec');

    // command: string or argv list, required non-empty (AC1).
    final List<String> command;
    final cmdNode = spec['command'];
    if (cmdNode == null) {
      throw ConfigException('$sourcePath.spec.command: required');
    } else if (cmdNode is String) {
      if (cmdNode.trim().isEmpty) {
        throw ConfigException('$sourcePath.spec.command: must be non-empty');
      }
      command = [cmdNode];
    } else if (cmdNode is YamlList) {
      command = [
        for (var i = 0; i < cmdNode.length; i++)
          _sanitizeArgvEntry(cmdNode[i], '$sourcePath.spec.command[$i]'),
      ];
      if (command.isEmpty) {
        throw ConfigException('$sourcePath.spec.command: must be non-empty');
      }
    } else {
      throw ConfigException(
        '$sourcePath.spec.command: must be a string or argv list, '
        'got ${cmdNode.runtimeType}',
      );
    }

    final agentRoot = sanitizeManifestPath(
      spec['agentRoot'],
      '$sourcePath.spec.agentRoot',
    );

    final agentRootEnvNode = spec['agentRootEnv'];
    if (agentRootEnvNode != null &&
        (agentRootEnvNode is! String ||
            !_envNamePattern.hasMatch(agentRootEnvNode))) {
      throw ConfigException(
        '$sourcePath.spec.agentRootEnv: must be an env var name '
        '([A-Za-z_][A-Za-z0-9_]*), got ${renderValue(agentRootEnvNode)}',
      );
    }

    final widenNode = spec['widenToDotParent'];
    if (widenNode != null && widenNode is! bool) {
      throw ConfigException(
        '$sourcePath.spec.widenToDotParent: must be a bool, '
        'got ${renderValue(widenNode)}',
      );
    }

    final env = _parseSpecEnv(spec['env'], '$sourcePath.spec.env');

    return HarnessSpec(
      name: name,
      description: description as String?,
      command: command,
      agentRoot: agentRoot,
      agentRootEnv: agentRootEnvNode as String?,
      widenToDotParent: widenNode as bool? ?? false,
      extraRead: _sanitizePathList(
        spec['extraRead'],
        '$sourcePath.spec.extraRead',
      ),
      extraWrite: _sanitizePathList(
        spec['extraWrite'],
        '$sourcePath.spec.extraWrite',
      ),
      extraWritePrefix: _sanitizePathList(
        spec['extraWritePrefix'],
        '$sourcePath.spec.extraWritePrefix',
      ),
      network: HarnessNetwork.parse(
        spec['network'],
        '$sourcePath.spec.network',
      ),
      env: env,
    );
  }

  /// Parses the optional `spec.env` block: a map with `pass:`/`inject:`
  /// only (unknown keys refused), sharing the env grammar with the env files
  /// and services.yaml. Absent/null is a valid no-op (default-deny base only).
  static SpecEnv _parseSpecEnv(Object? node, String where) {
    if (node == null) return const SpecEnv();
    if (node is! YamlMap) {
      throw ConfigException(
        '$where: must be a map with pass:/inject:, got ${node.runtimeType}',
      );
    }
    for (final key in node.keys) {
      if (key is! String || (key != 'pass' && key != 'inject')) {
        throw ConfigException(
          '$where.${key is String ? key : key.runtimeType}: unknown key '
          '(allowed: [inject, pass])',
        );
      }
    }
    final maps = parseEnvMaps(
      passNode: node['pass'],
      injectNode: node['inject'],
      passWhere: '$where.pass',
      injectWhere: '$where.inject',
    );
    return SpecEnv(pass: maps.pass, inject: maps.inject);
  }

  /// Renders this spec back to canonical manifest yaml (used by
  /// `cube-sandbox new`; the output must round-trip through [fromYamlText]).
  String toYamlText() {
    final b = StringBuffer();
    b.writeln(
      '# cube-sandbox harness manifest — strict schema (apiVersion $kManifestApiVersion)',
    );
    b.writeln('$kApiVersionKey: $kManifestApiVersion');
    b.writeln('kind: Harness');
    _emitMetadata(b);
    b.writeln('spec:');
    _emitCommand(b);
    b.writeln('  agentRoot: ${_quote(agentRoot)}');
    if (agentRootEnv != null) {
      b.writeln('  agentRootEnv: $agentRootEnv');
    }
    if (widenToDotParent) {
      b.writeln('  widenToDotParent: true');
    }
    _emitPathList(b, 'extraRead', extraRead);
    _emitPathList(b, 'extraWrite', extraWrite);
    _emitPathList(b, 'extraWritePrefix', extraWritePrefix);
    _emitEnv(b);
    b.writeln('  network: open');
    return b.toString();
  }

  void _emitEnv(StringBuffer b) {
    if (env.pass.isEmpty && env.inject.isEmpty) return;
    b.writeln('  env:');
    if (env.pass.isNotEmpty) {
      b.writeln('    pass:');
      final names = env.pass.keys.toList()..sort();
      for (final name in names) {
        b.writeln('      $name: ${env.pass[name]}');
      }
    }
    if (env.inject.isNotEmpty) {
      b.writeln('    inject:');
      final names = env.inject.keys.toList()..sort();
      for (final name in names) {
        b.writeln('      $name: ${_quote(env.inject[name]!)}');
      }
    }
  }

  void _emitMetadata(StringBuffer b) {
    b.writeln('metadata:');
    b.writeln('  name: $name');
    if (description != null) {
      b.writeln('  description: ${_quote(description!)}');
    }
  }

  void _emitCommand(StringBuffer b) {
    if (command.length == 1) {
      b.writeln('  command: ${_quote(command.first)}');
    } else {
      b.writeln('  command:');
      for (final c in command) {
        b.writeln('    - ${_quote(c)}');
      }
    }
  }

  void _emitPathList(StringBuffer b, String key, List<String> paths) {
    if (paths.isEmpty) return;
    b.writeln('  $key:');
    for (final p in paths) {
      b.writeln('    - ${_quote(p)}');
    }
  }

  static String _sanitizeArgvEntry(Object? v, String where) {
    if (v is! String || v.trim().isEmpty || v.contains('\x00')) {
      throw ConfigException('$where: must be a non-empty string without NUL');
    }
    return v;
  }

  static List<String> _sanitizePathList(Object? node, String where) {
    if (node == null) return const [];
    if (node is! YamlList) {
      throw ConfigException(
        '$where: must be a list of paths, got ${node.runtimeType}',
      );
    }
    return [
      for (var i = 0; i < node.length; i++)
        sanitizeManifestPath(node[i], '$where[$i]'),
    ];
  }

  static String _quote(String s) =>
      s.contains("'") ? '"${s.replaceAll('"', r'\"')}"' : "'$s'";
}

void _checkKeys(YamlMap node, Set<String> allowed, String where) {
  for (final key in node.keys) {
    if (key is! String || !allowed.contains(key)) {
      throw ConfigException(
        '$where.${key is String ? key : key.runtimeType}: unknown key '
        '(allowed: ${allowed.toList()..sort()})',
      );
    }
  }
}
