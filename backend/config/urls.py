from django.contrib import admin
from django.db import connection
from django.http import JsonResponse
from django.urls import include, path
from drf_spectacular.views import SpectacularAPIView

from core import accounts, devices, nearby, private, public, recovery, site


def health(request):
    with connection.cursor() as cursor:
        cursor.execute("SELECT 1")
    return JsonResponse({"status": "ok"})


api = [
    path("auth/password-change/", recovery.ChangePassword.as_view()),
    path("auth/password-reset/", recovery.RequestReset.as_view()),
    path("auth/password-reset/confirm/", recovery.ConfirmReset.as_view()),
    path("devices/current/", devices.Device.as_view()),
    path("streets/nearby/", nearby.Nearby.as_view()),
    path("auth/signup/", accounts.Signup.as_view()),
    path("auth/login/", accounts.Login.as_view()),
    path("auth/delete-account/", accounts.DeleteAccount.as_view()),
    path("auth/logout/", accounts.Logout.as_view()),
    path("auth/me/", accounts.Me.as_view()),
    path("cities/", public.Cities.as_view()),
    path("cities/<slug:code>/snapshot/", public.Snapshot.as_view()),
    path("cities/<slug:code>/blocks/", public.Blocks.as_view()),
    path("cities/<slug:code>/nearest/", public.Nearest.as_view()),
    path("cities/<slug:code>/blocks/<slug:key>/activity/", public.Activity.as_view()),
    path("parking/", private.Stays.as_view()),
    path("vehicles/", private.Vehicles.as_view()),
    path("vehicles/<uuid:pk>/", private.StopMonitoring.as_view()),
    path("tickets/", private.Tickets.as_view()),
    path("notifications/", private.Notifications.as_view()),
    path("notifications/<int:pk>/read/", private.ReadNotification.as_view()),
]
urlpatterns = [
    path("site-config.json", site.browser_config),
    path("admin/", admin.site.urls),
    path("health/", health),
    path("api/schema/", SpectacularAPIView.as_view()),
    path("api/v1/", include(api)),
]
