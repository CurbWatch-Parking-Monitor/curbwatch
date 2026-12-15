"""Keep the same wall-clock slots and weekday masks as the iOS RiskEngine."""

from zoneinfo import ZoneInfo


def activity(block, when, hours=None):
    city = block.city
    local = when.astimezone(ZoneInfo(city.timezone))
    # A planned hour counts with at least 15 minutes of overlap. With no
    # duration, always use the current hour, even at the end of the hour.
    first = local.hour
    count = 1
    if hours is not None:
        first += int(local.minute > 45)
        count = hours + int(15 <= local.minute <= 45)
    weekday = (local.weekday() + first // 24) % 7
    first %= 24
    result = dict(
        weekday=weekday,
        start_hour=first,
        hour_count=count,
        comparable_days=city.weeks,
        revision=city.revision,
        ticketed_days=None,
        chance=None,
        level="insufficient_data",
    )
    if not block.tickets or city.weeks < 4:
        return result
    days, chance, level = window_activity(
        block.slots, city.weeks, city.coverage_end.weekday(), weekday, first, count
    )
    result.update(ticketed_days=days, chance=chance, level=level)
    return result


def window_slots(end, weekday, first, count):
    """Align each hourly mask to the weekday on which the window starts."""
    for hour in range(first, first + count):
        later = (weekday + hour // 24) % 7
        shift = ((end - later) % 7 - (end - weekday) % 7 + hour // 24) // 7
        yield str(later * 24 + hour % 24), shift


def window_activity(slots, weeks, end, weekday, first, count):
    """Count distinct ticketed dates in a block's local time window."""
    mask = 0
    for key, shift in window_slots(end, weekday, first, count):
        mask |= slots.get(key, 0) << shift
    days = (mask & ((1 << weeks) - 1)).bit_count()
    chance = days / weeks
    return days, chance, "high" if chance >= 0.6 else "moderate" if chance >= 0.25 else "low"
