"""Assert app Home HTTP counts across native scene, lock, cache and account flows."""
from collections import Counter
from pathlib import Path
import sys


def read(directory, scenario):
    data = (directory / f"gallery-lifecycle-{scenario}.tsv").read_text()
    return [(float(t), step, int(i), round(float(n))) for t, step, i, n in
            (line.split() for line in data.splitlines() if line.strip())]


def times(rows, name, identity=None, ordinal=None):
    return [t for t, step, item, n in rows if step == name
            and (identity is None or item == identity) and (ordinal is None or n == ordinal)]


def point(rows, name, identity=None, ordinal=None):
    actual = times(rows, name, identity, ordinal)
    assert len(actual) == 1, (name, identity, ordinal, actual)
    return actual[0]


def count(rows, scope):
    expected = [(account, seq) for account, n in scope.items() for seq in range(1, n + 1)]
    for stage in ("homeRequest", "homeResponse"):
        actual = [(i, n) for _, step, i, n in rows if step == stage]
        assert Counter(actual) == Counter(expected), (stage, actual, expected)
    assert not times(rows, "homeCancelled"), rows
    for identity, seq in expected:
        assert point(rows, "homeRequest", identity, seq) < point(rows, "homeResponse", identity, seq)


def assert_only_one_appearance_per_artwork(rows):
    ids = Counter(i for _, step, i, _ in rows if step == "enter")
    assert ids, "the normal first-page bitmap animation did not run"
    assert max(ids.values()) == 1, ids


def verify(directory):
    off = read(directory, "off")
    count(off, {0: 2})
    assert point(off, "homeResponse", 0, 1) < point(off, "background") < point(off, "manualPull")
    assert point(off, "manualPull") < point(off, "homeRequest", 0, 2)
    assert not times(off, "authOK")
    assert_only_one_appearance_per_artwork(off)

    locked = read(directory, "lock")
    count(locked, {0: 2})
    assert point(locked, "authCancel", 1) < point(locked, "authOK", 2)
    assert point(locked, "authOK", 2) < point(locked, "snapshot", 6) < point(locked, "homeRequest", 0, 1)
    assert point(locked, "homeResponse", 0, 1) < point(locked, "background") < point(locked, "authOK", 3)
    assert point(locked, "authOK", 3) < point(locked, "manualPull") < point(locked, "homeRequest", 0, 2)
    assert not any(i >= 37 for _, step, i, _ in locked if step == "enter"), "cached cards moved"
    assert_only_one_appearance_per_artwork(locked)

    inflight = read(directory, "inflight")
    count(inflight, {0: 1})
    assert point(inflight, "authOK", 1) < point(inflight, "homeRequest", 0, 1)
    assert point(inflight, "homeRequest", 0, 1) < point(inflight, "background") < point(inflight, "homeResponse", 0, 1)
    assert point(inflight, "background") < point(inflight, "authOK", 2)

    account = read(directory, "account")
    signed_in = 700_000_000_047
    count(account, {signed_in: 1, 0: 1})
    assert point(account, "authOK", 1) < point(account, "homeRequest", signed_in, 1)
    assert point(account, "homeResponse", signed_in, 1) < point(account, "background") < point(account, "authOK", 2)
    assert point(account, "authOK", 2) < point(account, "switchAccount", 0) < point(account, "homeRequest", 0, 1)
    print("Home wire requests: unlocked cold/pull 1+1; locked snapshot/cancel/retry/resume/pull 1+1; "
          "in-flight lock 1; signed-in resume/guest switch 1+1. No cached or repeated bitmap entrances.")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
