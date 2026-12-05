# trajectory_runner

Runs each trajectory on this machine, from bring-up to teardown. The docking
station decides that a trajectory starts; trajectory_runner gives it what it
runs as, starts its processes, feeds its agent loop, and takes it all down
when the trajectory or its mission ends. It runs as an OS user of its own,
`trajectory-runner`.

## What it does

It reads every entry in the logbook from the start, then each new one. For
each trajectory the docking station admits, it:

1. hands it two users from pools made ahead of time: a **loop user**
   (`loop-<n>`), which runs the trajectory's agent loop and owns no files,
   and a **suit** (`suit-<n>`), which owns the trajectory's working tree and
   runs its programs. No two trajectories share either, and a suit is wiped
   before it is handed out. The handout is recorded as a
   `users-assigned-to-trajectory` entry;
2. opens the suit's programs;
3. starts the trajectory's loop, `agent-loop@loop-<n>`.

When the mission ends, or the trajectory closes, it stops the loop, closes
the programs and frees both users. After a restart it reads the logbook
again and brings up every live trajectory, skipping whatever is already
done: a loop still running is left running.

## The loops' feed

A loop never reads the logbook itself. trajectory_runner serves each loop
user a socket, `<FEED_DIR>/<loop user>/feed.sock`, that answers the
logbook's `subscribe` with the entries of the trajectory that user holds and
no other's: its history first, then each new entry. That routing is what
keeps a loop from reading another conversation, so trajectory_runner reads
every kind (`reads: trajectory-runner *` in the logbook's senders).

## Waiting to start

A trajectory waits, with no users, when no loop user or suit is free, or
when a model sign-in it could use is at its limit. A trajectory counts
against every sign-in the newest rules version lets it switch to, not only
the one it uses now, so no switch can take a sign-in past its limit. A
sign-in with no limit set can't be used at all. A waiting trajectory is
recorded once, as `waiting-to-start` (`{"trajectory": <hex>}`). Its
`users-assigned-to-trajectory` entry ends the wait. A mission's end, a
trajectory's close or a new rules version can make room, and whoever waits
is brought up oldest first. A new rules version never stops a running loop.

## The `users-assigned-to-trajectory` entry

    {"trajectory": <hex>, "mission": <hex>, "loopUser": "loop-<n>",
     "suit": "suit-<n>"}

Written only by `trajectory-runner`. It starts the trajectory's chain: the
logbook takes the chain's later entries only from the loop user it names,
until the trajectory closes. trajectory_runner reads its own entries back
on its subscription, so taking the same assignment twice is a no-op.

## Settings

- `LOGBOOK_READ_SOCKET`, `LOGBOOK_WRITE_SOCKET`: the logbook's sockets.
- `FEED_DIR`: where each loop user's feed socket is made.
- `LOOP_LIMIT_PER_MODEL_SIGN_IN`: `sign-in:count` pairs, each sign-in once.
- Exactly one of:
  - `POOL_SIZE=<n>`: the machine has `loop-1` to `loop-<n>` and `suit-1` to
    `suit-<n>`;
  - `ONE_USER=root`: one person's own machine, where root is both the loop
    user and the suit, one trajectory runs at a time, and nothing is wiped.

## Exit status

- 65: an entry it cannot read; starting again meets it again.
- 75: the logbook was unreachable or failed; starting again retries.
- 78: a setting is missing or wrong, or the logbook refused it.
- 1: the logbook broke its protocol, or the subscription ended.

The unit doesn't restart on 65 or 78.
