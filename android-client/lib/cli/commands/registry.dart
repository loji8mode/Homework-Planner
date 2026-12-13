import '../runner.dart';
import 'collect_commands.dart';
import 'data_commands.dart';
import 'diag_commands.dart';
import 'import_commands.dart';
import 'source_commands.dart';
import 'status_commands.dart';
import 'sync_commands.dart';

/// Every CLI command, in help order. One entry per GUI operation (see the
/// mapping table in README_DIAGNOSTICS.md).
List<CommandSpec> allCommands() => [
      ...statusCommands(),
      ...importCommands(),
      ...sourceCommands(),
      ...collectCommands(),
      ...syncCommands(),
      ...dataCommands(),
      ...diagCommands(),
    ];
