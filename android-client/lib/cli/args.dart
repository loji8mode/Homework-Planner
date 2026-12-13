/// Tiny declarative argument parser (no dependency on package:args, which is
/// only a transitive dependency of this project).

class UsageError implements Exception {
  UsageError(this.message);
  final String message;
  @override
  String toString() => message;
}

class OptionSpec {
  const OptionSpec(
    this.name, {
    this.abbr,
    this.help = '',
    this.flag = false,
    this.valueName = 'VALUE',
    this.allowed,
    this.repeatable = false,
  });

  final String name;
  final String? abbr;
  final String help;

  /// A switch without a value (`--dry-run`).
  final bool flag;
  final String valueName;
  final List<String>? allowed;
  final bool repeatable;
}

class ParsedArgs {
  ParsedArgs(this.positionals, this._values, this._flags, this.verbosity);

  final List<String> positionals;
  final Map<String, List<String>> _values;
  final Set<String> _flags;

  /// Number of -v / --verbose given.
  final int verbosity;

  bool flag(String name) => _flags.contains(name);
  String? str(String name) => _values[name]?.last;
  List<String> all(String name) => _values[name] ?? const [];

  int? integer(String name) {
    final v = str(name);
    if (v == null) return null;
    final n = int.tryParse(v);
    if (n == null) throw UsageError('--$name expects a whole number, got "$v"');
    return n;
  }

  /// on/off/true/false/yes/no/1/0 -> bool; null when the option is absent.
  bool? onOff(String name) {
    final v = str(name);
    if (v == null) return null;
    switch (v.toLowerCase()) {
      case 'on' || 'true' || 'yes' || '1':
        return true;
      case 'off' || 'false' || 'no' || '0':
        return false;
    }
    throw UsageError('--$name expects on or off, got "$v"');
  }
}

ParsedArgs parseArgs(List<String> tokens, List<OptionSpec> specs) {
  final byName = {for (final s in specs) s.name: s};
  final byAbbr = {
    for (final s in specs)
      if (s.abbr != null) s.abbr!: s,
  };
  final positionals = <String>[];
  final values = <String, List<String>>{};
  final flags = <String>{};
  var verbosity = 0;

  void addFlag(OptionSpec spec) {
    if (spec.name == 'verbose') {
      verbosity++;
    } else {
      flags.add(spec.name);
    }
  }

  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    if (t == '--') {
      positionals.addAll(tokens.skip(i + 1));
      break;
    }
    if (t.startsWith('--')) {
      final eq = t.indexOf('=');
      final name = eq == -1 ? t.substring(2) : t.substring(2, eq);
      final spec = byName[name];
      if (spec == null) throw UsageError('Unknown option --$name (see --help)');
      if (spec.flag) {
        if (eq != -1) throw UsageError('--$name does not take a value');
        addFlag(spec);
        continue;
      }
      late final String value;
      if (eq != -1) {
        value = t.substring(eq + 1);
      } else {
        if (i + 1 >= tokens.length) {
          throw UsageError('--$name needs a value (${spec.valueName})');
        }
        value = tokens[++i];
      }
      final allowed = spec.allowed;
      if (allowed != null && !allowed.contains(value)) {
        throw UsageError('--$name must be one of: ${allowed.join(', ')} (got "$value")');
      }
      final list = values.putIfAbsent(name, () => []);
      if (!spec.repeatable && list.isNotEmpty) {
        throw UsageError('--$name was given more than once');
      }
      list.add(value);
    } else if (t.length >= 2 && t.startsWith('-')) {
      // Bundled short flags such as -v, -vv, -q.
      for (final c in t.substring(1).split('')) {
        final spec = byAbbr[c];
        if (spec == null || !spec.flag) throw UsageError('Unknown option -$c (see --help)');
        addFlag(spec);
      }
    } else {
      positionals.add(t);
    }
  }
  return ParsedArgs(positionals, values, flags, verbosity);
}
