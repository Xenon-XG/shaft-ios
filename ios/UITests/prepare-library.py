"""Prepare local book and artwork fixtures in a fresh CI simulator."""
import json
import plistlib
import sys
from shutil import copyfile
from pathlib import Path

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

# Local download of the same open-access print used by the app's ranking cover.
downloads = book.parent.parent / "Downloads"
artwork = downloads / "70001"
artwork.mkdir(parents=True, exist_ok=False)
asset = Path(__file__).resolve().parents[1] / "App/Assets.xcassets/RankCover.imageset/cover.jpg"
copyfile(asset, artwork / "pixiv-70001-p1.jpg")
queue = downloads / "queue.json"
records = json.loads(queue.read_text(encoding="utf-8")) if queue.exists() else []
if any(record["id"] == 70001 for record in records):
    raise SystemExit("The test artwork ID is already in this download queue")
records.append({
    "id": 70001, "title": "神奈川冲浪里", "creator": "葛饰北斋", "status": "complete",
    "completedPages": 1, "originals": ["https://i.pximg.net/img-original/test-fixture.jpg"]
})
queue.write_text(json.dumps(records, ensure_ascii=False), encoding="utf-8")

# Open the offline print through the ordinary read-later gallery as a guest.
preferences = container / "Library/Preferences/org.pixshaft.ios.plist"
preferences.parent.mkdir(parents=True, exist_ok=True)
domain = plistlib.loads(preferences.read_bytes()) if preferences.exists() else {}
saved = json.loads(domain.get("readLater.v1", b"[]"))
original = records[-1]["originals"][0]
saved.append({
    "id": 70001, "title": "神奈川冲浪里", "creator": "葛饰北斋", "kind": "illust",
    "thumbnail": original, "pageCount": 1, "caption": "", "tags": ["浮世绘"],
    "isBookmarked": False,
    "pages": [{"image": original, "original": original, "width": 600, "height": 403}]
})
domain["readLater.v1"] = json.dumps(saved, ensure_ascii=False).encode("utf-8")
preferences.write_bytes(plistlib.dumps(domain, fmt=plistlib.FMT_BINARY))

history_path = book.parent.parent / "SearchHistory.json"
history = json.loads(history_path.read_text(encoding="utf-8")) if history_path.exists() else {}
if not any(entry["text"] == "seascape" for entry in history.get("artwork", [])):
    history.setdefault("artwork", []).insert(0, {"text": "seascape", "pinned": True})
history_path.write_text(json.dumps(history, ensure_ascii=False), encoding="utf-8")
