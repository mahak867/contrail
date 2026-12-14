#!/usr/bin/env python3
"""Rebuild Contrail/Resources/airports.json from OurAirports open data.

    pip install timezonefinder        # free, offline time zone lookup by coordinates
    python3 tools/update_airports.py  # downloads airports.csv and countries.csv, writes the JSON

Options:
    --airports-csv PATH / --countries-csv PATH   use local copies instead of downloading
    --base PATH                                  the current list (default: the bundled file)
    --out PATH                                   where to write (default: the bundled file)

What goes in: every OurAirports airport with a three-letter IATA code that is a large or medium
airport, or any other kind (small airport, seaplane base, heliport) with scheduled service.
Closed airports are left out.

The output keeps the schema AirportDatabase.swift reads, one object per airport:
    i  IATA code              c  ICAO code ("" when there is none)
    n  airport name           t  city shown in the app
    k  country name           la / lo  latitude / longitude, 4 decimals
    z  IANA time zone

Merging with the current list (--base), matched by IATA code when the base airport is the same
place (same ICAO code, or within 50 km):
  * time zone: the existing value is kept when it is a valid IANA name; otherwise, and for new
    airports, it is looked up from the coordinates with timezonefinder (offline). TZ_FIXES lists
    the few existing values that give the wrong local time today.
  * city: the existing value is kept (OurAirports' "municipality" is often the suburb the runway
    is in, such as Zaventem for Brussels), except for the renames and spelling fixes in
    CITY_RENAMES, and where OurAirports has the same name with accents ("Málaga"). New airports
    get OurAirports' municipality without its brackets or region ("Chengdu (Jianyang)" -> "Chengdu").
  * country: the app compares country names ("India", "United States", EU and US territory lists
    in PassengerRights.swift), so each ISO code keeps the name the current list uses for it;
    codes the current list never used get the OurAirports country name.

Output is sorted by size (large, medium, then the rest) and then by IATA code, so the app's
search lists big airports first. The same inputs always give the same bytes.

Sources: OurAirports (public domain, https://ourairports.com/data/). Time zones and city names
kept from the earlier list came from OpenFlights (ODbL); new time zones come from timezonefinder
(MIT), whose boundaries are from timezone-boundary-builder (ODbL).
"""

import argparse
import csv
import io
import json
import math
import os
import re
import sys
import unicodedata
import urllib.request
from collections import Counter, defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_JSON = os.path.join(HERE, "..", "Contrail", "Resources", "airports.json")
URLS = {
    "airports.csv": ["https://davidmegginson.github.io/ourairports-data/airports.csv",
                     "https://raw.githubusercontent.com/davidmegginson/ourairports-data/main/airports.csv"],
    "countries.csv": ["https://davidmegginson.github.io/ourairports-data/countries.csv",
                      "https://raw.githubusercontent.com/davidmegginson/ourairports-data/main/countries.csv"],
}
TYPE_RANK = {"large_airport": 0, "medium_airport": 1, "small_airport": 2, "seaplane_base": 3, "heliport": 4}

# The older list's city names that are out of date (official renames) or misspelt, old -> current.
CITY_RENAMES = {
    # Official renames
    "Madras": "Chennai", "Bangalore": "Bengaluru", "Calcutta": "Kolkata", "Bombay": "Mumbai",
    "Baroda": "Vadodara", "Trivandrum": "Thiruvananthapuram", "Mangalore": "Mangaluru", "Hubli": "Hubballi",
    "Cuddapah": "Kadapa", "Tanjore": "Thanjavur", "Poona": "Pune", "Cochin": "Kochi", "Gauhati": "Guwahati",
    "Godthaab": "Nuuk", "Nasik Road": "Nashik", "Sholapur": "Solapur", "Bhaunagar": "Bhavnagar",
    "Bhatinda": "Bathinda", "Dehra Dun": "Dehradun", "Pendicherry": "Puducherry", "Kiev": "Kyiv", "Lvov": "Lviv",
    "Kharkov": "Kharkiv", "Odessa": "Odesa",
    # Spelling mistakes
    "Patina": "Patna", "Tirupeti": "Tirupati", "Vishakhapatnam": "Visakhapatnam", "Mazuffarpur": "Muzaffarpur",
    "Hissar": "Hisar", "Aizwal": "Aizawl", "Ludhiaha": "Ludhiana", "Changcha": "Changsha", "Ninbo": "Ningbo",
    "Algier": "Algiers", "Port Hartcourt": "Port Harcourt", "Lubumashi": "Lubumbashi", "Gaberone": "Gaborone",
    "Kemorovo": "Kemerovo", "Magnetiogorsk": "Magnitogorsk", "Nouakschott": "Nouakchott", "Prince Pupert": "Prince Rupert",
    "Trinciomalee": "Trincomalee", "Luxemburg": "Luxembourg", "Gothenborg": "Gothenburg", "Teheran": "Tehran",
    "Charlieville": "Charleville", "Prosserpine": "Proserpine", "Colombus": "Columbus", "Greenvile": "Greenville",
    "Newquai": "Newquay", "Kalkmar": "Kalmar", "Diyabakir": "Diyarbakir", "Bourgas": "Burgas",
    "Nizhniy Novgorod": "Nizhny Novgorod", "Kzyl-Orda": "Kyzylorda", "Tanger": "Tangier", "Rhodos": "Rhodes",
    "Gerona": "Girona", "Sevilla": "Seville", "Fujeirah": "Fujairah", "Yenbo": "Yanbu",
}


