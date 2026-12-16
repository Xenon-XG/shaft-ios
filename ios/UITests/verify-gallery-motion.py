"""Assert events from the native simulator, not a replay of the queue logic."""
import collections
import pathlib
import sys

root = pathlib.Path(sys.argv[1])


def read(mode):
    events = []
    for line in (root / f"gallery-{mode}.tsv").read_text().splitlines():
        t, event, i, x = line.split("\t")
        events.append((float(t), event, int(i), float(x)))
    print(mode, collections.Counter(e[1] for e in events))
    return events


events = read("normal")
batches = [t for t, stage, _, _ in events if stage == "batch"]
assert len(batches) >= 3, "Cold load and two pulls must actually reach the transport"
arrivals = [(t, s, i, x) for t, s, i, x in events if s in ("enter", "page")]
counts = collections.Counter(i for t, s, i, x in arrivals)
assert counts and max(counts.values()) == 1, ("A reused cell replayed", counts)
assert {1, 2, 13, 14, 15} <= counts.keys(), ("Missing visible entry", counts)
assert {i for t, s, i, x in arrivals if s == "enter" and batches[1] < t < batches[2]} == {13, 14}
assert not any(t > batches[2] and i in (13, 14) for t, s, i, x in arrivals)
assert any(s == "page" and i >= 15 for t, s, i, x in arrivals)
assert not any(s == "page" and i < 15 for t, s, i, x in arrivals)
assert any(x < -50 for t, s, i, x in arrivals) and any(x > 50 for t, s, i, x in arrivals)

for t, s, i, x in arrivals:
    trace = [(stamp, kind) for stamp, kind, number, _ in events if number == i and stamp <= t]
    times = {kind: min(stamp for stamp, k in trace if k == kind)
             for kind in ("fetch", "bytes", "decoded")}
    assert times["bytes"] - times["fetch"] >= 0.70, (i, times)
    assert times["bytes"] <= times["decoded"] <= t, ("Entrance preceded bitmap", i)
    print(f"{i}: {s} x={x:.0f} ready after {times['decoded'] - times['fetch']:.2f}s")

# The presentation layer must contain visible pixels translated laterally.
# Static screenshots of a settled image are insufficient evidence.
samples = [(i, x) for t, s, i, x in events if s == "pixels" and abs(x) >= 1.0]
for cohort in ({1, 2, 3, 4, 5, 6}, {13, 14}, {15, 16, 17, 18}):
    assert any(i in cohort for i, x in samples), ("No visible moving pixels", cohort, samples)
print("Moving bitmap samples:", samples)

reduced = read("reduced")
assert {1, 2} <= {i for _, s, i, _ in reduced if s == "still"}
assert not any(s in ("enter", "page", "pixels") for _, s, _, _ in reduced)
print("Verified delayed cold start, changed and identical pulls, paging, reuse and reduced motion.")
