"""Baltimore Finance archive. Never request vehicle, owner or payment fields."""

import json
from datetime import date, timedelta

from ..import_errors import ImportValidationError
from . import baltimore
from . import dc_source as arcgis

FINANCE = baltimore.URL.removesuffix("/query")
PARKING = f"(isDeleted=0 OR isDeleted IS NULL) AND ViolCode IN ({baltimore.FILTER})"
FIELDS = "Citation,ViolDate,Address,ViolCode,Description,ViolFine,GeneralStatus"
ROADS = (
    "https://baltegis.baltimorecity.gov/mapping/rest/services/"
    "Address_Points/Street_Centerline_Native/FeatureServer/0"
)


def revision():
    version = arcgis.request(FINANCE)["editingInfo"]["lastEditDate"]
    if type(version) is not int or version <= 0:
        raise ImportValidationError("Invalid Baltimore release")
    return version


def coverage():
    stats = [
        dict(statisticType=kind, onStatisticField="ViolDate", outStatisticFieldName=alias)
        for kind, alias in (("min", "firstday"), ("max", "lastday"))
    ]
    result = arcgis.request(
        baltimore.URL, where=PARKING, outStatistics=json.dumps(stats), returnGeometry="false"
    )
    (record,) = result["features"]
    start, end = (
        baltimore.issue_time(record["attributes"][k]).date() for k in ("firstday", "lastday")
    )
    if (end - start).days < 364:
        raise ImportValidationError("Incomplete Baltimore history")
    return start, end


def older_counts(before):
    """Find late additions without retrieving historical citation details."""
    result = arcgis.request(
        baltimore.URL,
        where=f"{PARKING} AND ViolDate < DATE '{before}'",
        returnGeometry="false",
        groupByFieldsForStatistics="EXTRACT(YEAR FROM ViolDate)*100 + EXTRACT(MONTH FROM ViolDate)",
        outStatistics=json.dumps(
            [
                dict(
                    statisticType="count",
                    onStatisticField="ESRI_OID",
                    outStatisticFieldName="tickets",
                )
            ]
        ),
    )
    totals = {}
    for feature in result["features"]:
        row = feature["attributes"]
        year, month = divmod(row["EXPR_1"], 100)
        totals[date(year, month, 1)] = row["tickets"]
    if result.get("exceededTransferLimit") or len(totals) != len(result["features"]) or not totals:
        raise ImportValidationError("Incomplete Baltimore monthly inventory")
    return totals


def tickets(first, last, undated, version):
    # The layer compares the raw wall clock against SQL date literals.
    period = f"ViolDate >= DATE '{first}' AND ViolDate < DATE '{last + timedelta(days=1)}'"
    if undated:
        period = f"({period} OR ViolDate IS NULL)"
    where = f"{PARKING} AND {period}"
    # Several early quarters have no citations. Only advance across a gap
    # with an explicit empty ID list, a matching count and a stable revision.
    ids = arcgis.inventory(FINANCE, where)
    count = arcgis.request(baltimore.URL, where=where, returnCountOnly="true")["count"]
    if type(count) is not int or count != len(ids):
        raise ImportValidationError("Incomplete Baltimore parking inventory")
    if ids:
        for feature in arcgis.records(FINANCE, FIELDS, ids=ids, where=where, oid="ESRI_OID"):
            # The object ID is a paging cursor, not a durable identifier.
            row = feature["attributes"]
            yield {"attributes": {k: row[k] for k in FIELDS.split(",")}}
    if revision() != version:
        raise ImportValidationError("Baltimore changed during download")


def roads():
    where = "feat_status='A' AND (toaddl>0 OR toaddr>0)"
    ids = arcgis.membership(ROADS, where)
    if len(ids) != arcgis.request(ROADS + "/query", where=where, returnCountOnly="true")["count"]:
        raise ImportValidationError("Incomplete Baltimore street inventory")
    return arcgis.records(
        ROADS,
        "dirpre,feanme,featype,dirsuf,block_num,fraddl,toaddl,fraddr,toaddr",
        ids=ids,
        where=where,
        geometry=True,
    )