# Existing time zones whose UTC offset is wrong today (rules changed or never matched), checked by hand
# against timezonefinder. Xinjiang (flights run on Beijing time) and Gold Coast (Queensland time) keep theirs.
TZ_FIXES = {
    "AKT": "Asia/Nicosia", "AWK": "Pacific/Wake", "BUA": "Pacific/Bougainville", "BWO": "Europe/Saratov",
    "FEN": "America/Noronha", "CJS": "America/Ciudad_Juarez", "CUU": "America/Chihuahua",
    "ACN": "America/Matamoros", "MAM": "America/Matamoros", "NLD": "America/Matamoros", "PDS": "America/Matamoros",
    "REX": "America/Matamoros", "YDA": "America/Dawson", "YDB": "America/Dawson", "YOC": "America/Dawson",
    "YMA": "America/Whitehorse", "YQH": "America/Whitehorse", "YXY": "America/Whitehorse", "YZW": "America/Whitehorse",
    "ZFA": "America/Whitehorse", "YYE": "America/Fort_Nelson", "PUQ": "America/Punta_Arenas",
    "PNT": "America/Punta_Arenas", "WPR": "America/Punta_Arenas", "WPU": "America/Punta_Arenas",
    "BBA": "America/Punta_Arenas", "CCH": "America/Punta_Arenas", "GXQ": "America/Punta_Arenas",
    "XKS": "America/Winnipeg", "KIF": "America/Winnipeg", "WNN": "America/Winnipeg", "YGR": "America/Halifax",
    "YBI": "America/St_Johns",
}
# New airports whose OurAirports municipality is a village or district rather than the city people know.
NEW_AIRPORT_CITIES = {
    "ISB": "Islamabad", "DXN": "Noida", "SAG": "Shirdi", "HGI": "Itanagar", "KJB": "Kurnool", "RTC": "Ratnagiri",
    "SDW": "Sindhudurg", "NUM": "Neom", "HSA": "Turkistan", "RMU": "Murcia",
}
# Zones newer than the time zone data in iOS 17, mapped to an older zone with the same rules today.
NEWER_ZONES = {"America/Coyhaique": "America/Punta_Arenas"}

def fetch(name, local):
    if local:
        with open(local, encoding="utf-8") as f:
            return f.read()
    last = None
    for url in URLS[name]:
        try:
            with urllib.request.urlopen(url, timeout=60) as r:
                return r.read().decode("utf-8")
        except OSError as e:  # try the mirror
            last = e
    sys.exit(f"Could not download {name}: {last}")


def fold(s):
    s = unicodedata.normalize("NFKD", s)
    return "".join(ch for ch in s if not unicodedata.combining(ch)).lower().strip()


def tidy_city(m):
    """'Chengdu (Jianyang)' -> 'Chengdu', 'Manchester, Greater Manchester' -> 'Manchester', 'Kuopio / Siilinjärvi' -> 'Kuopio'."""
    m = re.sub(r"\s*\([^)]*\)", "", m)
    m = re.split(r",| / ", m)[0]
    return re.sub(r"\s+", " ", m).strip()


def km(a_lat, a_lon, b_lat, b_lon):
    p = math.pi / 180
    h = (math.sin((b_lat - a_lat) * p / 2) ** 2
         + math.cos(a_lat * p) * math.cos(b_lat * p) * math.sin((b_lon - a_lon) * p / 2) ** 2)
    return 12742 * math.asin(math.sqrt(min(1, h)))


def four_letters(*codes):
    for c in codes:
        c = (c or "").strip().upper()
        if re.fullmatch(r"[A-Z]{4}", c):
            return c
    return ""


def valid_zones():
    try:
        import zoneinfo
        zones = zoneinfo.available_timezones()
        if zones:
            return zones
    except ImportError:
        pass
    sys.exit("No IANA time zone list found (install the tzdata package).")


def letters(s):
    """Letters only, without accents, German umlauts also written out: 'Düsseldorf' -> 'dusseldorf', 'duesseldorf'."""
    out = {re.sub(r"[^a-z]", "", fold(s))}
    out.add(re.sub(r"[^a-z]", "", fold(s.translate(str.maketrans({"ä": "ae", "ö": "oe", "ü": "ue", "ø": "oe", "å": "aa"})))))
    return out


def pick_city(old_city, municipality, name):
    new_city = tidy_city(municipality) or name
    if not old_city:
        return new_city
    if old_city in CITY_RENAMES:
        return CITY_RENAMES[old_city]
    if letters(old_city) & letters(new_city):
        return new_city  # the same name with its accents ("Malaga" -> "Málaga", "Duesseldorf" -> "Düsseldorf")
    return old_city


