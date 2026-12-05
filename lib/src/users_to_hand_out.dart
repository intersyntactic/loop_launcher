import 'dart:collection';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart';
import 'package:is_shapes/is_shapes.dart' show MissionId, TrajectoryId;

import 'starts_and_stops_trajectory_processes.dart';
import 'users_assigned_to_trajectory.dart';

/// The users this box hands its trajectories, and which trajectory holds
/// which. Rebuilt from the logbook on every start.
///
/// [UserPools] for a box with pools of loop users and suits, where each
/// suit is wiped before it is handed out; [OneUserBox] for a box whose one
/// user, root, runs everything and is never wiped.
sealed class UsersToHandOut {
  /// The users a box hands out, from its settings: exactly one of
  /// [poolSize], a whole number of at least 1, and [oneUser], `root`. Throws
  /// [FormatException] saying what is wrong.
  static UsersToHandOut fromSettings({
    required String? poolSize,
    required String? oneUser,
    Future<void> Function(PooledSuit suit)? wipeSuit,
  }) => switch ((poolSize, oneUser)) {
    (final size?, null) => switch (int.tryParse(size)) {
      final n? when n >= 1 => UserPools(size: n, wipeSuit: wipeSuit),
      _ => throw const FormatException(
        'POOL_SIZE is not a whole number of at least 1',
      ),
    },
    (null, final one?) when OneUser.parse(one) != null => OneUserBox(),
    (null, _?) => throw const FormatException('ONE_USER is not root'),
    _ => throw const FormatException('set one of POOL_SIZE and ONE_USER=root'),
  };

  final _held = <TrajectoryId, (UsersAssignedToTrajectory, ObjectId)>{};
  final _loopsRunning = <LoopUser>{};
  final _suitsRunning = <Suit>{};

  /// Loop users whose loop, and suits whose programs, did not stop when
  /// asked. Neither is handed out until it has.
  ({Set<LoopUser> loopUsers, Set<Suit> suits}) get notYetStopped =>
      (loopUsers: {..._loopsRunning}, suits: {..._suitsRunning});

  /// Records whether [loopUser]'s loop, and [suit]'s programs, stopped.
  void stopped({LoopUser? loopUser, Suit? suit, required bool done}) {
    if (loopUser != null) {
      done ? _loopsRunning.remove(loopUser) : _loopsRunning.add(loopUser);
    }
    if (suit != null) {
      done ? _suitsRunning.remove(suit) : _suitsRunning.add(suit);
    }
  }

  /// Every loop user this box can hand out, held or not.
  List<LoopUser> get loopUsers;

  /// The loop users and suits no trajectory holds.
  ({List<LoopUser> loopUsers, List<Suit> suits}) get unheld;

  /// [trajectory]'s users and its chain root, if it has been handed any.
  (UsersAssignedToTrajectory, ObjectId)? of(TrajectoryId trajectory) =>
      _held[trajectory];

  Iterable<(UsersAssignedToTrajectory, ObjectId)> get live => _held.values;

  /// The trajectory [user] runs, if any.
  TrajectoryId? heldBy(LoopUser user) {
    for (final (users, _) in _held.values) {
      if (users.loopUser == user) return users.trajectory;
    }
    return null;
  }

  /// Free users for [trajectory], ready to hand out but not yet taken; null
  /// when none is free. Throws [StartOrStopFailed] when they could not be made
  /// ready.
  Future<UsersAssignedToTrajectory?> ready(
    TrajectoryId trajectory,
    MissionId mission,
  );

  /// Takes [users], recorded at [root]. False, taking nothing, when this box
  /// does not hand them out, when another trajectory holds either, or when
  /// their trajectory already holds others. Taking the users a trajectory
  /// already holds is done already: what trajectory_runner sends comes back on
  /// its subscription.
  bool take(UsersAssignedToTrajectory users, ObjectId root);

  bool _holdsAlready(UsersAssignedToTrajectory users) =>
      switch (_held[users.trajectory]) {
        (final held, _)? =>
          held.loopUser == users.loopUser && held.suit == users.suit,
        null => false,
      };

  /// Frees [trajectory]'s users, if it holds any.
  void free(TrajectoryId trajectory);
}

