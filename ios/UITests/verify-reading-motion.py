"""Check the real application HTTP and CA presentation layer, not delays alone."""
from pathlib import Path
import sys

folder, group = Path(sys.argv[1]), sys.argv[2]


def load(scenario):
    path = folder / f"gallery-lifecycle-{scenario}.tsv"
    return [(float(t), k, int(i), float(x)) for t, k, i, x in
            [line.split() for line in path.read_text().splitlines() if line]]


def hits(rows, category, identity=None):
    return [(t, x) for t, event, work, x in rows
            if category == event and (identity is None or work == identity)]


def stamp(rows, category, identity=None):
    points = hits(rows, category, identity)
    assert len(points) == 1, (category, identity, points)
    return points[0][0]


def values(rows, category, identity=None):
    return [round(x, 4) for _, x in hits(rows, category, identity)]


def check_requests(rows, total):
    assert values(rows, "homeRequest") == list(range(1, total + 1))
    assert not hits(rows, "homeCancelled")
    assert stamp(rows, "autoNotice") <= hits(rows, "homeRequest")[0][0]


if group == "reading":
    cold = load("autocache")
    check_requests(cold, 1)
    assert stamp(cold, "snapshot", 6) < stamp(cold, "homeRequest") < stamp(cold, "homeResponse")
    assert stamp(cold, "autoDone") >= stamp(cold, "homeResponse")
    for old, new in ((37, 25), (38, 26)):
        assert hits(cold, "decoded", old)[0][0] < stamp(cold, "homeResponse")
        assert values(cold, "retainedCover", new) == [old]
        assert stamp(cold, "fetch", new) < stamp(cold, "bytes", new) <= stamp(cold, "exchange", new)
        assert not hits(cold, "sweep", new) and not hits(cold, "near", new)
        print("Cache handoff", old, "→", new, values(cold, "blend", new))
    assert any(.005 < a < .998 and has for i in [25, 26]
               for a, has in zip(values(cold, "blend", i), values(cold, "hasPrior", i)))
    read = load("readcache")
    check_requests(read, 2)
    assert stamp(read, "readingCache") < hits(read, "homeResponse")[0][0]
    assert stamp(read, "keptCache") < stamp(read, "manualPull") < hits(read, "homeRequest")[1][0]
    assert stamp(read, "captured", 37) <= stamp(read, "nativeZoom", 37) < stamp(read, "detailResponse", 37)
    assert values(read, "captured", 37) == values(read, "nativeZoom", 37) and values(read, "captured", 37)[0] > 0
    assert stamp(read, "detailResponse", 37) <= stamp(read, "detailSharp", 1600)
    assert stamp(read, "manualPull") < stamp(read, "exchange", 25)
    print("Visible old pixels carried into native zoom, detail decoded after",
          round(stamp(read, "detailResponse") - stamp(read, "nativeZoom"), 3), "s.")
    scrolled = load("scrollcache")
    check_requests(scrolled, 1)
    assert stamp(scrolled, "readingCache") < stamp(scrolled, "keptCache") and not hits(scrolled, "exchange")
    assert not hits(scrolled, "continuation")
    same = load("samecache")
    check_requests(same, 1)
    assert stamp(same, "keptCache") < stamp(same, "continuation") and not hits(same, "exchange")
    failed = load("failcache")
    check_requests(failed, 1)
    assert stamp(failed, "cacheFailure") < stamp(failed, "keptOnFailure") <= stamp(failed, "autoFailed")
    assert not hits(failed, "exchange")
    print("One read each: untouched, scrolling, failure. One extra explicit pull after detail.")
elif group == "edges":
    rows = load("edges")
    check_requests(rows, 1)
    for kind in ["sweep", "near"]:
        ids = sorted({work for _, event, work, _ in rows if event == kind})
        useful = []
        for item in ids:
            x, y, scale, alpha = [values(rows, kind + key, item) for key in ["X", "Y", "Scale", "Alpha"]]
            print(kind, item, x, y, scale, alpha)
            if kind == "sweep" and any(abs(a) > .2 and b > .1 for a, b in zip(x, y)):
                useful.append(item)
            if kind == "near" and scale and min(scale) < .997 and max(scale) - min(scale) > .002:
                useful.append(item)
        assert useful, (kind, "no real moving pixels")
    assert any(x < 0 for x in values(rows, "sweep")) and any(x > 0 for x in values(rows, "sweep"))
    delayed = []
    for i in [9, 10]:
        wait = hits(rows, "waitingVisible", i)
        raw = hits(rows, "bytes", i)
        moves = hits(rows, "sweep", i)
        if wait and raw and moves and wait[0][0] + 1 < raw[0][0] <= moves[0][0]:
            delayed.append(i)
    assert delayed, "unbudgeted delayed raster was not driven by the viewport"
    quiet = load("quietedges")
    check_requests(quiet, 1)
    assert hits(quiet, "standardPush", 1) and hits(quiet, "captured", 1)
    assert not any(hits(quiet, k) for k in ["nativeZoom", "enter", "near", "sweep", "develop", "exchange"])
    print("Decoded after threshold:", delayed, "Quiet path is static.")
