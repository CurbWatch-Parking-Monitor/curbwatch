"""Read-side contracts for Scalar and the mobile/browser clients."""

from rest_framework import serializers


class Metric(serializers.Serializer):
    complete = serializers.BooleanField()


class IssuedCounts(Metric):
    total = serializers.IntegerField()
    unknown_dates = serializers.IntegerField(allow_null=True)


class IssuedFines(Metric):
    total_cents = serializers.IntegerField(allow_null=True)
    highest_cents = serializers.IntegerField(allow_null=True)


class ReportedPayments(Metric):
    total_cents = serializers.IntegerField(allow_null=True)
    paid_in_full_charges_cents = serializers.IntegerField(allow_null=True)


class ObservedStreaks(Metric):
    current_days = serializers.IntegerField(allow_null=True)
    longest_days = serializers.IntegerField(allow_null=True)


class BroadCategories(Metric):
    top = serializers.CharField(allow_null=True)
    repeat = serializers.IntegerField()


class StatsWindow(serializers.Serializer):
    start = serializers.DateField(allow_null=True)
    end = serializers.DateField(allow_null=True)
    empty = serializers.BooleanField(required=False)
    delayed = serializers.BooleanField()
    complete = serializers.BooleanField()


class ProfileStats(serializers.Serializer):
    """Private categories are omitted. An incomplete metric can only be shown as a subtotal."""

    counts = IssuedCounts(required=False)
    fines = IssuedFines(required=False)
    payments = ReportedPayments(required=False)
    streaks = ObservedStreaks(required=False)
    categories = BroadCategories(required=False)
    window = StatsWindow(required=False)
    badges = serializers.ListField(child=serializers.CharField(), required=False)
    equipped = serializers.CharField(allow_null=True, required=False)


class Comparison(serializers.Serializer):
    peer = ProfileStats()
    me = ProfileStats()


class EarnedBadges(serializers.Serializer):
    badges = serializers.ListField(child=serializers.CharField())
    equipped = serializers.CharField(allow_null=True)


class MonthlyAwards(serializers.Serializer):
    month = serializers.CharField()
    finalized = serializers.BooleanField()
    awards = serializers.ListField(child=serializers.CharField())


class Standing(serializers.Serializer):
    rank = serializers.IntegerField()
    handle = serializers.CharField()
    value = serializers.IntegerField()
    friendship_id = serializers.UUIDField(allow_null=True)


class FriendsLeaderboard(serializers.Serializer):
    board = serializers.CharField()
    start = serializers.DateField(allow_null=True)
    end = serializers.DateField()
    count = serializers.IntegerField()
    next = serializers.URLField(allow_null=True)
    previous = serializers.URLField(allow_null=True)
    results = Standing(many=True)