/// Pools of `loop-<n>` and `suit-<n>`, the same size, each trajectory taking
/// one of each. A suit is wiped before it is handed out.
final class UserPools extends UsersToHandOut {
  UserPools({
    required int size,
    Future<void> Function(PooledSuit suit)? wipeSuit,
  }) : _all = [
         for (var n = 1; n <= size; n++) PooledLoopUser.parse('loop-$n')!,
       ],
       _freeSuits = SplayTreeSet.of([
         for (var n = 1; n <= size; n++) PooledSuit.parse('suit-$n')!,
       ], (a, b) => a.n.compareTo(b.n)),
       _wipeSuit = wipeSuit ?? SystemdUnits().wipeSuit {
    _freeLoops.addAll(_all);
  }

  final List<PooledLoopUser> _all;
  final _freeLoops = SplayTreeSet<PooledLoopUser>((a, b) => a.n.compareTo(b.n));
  final SplayTreeSet<PooledSuit> _freeSuits;
  final Future<void> Function(PooledSuit suit) _wipeSuit;

  @override
  List<LoopUser> get loopUsers => _all;

  @override
  ({List<LoopUser> loopUsers, List<Suit> suits}) get unheld =>
      (loopUsers: [..._freeLoops], suits: [..._freeSuits]);

  @override
  Future<UsersAssignedToTrajectory?> ready(
    TrajectoryId trajectory,
    MissionId mission,
  ) async {
    final loop = _freeLoops
        .where((l) => !_loopsRunning.contains(l))
        .firstOrNull;
    final suit = _freeSuits
        .where((s) => !_suitsRunning.contains(s))
        .firstOrNull;
    if (loop == null || suit == null) return null;
    await _wipeSuit(suit);
    return UsersAssignedToTrajectory(
      trajectory: trajectory,
      mission: mission,
      loopUser: loop,
      suit: suit,
    );
  }

  @override
  bool take(UsersAssignedToTrajectory users, ObjectId root) {
    if (_holdsAlready(users)) return true;
    if ((users.loopUser, users.suit)
        case (final PooledLoopUser loop, final PooledSuit suit)
        when !_held.containsKey(users.trajectory) &&
            _freeLoops.contains(loop) &&
            _freeSuits.contains(suit)) {
      _freeLoops.remove(loop);
      _freeSuits.remove(suit);
      _held[users.trajectory] = (users, root);
      return true;
    }
    return false;
  }

  @override
  void free(TrajectoryId trajectory) {
    if (_held.remove(trajectory) case (final users, _)?) {
      if ((users.loopUser, users.suit) case (
        final PooledLoopUser loop,
        final PooledSuit suit,
      )) {
        _freeLoops.add(loop);
        _freeSuits.add(suit);
      }
    }
  }
}

/// Root alone, as both loop user and suit, for one trajectory at a time.
/// Root holds the box's sign-ins, so it is never wiped.
final class OneUserBox extends UsersToHandOut {
  @override
  List<LoopUser> get loopUsers => const [OneUser.root];

  @override
  ({List<LoopUser> loopUsers, List<Suit> suits}) get unheld => _held.isEmpty
      ? (loopUsers: const [OneUser.root], suits: const [OneUser.root])
      : (loopUsers: const [], suits: const []);

  @override
  Future<UsersAssignedToTrajectory?> ready(
    TrajectoryId trajectory,
    MissionId mission,
  ) async =>
      _held.isEmpty &&
          !_loopsRunning.contains(OneUser.root) &&
          !_suitsRunning.contains(OneUser.root)
      ? UsersAssignedToTrajectory(
          trajectory: trajectory,
          mission: mission,
          loopUser: OneUser.root,
          suit: OneUser.root,
        )
      : null;

  @override
  bool take(UsersAssignedToTrajectory users, ObjectId root) {
    if (_holdsAlready(users)) return true;
    if (users.loopUser != OneUser.root ||
        users.suit != OneUser.root ||
        _held.isNotEmpty) {
      return false;
    }
    _held[users.trajectory] = (users, root);
    return true;
  }

  @override
  void free(TrajectoryId trajectory) => _held.remove(trajectory);
}
