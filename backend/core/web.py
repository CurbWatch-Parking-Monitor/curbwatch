"""Same-origin browser API. The mobile API never consumes these cookies."""

import json
from datetime import timedelta

from django.conf import settings
from django.contrib.gis.geos import Polygon
from django.db import connection, transaction
from django.http import HttpResponse
from django.middleware.csrf import get_token
from django.urls import path
from django.utils import timezone
from django.utils.cache import patch_vary_headers
from django.utils.crypto import salted_hmac
from rest_framework import serializers
from rest_framework.authentication import BaseAuthentication, SessionAuthentication
from rest_framework.exceptions import AuthenticationFailed, PermissionDenied
from rest_framework.permissions import AllowAny, IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from . import accounts, atlas, nearby, overview, private, public, recovery, verification, webpush
from .auth import digest, valid_session
from .models import ParkingReminder, PushDevice
from .public import Timestamp


class CookieAuthentication(BaseAuthentication):
    def authenticate_header(self, request):
        return "Session"

    def authenticate(self, request):
        token = request.COOKIES.get(accounts.WEB_COOKIE)
        if token:
            return valid_session(token.encode(), browser=True)


class Browser:
    # Keep the native schema and its security definitions unchanged.
    schema = None
    browser = True

    def initial(self, request, *args, **kwargs):
        if request.headers.get("Authorization"):
            raise AuthenticationFailed("Use browser sign-in.")
        SessionAuthentication().enforce_csrf(request)
        super().initial(request, *args, **kwargs)
        if request.method in ("POST", "PUT") and not isinstance(request.data, dict):
            raise serializers.ValidationError("Expected a JSON object.")


class Private(Browser):
    authentication_classes = [CookieAuthentication]
    permission_classes = [IsAuthenticated]

    def initial(self, request, *args, **kwargs):
        super().initial(request, *args, **kwargs)
        owner = request.headers.get("X-CurbWatch-Owner")
        if owner is not None and owner != str(request.user.pk):
            raise PermissionDenied("The signed-in account changed.")


class Public(Browser):
    authentication_classes = []
    permission_classes = [AllowAny]
    throttle_scope = "public"


class Bootstrap(Public, APIView):
    def get(self, request):
        get_token(request)
        result = {"push_key": settings.WEB_PUSH_PUBLIC_KEY, "user": None, "ticket_push": False}
        try:
            auth = CookieAuthentication().authenticate(request)
            if auth:
                result["user"] = accounts.Profile(auth[0]).data
                result["map_key"] = salted_hmac(
                    "curbwatch-web-atlas", str(auth[1].pk), algorithm="sha256"
                ).hexdigest()
                result["expires_at"] = auth[1].expires_at
                result["ticket_push"] = PushDevice.objects.filter(
                    session=auth[1], platform="web"
                ).exists()
        except AuthenticationFailed:
            pass
        return Response(result)


class ClearCookie:
    def post(self, request, *args, **kwargs):
        response = super().post(request, *args, **kwargs)
        if response.status_code == 204:
            response.delete_cookie(accounts.WEB_COOKIE, samesite="Lax")
        return response


class WebStays(Private, private.Stays):
    def post(self, request):
        if request.data.get("owner") != request.user.pk:
            raise PermissionDenied("Sign in as the original driver to sync this stay.")
        return super().post(request)


class Catalog(Private, atlas.Catalog):
    pass


class File(Private, atlas.File):
    pass


class Context(Private, atlas.Context):
    pass


class Cities(Private, public.Cities):
    pass


class Nearby(Private, nearby.Nearby):
    pass


class ViewportRequest(serializers.Serializer):
    max_span = 0.08
    code = serializers.SlugField(max_length=50)
    west = serializers.FloatField(min_value=-180, max_value=180)
    south = serializers.FloatField(min_value=-90, max_value=90)
    east = serializers.FloatField(min_value=-180, max_value=180)
    north = serializers.FloatField(min_value=-90, max_value=90)

    def validate(self, attrs):
        # Bound work by area instead of dropping the streets farthest from the center.
        for low, high in (("west", "east"), ("south", "north")):
            if not 0 < attrs[high] - attrs[low] <= self.max_span + 1e-12:
                raise serializers.ValidationError("Invalid map bounds.")
        return attrs

    def blocks(self, queryset):
        self.is_valid(raise_exception=True)
        bounds = self.validated_data
        box = Polygon.from_bbox(tuple(bounds[k] for k in ("west", "south", "east", "north")))
        box.srid = 4326
        return queryset.filter(city_id=bounds["code"], geometry__intersects=box)


class Viewport(Private, APIView):
    throttle_scope = "private"

    def post(self, request):
        form = ViewportRequest(data=request.data)
        blocks = form.blocks(nearby.map_blocks())
        return Response(nearby.encode_blocks(list(blocks)))


class OverviewRequest(ViewportRequest):
    max_span = 0.6
    day = serializers.IntegerField(min_value=0, max_value=6)
    start = serializers.IntegerField(min_value=0, max_value=23)
    count = serializers.IntegerField(min_value=1, max_value=25)


class Overview(Private, APIView):
    """One stroke per activity level, without transferring every block's history."""

    throttle_scope = "private"

    def post(self, request):
        form = OverviewRequest(data=request.data)
        form.is_valid(raise_exception=True)
        encodings = request.headers.get("Accept-Encoding", "").lower().split(",")
        layer = overview.layer(
            form.validated_data, gzip_ok=any(value.strip() == "gzip" for value in encodings)
        )
        if isinstance(layer, bytes):
            response = HttpResponse(layer, content_type="application/json")
            response["Content-Encoding"] = "gzip"
        else:
            response = Response(layer)
        patch_vary_headers(response, ["Accept-Encoding"])
        return response


