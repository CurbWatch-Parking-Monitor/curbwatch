"""Admin writes that must keep published maps and the partitioned archive consistent."""

import gzip
import json
import zlib
from zoneinfo import ZoneInfo

from django import forms
from django.core.exceptions import ValidationError
from django.db import connection
from django.utils import timezone

from core.atlas import legacy

from . import leaderboards
from .archive import history
from .models import ActivitySlice, Block, City, PublicViolation
from .partitions import PARENT, lock_partition_set
from .providers import IMPORTERS, STATUS_FIELDS, new_york_city, nyc_source
from .providers.issuers import officer_fields, ticket_details
from .public_imports import Download
from .snapshots import block_key, encode_snapshot, prepare, publish, require

INVALID_DATA = (ValueError, TypeError, KeyError, IndexError, AttributeError, OverflowError, OSError)


def save_map(city, data):
    City.objects.filter(pk=city.pk).update(
        **encode_snapshot(data),
        name=city.name,
        timezone=city.timezone,
        next_check=city.next_check,
        summary=city.summary,
    )


class CityForm(forms.ModelForm):
    map_file = forms.FileField(
        label="City map",
        required=False,
        help_text="Upload a v1 hourly, v2 weekday, v3 citywide or v4 streets-only JSON or JSON.gz snapshot. A replacement updates all street blocks.",
    )

    class Meta:
        model = City
        fields = ("code", "name", "timezone", "next_check", "ticket_status_lookback_days")
        help_texts = {"code": "Use a city code such as us-ca-example."}

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if self.instance._state.adding:
            self.fields["map_file"].required = True
        elif not self.can_replace:
            self.fields.pop("map_file", None)

    def clean_ticket_status_lookback_days(self):
        days = self.cleaned_data["ticket_status_lookback_days"]
        if days and self.instance.pk not in STATUS_FIELDS:
            raise ValidationError("This city's public feed has no ticket status.")
        return days

    def clean_timezone(self):
        zone = self.cleaned_data["timezone"]
        try:
            ZoneInfo(zone)
        except (KeyError, ValueError) as exc:
            raise ValidationError("Use a time zone such as America/New_York.") from exc
        return zone

    def clean(self):
        data = super().clean()
        code = data.get("code")
        if not code or self.errors:
            return data
        if "name" in data and not data["name"].endswith(", " + self.instance.state):
            self.add_error("name", f"End the name with , {self.instance.state}.")
        upload = data.get("map_file")
        if upload:
            try:
                if upload.name.endswith(".gz"):
                    with gzip.GzipFile(fileobj=upload) as stream:
                        raw = stream.read(128 * 1024 * 1024 + 1)
                else:
                    raw = upload.read(128 * 1024 * 1024 + 1)
                require(len(raw) <= 128 * 1024 * 1024, "Map too large")
                self.prepared = prepare(code, json.loads(raw))
                values, blocks = self.prepared
                require(
                    len(values["name"]) <= 150 and len(values["timezone"]) <= 64, "Invalid city"
                )
                require(all(len(b.street) <= 180 for b in blocks), "Street name too long")
                if self.instance.coverage_end is not None:
                    require(values["coverage_end"] >= self.instance.coverage_end, "Older coverage")
            except (*INVALID_DATA, EOFError, zlib.error, RecursionError) as exc:
                self.add_error("map_file", f"Invalid public map. {exc}")
        return data

    def save_city(self, city):
        if "ticket_status_lookback_days" in self.changed_data:
            City.objects.filter(pk=city.pk).update(
                ticket_status_lookback_days=city.ticket_status_lookback_days
            )
        if self.cleaned_data.get("map_file"):
            publish(city.code, self.prepared)
            City.objects.filter(pk=city.pk).update(next_check=city.next_check)
            city.refresh_from_db(fields=["name", "timezone", "state"])
        elif city.coverage_end is None:
            city.save(update_fields=["name", "timezone", "next_check"])
        elif {"name", "timezone"}.intersection(self.changed_data):
            data = json.loads(legacy(city))
            data.update(city=city.name, timeZone=city.timezone)
            save_map(city, data)
        else:
            city.save(update_fields=["next_check"])


