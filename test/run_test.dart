// Each live trajectory's loop is handed its own entries once caught up, and
// nothing after its mission ends; a trajectory with no room waits to start,
// recorded once, until a mission's end makes room.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_docking_station_api/is_docking_station_api.dart'
    show
        CallSettingsChosen,
        ChosenInDialog,
        DockingStationEntryKind,
        MissionEnded,
        NoTranslatorForSource,
        OperatorName,
        TrajectoryClosedByOperator,
        encodeDecision;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show AddressInExternalSystem;
import 'package:is_flight_rules/is_flight_rules.dart'
    show
        AnyEffort,
        AnyModel,
        InThread,
        MayChooseCallSettings,
        Person,
        ProgramsNetwork,
        RulesTable,
        TrajectoryMakeup;
import 'package:is_logbook_client/is_logbook_client.dart'
    show CaughtUp, Entry, Subscribed;
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show Effort, ModelAndSignIn, ModelName, ModelSignInName;
import 'package:is_trajectory_runner/is_trajectory_runner.dart';
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart'
    show LoopUser, OneUser, Suit;
import 'package:is_shapes/is_shapes.dart'
    show
        ActorId,
        DecidedBy,
        MissionId,
        PersonAccounts,
        PersonName,
        RuleName,
        TrajectoryId;
import 'package:test/test.dart';

