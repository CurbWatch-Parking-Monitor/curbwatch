"""Evaluate awards from current permissions and corrected records, never a frozen score."""

from datetime import date, timedelta
from zoneinfo import ZoneInfo

from django.utils import timezone
from rest_framework.exceptions import ValidationError

from . import service, stats
from .models import FriendProfile, FriendSelection, FriendSharing

ZONE = ZoneInfo("America/New_York")
DAY = timedelta(days=1)
GRACE = timedelta(days=7)
BOARDS = {
    "biggest_taxpayer": ("fines", "total_cents"),
    "most_paid": ("payments", "total_cents"),
    "most_wanted": ("counts", "total"),
    "law_abiding_citizen": ("streaks", "longest_days"),
    "high_roller": ("fines", "highest_cents"),
    "repeat_offender": ("categories", "repeat"),
    "most_improved": ("counts", "improvement"),
}
EXTRA = ("speedrun", "tourist", "reformed_citizen", "local_celebrity")
BADGES = (
    "first_offense",
    "city_sponsor",
    "municipal_investor",
    "urban_legend",
    "inflation",
    *EXTRA,
)


def today():
    return timezone.localdate(timezone=ZONE)


def window(period, end=None):
    end = end or today()
    if period == "month":
        return end.replace(day=1), end
    if period == "year":
        return date(end.year, 1, 1), end
    if period == "all":
        return None, end
    raise ValidationError({"period": "Choose month, year or all."})


def since(share):
    if share.history:
        return None
    # Providers often supply only a day. Skip the ambiguous day of acceptance.
    return timezone.localdate(share.friendship.accepted_at, ZONE) + DAY


def lower(*bounds):
    return max((d for d in bounds if d), default=None)


def previous(day):
    try:
        return day.replace(year=day.year - 1)
    except ValueError:  # leap day
        return day.replace(year=day.year - 1, day=28)


def score(snapshot, board, prior=None):
    metric, key = BOARDS[board]
    values = snapshot.data[metric]
    if not values["complete"]:
        return None
    if board == "most_improved":
        if prior is None or not prior.data["counts"]["complete"]:
            return None
        return prior.data["counts"]["total"] - values["total"]
    return values[key]


class Contest:
    """A viewer's direct friends only. Cache calculations for a single operation."""

    def __init__(self, viewer):
        self.viewer = viewer
        self.snapshot = stats.calculator()
        self.profile = FriendProfile.objects.filter(pk=viewer).first()
        self.shares = list(
            FriendSharing.objects.filter(
                friendship_id__in=service.connections(viewer).exclude(accepted_at=None).values("pk")
            )
            .exclude(owner_id=viewer)
            .select_related("owner", "friendship")
        )

    def ranking(self, board, start, end):
        if board not in BOARDS:
            raise ValidationError({"board": "Unknown leaderboard."})
        metric, _ = BOARDS[board]
        if not self.profile:
            return []
        if start is None:
            if board == "most_improved":
                raise ValidationError({"period": "Improvement needs a month or year."})
            start = stats.comparable_start(self.viewer, end)
            if not start:
                return []
        earliest = previous(start) if board == "most_improved" else start
        entrants = [(self.profile, None)] + [
            (s.owner, s.friendship_id)
            for s in self.shares
            if board in s.boards and metric in s.metrics and (not since(s) or since(s) <= earliest)
        ]
        rows = []
        for profile, link in entrants:
            current = self.snapshot(profile.pk, start, end)
            old = None
            if board == "most_improved":
                old = self.snapshot(profile.pk, earliest, previous(end))
            value = score(current, board, old)
            if value is not None:
                rows.append(dict(handle=profile.handle, friendship_id=link, value=value))
        rows.sort(key=lambda row: (-row["value"], row["handle"]))
        for i, row in enumerate(rows):
            row["rank"] = (
                i + 1 if not i or row["value"] != rows[i - 1]["value"] else rows[i - 1]["rank"]
            )
        return rows

    def wins(self, start, end, subject):
        result = []
        for board in BOARDS:
            rows = self.ranking(board, start, end)
            if (
                len(rows) >= 2
                and any(row["rank"] == 1 and row["friendship_id"] == subject for row in rows)
                and rows[0]["value"] > 0
            ):
                result.append(board)
        return result


def monthly(contest, year, month, subject=None):
    start = date(year, month, 1)
    end = (start.replace(day=28) + 4 * DAY).replace(day=1) - DAY
    if end + GRACE >= today():
        return []
    results = contest.wins(start, end, subject)
    if subject is None:
        counts = contest.snapshot(contest.viewer, start, end).data["counts"]
        if counts["complete"] and counts["total"] == 0:
            results.append("ticket_free_month")
    return results


def annual(owner_id, year):
    contest = Contest(owner_id)
    prizes = [
        f"{month:02d} {award}" for month in range(1, 13) for award in monthly(contest, year, month)
    ]
    if date(year, 12, 31) + GRACE < today():
        prizes.extend(
            f"year {board}" for board in contest.wins(date(year, 1, 1), date(year, 12, 31), None)
        )
    return prizes


def earned(owner, share=None):
    from collections import Counter

    if share and "badges" not in share.metrics:
        return []
    start = since(share) if share else None
    if start and start > today():
        return []
    snap = stats.snapshot(owner, start, today())
    data = snap.data
    extra = share.extra_badges if share else EXTRA
    allowed = set(share.metrics) if share else set(data)
    result = []
    if "counts" in allowed:
        if data["counts"]["total"]:
            result.append("first_offense")
        dates = Counter(item.day for item in snap.citations.values())
        if "speedrun" in extra and any(n >= 2 for n in dates.values()):
            result.append("speedrun")
        if "tourist" in extra and len({city for city, _ in snap.citations}) >= 3:
            result.append("tourist")
        if (
            "reformed_citizen" in extra
            and "streaks" in allowed
            and (data["streaks"]["current_days"] or 0) >= 90
            and data["counts"]["total"] >= 5
        ):
            result.append("reformed_citizen")
    if "fines" in allowed:
        total = data["fines"]["total_cents"] or 0
        if total >= 50000:
            result.append("city_sponsor")
        if total >= 100000:
            result.append("municipal_investor")
        if (data["fines"]["highest_cents"] or 0) > 10000:
            result.append("inflation")
    if "streaks" in allowed and (data["streaks"]["longest_days"] or 0) >= 365:
        result.append("urban_legend")
    if "local_celebrity" in extra:
        year = (today() - GRACE).year - 1
        first = date(year, 1, 1)
        if not start or start <= first:
            # A hypothetical sharing preview can only consult the owner's own board.
            winners = Contest(owner).wins(first, date(year, 12, 31), None)
            if any(BOARDS[b][0] in allowed and (not share or b in share.boards) for b in winners):
                result.append("local_celebrity")
    return result


def titles(owner, share=None):
    badges = earned(owner, share)
    chosen = (
        FriendSelection.objects.filter(user_id=owner).values_list("equipped", flat=True).first()
    )
    return {"badges": badges, "equipped": chosen if chosen in badges else None}
