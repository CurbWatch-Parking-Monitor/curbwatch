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
    end = city.coverage_end.weekday()
    mask = 0
    for hour in range(first, first + count):
        later = (weekday + hour // 24) % 7
        shift = ((end - later) % 7 - (end - weekday) % 7 + hour // 24) // 7
        mask |= block.slots.get(str(later * 24 + hour % 24), 0) << shift
    days = (mask & ((1 << city.weeks) - 1)).bit_count()
    chance = days / city.weeks
    result.update(
        ticketed_days=days,
        chance=chance,
        level="high" if chance >= 0.6 else "moderate" if chance >= 0.25 else "low",
    )
    return result
