def prevent_private_caching(get_response):
    def middleware(request):
        response = get_response(request)
        if request.headers.get("Authorization") or request.path.startswith(
            ("/api/v1/auth/", "/api/v1/web/")
        ):
            response["Cache-Control"] = "private, no-store"
        return response

    return middleware
