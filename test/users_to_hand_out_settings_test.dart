// A box's settings pick pools or root alone, and only one of them.
import 'package:is_trajectory_runner/is_trajectory_runner.dart';
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart';
import 'package:test/test.dart';

void main() {
  UsersToHandOut from(String? poolSize, String? oneUser) =>
      UsersToHandOut.fromSettings(
        poolSize: poolSize,
        oneUser: oneUser,
        wipeSuit: (_) async {},
      );

  test('POOL_SIZE alone makes pools of that size', () {
    final users = from('3', null);
    expect(users, isA<UserPools>());
    expect(users.loopUsers.map((u) => u.name), ['loop-1', 'loop-2', 'loop-3']);
  });

  test('ONE_USER=root alone makes a one-user box', () {
    final users = from(null, 'root');
    expect(users, isA<OneUserBox>());
    expect(users.loopUsers, [OneUser.root]);
  });

  for (final (poolSize, oneUser, why) in [
    ('0', null, 'POOL_SIZE is not a whole number of at least 1'),
    ('-2', null, 'POOL_SIZE is not a whole number of at least 1'),
    ('two', null, 'POOL_SIZE is not a whole number of at least 1'),
    (null, 'nick', 'ONE_USER is not root'),
    ('3', 'root', 'set one of POOL_SIZE and ONE_USER=root'),
    (null, null, 'set one of POOL_SIZE and ONE_USER=root'),
  ]) {
    test('POOL_SIZE=$poolSize ONE_USER=$oneUser is refused: $why', () {
      expect(
        () => from(poolSize, oneUser),
        throwsA(isA<FormatException>().having((e) => e.message, 'why', why)),
      );
    });
  }
}
