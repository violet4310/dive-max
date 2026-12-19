"""Offscreen work orders from the UCI Appliances Energy Prediction dataset."""
import csv
from decimal import Decimal
from hashlib import sha256
import io
from pathlib import Path
import zipfile

SOURCE = "https://archive.ics.uci.edu/static/public/374/appliances+energy+prediction.zip"
SHA = "2820bf712ad0275cb18b85a05250926100d8e65ebb9f4d2d016ca91ea152a25d"
POOL = Path(__file__).resolve().parent/"meters.json"
KINDS = ("rooms", "chronology", "carry", "extremes")


def extract(data):
    # Only read the named public file. Compare using the rounded values
    # visible to all clients, including when establishing ties.
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        name = "energydata_complete.csv"
        if archive.getinfo(name).file_size != 11979363:
            raise ValueError("Unrecognized CSV")
        csvdata = archive.read(name)
    if sha256(csvdata).hexdigest() != SHA:
        raise ValueError("Unrecognized readings")
    fields = ["T2", "T4", "RH_2"]
    values = []
    for row in csv.DictReader(io.StringIO(csvdata.decode())):
        if row["date"].endswith(("07:00:00","19:00:00")):
            rounded = [format(Decimal(row[k]), ".1f") for k in fields]
            values.append([row["date"][:-3], *rounded, int(row["Appliances"])])
    if len(values) != 274 or len({r[0] for r in values}) != len(values):
        raise ValueError("Unexpected reading population")
    return dict(source=SOURCE,sha256=SHA,fields=["date",*fields,"Appliances"],values=values)


def draw_one(rng, kind, pool, view, board):
    # The correction comes after a verified change. Require a real change
    # on both turns, a unique reference and no tie on a requested boundary.
    for _ in range(5000):
        rows = rng.sample(pool, 6)
        names, living, office, humidity, energy = zip(*rows)
        living, office, humidity = [[Decimal(v) for v in column] for column in (living, office, humidity)]
        if energy.count(max(energy)) != 1:
            continue
        first = energy.index(max(energy))
        indices = set(range(len(rows)))
        if kind == "rooms":
            targets = {i for i in indices if living[i] > office[i]}
            if not 2 <= len(targets) <= 4:
                continue
            change = "改一下，把同一时刻两间房的温度直接比较，只勾客厅温度高于书房温度的所有时段。"
        elif kind == "chronology":
            targets = {names.index(min(names)), names.index(max(names))}
            change = "调整一下，只要日期时间最早和最晚的两条记录，其他都不勾。"
        elif kind == "carry":
            eligible = [i for i in indices if living[i] < living[first]]
            if len(eligible) < 2:
                continue
            maximum = max(humidity[i] for i in eligible)
            winners = [i for i in eligible if humidity[i] == maximum]
            if len(winners) != 1:
                continue
            targets = {first, winners[0]}
            change = "刚才勾上的保留。再从客厅温度比刚才低的记录里选客厅湿度最高的一条。只勾这两条。"
        elif kind == "extremes":
            if energy.count(min(energy)) != 1 or humidity.count(max(humidity)) != 1:
                continue
            targets = {humidity.index(max(humidity)), energy.index(min(energy))}
            if len(targets) != 2:
                continue
            change = "重新选，只留下客厅湿度最大和电器耗电最少的两个时段。其他都取消勾选。"
        else:
            raise ValueError("Unknown work order")
        initial = set(rng.sample(sorted(indices-{first}),2))
        if initial | {first} != targets:
            break
    else:
        raise ValueError("No suitable records")
    for row in rows:
        pool.remove(row)
    labels = [f"{date[5:13]}时·客厅 {a}°C·书房 {b}°C·客厅湿度 {c}%·耗电 {e}Wh"
              for date,a,b,c,e in rows]
    opening = "先勾上电器耗电最多的时段，然后再把剩下的全勾上，最后显示待办。"
    change += "最后只看待办。" if view == "Active" else "最后只看已完成的。"
    task = board(kind,labels,{labels[i] for i in initial},{labels[i] for i in targets},
                 view,opening,pixels=True,update=change,first=labels[first])
    return dict(task,spoken=True,captureQueue=True,offscreen=True)
