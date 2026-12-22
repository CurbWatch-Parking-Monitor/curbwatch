from django.conf import settings
from django.contrib import admin
from django.db import connection
from django.http import Http404, JsonResponse
from django.urls import include, path
from django.views.generic import TemplateView

from core import (
    accounts,
    analytics,
    atlas,
    contact,
    devices,
    nearby,
    private,
    public,
    recovery,
    site,
    staff_docs,
    verification,
)
from core.developer.operations import OPS
from core.developer.profile import Profile as DeveloperProfile
from core.friends import views as friends

handler404 = site.page_not_found


def health(request):
    # Only the local container probe needs this database check.
    if request.META.get("REMOTE_ADDR") not in {"127.0.0.1", "::1"} or request.headers.get(
        "X-Forwarded-For"
    ):
        raise Http404
    with connection.cursor() as cursor:
        cursor.execute("SELECT 1")
    return JsonResponse({"status": "ok"})


api = [
    path("legal/", site.legal_documents),
    path("web/legal/", site.legal_documents),
    path("analytics/events/", analytics.Events.as_view()),
    path("web/analytics/events/", analytics.WebEvents.as_view()),
    path("friends/", include(friends.routes(friends.Friends))),
    path("web/friends/", include(friends.routes(friends.BrowserFriends))),
    path("web/", include("core.web")),
    path("auth/email-verification/", verification.RequestVerification.as_view()),
    path("auth/email-verification/confirm/", verification.ConfirmVerification.as_view()),
    path("auth/password-change/", recovery.ChangePassword.as_view()),
    path("auth/password-reset/", recovery.RequestReset.as_view()),
    path("auth/password-reset/confirm/", recovery.ConfirmReset.as_view()),
    path("devices/current/", devices.Device.as_view()),
    path("devices/current/test/", devices.TestPush.as_view()),
    path("streets/nearby/", nearby.Nearby.as_view()),
    path("streets/leaderboards/", public.WeeklyStreets.as_view()),
    path("auth/signup/code/", accounts.SendSignupCode.as_view()),
    path("auth/signup/", accounts.Signup.as_view()),
    path("auth/login/", accounts.Login.as_view()),
    path("auth/delete-account/", accounts.DeleteAccount.as_view()),
    path("auth/logout/", accounts.Logout.as_view()),
    path("auth/me/", accounts.Me.as_view()),
    path("maps/catalog/", atlas.Catalog.as_view()),
    path("maps/files/<str:digest>/", atlas.File.as_view()),
    path("cities/", public.Cities.as_view()),
    path("cities/<slug:code>/snapshot/", public.Snapshot.as_view()),
    path("cities/<slug:code>/blocks/", public.Blocks.as_view()),
    path("cities/<slug:code>/nearest/", public.Nearest.as_view()),
    path("cities/<slug:code>/blocks/<slug:key>/activity/", public.Activity.as_view()),
    path("parking/", private.Stays.as_view()),
    path("vehicles/", private.Vehicles.as_view()),
    path("account-data/", private.AccountData.as_view()),
    path("garage-cars/<uuid:pk>/", private.GarageDetail.as_view()),
    path("vehicles/garage/", private.GarageMonitoring.as_view()),
    path("vehicles/garage/<uuid:pk>/", private.GarageRegistrationDetail.as_view()),
    path("vehicles/<uuid:pk>/fort-collins/", private.FortCollinsLookup.as_view()),
    path("vehicles/<uuid:pk>/", private.VehicleDetail.as_view()),
    path("tickets/", private.Tickets.as_view()),
    path("notifications/", private.Notifications.as_view()),
    path("notifications/<int:pk>/read/", private.ReadNotification.as_view()),
]
urlpatterns = [
    path("api/v1/web/profile/api-key/", DeveloperProfile.as_view()),
    path("api/public/v1/", include("core.developer.rest")),
    path("docs/", TemplateView.as_view(template_name="developer/reference.html")),
    path(
        "docs/integrations/",
        TemplateView.as_view(
            template_name="developer/guide.html",
            extra_context={
                "origin": settings.API_ORIGIN,
                "mcp": settings.MCP_ORIGIN,
                "web": settings.WEB_ORIGIN,
                "operations": OPS,
            },
        ),
    ),
    path("app/login/", site.open_app, {"mode": "login"}),
    path("app/signup/", site.open_app, {"mode": "signup"}),
    path("contact/submit/", contact.submit, name="contact-submit"),
    path("site-config.json", site.browser_config),
    path("web-config.json", site.browser_config, {"web": True}),
    path("admin/api-docs/", include(staff_docs)),
    path("admin/", admin.site.urls),
    path("health/", health),
    path("api/schema/", staff_docs.native_schema),
    path("api/v1/", include(api)),
]
