import re

from django.conf import settings
from django.db import transaction
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from .models import Delivery, PushDevice


class DeviceRegistration(serializers.Serializer):
    platform = serializers.ChoiceField(choices=["ios", "android"])
    token = serializers.CharField(min_length=32, max_length=2048, write_only=True)

    apns_environment = serializers.ChoiceField(
        choices=["development", "production"], required=False, write_only=True
    )

    def validate(self, attrs):
        if attrs["platform"] == "ios":
            if not re.fullmatch(r"(?:[a-fA-F0-9]{2}){16,256}", attrs["token"]):
                raise serializers.ValidationError({"token": "Use hexadecimal APNs device data."})
            attrs["token"] = attrs["token"].lower()
        return attrs


class Device(APIView):
    throttle_scope = "private"

    @extend_schema(request=DeviceRegistration, responses={204: None, 409: None, 503: None})
    @transaction.atomic
    def put(self, request):
        form = DeviceRegistration(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data
        environment = data.pop("apns_environment", None)
        if data["platform"] == "ios":
            if "ios" not in settings.PUSH_PLATFORMS or not settings.ENABLE_CHECKS:
                return Response(status=503)
            expected = "development" if settings.APNS_SANDBOX else "production"
            if environment and environment != expected:
                return Response(status=409)
        # Remove subscriptions to the previous session on shared phones.
        PushDevice.objects.filter(**data).exclude(session=request.auth).delete()
        PushDevice.objects.update_or_create(session=request.auth, defaults=data)
        return Response(status=204)

    @extend_schema(responses={204: None})
    def delete(self, request):
        PushDevice.objects.filter(session=request.auth).delete()
        return Response(status=204)


class TestPush(APIView):
    """Queue a fixed preview only for this authenticated iPhone."""

    throttle_scope = "push_test"

    @extend_schema(request=None, responses={202: None, 409: None, 503: None})
    @transaction.atomic
    def post(self, request):
        if "ios" not in settings.PUSH_PLATFORMS or not settings.ENABLE_CHECKS:
            return Response(status=503)
        device = (
            PushDevice.objects.select_for_update()
            .filter(session=request.auth, platform="ios")
            .first()
        )
        if not device:
            return Response(status=409)
        Delivery.objects.create(user=request.user, event="push_test", device=device)
        return Response(status=202)
