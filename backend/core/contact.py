"""Public, write-only intake for the two landing page forms."""

import re
from math import ceil

from django import forms
from django.http import JsonResponse
from django.middleware.csrf import get_token
from django.utils.crypto import salted_hmac
from django.views.decorators.cache import never_cache
from django.views.decorators.debug import sensitive_post_parameters
from django.views.decorators.http import require_http_methods
from rest_framework.throttling import SimpleRateThrottle

from .models import AbuseReport, ContactInquiry


class InquiryForm(forms.ModelForm):
    class Meta:
        model = ContactInquiry
        fields = ("topic", "email", "message")


class ReportForm(forms.ModelForm):
    class Meta:
        model = AbuseReport
        fields = ("category", "ongoing", "plate", "state", "email", "message")

    def clean_plate(self):
        plate = re.sub(r"[\s-]", "", self.cleaned_data["plate"]).upper()
        if self.cleaned_data["plate"] and not re.fullmatch("[A-Z0-9]{1,10}", plate):
            raise forms.ValidationError("Use up to 10 letters or numbers, or leave it blank.")
        return plate

    def clean_state(self):
        state = self.cleaned_data["state"]
        if state and not re.fullmatch("[a-zA-Z]{2}", state):
            raise forms.ValidationError("Use a two-letter state code, or leave it blank.")
        return state.upper()


class ContactThrottle(SimpleRateThrottle):
    rate = "5/hour"

    def get_cache_key(self, request, view):
        # Separate budgets so general messages cannot exhaust the reporting form.
        key = salted_hmac("contact-limit", self.get_ident(request) or "").hexdigest()
        return f"contact:{view}:{key}"


@never_cache
@sensitive_post_parameters()
@require_http_methods(["GET", "POST"])
def submit(request):
    # WhiteNoise serves the static page. Fetch a fresh, masked token at send time.
    # Django's CSRF middleware validates the POST, including for signed-out reporters.
    if request.method == "GET":
        return JsonResponse({"token": get_token(request)})
    if request.content_type != "application/x-www-form-urlencoded":
        return JsonResponse({"detail": "Use the contact form."}, status=415)
    kind = request.POST.get("kind")
    form_class = {"inquiry": InquiryForm, "abuse": ReportForm}.get(kind)
    if form_class is None:
        return JsonResponse({"detail": "Choose a message type."}, status=400)
    throttle = ContactThrottle()
    if not throttle.allow_request(request, kind):
        wait = max(1, ceil(throttle.wait() or 60))
        return JsonResponse(
            {"detail": "Too many messages. Please try again later."},
            status=429,
            headers={"Retry-After": str(wait)},
        )
    form = form_class(request.POST)
    if not form.is_valid():
        return JsonResponse({"errors": form.errors}, status=400)
    submission = form.save()
    return JsonResponse({"reference": submission.reference}, status=201)