def find_block(data, block):
    for street in data["streets"]:
        if street["name"] == block.street:
            for item in street["blocks"]:
                if block_key(block.city_id, street["name"], item) == block.key:
                    return street, item
    raise ValidationError("This street block has changed. Reload the map.")


def change_map(city, data, old=None, new=None, item=None):
    # Only validate/build geometry for the edited block, even on a city-wide map.
    summary = city.summary
    if old:
        street, previous = find_block(data, old)
        street["blocks"].remove(previous)
        if not street["blocks"]:
            data["streets"].remove(street)
    if new:
        street = next((s for s in data["streets"] if s["name"] == new.street), None)
        if not street:
            street = {"name": new.street, "blocks": []}
            data["streets"].append(street)
        street["blocks"].append(item)
    for block, sign in ((old, -1), (new, 1)):
        if block:
            summary["blocks"] += sign
            if "scheduled_blocks" in summary and "sweeping" in block.map_details:
                summary["scheduled_blocks"] += sign
            summary["tickets"] += sign * block.tickets
            for category, count in block.map_details["categories"]:
                summary["categories"][category] += sign * count
    summary["uncategorized"] = summary["tickets"] - sum(summary["categories"].values())
    save_map(city, data)
    from . import atlas

    # Manual geometry edits invalidate the provider placement baseline.
    city.atlas.pop("baseline", None)
    groups = set()
    if old:
        groups.add(old.group)
    if new:
        new.group = old.group if old else f"manual-{new.key}"
        new.evidence = {}
        new.source_key = ""
        atlas.calculate(new, city)
        new.save(update_fields=["group", "windows", "evidence", "source_key"])
        groups.add(new.group)
    rows = Block.objects.filter(city=city, group__in=groups)
    if not new:
        rows = rows.exclude(pk=old.pk)
    atlas.publish_files(
        city,
        rows,
        partial=True,
        recalculated=new is not None,
        streets_changed={b.street for b in (old, new) if b},
        deleting=old.pk if not new else None,
        replaced_groups=groups,
    )
    ActivitySlice.objects.filter(city=city).delete()
    city.mapchange_set.all().delete()


class BlockForm(forms.ModelForm):
    block_data = forms.JSONField(
        label="Block data",
        help_text=(
            'Use the v1 block format, e.g. {"block":100,"from":"A","to":"B",'
            '"lines":[[-76.1,43,-76.1,43.01]]}. For v2 include seven Monday–Sunday counts in '
            '"weekdays" and omit "slots". For v3 include only geometry, street details and an '
            'optional "sweeping" label. For v4 include only geometry and street details. '
            "Changes update the published map."
        ),
    )

    class Meta:
        model = Block
        fields = ("city", "street")

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if "city" in self.fields:
            self.fields["city"].queryset = self.fields["city"].queryset.filter(
                coverage_end__isnull=False
            )
        if self.instance.pk and not self.is_bound and "street" in self.fields:
            data = json.loads(legacy(self.instance.city))
            self.initial["block_data"] = find_block(data, self.instance)[1]

    def clean(self):
        data = super().clean()
        if self.errors:
            return data
        city = City.objects.select_for_update().get(pk=data["city"].pk)
        self.snapshot = json.loads(legacy(city))
        self.old = Block.objects.get(pk=self.instance.pk) if self.instance.pk else None
        item = data["block_data"]
        try:
            subset = self.snapshot | {"streets": [{"name": data["street"], "blocks": [item]}]}
            _, (block,) = prepare(city.pk, subset)
            require(
                -(2**31) <= block.number < 2**31 and block.tickets < 2**31, "Count out of range"
            )
        except INVALID_DATA as exc:
            self.add_error("block_data", f"Invalid block. {exc}")
            return data
        if Block.objects.filter(city=city, key=block.key).exclude(pk=self.instance.pk).exists():
            self.add_error("block_data", "This block already exists.")
        data["city"] = city
        for field in ("key", "number", "geometry", "tickets", "slots", "map_details"):
            setattr(self.instance, field, getattr(block, field))
        return data


