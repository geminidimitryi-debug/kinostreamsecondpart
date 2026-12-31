# -*- coding: utf-8 -*-
"""
Генератор встроенного каталога для ПК-версии KinoStream.

Берёт списки фильмов/сериалов/аниме из Android-исходника
`android/app/src/main/java/com/local/kinostream/services/MediaProvider.kt`
и сохраняет их в `pc/data/catalog.json`.

Запуск:  python pc/tools/generate_catalog.py
"""
import io
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SOURCE = os.path.join(ROOT, "android", "app", "src", "main", "java", "com", "local", "kinostream", "services", "MediaProvider.kt")
OUTPUT = os.path.join(ROOT, "pc", "data", "catalog.json")

KOTLIN_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "'": "'", "\\": "\\", "$": "$"}


def read_source():
    with io.open(SOURCE, encoding="utf-8") as f:
        return f.read()


def unescape_kotlin(s):
    out = []
    i = 0
    while i < len(s):
        ch = s[i]
        if ch == "\\" and i + 1 < len(s):
            nxt = s[i + 1]
            if nxt in KOTLIN_ESCAPES:
                out.append(KOTLIN_ESCAPES[nxt])
                i += 2
                continue
            if nxt == "u" and i + 5 < len(s) + 1:
                try:
                    out.append(chr(int(s[i + 2:i + 6], 16)))
                    i += 6
                    continue
                except ValueError:
                    pass
        out.append(ch)
        i += 1
    return "".join(out)


def parse_make_calls(block):
    """Возвращает список списков аргументов из вызовов make(...) внутри блока."""
    calls = []
    for m in re.finditer(r"\bmake\s*\(", block):
        i = m.end()
        depth = 1
        in_str = False
        escaped = False
        args = []
        cur = []
        while i < len(block) and depth > 0:
            ch = block[i]
            if in_str:
                cur.append(ch)
                if escaped:
                    escaped = False
                elif ch == "\\":
                    escaped = True
                elif ch == '"':
                    in_str = False
            else:
                if ch == '"':
                    in_str = True
                    cur.append(ch)
                elif ch == "(":
                    depth += 1
                    cur.append(ch)
                elif ch == ")":
                    depth -= 1
                    if depth == 0:
                        args.append("".join(cur).strip())
                    else:
                        cur.append(ch)
                elif ch == "," and depth == 1:
                    args.append("".join(cur).strip())
                    cur = []
                else:
                    cur.append(ch)
            i += 1
        calls.append(args)
    return calls


def parse_value(raw):
    raw = raw.strip()
    if raw.startswith('"') and raw.endswith('"'):
        return unescape_kotlin(raw[1:-1])
    if raw.startswith("listOf(") and raw.endswith(")"):
        inner = raw[len("listOf("):-1].strip()
        if not inner:
            return []
        return [parse_value(x) for x in inner.split(",")]
    try:
        if "." in raw:
            return float(raw)
        return int(raw)
    except ValueError:
        return raw


def extract_object(src, name):
    start = src.find("private object " + name)
    if start < 0:
        raise RuntimeError("Не найден объект " + name)
    nxt = src.find("\nprivate object ", start + 10)
    end = nxt if nxt > 0 else len(src)
    return src[start:end]


def extract_val_block(obj_src, val_name):
    m = re.search(r"(?:private\s+)?val\s+" + re.escape(val_name) + r"\b[^=]*=\s*listOf\(", obj_src)
    if not m:
        return ""
    i = m.end()
    depth = 1
    in_str = False
    escaped = False
    while i < len(obj_src) and depth > 0:
        ch = obj_src[i]
        if in_str:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_str = False
        else:
            if ch == '"':
                in_str = True
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
        i += 1
    return obj_src[m.end():i - 1]


