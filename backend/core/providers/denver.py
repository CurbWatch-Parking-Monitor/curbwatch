"""Denver publishes street and sweeping maps, but only citywide issuance totals."""

import json
from collections import defaultdict
from datetime import UTC, date, datetime
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

CODE = "us-co-denver"
ZONE = ZoneInfo("America/Denver")
BASE = "https://services1.arcgis.com/zdB7qR0BtYrg0Xpl/ArcGIS/rest/services/"
STREETS = "ODC_TRANS_STREET_L/FeatureServer/145"
SCHEDULES = "ODC_ADMN_STREETSWEEPSCHEDULE_A/FeatureServer/17"
CITATIONS = "rowe_citations_issued/FeatureServer/0"
ROAD_FILTER = (
    "JURISID='DENVER' AND CITYID='Denver' AND STATUS='CONSTRUCTED' "
    "AND MASTERID>0 AND FULLNAME IS NOT NULL AND (L_F_ADD>0 OR R_F_ADD>0)"
)


def request(layer, **params):
    path = layer + ("/query" if params else "")
    url = BASE + path + "?" + urlencode({"f": "json", **params})
    with urlopen(Request(url, headers={"User-Agent": "CurbWatch Denver"}), timeout=60) as response:
        data = json.load(response)
    if "error" in data:
        raise ValueError("Denver ArcGIS error")
    return data


def revisions():
    result = {}
    for layer in (STREETS, SCHEDULES, CITATIONS):
        version = request(layer)["editingInfo"]["dataLastEditDate"]
        if type(version) is not int or version <= 0:
            raise ValueError("Missing Denver source revision")
        result[layer] = version
    return result


def features(layer, fields):
    roads = layer == STREETS
    where = ROAD_FILTER if roads else "1=1"
    count = request(layer, where=where, returnCountOnly="true")["count"]
    if type(count) is not int or count < 1:
        raise ValueError("Missing Denver inventory")
    received = 0
    last = 0
    oid = "ObjectId" if layer == CITATIONS else "OBJECTID"
    while received < count:
        page = request(
            layer,
            where=where,
            outFields=oid + "," + fields,
            orderByFields=oid,
            returnGeometry="true" if roads else "false",
            outSR=4326,
            geometryPrecision=6,
            resultOffset=received,
            resultRecordCount=min(1000, count - received),
        )["features"]
        if not page or received + len(page) > count:
            raise ValueError("Incomplete Denver export")
        for feature in page:
            key = feature["attributes"][oid]
            if type(key) is not int or key <= last:
                raise ValueError("Unordered Denver export")
            last = key
            yield feature
        received += len(page)


def citywide(rows, updated):
    years = defaultdict(dict)
    for row in rows:
        year, label, total = row["Year"], row["Citation_Type"].strip(), row["Total_Citations"]
        if (
            type(year) is not int
            or not 2023 <= year <= updated.year
            or not label
            or label in years[year]
            or type(total) is not int
            or total < 0
        ):
            raise ValueError("Invalid Denver citation summary")
        years[year][label] = total
    year = max(years)
    return {"year": year, "categories": dict(sorted(years[year].items()))}


def schedules(rows):
    result = {}
    for row in rows:
        key = row["SSSID"]
        # These are area schedules. The per-side codes on centerlines aren't documented.
        if not key or not all(row[k] for k in ("DAYS", "MONTHS", "WEEK")):
            raise ValueError("Incomplete Denver schedule")
        days = {"T, W, F": "Tue, Wed, Fri", "T, TH, F": "Tue, Thu, Fri"}.get(
            row["DAYS"], row["DAYS"]
        )
        label = f"{row['WEEK']} week · {days} · {row['MONTHS']}"
        if result.setdefault(key, label) != label:
            raise ValueError("Conflicting Denver schedules")
    return result


def cross_street(value):
    # Centerline nodes can list multiple cross streets followed by GIS annotations.
    parts = (value or "").strip().split("/")
    while len(parts) > 1 and parts[-1] in {"TRAFFIC SIGNAL", "NMCHG", "COLI", "STR"}:
        parts.pop()
    return " / ".join(parts)


def build(roads, areas, citations, versions):
    updated = datetime.fromtimestamp(versions[CITATIONS] / 1000, ZONE).date()
    counts = citywide(citations, updated)
    year = counts["year"]
    streets = defaultdict(list)
    for feature in roads:
        row = feature["attributes"]
        name = row["FULLNAME"].strip()
        lines = []
        for path in feature["geometry"]["paths"]:
            if len(path) < 2 or any(not (-105.2 < x < -104.5 and 39.5 < y < 40) for x, y in path):
                raise ValueError("Invalid Denver street geometry")
            lines.append([v for point in path for v in point])
        block = {
            "block": row["HUNDBLKNUM"] or 0,
            "segment": row["MASTERID"],
            "from": cross_street(row["FROMNAME"]),
            "to": cross_street(row["TONAME"]),
            "lines": lines,
        }
        if row["NIGHTSWEEP"] == "Yes":
            block["sweeping"] = "Night sweeping"
        elif row["SSSID"] in areas:
            block["sweeping"] = areas[row["SSSID"]]
        streets[name].append(block)
    return dict(
        version=3,
        city="Denver, CO",
        timeZone=ZONE.key,
        weeks=0,
        coverageStart=str(date(year, 1, 1)),
        coverageEnd=str(min(updated, date(year, 12, 31))),
        generatedAt=datetime.fromtimestamp(max(versions.values()) / 1000, UTC).isoformat(),
        attribution="City and County of Denver · Streets, sweeping areas and citywide citations",
        categories=[],
        citywide=counts,
        streets=[
            dict(name=k, blocks=sorted(v, key=lambda b: (b["block"], b["segment"])))
            for k, v in sorted(streets.items())
        ],
    )


def download(previous=None, full=False):
    versions = revisions()
    if previous:
        if any(previous.get(k, 0) > v for k, v in versions.items()):
            raise ValueError("Stale Denver source")
        if not full and previous == versions:
            return None, versions
    areas = schedules(f["attributes"] for f in features(SCHEDULES, "SSSID,MONTHS,WEEK,DAYS"))
    citations = (f["attributes"] for f in features(CITATIONS, "Year,Citation_Type,Total_Citations"))
    roads = features(STREETS, "MASTERID,FULLNAME,FROMNAME,TONAME,HUNDBLKNUM,SSSID,NIGHTSWEEP")
    snapshot = build(roads, areas, citations, versions)
    if revisions() != versions:
        raise ValueError("Denver sources changed during download")
    return snapshot, versions