def lock_subscription(token):
    # A first registration has no row to lock. Serialize concurrent tabs on
    # the same subscription until the replacement has committed.
    with connection.cursor() as cursor:
        cursor.execute("SELECT pg_advisory_xact_lock(hashtextextended(%s, 1))", [token])


class Subscription(Private, APIView):
    throttle_scope = "private"

    @transaction.atomic
    def put(self, request):
        if not settings.WEB_PUSH_PUBLIC_KEY:
            return Response(status=503)
        token = json.dumps(webpush.validate_subscription(request.data), sort_keys=True)
        lock_subscription(token)
        PushDevice.objects.filter(platform="web", token=token).exclude(
            session=request.auth
        ).delete()
        PushDevice.objects.update_or_create(
            session=request.auth, defaults={"platform": "web", "token": token}
        )
        return Response(status=204)

    def delete(self, request):
        PushDevice.objects.filter(session=request.auth).delete()
        return Response(status=204)


class Reminders(Private, APIView):
    throttle_scope = "web_reminders"

    @transaction.atomic
    def put(self, request):
        subscription = webpush.validate_subscription(request.data.get("subscription"))
        key = digest(json.dumps(subscription, sort_keys=True).encode())
        events = request.data.get("events", {})
        if not isinstance(events, dict) or not events.keys() <= webpush.MESSAGES.keys():
            raise serializers.ValidationError("Invalid schedule.")
        if events and not settings.WEB_PUSH_PUBLIC_KEY:
            return Response(status=503)
        now = timezone.now()
        lock_subscription(key)
        ParkingReminder.objects.filter(subscription_id=key).delete()
        for name, stamp in events.items():
            due = Timestamp().run_validation(stamp)
            if due > now + timedelta(hours=25):
                raise serializers.ValidationError("Schedule too far in the future.")
            if due > now:
                ParkingReminder.objects.create(
                    subscription_id=key, subscription=subscription, event=name, due=due
                )
        return Response(status=204)


class SendSignupCode(Browser, accounts.SendSignupCode):
    pass


class Signup(Browser, accounts.Signup):
    pass


class Login(Browser, accounts.Login):
    pass


class Logout(ClearCookie, Private, accounts.Logout):
    pass


class Me(Private, accounts.Me):
    pass


class RequestVerification(Private, verification.RequestVerification):
    pass


class ConfirmVerification(Private, verification.ConfirmVerification):
    pass


class ChangePassword(ClearCookie, Private, recovery.ChangePassword):
    pass


class Reset(Browser, recovery.RequestReset):
    pass


class Confirm(Browser, recovery.ConfirmReset):
    pass


class Vehicles(Private, private.Vehicles):
    pass


class AccountData(Private, private.AccountData):
    pass


class GarageDetail(Private, private.GarageDetail):
    pass


class GarageMonitoring(Private, private.GarageMonitoring):
    pass


class GarageRegistrationDetail(Private, private.GarageRegistrationDetail):
    pass


class FortCollinsLookup(Private, private.FortCollinsLookup):
    pass


class VehicleDetail(Private, private.VehicleDetail):
    pass


class Tickets(Private, private.Tickets):
    pass


class Notifications(Private, private.Notifications):
    pass


class Read(Private, private.ReadNotification):
    pass


urlpatterns = [
    path("bootstrap/", Bootstrap.as_view()),
    path("auth/signup/code/", SendSignupCode.as_view()),
    path("auth/signup/", Signup.as_view()),
    path("auth/login/", Login.as_view()),
    path("auth/logout/", Logout.as_view()),
    path("auth/me/", Me.as_view()),
    path("auth/email-verification/", RequestVerification.as_view()),
    path("auth/email-verification/confirm/", ConfirmVerification.as_view()),
    path("auth/password-change/", ChangePassword.as_view()),
    path("auth/password-reset/", Reset.as_view()),
    path("auth/password-reset/confirm/", Confirm.as_view()),
    path("maps/catalog/", Catalog.as_view()),
    path("maps/files/<str:digest>/", File.as_view()),
    path("maps/context/<slug:name>/", Context.as_view()),
    path("cities/", Cities.as_view()),
    path("streets/nearby/", Nearby.as_view()),
    path("streets/viewport/", Viewport.as_view()),
    path("streets/overview/", Overview.as_view()),
    path("parking/", WebStays.as_view()),
    path("push/", Subscription.as_view()),
    path("reminders/", Reminders.as_view()),
    path("vehicles/", Vehicles.as_view()),
    path("account-data/", AccountData.as_view()),
    path("garage-cars/<uuid:pk>/", GarageDetail.as_view()),
    path("vehicles/garage/", GarageMonitoring.as_view()),
    path("vehicles/garage/<uuid:pk>/", GarageRegistrationDetail.as_view()),
    path("vehicles/<uuid:pk>/fort-collins/", FortCollinsLookup.as_view()),
    path("vehicles/<uuid:pk>/", VehicleDetail.as_view()),
    path("tickets/", Tickets.as_view()),
    path("notifications/", Notifications.as_view()),
    path("notifications/<int:pk>/read/", Read.as_view()),
]