class ViolationForm(forms.ModelForm):
    class Meta:
        model = PublicViolation
        fields = ("city", "feature", "in_feed")
        help_texts = {
            "feature": (
                "Enter the municipal source record. Its ticket number, issue date and status "
                "are extracted automatically. A later source import may replace it."
            )
        }

    def clean(self):
        data = super().clean()
        if self.errors:
            return data
        city = data["city"]
        provider = IMPORTERS.get(city.pk)
        if not provider or not hasattr(provider, "identify"):
            self.add_error("city", "Choose a city with a municipal ticket source.")
            return data
        feature = data["feature"]
        try:
            json.dumps(feature, allow_nan=False)
            if provider is new_york_city:
                require(
                    isinstance(feature, list)
                    and len(feature) == nyc_source.ISSUE_WIDTH - 1
                    and all(isinstance(v, str) for v in feature),
                    "Expected the ten NYC columns",
                )
            else:
                attributes = feature["attributes"]
                require(isinstance(attributes, dict), "Expected source attributes")
                for name, value in officer_fields(attributes).items():
                    setattr(self.instance, name, value)
                feature["attributes"] = ticket_details(attributes)
            number, day, status = provider.identify(feature)
            require(
                isinstance(number, str) and number.strip() and len(number) <= 255,
                "Missing or invalid ticket number",
            )
            require(status is None or isinstance(status, str), "Invalid status")
        except INVALID_DATA as exc:
            self.add_error("feature", f"Invalid municipal ticket. {exc}")
            return data
        data["city"] = City.objects.select_for_update().defer("snapshot").get(pk=city.pk)
        if (
            PublicViolation.objects.filter(city=city, ticket_number=number)
            .exclude(pk=self.instance.pk)
            .exists()
        ):
            self.add_error("feature", "This ticket already exists in this city.")
        self.previous_day = self.instance.issued_on
        self.instance.ticket_number = number
        self.instance.issued_on = day
        self.instance.status = status
        self.instance.updated_at = timezone.now()
        return data


def save_violation(obj):
    # The partition's id is owned by core_violationkey. PostgreSQL validates both
    # records together at commit, including when a date correction moves a row.
    with connection.cursor() as cursor:
        lock_partition_set(cursor)
        if obj.issued_on:
            cursor.execute(
                "SELECT partman.create_partition_time(%s, ARRAY[%s::timestamptz])",
                [PARENT, obj.issued_on.replace(day=1)],
            )
        if obj.pk:
            cursor.execute(
                """UPDATE core_violationkey SET ticket_number=%s, route=coalesce(%s,'-infinity'::date)
                   WHERE id=%s""",
                [obj.ticket_number, obj.issued_on, obj.pk],
            )
        else:
            cursor.execute(
                """INSERT INTO core_violationkey (city_id, ticket_number, route)
                   VALUES (%s,%s,coalesce(%s,'-infinity'::date)) RETURNING id""",
                [obj.city_id, obj.ticket_number, obj.issued_on],
            )
            obj.pk = cursor.fetchone()[0]
    obj.save(force_insert=obj._state.adding)


def refresh_archive(city, days):
    provider = IMPORTERS[city.pk]
    ranges = [(day, day) for day in days if day]
    batch = Download([], None, city.archive_state, ranges, undated=None in days)
    counts = history(city, batch, [])
    if "history" in city.summary:
        city.summary["history"].update(counts)
    city.save(update_fields=["summary", "archive_state"])
    for day, _ in ranges:
        ActivitySlice.objects.filter(city=city, start__lte=day, end__gte=day).delete()
    if ranges:
        leaderboards.refresh_days(
            city.pk, provider, "saved.issued_on = ANY(%s)", [[d for d, _ in ranges]]
        )
        if not city.archive_state.get("pending"):
            leaderboards.publish_leaderboards(city.pk, provider)
