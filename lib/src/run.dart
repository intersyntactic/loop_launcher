import 'dart:async';
import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:is_airlock_api/is_airlock_api.dart'
    show JsonObject, WaitingToStart;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_docking_station_api/trajectory_followers.dart'
    show
        CallSettingsChosenRead,
        EventGoesOnTrajectory,
        EventJoinsMission,
        EventNotAdmittedRead,
        MissionEndedRead,
        NotADecision,
        RulesVersionRead,
        TrajectoryClosedRead,
        TrajectoryStarts,
        UnreadableForTrajectoryFollowers,
        readForTrajectoryFollowers;
import 'package:is_flight_rules/is_flight_rules.dart'
    show RulesTable, RulesVersion, TrajectoryAddress, TrajectoryMakeup;
import 'package:is_logbook_client/is_logbook_client.dart'
    show CaughtUp, Entry, Subscribed;
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show ModelSignInName;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart'
    show LoopUser, Suit;
import 'package:is_shapes/is_shapes.dart' show MissionId, TrajectoryId;

import 'loop_limit_per_model_sign_in.dart';
import 'starts_and_stops_trajectory_processes.dart';
import 'trajectory_router.dart';
import 'users_assigned_to_trajectory.dart';
import 'users_to_hand_out.dart';

final waitingToStartKind = Kind.parse(WaitingToStart.kind)!;

/// A live trajectory as its start admitted it, with the sign-ins the newest
/// rules version could let its calls go as.
typedef _Started = ({
  MissionId mission,
  TrajectoryMakeup makeup,
  TrajectoryAddress at,
  Set<ModelSignInName> signIns,
});