void main() {
  final turn = Kind.parse('turn')!;
  final returned = Kind.parse('returned')!;
  Entry entry(
    Kind kind,
    ObjectId? previous,
    Uint8List body, {
    TrajectoryId? on,
  }) {
    final recorded = Uint8List.fromList([
      ...utf8.encode('${kind.name}\n${previous?.hex ?? '-'}\n'),
      ...body,
    ]);
    return Entry(
      id: ObjectId.of(recorded),
      kind: kind,
      previous: previous,
      trajectory: on,
      recorded: recorded,
    );
  }

  // loop-[n] and suit-[n], or root as both when [n] is null.
  Entry assigned(TrajectoryId trajectory, MissionId mission, int? n) => entry(
    UsersAssignedToTrajectory.kind,
    null,
    UsersAssignedToTrajectory(
      trajectory: trajectory,
      mission: mission,
      loopUser: n == null ? OneUser.root : LoopUser.parse('loop-$n')!,
      suit: n == null ? OneUser.root : Suit.parse('suit-$n')!,
    ).encode(),
    on: trajectory,
  );

  Entry said(TrajectoryId on, ObjectId previous, String text) =>
      entry(turn, previous, Uint8List.fromList(utf8.encode(text)), on: on);

  // The thread of the admission numbered [n].
  String threadOf(int n) => 'teams:19:x;messageid=$n';

  // A rules version starting every trajectory's calls on [starting], and
  // letting the one [admitted] numbered n also choose each of [choices][n].
  Entry rulesVersion({
    String starting = 'team',
    Map<int, List<String>> choices = const {},
  }) {
    final nick = PersonName.parse('nick')!;
    final table = RulesTable.of(
      startingModel: ModelAndSignIn(
        signIn: ModelSignInName.parse(starting)!,
        model: ModelName.parse('m')!,
      ),
      people: PersonAccounts.of({
        nick: {ActorId.parse('teams:t/p')!},
      }),
      rules: [
        for (final MapEntry(key: n, value: signIns) in choices.entries)
          for (final signIn in signIns)
            MayChooseCallSettings(
              name: RuleName.parse('choose-$signIn-$n')!,
              who: Person(nick),
              where: InThread(AddressInExternalSystem.parse(threadOf(n))!),
              signIn: ModelSignInName.parse(signIn)!,
              models: const AnyModel(),
              effort: const AnyEffort(),
            ),
      ],
    )!;
    return entry(
      DockingStationEntryKind.rulesVersion,
      null,
      Uint8List.fromList(utf8.encode(jsonEncode(table.toJson()))),
    );
  }

  // A makeup with no programs and no given tools.
  final makeupJson = jsonEncode(
    TrajectoryMakeup.of(
      programsNetwork: ProgramsNetwork.noNetworkOfTheirOwn,
      programsItMayRun: const [],
      programsItNeeds: const [],
      givenTools: const [],
    )!.toJson(),
  );

  // An admission that starts a mission and its first trajectory, in the
  // thread [threadOf] names, made up of [makeupJson] or [makeup] when given.
  // [n] keeps each one's bytes, and so its ids, its own.
  Entry admitted(int n, {String? makeup}) => entry(
    DockingStationEntryKind.eventAdmittedToMission,
    null,
    Uint8List.fromList(
      utf8.encode(
        '{"decisionFormat":2,"event":"${n.toRadixString(16).padLeft(64, '0')}","by":"rules",'
        '"translatedEvent":{"case":"message-said",'
        '"addressInExternalSystem":"${threadOf(n)}",'
        '"containingAddress":"teams:19:x",'
        '"key":"message:$n","node":{"shape":"UserSaid",'
        '"author":"teams:t/p","source":"19:x;messageid=$n|1","text":"hi"}},'
        '"startsTrajectory":true,"startsMission":true,'
        '"trajectoryMakeup":${makeup ?? makeupJson},'
        '"startsTurn":true}',
      ),
    ),
  );

  // Something said on [trajectory], [n] keeping its bytes its own.
  Entry saidOn(int n, TrajectoryId trajectory) => entry(
    DockingStationEntryKind.eventAdmittedToMission,
    null,
    Uint8List.fromList(
      utf8.encode(
        '{"decisionFormat":2,"event":"${n.toRadixString(16).padLeft(64, '0')}","by":"rules",'
        '"translatedEvent":{"case":"message-said",'
        '"addressInExternalSystem":"teams:19:x;messageid=$n",'
        '"containingAddress":"teams:19:x",'
        '"key":"message:$n","node":{"shape":"UserSaid",'
        '"author":"teams:t/p","source":"19:x;messageid=$n|1","text":"hi"}},'
        '"trajectory":"${trajectory.hex}","startsTurn":true}',
      ),
    ),
  );

  // Someone joining the thread [mission] is in, [n] keeping its bytes its own.
  Entry joined(int n, MissionId mission) => entry(
    DockingStationEntryKind.eventAdmittedToMission,
    null,
    Uint8List.fromList(
      utf8.encode(
        '{"decisionFormat":2,"event":"${n.toRadixString(16).padLeft(64, '0')}","by":"rules",'
        '"translatedEvent":{"case":"actors-joined-address",'
        '"addressInExternalSystem":"teams:19:x",'
        '"key":"join:$n","joiners":["teams:t/q"]},'
        '"mission":"${mission.hex}"}',
      ),
    ),
  );

  Entry notAdmitted() {
    final (kind, body) = encodeDecision(
      NoTranslatorForSource(ObjectId.parse('f6' * 32)!, by: DecidedBy.rules),
    );
    return entry(kind, null, body);
  }

  Entry ended(MissionId mission) {
    final (kind, body) = encodeDecision(
      MissionEnded(
        ObjectId.parse('e5' * 32)!,
        by: DecidedBy.rules,
        mission: mission,
      ),
    );
    return entry(kind, null, body);
  }

  TrajectoryId trajectoryOf(Entry admitted) =>
      TrajectoryId.startedBy(admitted.entryId);
  MissionId missionOf(Entry admitted) => MissionId.startedBy(admitted.entryId);

  // A person's close of [admitted]'s trajectory.
  Entry closed(Entry admitted, int n) => entry(
    DockingStationEntryKind.trajectoryClosed,
    null,
    Uint8List.fromList(
      utf8.encode(
        '{"decisionFormat":2,"event":"${(0xc000 + n).toRadixString(16).padLeft(64, '0')}",'
        '"by":"rules","translatedEvent":'
        '{"case":"person-asked-to-close-trajectory",'
        '"addressInExternalSystem":"teams:19:x;messageid=$n",'
        '"containingAddress":"teams:19:x","key":"invoke:$n",'
        '"from":"teams:t/p","message":"19:x;messageid=$n|1",'
        '"trajectory":"${trajectoryOf(admitted).hex}"},'
        '"trajectory":"${trajectoryOf(admitted).hex}",'
        '"mission":"${missionOf(admitted).hex}"}',
      ),
    ),
  );

  // An operator's close of [admitted]'s trajectory, which names no event.
  Entry closedByOperator(Entry admitted) {
    final (kind, body) = encodeDecision(
      TrajectoryClosedByOperator(
        trajectory: trajectoryOf(admitted),
        mission: missionOf(admitted),
        operator: OperatorName.parse('nick')!,
        reason: 'stuck in a loop',
      ),
    );
    return entry(kind, null, body);
  }

  // A logbook that takes what trajectory_runner sends and hands it back on the
  // subscription.
  ({
    StreamController<Subscribed> logbook,
    List<Entry> sent,
    List<String> said,
    _Machine machine,
    TrajectoryRouter router,
    List<(TrajectoryId, Entry)> delivered,
    List<(Duration, void Function())> scheduled,
    Future<void> run,
  })
  // Pools of [users] loop users and suits, or root alone when [users] is
  // null.
  runner({required int? users, required String loopLimits}) {
    final logbook = StreamController<Subscribed>();
    final sent = <Entry>[];
    final said = <String>[];
    final machine = _Machine();
    final delivered = <(TrajectoryId, Entry)>[];
    final scheduled = <(Duration, void Function())>[];
    final router = TrajectoryRouter(
      outcomeKinds: {returned},
      proposalOf: (_, body) => ObjectId.parse(utf8.decode(body)),
    );
    final run = runTrajectoryRunner(
      subscribe: () => logbook.stream,
      send: (kind, previous, body) async {
        final e = entry(kind, previous, body);
        sent.add(e);
        logbook.add(e);
        return e.id;
      },
      usersToHandOut: switch (users) {
        final size? => UserPools(
          size: size,
          wipeSuit: (suit) async => machine.calls.add('wipe $suit'),
        ),
        null => OneUserBox(),
      },
      router: router,
      deliver: (trajectory, entry) => delivered.add((trajectory, entry)),
      loopLimits: LoopLimitPerModelSignIn.parse(loopLimits)!,
      machine: machine,
      say: said.add,
      schedule: (after, then) => scheduled.add((after, then)),
    );
    return (
      logbook: logbook,
      sent: sent,
      said: said,
      machine: machine,
      router: router,
      delivered: delivered,
      scheduled: scheduled,
      run: run,
    );
  }

  List<String> kindsOf(Iterable<Entry> entries) => [
    for (final e in entries) e.kind.name,
  ];

  test("once caught up, a trajectory's entries go to its loop, its history "
      "first, and none after its mission ends", () async {
    final l = runner(users: 2, loopLimits: 'team:4');
    final [pA, pB] = [admitted(1), admitted(2)];
    final mission = missionOf(pA);
    final a = trajectoryOf(pA);
    final b = trajectoryOf(pB);
    final rootA = assigned(a, mission, 1);
    final rootB = assigned(b, missionOf(pB), 2);
    final a1 = said(a, rootA.id, 'a1');
    l.logbook
      ..add(rulesVersion())
      ..add(pA)
      ..add(pB)
      ..add(rootA)
      ..add(rootB)
      ..add(a1)
      ..add(const CaughtUp(null));
    await pumpEventQueue();
    expect(l.delivered, isEmpty, reason: 'before caught up, history only');
    expect(l.router.history(a), [pA, rootA, a1]);
    l.machine.calls.clear();

    final a2 = said(a, a1.id, 'a2');
    final b1 = said(b, rootB.id, 'b1');
    final outcome = entry(
      returned,
      null,
      Uint8List.fromList(utf8.encode(a2.id.hex)),
    );
    l.logbook
      ..add(a2)
      ..add(b1)
      ..add(entry(turn, null, Uint8List(0)))
      ..add(outcome);
    await pumpEventQueue();
    expect(l.delivered, [(a, a2), (b, b1), (a, outcome)]);

    l.logbook
      ..add(ended(mission))
      ..add(said(a, a2.id, 'late'));
    await pumpEventQueue();
    expect(l.delivered, hasLength(3), reason: 'nothing after the end');
    expect(l.router.history(a), isEmpty);
    expect(l.machine.calls, ['stop loop-1', 'close suit-1']);

    await l.logbook.close();
    await l.run;
  });

  test('an admission placed on a live trajectory goes to its loop; one on a '
      'trajectory not live, a join and a refusal go to none', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    final start = admitted(1);
    l.logbook
      ..add(rulesVersion())
      ..add(start)
      ..add(const CaughtUp(null));
    await pumpEventQueue();
    final trajectory = trajectoryOf(start);
    final followUp = saidOn(2, trajectory);
    final elsewhere = saidOn(3, TrajectoryId.parse('a7' * 32)!);
    final join = joined(4, missionOf(start));
    l.logbook
      ..add(followUp)
      ..add(elsewhere)
      ..add(join)
      ..add(notAdmitted());
    await pumpEventQueue();
    expect(l.delivered.last, (trajectory, followUp));
    expect(
      [for (final (_, e) in l.delivered) e.kind.name],
      ['users-assigned-to-trajectory', 'event-admitted-to-mission'],
    );
    expect(l.router.history(trajectory), [start, l.sent.single, followUp]);

    await l.logbook.close();
    await l.run;
  });

  test('a settings choice, the airlock\'s to judge, goes to no loop and '
      'stops nothing', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    final start = admitted(1);
    final choice = entry(
      DockingStationEntryKind.callSettingsChosen,
      null,
      Uint8List.fromList(
        utf8.encode(
          jsonEncode(
            CallSettingsChosen(
              event: ObjectId.parse('c5' * 32)!,
              chooser: ActorId.parse('teams:t/p')!,
              settings: ModelAndSignIn(
                signIn: ModelSignInName.parse('team')!,
                model: ModelName.parse('m')!,
              ),
              effort: Effort.medium,
              how: const ChosenInDialog(),
            ).toJson(),
          ),
        ),
      ),
    );
    l.logbook
      ..add(rulesVersion())
      ..add(start)
      ..add(const CaughtUp(null))
      ..add(choice);
    await pumpEventQueue();
    final trajectory = trajectoryOf(start);
    final followUp = saidOn(2, trajectory);
    l.logbook.add(followUp);
    await pumpEventQueue();
    expect(l.delivered.last, (trajectory, followUp));
    expect(l.router.history(trajectory), [start, l.sent.single, followUp]);

    await l.logbook.close();
    await l.run;
  });

  test("the logbook's records of who reads go to no loop and stop nothing, "
      'in the backlog and as the head it caught up to', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    Entry readRecord(String kind, String reader) => entry(
      Kind.parse(kind)!,
      null,
      Uint8List.fromList(utf8.encode(jsonEncode({'reader': reader}))),
    );
    final start = admitted(1);
    final ours = readRecord('read-accepted', 'trajectory-runner');
    l.logbook
      ..add(readRecord('read-accepted', 'trajectory-runner'))
      ..add(rulesVersion())
      ..add(readRecord('read-refused', 'someone'))
      ..add(start)
      ..add(ours)
      ..add(CaughtUp(ours.id));
    await pumpEventQueue();
    final trajectory = trajectoryOf(start);
    expect(l.sent, hasLength(1), reason: 'the trajectory was brought up');

    l.logbook.add(readRecord('read-accepted', 'airlock'));
    final followUp = saidOn(2, trajectory);
    l.logbook.add(followUp);
    await pumpEventQueue();
    expect([for (final (_, e) in l.delivered) e], [l.sent.single, followUp]);
    expect(l.router.history(trajectory), [start, l.sent.single, followUp]);

    await l.logbook.close();
    await l.run;
  });

  test(
    'after a restart, a loop whose trajectory closed while trajectory_runner '
    'was down is stopped once caught up, before its user is handed out '
    'again',
    () async {
      final l = runner(users: 1, loopLimits: 'team:4');
      final p1 = admitted(1);
      final p2 = admitted(2);
      l.logbook
        ..add(rulesVersion())
        ..add(p1)
        ..add(assigned(trajectoryOf(p1), missionOf(p1), 1))
        ..add(closed(p1, 1))
        ..add(p2)
        ..add(const CaughtUp(null));
      await pumpEventQueue();
      expect(l.machine.calls.take(2), ['stop loop-1', 'close suit-1']);
      expect(l.machine.calls.skip(2), [
        'wipe suit-1',
        'open suit-1 noNetworkOfTheirOwn',
        'start loop-1',
      ]);
      expect(
        UsersAssignedToTrajectory.decode(l.sent.single.body)!.trajectory,
        trajectoryOf(p2),
      );

      await l.logbook.close();
      await l.run;
    },
  );

  test('a Team-login trajectory past the limit, or one finding no user '
      'free, waits with no users, recorded once, until a mission ends; '
      'the oldest waiting starts first', () async {
    final l = runner(users: 3, loopLimits: 'team:2,other:9');
    final [p1, p2, p3, p4, p5] = [
      admitted(1),
      admitted(2),
      admitted(3),
      admitted(4),
      admitted(5),
    ];
    l.logbook
      ..add(
        rulesVersion(
          starting: 'other',
          choices: {
            1: ['team'],
            2: ['team'],
            3: ['team'],
          },
        ),
      )
      ..add(const CaughtUp(null))
      ..add(p1)
      ..add(p2)
      ..add(p3)
      ..add(p4)
      ..add(p5);
    await pumpEventQueue();
    expect(kindsOf(l.sent), [
      'users-assigned-to-trajectory',
      'users-assigned-to-trajectory',
      'waiting-to-start', // p3: the Team login is at its limit
      'users-assigned-to-trajectory', // p4: not on the Team login
      'waiting-to-start', // p5: no user free
    ]);
    expect(
      utf8.decode(l.sent[2].body),
      '{"trajectory":"${trajectoryOf(p3).hex}"}',
    );
    expect(l.sent[2].previous, isNull);
    final first = UsersAssignedToTrajectory.decode(l.sent[0].body)!;
    expect(first.trajectory, trajectoryOf(p1));
    expect(first.mission, missionOf(p1), reason: 'ids hash the bytes');
    expect(l.router.history(trajectoryOf(p1)).map((e) => e.id), [
      p1.id,
      l.sent[0].id,
    ], reason: 'the feed starts with the admission, then the root');
    expect(l.machine.calls.where((c) => c.startsWith('start')), [
      'start loop-1',
      'start loop-2',
      'start loop-3',
    ]);

    l.logbook.add(ended(missionOf(p1)));
    await pumpEventQueue();
    expect(kindsOf(l.sent.skip(5)), ['users-assigned-to-trajectory']);
    expect(
      UsersAssignedToTrajectory.decode(l.sent[5].body)!.trajectory,
      trajectoryOf(p3),
    );
    expect(l.machine.calls.skip(15), [
      'stop loop-1',
      'close suit-1',
      'wipe suit-1',
      'open suit-1 noNetworkOfTheirOwn',
      'start loop-1',
    ]);

    await l.logbook.close();
    await l.run;
  });

  test('a restart reads who is waiting from the logbook, and does not '
      'record it again', () async {
    final l = runner(users: 3, loopLimits: 'team:1');
    final [p1, p2] = [admitted(1), admitted(2)];
    l.logbook
      ..add(rulesVersion())
      ..add(p1)
      ..add(p2)
      ..add(
        entry(
          waitingToStartKind,
          null,
          Uint8List.fromList(
            utf8.encode('{"trajectory":"${trajectoryOf(p2).hex}"}'),
          ),
        ),
      )
      ..add(const CaughtUp(null));
    await pumpEventQueue();
    expect(kindsOf(l.sent), ['users-assigned-to-trajectory']);
    expect(l.said, isEmpty);

    await l.logbook.close();
    await l.run;
  });

  test('each sign-in has its own limit; a trajectory holds a place under '
      'every sign-in its rules allow, and waits on one with no limit '
      'set', () async {
    final l = runner(users: 5, loopLimits: 'claude:1,chatgpt:1,start:9');
    final [p1, p2, p3, p4, p5] = [
      admitted(1),
      admitted(2),
      admitted(3),
      admitted(4),
      admitted(5),
    ];
    l.logbook
      ..add(
        rulesVersion(
          starting: 'start',
          choices: {
            1: ['claude'],
            2: ['chatgpt'],
            3: ['claude'],
            4: ['claude', 'chatgpt'],
            5: ['other'],
          },
        ),
      )
      ..add(const CaughtUp(null))
      ..add(p1)
      ..add(p2)
      ..add(p3)
      ..add(p4)
      ..add(p5);
    await pumpEventQueue();
    expect(kindsOf(l.sent), [
      'users-assigned-to-trajectory',
      'users-assigned-to-trajectory',
      'waiting-to-start',
      'waiting-to-start',
      'waiting-to-start',
    ]);
    expect(l.said, [
      '${trajectoryOf(p3).hex}: waiting to start: '
          'claude is at its limit of 1',
      '${trajectoryOf(p4).hex}: waiting to start: '
          'claude is at its limit of 1',
      '${trajectoryOf(p5).hex}: waiting to start: '
          'no loop limit is set for other',
    ]);

    l.logbook.add(ended(missionOf(p1)));
    await pumpEventQueue();
    expect(kindsOf(l.sent.skip(5)), ['users-assigned-to-trajectory']);
    expect(
      UsersAssignedToTrajectory.decode(l.sent[5].body)!.trajectory,
      trajectoryOf(p3),
      reason: 'the oldest waiting takes the free claude place',
    );

    await l.logbook.close();
    await l.run;
  });

  test("a closed trajectory's loop stops and its users go to the oldest "
      'waiting; its mission and the others run on', () async {
    final l = runner(users: 2, loopLimits: 'team:4');
    final [p1, p2, p3] = [admitted(1), admitted(2), admitted(3)];
    l.logbook
      ..add(rulesVersion())
      ..add(const CaughtUp(null))
      ..add(p1)
      ..add(p2)
      ..add(p3);
    await pumpEventQueue();
    expect(kindsOf(l.sent), [
      'users-assigned-to-trajectory',
      'users-assigned-to-trajectory',
      'waiting-to-start',
    ]);

    l.logbook.add(closed(p1, 1));
    await pumpEventQueue();
    expect(l.machine.calls.skip(10), [
      'stop loop-1',
      'close suit-1',
      'wipe suit-1',
      'open suit-1 noNetworkOfTheirOwn',
      'start loop-1',
    ]);
    expect(
      UsersAssignedToTrajectory.decode(l.sent[3].body)!.trajectory,
      trajectoryOf(p3),
    );
    expect(l.router.history(trajectoryOf(p1)), isEmpty);
    expect(l.router.history(trajectoryOf(p2)), isNotEmpty);

    await l.logbook.close();
    await l.run;
  });

  test("an operator's close stops the loop and frees its users as a "
      "person's does", () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    final [p1, p2] = [admitted(1), admitted(2)];
    l.logbook
      ..add(rulesVersion())
      ..add(const CaughtUp(null))
      ..add(p1)
      ..add(p2);
    await pumpEventQueue();
    expect(kindsOf(l.sent), [
      'users-assigned-to-trajectory',
      'waiting-to-start',
    ]);

    l.logbook.add(closedByOperator(p1));
    await pumpEventQueue();
    expect(l.machine.calls.skip(5), [
      'stop loop-1',
      'close suit-1',
      'wipe suit-1',
      'open suit-1 noNetworkOfTheirOwn',
      'start loop-1',
    ]);
    expect(
      UsersAssignedToTrajectory.decode(l.sent[2].body)!.trajectory,
      trajectoryOf(p2),
    );
    expect(l.router.history(trajectoryOf(p1)), isEmpty);

    await l.logbook.close();
    await l.run;
  });

  test('a closed trajectory that was waiting never starts', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    final [p1, p2] = [admitted(1), admitted(2)];
    l.logbook
      ..add(rulesVersion())
      ..add(const CaughtUp(null))
      ..add(p1)
      ..add(p2)
      ..add(closed(p2, 2))
      ..add(ended(missionOf(p1)));
    await pumpEventQueue();
    expect(kindsOf(l.sent), [
      'users-assigned-to-trajectory',
      'waiting-to-start',
    ]);
    expect(l.router.history(trajectoryOf(p2)), isEmpty);

    await l.logbook.close();
    await l.run;
  });

  test('a trajectory allowed two sign-ins uses up both limits', () async {
    final l = runner(users: 3, loopLimits: 'claude:1,chatgpt:1,start:9');
    final [p1, p2] = [admitted(1), admitted(2)];
    l.logbook
      ..add(
        rulesVersion(
          starting: 'start',
          choices: {
            1: ['claude', 'chatgpt'],
            2: ['chatgpt'],
          },
        ),
      )
      ..add(const CaughtUp(null))
      ..add(p1)
      ..add(p2);
    await pumpEventQueue();
    expect(kindsOf(l.sent), [
      'users-assigned-to-trajectory',
      'waiting-to-start',
    ]);

    await l.logbook.close();
    await l.run;
  });

  test('a loop start the machine refuses is tried again after 2s, then 4s, '
      'until it starts, with its users handed out once', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    l.machine.refusedStarts = 2;
    l.logbook
      ..add(rulesVersion())
      ..add(const CaughtUp(null))
      ..add(admitted(1));
    await pumpEventQueue();
    expect(
      [for (final (after, _) in l.scheduled) after],
      [const Duration(seconds: 2)],
    );

    l.scheduled.last.$2();
    await pumpEventQueue();
    expect(
      [for (final (after, _) in l.scheduled) after],
      [const Duration(seconds: 2), const Duration(seconds: 4)],
    );

    l.scheduled.last.$2();
    await pumpEventQueue();
    expect(l.scheduled, hasLength(2), reason: 'started, so no more tries');
    expect(l.machine.calls, [
      'stop loop-1',
      'close suit-1',
      'wipe suit-1',
      for (var i = 0; i < 3; i++) ...[
        'open suit-1 noNetworkOfTheirOwn',
        'start loop-1',
      ],
    ]);
    expect(kindsOf(l.sent), ['users-assigned-to-trajectory']);

    await l.logbook.close();
    await l.run;
  });

  test('a trajectory closed while its try waits is not tried', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    l.machine.refusedStarts = 1;
    final p = admitted(1);
    l.logbook
      ..add(rulesVersion())
      ..add(const CaughtUp(null))
      ..add(p);
    await pumpEventQueue();
    l.logbook.add(closed(p, 1));
    await pumpEventQueue();
    l.machine.calls.clear();

    l.scheduled.single.$2();
    await pumpEventQueue();
    expect(l.machine.calls, isEmpty);
    expect(l.scheduled, hasLength(1));

    await l.logbook.close();
    await l.run;
  });

  test('a one-user box hands root to one trajectory at a time, as loop user '
      'and suit', () async {
    final l = runner(users: null, loopLimits: 'team:4');
    final [p1, p2] = [admitted(1), admitted(2)];
    l.logbook
      ..add(rulesVersion())
      ..add(const CaughtUp(null))
      ..add(p1)
      ..add(p2);
    await pumpEventQueue();
    expect(kindsOf(l.sent), [
      'users-assigned-to-trajectory',
      'waiting-to-start',
    ]);
    final first = UsersAssignedToTrajectory.decode(l.sent.first.body)!;
    expect((first.loopUser, first.suit), (OneUser.root, OneUser.root));

    l.logbook.add(closed(p1, 1));
    await pumpEventQueue();
    expect(l.machine.calls, [
      'stop root',
      'close root',
      'open root noNetworkOfTheirOwn',
      'start root',
      'stop root',
      'close root',
      'open root noNetworkOfTheirOwn',
      'start root',
    ]);
    expect(
      UsersAssignedToTrajectory.decode(l.sent.last.body)!.trajectory,
      trajectoryOf(p2),
    );

    await l.logbook.close();
    await l.run;
  });

  for (final (box, users, n) in [
    ('a pooled box, root', 1, null),
    ('a pooled box, a user past its size', 1, 2),
    ('a one-user box, a pooled user', null, 1),
  ]) {
    test('on $box: an assignment of users the box does not hand out stops '
        'it, naming the entry', () async {
      final l = runner(users: users, loopLimits: 'team:4');
      final p1 = admitted(1);
      final foreign = assigned(trajectoryOf(p1), missionOf(p1), n);
      final stopped = expectLater(
        l.run,
        throwsA(
          isA<EntryUnreadable>().having((e) => e.entry, 'entry', foreign.id),
        ),
      );
      l.logbook
        ..add(rulesVersion())
        ..add(p1)
        ..add(foreign);
      await stopped;
      expect(l.machine.calls, isEmpty);
    });
  }

  for (final (box, users, n) in [
    ('a pooled box', 2, 1),
    ('a one-user box', null, null),
  ]) {
    test('on $box, a second trajectory assigned users another holds stops '
        'it, naming the entry', () async {
      final l = runner(users: users, loopLimits: 'team:4');
      final [p1, p2] = [admitted(1), admitted(2)];
      final second = assigned(trajectoryOf(p2), missionOf(p2), n);
      final stopped = expectLater(
        l.run,
        throwsA(
          isA<EntryUnreadable>().having((e) => e.entry, 'entry', second.id),
        ),
      );
      l.logbook
        ..add(rulesVersion())
        ..add(p1)
        ..add(p2)
        ..add(assigned(trajectoryOf(p1), missionOf(p1), n))
        ..add(second);
      await stopped;
      expect(l.machine.calls, isEmpty);
    });
  }

  for (final (box, users, loop, suit) in [
    ('a pooled box', 1, 'loop-1', 'suit-1'),
    ('a one-user box', null, 'root', 'root'),
  ]) {
    test('on $box, a loop that did not stop is not handed to the next '
        'trajectory until a later stop succeeds', () async {
      final l = runner(users: users, loopLimits: 'team:4');
      final [p1, p2] = [admitted(1), admitted(2)];
      l.logbook
        ..add(rulesVersion())
        ..add(const CaughtUp(null))
        ..add(p1)
        ..add(p2);
      await pumpEventQueue();
      l.machine.calls.clear();
      l.machine.refusedStops = 1;

      l.logbook.add(closed(p1, 1));
      await pumpEventQueue();
      expect(l.machine.calls, ['stop $loop', 'close $suit']);
      expect(kindsOf(l.sent), [
        'users-assigned-to-trajectory',
        'waiting-to-start',
      ], reason: 'the next trajectory waits while the old loop runs');

      l.machine.calls.clear();
      l.scheduled.last.$2();
      await pumpEventQueue();
      expect(l.machine.calls, [
        'stop $loop',
        if (users != null) 'wipe $suit',
        'open $suit noNetworkOfTheirOwn',
        'start $loop',
      ]);
      expect(
        UsersAssignedToTrajectory.decode(l.sent.last.body)!.trajectory,
        trajectoryOf(p2),
      );

      await l.logbook.close();
      await l.run;
    });
  }

  test('an assignment naming a mission other than its trajectory\'s stops '
      'it, naming the entry', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    final [p1, p2] = [admitted(1), admitted(2)];
    final wrong = assigned(trajectoryOf(p1), missionOf(p2), 1);
    final stopped = expectLater(
      l.run,
      throwsA(isA<EntryUnreadable>().having((e) => e.entry, 'entry', wrong.id)),
    );
    l.logbook
      ..add(rulesVersion())
      ..add(p1)
      ..add(wrong);
    await stopped;
  });

  test('an assignment recorded after its trajectory closed holds nothing, '
      'so root goes to the next trajectory', () async {
    final l = runner(users: null, loopLimits: 'team:4');
    final [p1, p2] = [admitted(1), admitted(2)];
    l.logbook
      ..add(rulesVersion())
      ..add(p1)
      ..add(closed(p1, 1))
      ..add(assigned(trajectoryOf(p1), missionOf(p1), null))
      ..add(p2)
      ..add(const CaughtUp(null));
    await pumpEventQueue();
    expect(
      UsersAssignedToTrajectory.decode(l.sent.single.body)!.trajectory,
      trajectoryOf(p2),
    );

    await l.logbook.close();
    await l.run;
  });

  test('an admission whose makeup this version cannot read stops it, naming '
      'the entry', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    final old = admitted(1, makeup: '{"whatMayLeaveThisMachine":{}}');
    final stopped = expectLater(
      l.run,
      throwsA(isA<EntryUnreadable>().having((e) => e.entry, 'entry', old.id)),
    );
    l.logbook
      ..add(rulesVersion())
      ..add(old);
    await stopped;
    expect(l.machine.calls, isEmpty);
  });

  test('a start before any rules version stops it, naming the entry', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    final early = admitted(1);
    final stopped = expectLater(
      l.run,
      throwsA(
        isA<EntryUnreadable>()
            .having((e) => e.entry, 'entry', early.id)
            .having((e) => e.why, 'why', contains('before any rules version')),
      ),
    );
    l.logbook.add(early);
    await stopped;
    expect(l.machine.calls, isEmpty);
  });

  test(
    'a new rules version recounts: one waiting on a sign-in it can no '
    'longer go as starts, and a running loop now over a limit runs on',
    () async {
      final l = runner(users: 3, loopLimits: 'team:9,claude:1');
      final [p1, p2, p3] = [admitted(1), admitted(2), admitted(3)];
      l.logbook
        ..add(
          rulesVersion(
            choices: {
              1: ['claude'],
              2: ['claude'],
            },
          ),
        )
        ..add(const CaughtUp(null))
        ..add(p1)
        ..add(p2);
      await pumpEventQueue();
      expect(kindsOf(l.sent), [
        'users-assigned-to-trajectory',
        'waiting-to-start', // p2: claude is at its limit
      ]);
      l.machine.calls.clear();

      // p2 may no longer choose claude, so it starts; p1 keeps its loop.
      l.logbook.add(
        rulesVersion(
          choices: {
            1: ['claude'],
          },
        ),
      );
      await pumpEventQueue();
      expect(kindsOf(l.sent.skip(2)), ['users-assigned-to-trajectory']);
      expect(
        UsersAssignedToTrajectory.decode(l.sent[2].body)!.trajectory,
        trajectoryOf(p2),
      );

      // Every trajectory may now choose claude: p3 waits, p1 and p2 run on.
      l.logbook
        ..add(
          rulesVersion(
            choices: {
              1: ['claude'],
              2: ['claude'],
              3: ['claude'],
            },
          ),
        )
        ..add(p3);
      await pumpEventQueue();
      expect(kindsOf(l.sent.skip(3)), ['waiting-to-start']);
      expect(l.machine.calls.where((c) => c.startsWith('stop')), isEmpty);

      await l.logbook.close();
      await l.run;
    },
  );

  test('a try due after the logbook ends does nothing', () async {
    final l = runner(users: 1, loopLimits: 'team:4');
    l.machine.refusedStarts = 1;
    l.logbook
      ..add(rulesVersion())
      ..add(const CaughtUp(null))
      ..add(admitted(1));
    await pumpEventQueue();
    await l.logbook.close();
    await l.run;
    l.machine.calls.clear();

    l.scheduled.single.$2();
    await pumpEventQueue();
    expect(l.machine.calls, isEmpty);
  });
}

final class _Machine implements StartsAndStopsTrajectoryProcesses {
  final calls = <String>[];

  /// How many loop starts to refuse before one is done.
  var refusedStarts = 0;

  @override
  Future<void> openSuitPrograms(Suit suit, ProgramsNetwork network) async =>
      calls.add('open $suit ${network.name}');

  @override
  Future<void> closeSuitPrograms(Suit suit) async => calls.add('close $suit');

  @override
  Future<void> startTrajectoryLoop(LoopUser user) async {
    calls.add('start $user');
    if (refusedStarts > 0) {
      refusedStarts--;
      throw const StartOrStopFailed('start request repeated too quickly');
    }
  }

  /// How many loop stops to refuse before one is done.
  var refusedStops = 0;

  @override
  Future<void> stopTrajectoryLoop(LoopUser user) async {
    calls.add('stop $user');
    if (refusedStops > 0) {
      refusedStops--;
      throw const StartOrStopFailed('stop timed out');
    }
  }
}
