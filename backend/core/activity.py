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
        model=MODEL,
        metric="ticketed-days-v1",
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
    if block.windows:
        value = bytes(block.windows)[(weekday * 24 + first) * 25 + count - 1]
        days = value & 63
        result.update(ticketed_days=days, chance=days / city.weeks, level=LEVELS[value >> 6])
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


# Each byte encodes distinct dates (low six bits) and level (top two bits).
# Adjacent lengths share the previous union. No ticket history on the wire
# is required to combine dates, even across Sunday and the coverage cutoff.
MODEL = "weekday-peaks-1"
LEVELS = ("low", "moderate", "high")


def compile_windows(slots, weeks, end):
    if not slots or weeks < 4:
        return b""
    values = [0] * 168
    for k, v in slots.items():
        values[int(k)] = v
    # Fixed bands for pooled hourly frequency. A single date never qualifies
    # as a recurring peak. Weekends are compared only to other weekends.
    levels = []
    for i, bits in enumerate(values):
        first, size = (0, 5) if i < 120 else (5, 2)
        pooled = sum(values[d * 24 + i % 24].bit_count() for d in range(first, first + size))
        n = bits.bit_count()
        peak = 0
        if weeks >= 12 and n >= 2:
            peak = 2 if pooled * 10 >= size * weeks and n >= 3 else int(pooled * 25 >= size * weeks)
        levels.append(peak)
    full = (1 << weeks) - 1
    high, moderate = (weeks * 3 + 4) // 5, (weeks + 3) // 4
    output = bytearray(4200)
    values += values[:24]
    levels += levels[:24]
    for i in range(168):
        cutoff = i + ((end - i // 24) % 7 + 1) * 24 - i % 24
        union = peak = 0
        offset = i * 25
        for j in range(i, i + 25):
            v = values[j]
            if v:
                union |= v if j < cutoff else (v << 1) & full
                peak = max(peak, levels[j])
            n = union.bit_count()
            if n:
                level = 2 if n >= high or peak == 2 else int(n >= moderate or peak > 0)
                output[offset + j - i] = n | level << 6
    return bytes(output)
