from django.http import HttpResponseNotFound


def prevent_private_caching(get_response):
    def middleware(request):
        # Upgraded hosts may still have the old street volume under WhiteNoise.
        if request.path.startswith("/maps/"):
            return HttpResponseNotFound()
        response = get_response(request)
        if request.headers.get("Authorization") or request.path.startswith(
            (
                "/api/v1/auth/",
                "/api/v1/web/",
                "/api/v1/friends/",
                "/api/v1/analytics/",
                "/api/public/v1/",
            )
        ):
            response["Cache-Control"] = "private, no-store"
        return response

    return middleware
