"""Validate a public aggregate completely before atomically replacing the active city."""

import json
import re
from collections import Counter
from datetime import date, datetime
from hashlib import sha256
from zoneinfo import ZoneInfo

from django.contrib.gis.geos import LineString, MultiLineString
from django.db import transaction
from django.utils import timezone

from .models import Block, City


def require(condition, message):
    if not condition:
        raise ValueError(message)


def pairs(entries, size, limit):
    result = {}
    for index, value in entries:
        require(
            type(index) is int
            and 0 <= index < size
            and index not in result
            and type(value) is int
            and 0 < value <= limit,
            "Invalid index or count",
        )
        result[index] = value
    return result


def geometry(lines):
    result = []
    for line in lines:
        require(len(line) >= 4 and len(line) % 2 == 0, "Invalid line")
        points = list(zip(line[::2], line[1::2], strict=True))
        require(all(-180 <= x <= 180 and -90 <= y <= 90 for x, y in points), "Invalid coordinates")
        result.append(LineString(points))
    require(result, "No street geometry")
    return MultiLineString(*result, srid=4326)


def block_key(code, street, block):
    # A numbered block can have multiple physical segments and street labels
    # can change without changing the saved spot.
    if "segment" in block:
        require(type(block["segment"]) is int and block["segment"] > 0, "Invalid source segment")
        identity = f"{code}/segment-id/{block['segment']}"
    else:
        identity = f"{code}/{street.casefold()}/{block['block']}"
    return sha256(identity.encode()).hexdigest()[:32]


def encode_snapshot(data):
    raw = json.dumps(data, separators=(",", ":"), allow_nan=False).encode()
    return {"revision": sha256(raw).hexdigest(), "snapshot": raw}