def build(airports_csv, countries_csv, base):
    zones = valid_zones()
    from timezonefinder import TimezoneFinder  # imported here so --help works without it
    tf = TimezoneFinder()

    countries = {r["code"]: r["name"] for r in csv.DictReader(io.StringIO(countries_csv))}
    base_by_iata = {b["i"]: b for b in base}

    # Pick candidates, one per IATA code (largest, scheduled, then lowest OurAirports id).
    chosen = {}
    for r in csv.DictReader(io.StringIO(airports_csv)):
        iata = r["iata_code"].strip().upper()
        kind = r["type"]
        if not re.fullmatch(r"[A-Z]{3}", iata) or kind == "closed" or kind not in TYPE_RANK:
            continue
        if kind not in ("large_airport", "medium_airport") and r["scheduled_service"] != "yes":
            continue
        key = (TYPE_RANK[kind], r["scheduled_service"] != "yes", int(r["id"]))
        if iata not in chosen or key < chosen[iata][0]:
            chosen[iata] = (key, r)

    # Country names: keep the base list's name for each ISO code.
    votes = defaultdict(Counter)
    for iata, (_, r) in chosen.items():
        b = base_by_iata.get(iata)
        if b and b["k"]:
            votes[r["iso_country"]][b["k"]] += 1
    def top(c):
        return sorted(c.items(), key=lambda kv: (-kv[1], kv[0]))[0]
    raw_top = {iso: top(c)[0] for iso, c in votes.items()}
    country_name = {}
    for iso, c in votes.items():
        # Ignore names that belong to another code (a mislabelled airport), then require a clear majority.
        mine = Counter({n: k for n, k in c.items() if all(raw_top[o] != n for o in raw_top if o != iso)})
        if mine:
            name, count = top(mine)
            if count / sum(mine.values()) >= 0.75:
                country_name[iso] = name

    out, stats = [], Counter()
    for iata, (key, r) in chosen.items():
        lat, lon = round(float(r["latitude_deg"]), 4), round(float(r["longitude_deg"]), 4)
        icao = four_letters(r["icao_code"], r["gps_code"], r["ident"])
        b = base_by_iata.get(iata)
        same = b is not None and ((icao and b["c"] == icao) or km(lat, lon, b["la"], b["lo"]) < 50)
        if same and b["z"] in zones:
            tz = b["z"]
            stats["tz kept"] += 1
        else:
            tz = tf.timezone_at(lng=lon, lat=lat) or tf.closest_timezone_at(lng=lon, lat=lat)
            if r["iso_country"] == "CN":
                tz = "Asia/Shanghai"  # all of China, Xinjiang included, flies on Beijing time
            stats["tz from coordinates"] += 1
        if iata in TZ_FIXES and tz != TZ_FIXES[iata]:
            tz = TZ_FIXES[iata]
            stats["tz corrected"] += 1
        tz = NEWER_ZONES.get(tz, tz)
        if tz not in zones:
            sys.exit(f"{iata}: no valid time zone for {lat},{lon} ({tz})")
        name = r["name"].strip()
        city = NEW_AIRPORT_CITIES.get(iata) or pick_city(b["t"] if same else "", r["municipality"], name)
        iso = r["iso_country"]
        country = country_name.get(iso) or countries.get(iso) or iso
        out.append((key[0], iata, {"i": iata, "c": icao, "n": name, "t": city, "k": country,
                                   "la": lat, "lo": lon, "z": tz}))
        stats["kept from base" if same else "new"] += 1

    out.sort(key=lambda x: (x[0], x[1]))
    rows = [x[2] for x in out]

    # ICAO codes must be unique too (AirportDatabase looks them up); the larger airport keeps it.
    seen = set()
    for row in rows:
        if row["c"] in seen:
            row["c"] = ""
            stats["duplicate ICAO cleared"] += 1
        elif row["c"]:
            seen.add(row["c"])
    stats["dropped from base"] = len(set(base_by_iata) - {r["i"] for r in rows})
    return rows, stats


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--airports-csv")
    ap.add_argument("--countries-csv")
    ap.add_argument("--base", default=DEFAULT_JSON)
    ap.add_argument("--out", default=DEFAULT_JSON)
    args = ap.parse_args()

    base = []
    if args.base and os.path.exists(args.base):
        with open(args.base, encoding="utf-8") as f:
            base = json.load(f)
    rows, stats = build(fetch("airports.csv", args.airports_csv), fetch("countries.csv", args.countries_csv), base)
    text = json.dumps(rows, ensure_ascii=False, separators=(",", ":"))
    before = os.path.getsize(args.out) if os.path.exists(args.out) else 0
    with open(args.out, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    after = os.path.getsize(args.out)
    print(f"{len(rows)} airports written to {os.path.relpath(args.out)} ({before:,} -> {after:,} bytes)")
    for k in sorted(stats):
        print(f"  {k}: {stats[k]}")


if __name__ == "__main__":
    main()
