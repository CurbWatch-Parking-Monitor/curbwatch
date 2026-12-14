from datetime import UTC, datetime, time, timedelta
from zoneinfo import ZoneInfo


def next_night(now, zone):
    local = now.astimezone(ZoneInfo(zone))
    day = local.date() + timedelta(days=int(local.hour >= 3))
    return datetime.combine(day, time(3), tzinfo=local.tzinfo).astimezone(UTC)


def nightly_window(now, zone):
    return 3 <= now.astimezone(ZoneInfo(zone)).hour < 6
