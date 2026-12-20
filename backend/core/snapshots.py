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

from . import atlas
from .models import Block, City
from .providers import status_defaults
from .providers.ticket_agencies import BALTIMORE, BALTIMORE_MONITORING, PASSPORT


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


def prepare(code, data, evidence=None):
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
            source = evidence.sources[id(b)] if evidence else ""
            amounts = evidence.blocks.get(source, [None, None, 0, 0])[2:] if evidence else []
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
                    source_key=source,
                    evidence=(
                        {
                            "hours": evidence.hits.get(source, {}),
                            "amount": amounts[0],
                            "n": amounts[1],
                        }
                        if evidence
                        else {}
                    ),
                    map_details={
                        **({"segment": b["segment"]} if "segment" in b else {}),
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
    if code == BALTIMORE:
        summary.update(BALTIMORE_MONITORING)
    elif code in PASSPORT:
        summary.update(ticket_only=True, provider="Passport", portal=PASSPORT[code].origin + "/")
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
def publish(code, prepared, lease=None, baseline=None):
    values, blocks = prepared
    city = City.objects.select_for_update().defer("snapshot").filter(pk=code).first()
    if lease and (city is None or city.lease != lease):
        return False
    if city and city.coverage_end is not None:
        require(values["coverage_end"] >= city.coverage_end, "Refusing older coverage")
        if (
            city.revision == values["revision"]
            and city.atlas.get("model") == atlas.MODEL
            and (not baseline or city.atlas.get("baseline") == baseline)
        ):
            # A feed correction outside the map window can change history only.
            if "history" in values["summary"]:
                city.summary = values["summary"]
                city.save(update_fields=["summary"])
            return True
    compatible = (
        city
        and city.atlas.get("model") == atlas.MODEL
        and city.weeks == values["weeks"]
        and city.coverage_end.weekday() == values["coverage_end"].weekday()
        and sorted(city.summary["categories"]) == sorted(values["summary"]["categories"])
    )
    city, _ = City.objects.update_or_create(
        code=code, defaults=values, create_defaults=values | status_defaults(code)
    )
    if compatible:
        # Complete source files (including weekday-only releases) can arrive
        # without a ticket journal. Diff by stable key, preserving row IDs.
        incoming = {b.key: b for b in blocks}
        changed = []
        recalculated = False
        removed = []
        groups = set()
        changed_streets = set()
        for old in Block.objects.filter(city=city).iterator(chunk_size=250):
            new = incoming.pop(old.key, None)
            if new is None:
                changed_streets.add(old.street)
                removed.append(old.pk)
                groups.add(old.group)
                continue
            new.pk, new.group = old.pk, old.group
            new.slots = {str(k): v for k, v in new.slots.items()}
            if new.evidence:
                new.evidence["hours"] = {str(k): v for k, v in new.evidence["hours"].items()}
            if old.slots != new.slots:
                atlas.calculate(new, city)
                recalculated = True
            else:
                new.windows = old.windows
            if (
                old.slots != new.slots
                or old.tickets != new.tickets
                or old.map_details != new.map_details
                or old.source_key != new.source_key
                or old.geometry != new.geometry
                or old.street != new.street
                or old.number != new.number
                or old.evidence != new.evidence
            ):
                changed_streets.update((new.street, old.street))
                changed.append(new)
                groups.add(old.group)
        added = list(incoming.values())
        for index, new in enumerate(added):
            new.group = f"{city.revision[:16]}-{index // 192}"
            changed_streets.add(new.street)
            groups.add(new.group)
            atlas.calculate(new, city)
        if removed:
            Block.objects.filter(pk__in=removed).delete()
        Block.objects.bulk_update(
            changed,
            [
                "geometry",
                "street",
                "number",
                "tickets",
                "slots",
                "map_details",
                "source_key",
                "windows",
                "evidence",
            ],
            batch_size=100,
        )
        Block.objects.bulk_create(added, batch_size=200)
        city.atlas.pop("baseline", None)
        atlas.publish_files(
            city,
            Block.objects.filter(city=city, group__in=groups),
            partial=True,
            recalculated=recalculated or bool(added),
            streets_changed=changed_streets,
            replaced_groups=groups,
        )
    else:
        atlas.initialize(city, blocks)
        Block.objects.filter(city_id=code).delete()
        Block.objects.bulk_create(blocks, batch_size=300)
    city.mapchange_set.all().delete()
    if baseline:
        city.atlas["baseline"] = baseline
        city.save(update_fields=["atlas"])
    return True