def parse_movies(obj_src):
    items = []
    for group, val_name in [
        ("newyear", "newYearMovies"),
        ("foreign", "foreignMovies"),
        ("foreign", "extraForeignMovies_1"),
        ("foreign", "extraForeignMovies_2"),
        ("foreign", "extraForeignMovies_3"),
        ("foreign", "extraForeignMovies_4"),
        ("foreign", "extraForeignMovies_5"),
        ("russian", "russianMovies"),
        ("soviet", "sovietMovies"),
        ("cartoon", "cartoonMovies"),
    ]:
        block = extract_val_block(obj_src, val_name)
        if not block:
            continue
        for args in parse_make_calls(block):
            if len(args) < 8:
                continue
            a = [parse_value(x) for x in args[:8]]
            item_id, kp_id, title, orig, year, rating, genre, desc = a
            key = "builtin_" + str(item_id)
            poster = "https://kinopoiskapiunofficial.tech/images/posters/kp/%s.jpg" % kp_id
            items.append({
                "id": key,
                "normalizedKey": key,
                "kpId": int(kp_id),
                "providerName": "Фильмы",
                "title": title,
                "originalTitle": orig,
                "year": str(year),
                "rating": float(rating),
                "genre": genre,
                "description": desc,
                "isSeries": False,
                "isAnime": False,
                "posterURL": poster,
                "backdropURL": poster,
                "pageURL": "https://rutube.ru",
                "collection": group,
            })
    return items


def parse_series(obj_src):
    items = []
    poster_overrides = {
        "builtin_s279": "https://static.tvmaze.com/uploads/images/medium_portrait/648/1621498.jpg",
    }
    for group, val_name in [("foreign", "foreignSeries"), ("russian", "russianSeries")]:
        block = extract_val_block(obj_src, val_name)
        for args in parse_make_calls(block):
            if len(args) < 9:
                continue
            a = [parse_value(x) for x in args[:9]]
            item_id, kp_id, title, orig, year, rating, genre, desc, season_counts = a
            key = "builtin_" + str(item_id)
            poster = poster_overrides.get(key) or ("https://kinopoiskapiunofficial.tech/images/posters/kp/%s.jpg" % kp_id)
            counts = [int(x) for x in season_counts] if isinstance(season_counts, list) else []
            items.append({
                "id": key,
                "normalizedKey": key,
                "kpId": int(kp_id),
                "providerName": "Сериалы",
                "title": title,
                "originalTitle": orig,
                "year": str(year),
                "rating": float(rating),
                "genre": genre,
                "description": desc,
                "isSeries": True,
                "isAnime": False,
                "seasonCounts": counts,
                "posterURL": poster,
                "backdropURL": poster,
                "pageURL": "https://rutube.ru",
                "collection": group,
            })
    return items


def parse_anime(obj_src):
    items = []
    block = extract_val_block(obj_src, "allAnime")
    for args in parse_make_calls(block):
        if len(args) < 9:
            continue
        a = [parse_value(x) for x in args[:10]]
        item_id, shiki_id, title, orig, year, rating, genre, desc, ep_raw = a[:9]
        if isinstance(ep_raw, list):
            season_counts = [max(1, int(x)) for x in ep_raw]
            ep_count = sum(season_counts)
        else:
            ep_count = max(1, int(ep_raw))
            season_counts = [ep_count]
        poster_override = a[9] if len(a) >= 10 and isinstance(a[9], str) and a[9].startswith("http") else None
        key = "builtin_" + str(item_id)
        poster = poster_override or ("https://shikimori.io/system/animes/original/%s.jpg" % shiki_id)
        kp_m = re.search(r"/kp/(\d+)\.(?:jpg|jpeg|png|webp)", poster, re.I)
        entry = {
            "id": key,
            "normalizedKey": key,
            "shikimoriId": int(shiki_id),
            "providerName": "Аниме",
            "title": title,
            "originalTitle": orig,
            "year": str(year),
            "rating": float(rating),
            "genre": genre,
            "description": desc,
            "isSeries": True,
            "isAnime": True,
            "seasonCounts": season_counts,
            "episodeCount": int(ep_count),
            "posterURL": poster,
            "backdropURL": poster,
            "pageURL": "https://anilibria.top",
            "collection": "anime",
        }
        if kp_m:
            entry["kpId"] = int(kp_m.group(1))
        items.append(entry)
    return items


def shelf(shelf_id, title, items, limit=None):
    chosen = items[:limit] if limit else items
    return {"id": shelf_id, "title": title, "items": [x["normalizedKey"] for x in chosen]}


