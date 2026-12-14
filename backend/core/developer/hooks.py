"""Signed, asynchronous deliveries. No redirects, proxies or unvalidated connections."""

import base64
import hashlib
import hmac
import ipaddress
import json
import re
import secrets
import socket
import time
from datetime import timedelta
from urllib.parse import urlsplit

import urllib3
from cryptography.fernet import Fernet
from django.conf import settings
from django.db import transaction
from django.utils import timezone
from django.utils.crypto import salted_hmac
from rest_framework import serializers

from .models import HookDelivery, RequestedCheck, Webhook

EVENTS = (
    "ticket.created",
    "ticket.status_changed",
    "ticket.balance_changed",
    "vehicle.check_completed",
    "vehicle.check_failed",
)


def vault():
    return Fernet(
        base64.urlsafe_b64encode(
            salted_hmac("developer.secrets", "v1", algorithm="sha256").digest()
        )
    )


def rotate(hook):
    secret = secrets.token_bytes(32)
    hook.secret = vault().encrypt(secret)
    hook.save(update_fields=["secret"])
    return "whsec_" + base64.b64encode(secret).decode()


def emit(vehicle, event, resource):
    if not settings.DEVELOPER_HOOKS:
        return
    hooks = Webhook.objects.filter(
        key__user_id=vehicle.user_id,
        key__revoked=None,
        vehicles=vehicle,
        verified=True,
        paused=False,
    )
    for hook in hooks:
        if event in hook.events:
            HookDelivery.objects.create(hook=hook, vehicle=vehicle, event=event, resource=resource)


def validate_url(value):
    if not re.fullmatch(r"https://[a-zA-Z0-9.-]+(?:/[^\s#\\]*)?", value):
        raise serializers.ValidationError("Use a public HTTPS URL on the default port.")
    return value


def send(url, body, headers):
    target = urlsplit(validate_url(url))
    host = target.hostname
    addresses = {
        ipaddress.ip_address(r[4][0])
        for r in socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)
    }
    if not addresses or any(
        not ip.is_global
        or ip.is_multicast
        or ip.is_reserved
        or (
            ip.version == 6
            and (
                ip.ipv4_mapped
                or ip.sixtofour
                or ip.teredo
                or ip in ipaddress.ip_network("64:ff9b::/96")
            )
        )
        for ip in addresses
    ):
        raise ValueError("Invalid destination")
    # Pin the connection to a checked address. Validate TLS against the original DNS name.
    ip = min(addresses, key=lambda a: a.version)
    path = (target.path or "/") + ("?" + target.query if target.query else "")
    with urllib3.HTTPSConnectionPool(
        str(ip),
        443,
        server_hostname=host,
        assert_hostname=host,
        cert_reqs="CERT_REQUIRED",
        timeout=urllib3.Timeout(connect=3, read=5),
    ) as pool:
        response = pool.urlopen(
            "POST",
            path,
            body=body,
            headers={"Host": host, **headers},
            redirect=False,
            retries=False,
            preload_content=False,
        )
        try:
            return response.status, response.read(256, decode_content=False)
        finally:
            response.close()


def transmit(item):
    hook = item.hook
    challenge = item.event == "webhook.verify"
    if (
        not hook.key.active
        or hook.paused
        or not (hook.verified or challenge)
        or (
            item.vehicle_id
            and not hook.vehicles.filter(pk=item.vehicle_id, user_id=hook.key.user_id).exists()
        )
    ):
        return "cancelled"
    event = {"version": 1, "id": str(item.id), "type": item.event, "time": item.created.isoformat()}
    if challenge:
        event["challenge"] = secrets.token_urlsafe(24)
    if item.vehicle_id:
        event["vehicle_id"] = str(item.vehicle_id)
        if item.event.startswith("ticket."):
            event["ticket_id"] = str(item.resource)
        else:
            event["check_id"] = str(item.resource)
            event["outcome"] = (
                RequestedCheck.objects.filter(pk=item.resource)
                .values_list("state", flat=True)
                .first()
            )
            if item.event == "vehicle.check_failed":
                event["reason"] = "provider_unavailable"
    body = json.dumps(event, separators=(",", ":")).encode()
    stamp = str(int(time.time()))
    signed = f"{item.id}.{stamp}.".encode() + body
    mac = hmac.digest(vault().decrypt(bytes(hook.secret)), signed, hashlib.sha256)
    status, response = send(
        hook.destination,
        body,
        {
            "Content-Type": "application/json",
            "webhook-id": str(item.id),
            "webhook-timestamp": stamp,
            "webhook-signature": "v1," + base64.b64encode(mac).decode(),
        },
    )
    item.status = status
    if 200 <= status < 300:
        if challenge:
            if response.strip() != event["challenge"].encode():
                return "failed"
            Webhook.objects.filter(pk=hook.pk, paused=False).update(verified=True)
        return "sent"
    return "pending" if status >= 500 or status in (408, 429) else "failed"


def flush():
    if not settings.DEVELOPER_HOOKS:
        return
    HookDelivery.objects.filter(created__lt=timezone.now() - timedelta(days=7)).delete()
    for _ in range(10):
        with transaction.atomic():
            item = (
                HookDelivery.objects.select_for_update(skip_locked=True)
                .filter(state="pending", due__lte=timezone.now())
                .order_by("due")
                .first()
            )
            if not item:
                return
            item.attempts += 1
            item.due = timezone.now() + timedelta(minutes=2)
            item.save(update_fields=["attempts", "due"])
        try:
            item.state = transmit(item)
        except Exception:
            # Do not forward URLs, response bodies or exception text to logs.
            item.state = "pending"
        if item.state == "pending" and item.attempts >= 6:
            item.state = "failed"
        HookDelivery.objects.filter(pk=item.pk, attempts=item.attempts, state="pending").update(
            status=item.status,
            state=item.state,
            due=timezone.now() + timedelta(seconds=10 * 2**item.attempts),
        )
