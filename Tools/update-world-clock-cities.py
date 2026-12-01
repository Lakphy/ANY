"""Rebuild the bundled catalog from GeoNames cities15000.zip and alternateNamesV2.zip.

Also rewrites city-profiles.tsv (population, coordinates, and capital flag) beside the catalog.
Population may be 0. Those rows still carry coordinates and the capital flag.

Download both archives from https://download.geonames.org/export/dump/ and pass
their paths in that order. Requires Python 3 and ICU's uconv on PATH.
"""
import subprocess
import sys
from collections import defaultdict
from pathlib import Path
from zipfile import ZipFile


def rows(archive, member):
    with ZipFile(archive) as zipped, zipped.open(member) as stream:
        for line in stream:
            yield line.decode("utf-8").rstrip("\r\n").split("\t")


def main(cities_path, names_path):
    cities = {
        row[0]: row for row in rows(cities_path, "cities15000.txt")
        if row[17] and (row[7] == "PPLC" or int(row[14] or 0) >= 250_000)
    }
    names = defaultdict(list)
    chinese = set()
    for _, city_id, lang, name, preferred, short, colloquial, historic, *_ in rows(names_path, "alternateNamesV2.txt"):
        if city_id not in cities or lang not in {"en", "zh", "zh-CN", "zh-Hans", "zh-TW", "zh-Hant", "zh-HK", "iata"}:
            continue
        if historic or colloquial or "|" in name:
            continue
        if lang.startswith("zh"):
            chinese.add(name)
        names[city_id].append((lang, name, bool(preferred), bool(short)))

    originals = sorted(chinese)
    converted = subprocess.run(
        ["uconv", "-x", "Traditional-Simplified"], input="\n".join(originals),
        text=True, check=True, capture_output=True
    ).stdout.splitlines()
    simplified = dict(zip(originals, converted, strict=True))

    target = Path(__file__).resolve().parents[1] / "ANY/Resources/world-clock-cities.tsv"
    profiles = target.with_name("city-profiles.tsv")
    with target.open("w", encoding="utf-8") as out, profiles.open("w", encoding="utf-8") as profile:
        print("# Adapted from GeoNames (https://www.geonames.org/), CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).", file=out)
        print("# Capitals and cities with population >= 250000. Names selected and simplified for search.", file=out)
        print("# GeoNames ID\tcountry\tIANA zone\tChinese name\taliases (pipe-separated)\tname", file=out)
        print("# GeoNames ID, population, latitude, longitude, capital (1 = PPLC).", file=profile)
        print("# Adapted from GeoNames (https://www.geonames.org/), CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).", file=profile)
        # GeoNames gives these names to a different city. Keep them searchable here.
        extra_aliases = {
            "2193733": {"奥克兰"},  # Auckland, not only Oakland
            "3489854": {"金斯敦"},  # Kingston, Jamaica, not only Kingstown / Norfolk
        }
        for city in sorted(cities.values(), key=lambda r: (-int(r[14] or 0), int(r[0]))):
            translations = names[city[0]]
            local_names = {n[1] for n in translations}
            zh = sorted((n for n in translations if n[0].startswith("zh")),
                        key=lambda n: (n[0] not in {"zh-CN", "zh-Hans"}, not n[2], n[1] + "市" not in local_names, n[3], len(n[1]), n[1]))
            label = simplified[zh[0][1]] if zh else ""
            aliases = {n[1] for n in translations} | {simplified[n[1]] for n in zh} | {city[2]}
            aliases -= {"", city[1], label}
            aliases |= extra_aliases.get(city[0], set())
            print(city[0], city[8], city[17], label, "|".join(sorted(aliases)), city[1], sep="\t", file=out)
            print(city[0], city[14] or "0", city[4], city[5], "1" if city[7] == "PPLC" else "0", sep="\t", file=profile)


if __name__ == "__main__":
    main(*sys.argv[1:])
