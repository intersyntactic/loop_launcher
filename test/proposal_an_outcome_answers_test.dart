// An outcome goes to the loop that proposed it, whatever its result, as the
// airlock writes it.
import 'dart:convert';
import 'dart:typed_data';

import 'package:is_airlock_api/is_airlock_api.dart'
    show outcomeOfProposedActionKind, proposalRejectedToJson;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart' show Entry;
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_trajectory_runner/is_trajectory_runner.dart';
import 'package:is_shapes/is_shapes.dart' show TrajectoryId;
import 'package:test/test.dart';

void main() {
  final outcomeKind = Kind.parse(outcomeOfProposedActionKind)!;
  final turn = Kind.parse('turn')!;

  Entry entry(Kind kind, ObjectId? previous, String body, {TrajectoryId? on}) {
    final recorded = Uint8List.fromList(
      utf8.encode('${kind.name}\n${previous?.hex ?? '-'}\n$body'),
    );
    return Entry(
      id: ObjectId.of(recorded),
      kind: kind,
      previous: previous,
      trajectory: on,
      recorded: recorded,
    );
  }

  test('a refused proposal, nothing ran, goes to the loop whose chain holds '
      'it', () {
    final router = TrajectoryRouter(
      outcomeKinds: {outcomeKind},
      proposalOf: proposalAnOutcomeAnswers,
    );
    final a = TrajectoryId.parse('a1' * 32)!;
    final root = entry(turn, null, 'root', on: a);
    router.rooted(a, root);
    final proposal = entry(turn, root.id, 'proposes', on: a);
    expect(router.route(proposal), a);

    final refused = entry(
      outcomeKind,
      null,
      jsonEncode(proposalRejectedToJson(proposal.entryId, 'not allowed')),
    );
    expect(router.route(refused), a);
    expect(router.history(a).last, refused);
  });

  test('a body that is not an outcome answers no proposal', () {
    expect(
      proposalAnOutcomeAnswers(
        outcomeKind,
        Uint8List.fromList(utf8.encode('{"result":null}')),
      ),
      isNull,
    );
    expect(
      proposalAnOutcomeAnswers(outcomeKind, Uint8List.fromList([0xff])),
      isNull,
    );
  });
}
