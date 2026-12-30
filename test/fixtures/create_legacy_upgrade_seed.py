"""Create old library.json plus SharedPreferences values for SQLite migration QA."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

from create_continuous_reader_fixture import png


BOOKS = [
    ("11111111111111111111111111111111", (195, 67, 79)),
    ("22222222222222222222222222222222", (62, 125, 188)),
]


def add(archive: ZipFile, name: str, data: bytes) -> None:
    info = ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
    info.compress_type = ZIP_DEFLATED
    archive.writestr(info, data)


def main() -> None:
    target = Path(__file__).with_name("legacy-upgrade-seed.zip")
    library = []
    expected = {"ids": [], "titles": [], "page_sha256": {}}
    prefs = {"paopao:saved": [], "paopao:default-mode": "rtl", "vertical": False}
    with ZipFile(target, "w", ZIP_DEFLATED) as archive:
        for number, (book_id, color) in enumerate(BOOKS):
            expected["ids"].append(book_id)
            expected["titles"].append("同名漫画")
            chapters = []
            for chapter_number in (1, 2):
                filenames = []
                for page_number in (1, 2):
                    filename = f"{(chapter_number - 1) * 2 + page_number:05d}.png"
                    content = png(
                        600 + 250 * page_number + 100 * chapter_number,
                        color,
                        number * 4 + chapter_number * 2 + page_number,
                    )
                    path = f"local-library/{book_id}/{filename}"
                    add(archive, path, content)
                    expected["page_sha256"][path] = hashlib.sha256(content).hexdigest()
                    filenames.append(filename)
                chapters.append(
                    {"id": f"ch{chapter_number}", "title": f"Chapter {chapter_number}", "pages": filenames}
                )
            library.append({"id": book_id, "title": "同名漫画", "chapters": chapters})
            key = f"local-zip:{book_id}"
            prefs["paopao:saved"].append(key)
            prefs[f"paopao:progress:{key}:chapter"] = "ch2"
            prefs[f"paopao:progress:{key}:page"] = number
            prefs[f"paopao:progress:{key}:time"] = 1735300000000 + number
            prefs[f"paopao:mode:{key}"] = "vertical" if number else "rtl"
        prefs["paopao:searches"] = ["同名漫画", "Pepper"]
        add(
            archive,
            "local-library/library.json",
            json.dumps(library, ensure_ascii=False).encode("utf-8"),
        )
        add(
            archive,
            "legacy-shared-preferences.json",
            json.dumps(prefs, ensure_ascii=False, indent=2).encode("utf-8"),
        )
        add(
            archive,
            "expected.json",
            json.dumps(expected, ensure_ascii=False, indent=2).encode("utf-8"),
        )
    print(f"{target} {target.stat().st_size} bytes")
    print(f"SHA-256 {hashlib.sha256(target.read_bytes()).hexdigest()}")


if __name__ == "__main__":
    main()
