"""Populate an installed simulator app's local shelf for the offline reader UI test."""
import json
import sys
from pathlib import Path

book = Path(sys.argv[1]) / "Library/Application Support/PixShaft/Novels/ui-reading-test"
book.mkdir(parents=True, exist_ok=True)
(book / "book.json").write_text(json.dumps({
    "id": book.name, "title": "海边手记", "creator": "模拟器测试", "date": 0
}, ensure_ascii=False), encoding="utf-8")
(book / "document.json").write_text(json.dumps({
    "text": "\n\n".join(f"第 {n} 段。潮水沿着沙岸慢慢退去，礁石上的水纹也逐渐清晰。" for n in range(1, 61)),
    "imageURLs": {}
}, ensure_ascii=False), encoding="utf-8")
