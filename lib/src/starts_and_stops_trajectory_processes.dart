import 'dart:io';

import 'package:is_flight_rules/is_flight_rules.dart' show ProgramsNetwork;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart';

/// What trajectory_runner asks of the machine for a trajectory. Each call throws
/// [StartOrStopFailed] when it did not do what it says.
abstract interface class StartsAndStopsTrajectoryProcesses {
  Future<void> openSuitPrograms(Suit suit, ProgramsNetwork network);

  Future<void> closeSuitPrograms(Suit suit);

  /// Starts the loop that runs as [user]; it finds its trajectory in the
  /// logbook. Does nothing if it is running.
  Future<void> startTrajectoryLoop(LoopUser user);

  Future<void> stopTrajectoryLoop(LoopUser user);
}

final class StartOrStopFailed implements Exception {
  const StartOrStopFailed(this.why);

  final String why;

  @override
  String toString() => 'StartOrStopFailed: $why';
}

/// The machine's template units, started and stopped by name with systemctl;
/// polkit lets trajectory_runner's user touch these instances and nothing else.
final class SystemdUnits implements StartsAndStopsTrajectoryProcesses {
  SystemdUnits({
    Future<ProcessResult> Function(List<String> arguments)? systemctl,
  }) : _systemctl =
           systemctl ??
           ((arguments) =>
               Process.run('systemctl', ['--no-ask-password', ...arguments]));

  final Future<ProcessResult> Function(List<String> arguments) _systemctl;

  Future<void> _run(List<String> arguments) async {
    final result = await _systemctl(arguments);
    if (result.exitCode != 0) {
      throw StartOrStopFailed(
        'systemctl ${arguments.join(' ')}: exit ${result.exitCode}: '
        '${'${result.stderr}'.trim()}',
      );
    }
  }

  static String _unit(ProgramsNetwork network, Suit suit) => switch (network) {
    ProgramsNetwork.noNetworkOfTheirOwn => 'program-contained@$suit',
    ProgramsNetwork.sharesThisMachinesNetwork => 'program-open@$suit',
  };

  /// Stops [suit]'s programs, then empties its home and ends every process
  /// running as it. Only a pooled suit is ever wiped.
  Future<void> wipeSuit(PooledSuit suit) async {
    await closeSuitPrograms(suit);
    await _run(['start', 'suit-wipe@$suit']);
  }

  @override
  Future<void> openSuitPrograms(Suit suit, ProgramsNetwork network) =>
      _run(['start', _unit(network, suit)]);

  @override
  Future<void> closeSuitPrograms(Suit suit) => _run([
    'stop',
    for (final network in ProgramsNetwork.values) _unit(network, suit),
  ]);

  @override
  Future<void> startTrajectoryLoop(LoopUser user) =>
      _run(['start', 'agent-loop@$user']);

  @override
  Future<void> stopTrajectoryLoop(LoopUser user) =>
      _run(['stop', 'agent-loop@$user']);
}
