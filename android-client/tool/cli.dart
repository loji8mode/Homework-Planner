// Terminal interface to the Homework Planner: the SAME services, repositories and
// database as the GUI, with detailed diagnostic logging.
//
//   cd ~/homework_planner/homework_planner
//   fvm dart run tool/cli.dart --help
//
// Run it from the project root: the GUI keeps its database under .dart_tool/ of the
// directory it was started from, and the CLI resolves the same file.
import 'dart:io';

import 'package:homework_planner/cli/commands/registry.dart';
import 'package:homework_planner/cli/runner.dart';

Future<void> main(List<String> args) async {
  final code = await CliRunner(commands: allCommands()).run(args);
  await stdout.flush();
  await stderr.flush();
  exit(code);
}
