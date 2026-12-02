"""Prepare local book and artwork fixtures in a fresh CI simulator."""
import json
import plistlib
import sys
from shutil import copyfile
from pathlib import Path

ARTWORK_ID = 7_000_000_000_001

container = Path(sys.argv[1])
book = container / "Library/Application Support/PixShaft/Novels/ui-reading-test"
book.mkdir(parents=True, exist_ok=True)
(book / "book.json").write_text(json.dumps({
    "id": book.name, "title": "海边手记", "creator": "模拟器测试", "date": 0
}, ensure_ascii=False), encoding="utf-8")
(book / "document.json").write_text(json.dumps({
    "text": "\n\n".join(f"第 {n} 段。潮水沿着沙岸慢慢退去，礁石上的水纹也逐渐清晰。" for n in range(1, 61)),
    "imageURLs": {}
}, ensure_ascii=False), encoding="utf-8")

# The two local pages show the app's open-access ranking cover and a crop of its wave.
downloads = book.parent.parent / "Downloads"
artwork = downloads / str(ARTWORK_ID)
artwork.mkdir(parents=True, exist_ok=False)
fixtures = Path(__file__).resolve().parent
asset = fixtures.parent / "App/Assets.xcassets/RankCover.imageset/cover.jpg"
copyfile(asset, artwork / f"pixiv-{ARTWORK_ID}-p1.jpg")
copyfile(fixtures / "Fixtures/wave-detail.jpg", artwork / f"pixiv-{ARTWORK_ID}-p2.jpg")
originals = [
    "https://i.pximg.net/img-original/test-fixture.jpg",
    "https://i.pximg.net/img-original/test-fixture-detail.jpg",
]
queue = downloads / "queue.json"
records = json.loads(queue.read_text(encoding="utf-8")) if queue.exists() else []
if any(record["id"] == ARTWORK_ID for record in records):
    raise SystemExit("The test artwork ID is already in this download queue")
records.append({
    "id": ARTWORK_ID, "title": "神奈川冲浪里", "creator": "葛饰北斋", "status": "complete",
    "completedPages": len(originals), "originals": originals
})
queue.write_text(json.dumps(records, ensure_ascii=False), encoding="utf-8")

# Saved gallery cards can have a page count and cover before any page details are loaded.
preferences = container / "Library/Preferences/org.pixshaft.ios.plist"
preferences.parent.mkdir(parents=True, exist_ok=True)
domain = plistlib.loads(preferences.read_bytes()) if preferences.exists() else {}
saved = json.loads(domain.get("readLater.v1", b"[]"))
saved.append({
    "id": ARTWORK_ID, "title": "神奈川冲浪里", "creator": "葛饰北斋", "kind": "illust",
    "thumbnail": originals[0], "pageCount": len(originals), "caption": "", "tags": ["浮世绘"],
    "coverWidth": 600, "coverHeight": 403, "isBookmarked": False, "pages": []
})
domain["readLater.v1"] = json.dumps(saved, ensure_ascii=False).encode("utf-8")
preferences.write_bytes(plistlib.dumps(domain, fmt=plistlib.FMT_BINARY))

history_path = book.parent.parent / "SearchHistory.json"
history = json.loads(history_path.read_text(encoding="utf-8")) if history_path.exists() else {}
if not any(entry["text"] == "seascape" for entry in history.get("artwork", [])):
    history.setdefault("artwork", []).insert(0, {"text": "seascape", "pinned": True})
history_path.write_text(json.dumps(history, ensure_ascii=False), encoding="utf-8")
