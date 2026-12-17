"""Check the real iPhone app transport + covers during Search scrolling."""
from collections import Counter
from pathlib import Path
from sys import argv


def trace(mode):
    dest = Path(argv[1]) / f"gallery-search-{mode}.tsv"
    return [(float(t), stage, int(i), float(x)) for t, stage, i, x in
            (line.split("\t") for line in dest.read_text().splitlines())]


def match(rows, stage, ident=None):
    return [(t, x) for t, k, i, x in rows if k == stage and (ident is None or i == ident)]


def only(rows, stage, ident=None):
    values = match(rows, stage, ident)
    assert len(values) == 1, (stage, ident, values)
    return values[0]


for mode in ("ahead", "gated", "baseline"):
    rows = trace(mode)
    req, rated = only(rows, "searchNetwork", 2)
    batch, _ = only(rows, "searchBatch", 2)
    assert 1.5 < batch - req < 12, (mode, "fixture delay", batch - req)
    assert rated == (1 if mode == "gated" else 0), mode
    visible, _ = match(rows, "searchVisible", 201)[0]
    count = Counter(i for _, s, i, _ in rows if s == "fetch")
    assert visible >= batch and count[201] == 1, (mode, visible, count[201])
    if mode == "baseline":
        assert match(rows, "searchFooter") and not match(rows, "searchWarmStart"), mode
        print(f"Legacy footer: request → first new card visible {visible - req:.2f}s.")
    else:
        lead = match(rows, "searchAhead", 26)
        assert len(lead) == 1 and 0.25 <= lead[0][1] <= 2.25, (mode, lead)
        for cover in (201, 202):
            begun, _ = only(rows, "searchWarmStart", cover)
            decoded, _ = only(rows, "searchWarmReady", cover)
            fetch, _ = only(rows, "fetch", cover)
            assert batch <= begun <= fetch < decoded, (mode, cover, batch, begun, fetch, decoded)
        assert len([i for _, s, i, _ in rows if s == "searchWarmStart" and 201 <= i <= 220]) <= 7
        print(f"{mode}: requested {lead[0][1]:.2f} screens before end; "
              f"fixture waited {batch - req:.2f}s; first new card at +{visible - req:.2f}s. "
              "Two delayed covers shared one fetch each.")
stale = trace("stale")
started, _ = only(stale, "searchNetwork", 2)
cancelled, _ = only(stale, "searchCancelled", 2)
next_query, _ = only(stale, "searchNetwork", 10)
assert started < cancelled and started < next_query and abs(cancelled - next_query) < 20
assert not match(stale, "searchBatch", 2) and not match(stale, "fetch", 201)
print("Leaving the query canceled page two; no outdated artwork reached the new results.")