def build_shelves(movies, series, anime):
    foreign_shelf = [m for m in movies if m["collection"] == "foreign"]
    russian = [m for m in movies if m["collection"] == "russian"]
    soviet = [m for m in movies if m["collection"] == "soviet"]
    holiday_kw = (
        "один дома", "ёлки", "елки", "ирония судьбы", "карнавальная ночь",
        "холодное сердце", "гринч", "клаус", "санта", "лапус", "полярный экспресс",
        "рождеств", "новогод", "новый год", "морозко", "чародеи", "эльф",
        "реальная любовь", "отпуск по обмену", "интуиция", "семьянин",
        "щелкунчик", "гремлины", "кошмар перед рождеством", "три орешка"
    )
    ny_items = [m for m in movies if m["collection"] == "newyear"]
    ny_keys = {m["normalizedKey"] for m in ny_items}
    ny_extras = [m for m in movies if m["normalizedKey"] not in ny_keys and any(k in m["title"].lower() for k in holiday_kw)]
    movie_shelves = [
        shelf("bi_newyear", "Новогодние и рождественские", ny_items + ny_extras),
        shelf("bi_top25", "Лучшие фильмы", movies, 40),
        shelf("bi_russian", "Русское кино", russian),
        shelf("bi_soviet", "Советская классика", soviet),
        shelf("bi_cartoons", "Мультфильмы", [m for m in movies if "мультфильм" in m["genre"]], 300),
        shelf("bi_scifi", "Фантастика", [m for m in movies if "фантастика" in m["genre"]], 120),
        shelf("bi_action", "Боевики и криминал", [m for m in movies if "боевик" in m["genre"] or "криминал" in m["genre"]], 120),
        shelf("bi_comedy", "Комедии", [m for m in movies if "комедия" in m["genre"]], 120),
        shelf("bi_thriller", "Триллеры и драмы", [m for m in movies if "триллер" in m["genre"] or "драма" in m["genre"]], 120),
    ]
    russian_series = [s for s in series if s["collection"] == "russian"]
    series_shelves = [
        shelf("bs_pop", "Популярные сериалы", series, 35),
        shelf("bs_ru", "Российские сериалы", russian_series),
        shelf("bs_crime", "Криминал и триллеры", [s for s in series if "криминал" in s["genre"] or "триллер" in s["genre"]], 50),
        shelf("bs_drama", "Драмы и детективы", [s for s in series if "драма" in s["genre"] or "детектив" in s["genre"]], 50),
        shelf("bs_scifi", "Фантастика и фэнтези", [s for s in series if "фантастика" in s["genre"] or "фэнтези" in s["genre"]], 50),
        shelf("bs_comedy", "Комедии", [s for s in series if "комедия" in s["genre"]], 50),
    ]
    anime_shelves = [
        shelf("ba_best", "Лучшие аниме", anime, 50),
        shelf("ba_action", "Экшен и фэнтези", [a for a in anime if "экшен" in a["genre"] or "фэнтези" in a["genre"]]),
        shelf("ba_sports", "Спортивные аниме", [a for a in anime if "спорт" in a["genre"]]),
    ]

    def clean(lst):
        return [s for s in lst if s["items"]]

    return {
        "movies": clean(movie_shelves),
        "series": clean(series_shelves),
        "anime": clean(anime_shelves),
    }


def main():
    src = read_source()
    movies = parse_movies(extract_object(src, "BuiltInMoviesCatalog"))
    series = parse_series(extract_object(src, "BuiltInSeriesCatalog"))
    anime = parse_anime(extract_object(src, "BuiltInAnimeCatalog"))
    if not movies or not series or not anime:
        print("Не удалось разобрать каталоги: movies=%d series=%d anime=%d" % (len(movies), len(series), len(anime)))
        sys.exit(1)
    catalog = {
        "version": 1,
        "movies": movies,
        "series": series,
        "anime": anime,
        "shelves": build_shelves(movies, series, anime),
    }
    os.makedirs(os.path.dirname(OUTPUT), exist_ok=True)
    compact = json.dumps(catalog, ensure_ascii=False, separators=(",", ":"))
    with io.open(OUTPUT, "w", encoding="utf-8", newline="\n") as f:
        f.write(compact)
    # catalog.js — тот же каталог как JS-файл, чтобы приложение открывалось и по file:// без fetch
    js_output = os.path.join(os.path.dirname(OUTPUT), "catalog.js")
    with io.open(js_output, "w", encoding="utf-8", newline="\n") as f:
        f.write("// Автосгенерировано: pc/tools/generate_catalog.py (источник — MediaProvider.kt)\n")
        f.write("window.KS_CATALOG = " + compact + ";\n")
    print("OK: movies=%d series=%d anime=%d -> %s (%d bytes)" % (
        len(movies), len(series), len(anime), OUTPUT, os.path.getsize(OUTPUT)))


if __name__ == "__main__":
    main()
