#!/usr/bin/env python3
"""Reproduce a minimal CC BY 4.0 data extract, without looking at the trial seed."""
import argparse
import csv
from hashlib import sha256
from io import BytesIO, StringIO
import json
from pathlib import Path
from urllib.request import urlopen
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "Benchmarks/records.json"
SOURCE = "https://archive.ics.uci.edu/static/public/"


def read(name, item, expected):
    cached = ROOT / ".build/uci" / (name.split("/")[0] + ".zip")
    if cached.exists():
        raw = cached.read_bytes()
    else:
        with urlopen(SOURCE + name + ".zip", timeout=20) as response:
            raw = response.read(1_000_000)
    with ZipFile(BytesIO(raw)) as archive:
        with archive.open(item) as selected:
            data = selected.read(1_000_000)
    if sha256(data).hexdigest() != expected:
        raise ValueError("Different version of " + item)
    return data.decode("ascii")


def extract():
    cars = read("9/auto+mpg", "auto-mpg.data", "48b830e11feee5572525f8f1691ddb9d38d3d7b7063edcd8fca672c2a5e17d8d")
    bikes = read("275/bike+sharing+dataset", "day.csv", "a6bcf826782d3c0fbfdcbeead17cd0884185a0dafe8ff10cd48a874ee7ba18be")
    vehicles, days = [], []
    for index, line in enumerate(cars.splitlines(), 1):
        row = line.split()
        if row[3] != "?":
            power, weight = map(float, row[3:5])
            assert power.is_integer() and weight.is_integer()
            vehicles.append([index, int(power), int(weight)])
    for row in csv.DictReader(StringIO(bikes)):
        casual, registered, count = (int(row[k]) for k in ("casual", "registered", "cnt"))
        assert casual + registered == count
        days.append([row["dteday"], int(row["workingday"]), casual, registered])
    assert len(vehicles) == 392 and len(days) == 731
    return {
        "license": "https://creativecommons.org/licenses/by/4.0/",
        "cars": {"source": "R. Quinlan (1993), Auto MPG, UCI. https://doi.org/10.24432/C5859H",
                 "columns": ["sourceLine", "horsepower", "weight"], "rows": vehicles},
        "bikes": {"source": "H. Fanaee-T (2013), Bike Sharing, UCI. https://doi.org/10.24432/C5W894",
                  "columns": ["dteday", "workingday", "casual", "registered"], "rows": days},
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--create", action="store_true", help="Write only if the extract is missing")
    args = parser.parse_args()
    values = extract()
    if args.create:
        with OUTPUT.open("x", encoding="utf-8") as stream:
            stream.write(json.dumps(values, separators=(",", ":")) + "\n")
    if values != json.loads(OUTPUT.read_text(encoding="utf-8")):
        raise ValueError("Committed extract differs from original data")
    print("PASS · UCI Auto MPG and Bike Sharing · 392 cars and 731 days")