/// Runs until [subscribe]'s stream ends. Reads every entry from the
/// logbook's start; once caught up, brings up each live trajectory in the
/// logbook's order, then each new one. Bringing one up hands it a loop user
/// and a suit from [usersToHandOut], records that with [send], opens the
/// suit's programs and starts its loop, skipping whatever is already done.
///
/// A trajectory waits, recorded once as `waiting-to-start`, when no users are
/// free, or when the newest rules version could let its calls go as a
/// sign-in that [loopLimits] sets no limit for, or one whose limit is reached
/// by trajectories that have users and could go as it. Could, not do: a
/// trajectory may switch to any sign-in the rules allow it. A new rules
/// version recounts every live trajectory and brings up whoever waits; it
/// never stops a loop. A mission's end stops its loops, and a trajectory's
/// close stops its own; either frees the users and brings up whoever waits,
/// oldest first.
///
/// A step the machine refuses is tried again, through [schedule], after a
/// wait that doubles from 2s to a minute, for as long as the trajectory is
/// live. A try waits its turn behind the logbook's entries.
///
/// Entries on a live trajectory's chain are kept in [router]; once caught
/// up, each is also handed to [deliver].
Future<void> runTrajectoryRunner({
  required Stream<Subscribed> Function() subscribe,
  required Future<ObjectId> Function(
    Kind kind,
    ObjectId? previous,
    Uint8List body,
  )
  send,
  required UsersToHandOut usersToHandOut,
  required TrajectoryRouter router,
  required void Function(TrajectoryId trajectory, Entry entry) deliver,
  required LoopLimitPerModelSignIn loopLimits,
  required StartsAndStopsTrajectoryProcesses machine,
  required void Function(String line) say,
  void Function(Duration after, void Function() then) schedule = _later,
}) async {
  final started = <TrajectoryId, _Started>{};
  final waiting = <TrajectoryId>{};
  RulesVersion? rules;
  // The logbook's items and the tries again, taken one at a time.
  late final StreamController<Future<void> Function()> lane;

  int holdingUsers(ModelSignInName signIn) => started.entries
      .where((s) => s.value.signIns.contains(signIn))
      .where((s) => usersToHandOut.of(s.key) != null)
      .length;

  Future<void> wait(TrajectoryId trajectory, String why) async {
    if (!waiting.add(trajectory)) return;
    say('${trajectory.hex}: waiting to start: $why');
    await send(
      waitingToStartKind,
      null,
      utf8.encode(jsonEncode(WaitingToStart(trajectory).toJson())),
    );
  }

  /// False when the machine refused a step, so trying again may help.
  Future<bool> bringUp(TrajectoryId trajectory, _Started start) async {
    var held = usersToHandOut.of(trajectory);
    if (held == null) {
      for (final signIn in start.signIns) {
        switch (loopLimits.of(signIn)) {
          case null:
            await wait(trajectory, 'no loop limit is set for $signIn');
            return true;
          case final limit when holdingUsers(signIn) >= limit:
            await wait(trajectory, '$signIn is at its limit of $limit');
            return true;
        }
      }
      final UsersAssignedToTrajectory? users;
      try {
        users = await usersToHandOut.ready(trajectory, start.mission);
      } on StartOrStopFailed catch (e) {
        say('${trajectory.hex}: no users made ready: ${e.why}');
        return false;
      }
      if (users == null) {
        final (:loopUsers, :suits) = usersToHandOut.notYetStopped;
        await wait(
          trajectory,
          loopUsers.isEmpty && suits.isEmpty
              ? 'no loop user or suit free'
              : 'no loop user or suit free; not yet stopped: '
                    '${[...loopUsers, ...suits].join(', ')}',
        );
        return true;
      }
      final root = await send(
        UsersAssignedToTrajectory.kind,
        null,
        users.encode(),
      );
      if (!usersToHandOut.take(users, root)) {
        throw StateError('${users.loopUser}: not taken after ready');
      }
      held = (users, root);
    }
    final (users, _) = held;
    try {
      await machine.openSuitPrograms(users.suit, start.makeup.programsNetwork);
    } on StartOrStopFailed catch (e) {
      say('${trajectory.hex}: its programs cannot run: ${e.why}');
      return false;
    }
    try {
      await machine.startTrajectoryLoop(users.loopUser);
    } on StartOrStopFailed catch (e) {
      say('${trajectory.hex}: its loop did not start: ${e.why}');
      return false;
    }
    return true;
  }

  final tries = <TrajectoryId, int>{};
  final tryPending = <TrajectoryId>{};

  // Brings [trajectory] up again once the wait is over and the lane reaches
  // it, unless a try is already pending or the trajectory has gone.
  void retry(TrajectoryId trajectory) {
    if (!tryPending.add(trajectory)) return;
    final tried = tries[trajectory] = (tries[trajectory] ?? 0) + 1;
    final after = Duration(seconds: min(1 << min(tried, 6), 60));
    say('${trajectory.hex}: trying again in ${after.inSeconds}s');
    schedule(after, () {
      if (lane.isClosed) return;
      lane.add(() async {
        tryPending.remove(trajectory);
        final done = switch (started[trajectory]) {
          final start? => await bringUp(trajectory, start),
          null => true,
        };
        if (done) {
          tries.remove(trajectory);
        } else {
          retry(trajectory);
        }
      });
    });
  }

  /// Brings up every live trajectory with no users, oldest first.
  Future<void> bringUpWaiting() async {
    for (final MapEntry(key: trajectory, value: start)
        in started.entries.toList()) {
      if (usersToHandOut.of(trajectory) == null &&
          !await bringUp(trajectory, start)) {
        retry(trajectory);
      }
    }
  }

  /// Stops each of [loopUsers]' loops and closes each of [suits]' programs,
  /// recording which did not, so none is handed out while still running.
  Future<void> stopEach(
    Iterable<LoopUser> loopUsers,
    Iterable<Suit> suits,
  ) async {
    for (final user in loopUsers) {
      try {
        await machine.stopTrajectoryLoop(user);
        usersToHandOut.stopped(loopUser: user, done: true);
      } on StartOrStopFailed catch (e) {
        say('$user: did not stop: ${e.why}');
        usersToHandOut.stopped(loopUser: user, done: false);
      }
    }
    for (final suit in suits) {
      try {
        await machine.closeSuitPrograms(suit);
        usersToHandOut.stopped(suit: suit, done: true);
      } on StartOrStopFailed catch (e) {
        say('$suit: programs did not close: ${e.why}');
        usersToHandOut.stopped(suit: suit, done: false);
      }
    }
  }

  var stopTries = 0;
  var stopPending = false;

  // Stops again whatever did not stop, after a wait that doubles from 2s to a
  // minute, then brings up whoever waits.
  void retryStops() {
    final (:loopUsers, :suits) = usersToHandOut.notYetStopped;
    if (loopUsers.isEmpty && suits.isEmpty) {
      stopTries = 0;
      return;
    }
    if (stopPending) return;
    stopPending = true;
    final after = Duration(seconds: min(1 << min(++stopTries, 6), 60));
    say('stopping again in ${after.inSeconds}s');
    schedule(after, () {
      if (lane.isClosed) return;
      lane.add(() async {
        stopPending = false;
        final (:loopUsers, :suits) = usersToHandOut.notYetStopped;
        await stopEach(loopUsers, suits);
        retryStops();
        await bringUpWaiting();
      });
    });
  }

  /// Stops and frees every trajectory [ending] picks, forgets it, and once
  /// caught up ([stop]) brings up whoever waits, oldest first. Users whose
  /// loop or programs did not stop are not handed out until they have.
  Future<void> release(
    bool Function(TrajectoryId trajectory, MissionId mission) ending, {
    required bool stop,
  }) async {
    final freed = [
      for (final (users, _) in usersToHandOut.live)
        if (ending(users.trajectory, users.mission)) users,
    ];
    if (stop) {
      await stopEach(
        [for (final users in freed) users.loopUser],
        [for (final users in freed) users.suit],
      );
    }
    for (final users in freed) {
      router.ended(users.trajectory);
      usersToHandOut.free(users.trajectory);
    }
    final gone = [
      for (final MapEntry(key: trajectory, value: start) in started.entries)
        if (ending(trajectory, start.mission)) trajectory,
    ];
    for (final trajectory in gone) {
      router.ended(trajectory);
      waiting.remove(trajectory);
      started.remove(trajectory);
    }
    if (stop) {
      retryStops();
      await bringUpWaiting();
    }
  }

  var caughtUp = false;
  Future<void> take(Subscribed item) async {
    switch (item) {
      case Entry(:final kind, :final id, :final body)
          when kind == UsersAssignedToTrajectory.kind:
        final users =
            UsersAssignedToTrajectory.decode(body) ??
            (throw EntryUnreadable(id, 'not users assigned to a trajectory'));
        // An assignment recorded after its trajectory closed holds nothing:
        // the close already freed whatever the trajectory held.
        final start = started[users.trajectory];
        if (start == null) break;
        if (users.mission != start.mission) {
          throw EntryUnreadable(
            id,
            'assigns ${users.trajectory.hex} to mission ${users.mission.hex}, '
            'but it started in ${start.mission.hex}',
          );
        }
        if (!usersToHandOut.take(users, id)) {
          throw EntryUnreadable(
            id,
            'assigns ${users.loopUser} and ${users.suit}, which this box '
            'does not hand out or has already handed out',
          );
        }
        router.rooted(users.trajectory, item);
        if (caughtUp) deliver(users.trajectory, item);
      case Entry(:final kind, :final id, :final body)
          when kind == waitingToStartKind:
        try {
          waiting.add(
            WaitingToStart.fromJson(JsonObject.decode(utf8.decode(body)))
                .trajectory,
          );
        } on FormatException catch (e) {
          throw EntryUnreadable(id, e.message);
        }
      case Entry(:final id, recorded: final bytes):
        switch (readForTrajectoryFollowers(
          bytes,
          logbookId: id,
          trajectoryMakeup: TrajectoryMakeup.fromJson,
          rulesTable: RulesTable.fromJson,
        )) {
          // A settings choice is the airlock's to judge; it is routed as any
          // entry that is no decision.
          case NotADecision() || CallSettingsChosenRead():
            if (router.route(item) case final trajectory? when caughtUp) {
              deliver(trajectory, item);
            }
          case RulesVersionRead(:final version, :final table):
            final newest = rules = RulesVersion(version, table);
            for (final MapEntry(key: trajectory, value: start)
                in started.entries.toList()) {
              started[trajectory] = (
                mission: start.mission,
                makeup: start.makeup,
                at: start.at,
                signIns: newest.signInsCallsCouldGoAs(start.at),
              );
            }
            if (caughtUp) await bringUpWaiting();
          case TrajectoryStarts(
            :final trajectory,
            :final mission,
            :final trajectoryMakeup,
            :final address,
            :final containingAddress,
          ):
            // The docking station writes a rules version before it admits
            // anything, so a start before one is not one it wrote.
            final newest =
                rules ??
                (throw EntryUnreadable(
                  id,
                  'starts a trajectory before any rules version',
                ));
            final at = (address: address, containingAddress: containingAddress);
            final start = (
              mission: mission,
              makeup: trajectoryMakeup,
              at: at,
              signIns: newest.signInsCallsCouldGoAs(at),
            );
            started[trajectory] = start;
            router.started(trajectory, item);
            if (caughtUp && !await bringUp(trajectory, start)) {
              retry(trajectory);
            }
          case EventGoesOnTrajectory(:final trajectory):
            if (router.placed(trajectory, item) && caughtUp) {
              deliver(trajectory, item);
            }
          case MissionEndedRead(:final mission):
            await release((_, m) => m == mission, stop: caughtUp);
          case TrajectoryClosedRead(:final trajectory):
            await release((t, _) => t == trajectory, stop: caughtUp);
          // Neither starts a trajectory nor joins one, so no loop is handed it.
          case EventJoinsMission():
          case EventNotAdmittedRead():
            break;
          case UnreadableForTrajectoryFollowers(:final why):
            throw EntryUnreadable(id, why);
        }
      case CaughtUp():
        caughtUp = true;
        // A trajectory closed while trajectory_runner was down was freed in the
        // replay without its loop stopped, so nothing unheld may run on.
        final (:loopUsers, :suits) = usersToHandOut.unheld;
        await stopEach(loopUsers, suits);
        retryStops();
        for (final MapEntry(key: trajectory, value: start)
            in started.entries.toList()) {
          if (!await bringUp(trajectory, start)) retry(trajectory);
        }
    }
  }

  late final StreamSubscription<Subscribed> logbook;
  lane = StreamController(
    onListen: () => logbook = subscribe().listen(
      (item) => lane.add(() => take(item)),
      onError: lane.addError,
      onDone: lane.close,
    ),
    onPause: () => logbook.pause(),
    onResume: () => logbook.resume(),
    onCancel: () => logbook.cancel(),
  );
  await for (final work in lane.stream) {
    await work();
  }
}

void _later(Duration after, void Function() then) => Timer(after, then);

/// An entry trajectory_runner cannot read, such as one written under rules
/// this version no longer reads. Reading the logbook again meets it again.
final class EntryUnreadable implements Exception {
  const EntryUnreadable(this.entry, this.why);

  final ObjectId entry;
  final String why;

  @override
  String toString() => 'cannot read ${entry.hex}: $why';
}