def prepare(code, data):
    require(
        re.fullmatch(r"us-[a-z]{2}-[a-z0-9]+(?:-[a-z0-9]+)*", code) and len(code) <= 50,
        "Expected us-xx-city",
    )
    state = code.split("-")[1].upper()
    require(isinstance(data, dict), "Expected a public snapshot object")
    annual = data.get("version") == 3
    streets_only = data.get("version") == 4
    require(
        set(data)
        == set(
            "version city timeZone weeks coverageStart coverageEnd generatedAt attribution categories streets".split()
        )
        | ({"citywide"} if annual else set())
        and type(data["version"]) is int
        and data["version"] in (1, 2, 3, 4),
        "Expected a public v1, v2, v3 or v4 snapshot",
    )
    require(
        data["city"].endswith(", " + state)
        and isinstance(data["attribution"], str)
        and data["attribution"].strip(),
        "Missing attribution or wrong state",
    )
    ZoneInfo(data["timeZone"])
    start, end = date.fromisoformat(data["coverageStart"]), date.fromisoformat(data["coverageEnd"])
    generated = datetime.fromisoformat(data["generatedAt"])
    weeks = data["weeks"]
    # v2 is a calendar-period histogram. Zero comparable weeks prevents even
    # clients unaware of weekday counts from calculating a spurious 0% score.
    daily = data["version"] == 2
    days = (end - start).days + 1
    require(
        timezone.is_aware(generated)
        and type(weeks) is int
        and (
            weeks == 0 and 1 <= days <= 366
            if daily or annual or streets_only
            else 1 <= weeks <= 52 and days == weeks * 7
        ),
        "Invalid date coverage",
    )
    categories = data["categories"]
    if streets_only:
        require(categories == [], "Street maps must omit ticket categories")
    if annual:
        # Citywide totals must never become observations on an individual block.
        counts = data["citywide"]
        require(
            isinstance(counts, dict)
            and set(counts) == {"year", "categories"}
            and type(counts["year"]) is int
            and start.year == counts["year"] == end.year
            and start == date(start.year, 1, 1)
            and categories == []
            and isinstance(counts["categories"], dict)
            and counts["categories"]
            and all(
                isinstance(k, str) and k.strip() and type(v) is int and 0 <= v <= 2**31 - 1
                for k, v in counts["categories"].items()
            ),
            "Invalid citywide counts",
        )
    require(isinstance(categories, list), "Expected a category list")
    require(
        len(categories) == len(set(categories)) and all(isinstance(c, str) for c in categories),
        "Invalid categories",
    )
    totals = Counter()
    blocks = []
    keys = set()
    for street in data["streets"]:
        require(set(street) == {"name", "blocks"} and street["name"].strip(), "Invalid street")
        for b in street["blocks"]:
            allowed = {"block", "from", "to", "lines", "segment"}
            if annual:
                allowed.add("sweeping")
                if "sweeping" in b:
                    require(
                        isinstance(b["sweeping"], str) and 0 < len(b["sweeping"].strip()) <= 120,
                        "Invalid sweeping schedule",
                    )
            elif not streets_only:
                allowed.update(("tickets", "fine", "cats", "weekdays" if daily else "slots"))
            require(set(b) <= allowed, "Unexpected block data")
            number = b["block"]
            require(
                type(number) is int and all(isinstance(b[x], str) for x in ("from", "to")),
                "Invalid block",
            )
            key = block_key(code, street["name"], b)
            require(key not in keys, "Duplicate block")
            keys.add(key)
            tickets = b.get("tickets", 0)
            require(
                type(tickets) is int
                and tickets >= 0
                and (b.get("fine") is None or type(b["fine"]) is int),
                "Invalid tickets",
            )
            slots = pairs(b.get("slots", []), 168, (1 << weeks) - 1)
            counts = pairs(b.get("cats", []), len(categories), tickets)
            if daily:
                weekdays = b.get("weekdays")
                require(
                    isinstance(weekdays, list)
                    and len(weekdays) == 7
                    and all(type(n) is int and n >= 0 for n in weekdays)
                    and sum(weekdays) == tickets,
                    "Invalid weekday counts",
                )
            require(
                sum(counts.values()) <= tickets
                and (daily or bool(slots) == bool(tickets))
                and sum(mask.bit_count() for mask in slots.values()) <= tickets,
                "Inconsistent ticket counts",
            )
            totals.update(counts)
            blocks.append(
                Block(
                    city_id=code,
                    key=key,
                    street=street["name"],
                    number=number,
                    geometry=geometry(b["lines"]),
                    tickets=tickets,
                    slots=slots,
                    map_details={
                        **({"weekdays": weekdays} if daily else {}),
                        **({"sweeping": b["sweeping"]} if "sweeping" in b else {}),
                        "from": b["from"],
                        "to": b["to"],
                        "fine": b.get("fine"),
                        "categories": [[categories[i], n] for i, n in counts.items()],
                    },
                )
            )
    require(blocks, "Empty street collection")
    total = sum(b.tickets for b in blocks)
    summary = {
        **({"granularity": "streets"} if streets_only else {}),
        **({"granularity": "weekday"} if daily else {}),
        **(
            {
                "granularity": "citywide",
                "citywide": data["citywide"],
                "scheduled_blocks": sum("sweeping" in b.map_details for b in blocks),
            }
            if annual
            else {}
        ),
        "blocks": len(blocks),
        "tickets": total,
        "categories": {name: totals[i] for i, name in enumerate(categories)},
        "uncategorized": total - sum(totals.values()),
        "attribution": data["attribution"],
    }
    return dict(
        state=state,
        name=data["city"],
        timezone=data["timeZone"],
        coverage_start=start,
        coverage_end=end,
        weeks=weeks,
        generated_at=generated,
        summary=summary,
        **encode_snapshot(data),
    ), blocks


@transaction.atomic
def publish(code, prepared, lease=None):
    values, blocks = prepared
    city = City.objects.select_for_update().defer("snapshot").filter(pk=code).first()
    if lease and (city is None or city.lease != lease):
        return False
    if city and city.coverage_end is not None:
        require(values["coverage_end"] >= city.coverage_end, "Refusing older coverage")
        if city.revision == values["revision"]:
            # A feed correction outside the map window can change history only.
            if "history" in values["summary"]:
                city.summary = values["summary"]
                city.save(update_fields=["summary"])
            return True
    City.objects.update_or_create(code=code, defaults=values)
    Block.objects.filter(city_id=code).delete()
    Block.objects.bulk_create(blocks, batch_size=300)
    return True
