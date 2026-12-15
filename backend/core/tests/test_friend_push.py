"""Social alerts never substitute for a ticket notification or an email."""

from datetime import timedelta
from unittest.mock import patch

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APIClient, APITestCase

from core.accounts import WEB_COOKIE
from core.auth import digest
from core.delivery import flush_deliveries
from core.friends import awards, feed, service, social_push
from core.friends.models import FriendEvent, FriendMute, FriendSelection, FriendSharing, Friendship
from core.friends.social_push_models import FriendPushReceipt, FriendPushSubscription
from core.models import City, Delivery, PushDevice, Session, Ticket, Vehicle

from .test_api import API, CACHE
from .test_friends import ROOT, WEB, account

PATH = ROOT + "feed/push/"
DEVICE = API + "devices/current/"


@override_settings(CACHES=CACHE, DELIVERY_PROVIDERS={"mail"}, PUSH_PLATFORMS=["android", "web"])
class ActivityPushTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.author, self.viewer, self.other = map(account, ["tony", "jacob", "other"])
        self.now = timezone.now()
        old = self.now - timedelta(days=10)
        self.link = Friendship.objects.create(
            sender_id=self.author.pk, recipient_id=self.viewer.pk, accepted_at=old
        )
        self.share = FriendSharing.objects.create(
            friendship=self.link, owner_id=self.author.pk, metrics=["activity", "counts"]
        )
        FriendSharing.objects.update(updated_at=old)
        city = City.objects.create(
            code="us-ny-syracuse",
            name="City",
            state="NY",
            timezone="America/New_York",
            coverage_start=old.date(),
            coverage_end=self.now.date(),
            generated_at=self.now,
            weeks=1,
            summary={},
            snapshot=b"",
        )
        self.car = Vehicle.objects.create(
            user=self.author,
            city=city,
            plate="SECRET",
            state="NY",
            last_success=self.now - timedelta(hours=1),
        )
        self.selection = FriendSelection.objects.create(user=self.author)
        self.selection.vehicles.add(self.car)
        FriendSelection.objects.update(updated_at=old)
        self.ticket = Ticket.objects.create(
            vehicle=self.car, number="PRIVATE123", details={"issued_on": awards.today().isoformat()}
        )
        self.phone, self.first = self.session(self.viewer, "mobile")
        self.tablet, self.second = self.session(self.viewer, "tablet")
        self.stranger, self.third = self.session(self.other, "other")

    def session(self, user, key, *, browser=False):
        session = Session.objects.create(
            digest=digest(key.encode()),
            user=user,
            browser=browser,
            password_tag=user.get_session_auth_hash(),
            expires_at=self.now + timedelta(days=1),
        )
        device = PushDevice.objects.create(
            session=session, platform="web" if browser else "android", token=key * 32
        )
        client = APIClient(enforce_csrf_checks=True)
        if browser:
            client.cookies[WEB_COOKIE] = key
        else:
            client.credentials(HTTP_AUTHORIZATION=f"Bearer {key}")
        return client, device

    def subscribe(self, client):
        self.assertEqual(client.post(PATH, {}, format="json").status_code, 204)
        self.assertEqual(client.get(PATH).json(), {"subscribed": True})

    def publish(self):
        feed.new_ticket(self.car, self.ticket)
        return FriendEvent.objects.get()

    def cancelled(self):
        with patch("core.delivery.push") as send, patch("core.delivery.send_mail") as email:
            self.assertEqual(flush_deliveries()["cancelled"], 1)
            send.assert_not_called()
            email.assert_not_called()

    def test_generic_alert_is_deduplicated_and_limited_to_opted_in_sessions(self):
        self.assertEqual(APIClient().get(PATH).status_code, 401)
        self.assertEqual(self.phone.get(PATH).json(), {"subscribed": False})
        self.assertEqual(
            self.phone.post(PATH, {"device": self.third.pk}, format="json").status_code, 400
        )
        self.subscribe(self.phone)
        self.subscribe(self.phone)
        self.subscribe(self.stranger)
        self.assertEqual(self.tablet.get(PATH).json(), {"subscribed": False})
        self.subscribe(self.tablet)
        event = self.publish()
        self.publish()
        social_push.enqueue(event)
        event.reaction = "🎉"
        event.save(update_fields=["reaction"])
        self.assertEqual(FriendPushReceipt.objects.count(), 2)
        self.assertCountEqual(
            Delivery.objects.values_list("device_id", flat=True), [self.first.pk, self.second.pk]
        )
        with patch("core.delivery.push") as send, patch("core.delivery.send_mail") as email:
            self.assertEqual(flush_deliveries()["sent"], 2)
            self.assertEqual(flush_deliveries()["sent"], 0)
            self.assertEqual(send.call_count, 2)
            for call in send.call_args_list:
                self.assertEqual(call.args[1:3], ("CurbWatch", "You have a new Friends update."))
                self.assertEqual(call.kwargs, {"destination": "friends"})
            email.assert_not_called()

    def test_registration_required_and_no_replay_after_resubscription(self):
        self.publish()
        self.subscribe(self.phone)
        self.publish()
        self.assertFalse(Delivery.objects.exists())
        self.ticket.number = "SECOND"
        self.ticket.save()
        feed.new_ticket(self.car, self.ticket)
        self.assertEqual(self.phone.delete(PATH).status_code, 204)
        self.assertTrue(PushDevice.objects.filter(pk=self.first.pk).exists())
        self.subscribe(self.phone)
        self.cancelled()
        self.phone.delete(DEVICE)
        self.assertEqual(self.phone.post(PATH, {}, format="json").status_code, 409)

    def test_replaced_token_and_transferred_device_require_fresh_consent(self):
        self.subscribe(self.phone)
        self.publish()
        token = "replacement" * 6
        for client in (self.phone, self.stranger):
            result = client.put(DEVICE, {"platform": "android", "token": token}, format="json")
            self.assertEqual(result.status_code, 204)
            self.assertEqual(client.get(PATH).json(), {"subscribed": False})
            if client is self.phone:
                self.cancelled()
                self.subscribe(self.phone)
        self.assertFalse(FriendPushSubscription.objects.exists())

    def test_mute_and_block_cancel_pending_delivery(self):
        self.subscribe(self.phone)
        self.publish()
        FriendMute.objects.create(friendship=self.link, viewer_id=self.viewer.pk)
        self.cancelled()
        FriendMute.objects.all().delete()
        self.ticket.number = "SECOND"
        self.ticket.save()
        feed.new_ticket(self.car, self.ticket)
        service.block(self.viewer.pk, self.link.pk)
        self.cancelled()

    def test_retry_rechecks_corrected_selection_and_session_credentials(self):
        self.subscribe(self.phone)
        self.subscribe(self.tablet)
        self.publish()
        with patch("core.delivery.push", side_effect=TimeoutError):
            self.assertEqual(flush_deliveries()["pending"], 2)
        Delivery.objects.update(due=self.now)
        self.selection.excluded.add(self.ticket)
        Session.objects.filter(pk=self.second.session_id).update(password_tag="invalid")
        with patch("core.delivery.push") as send:
            self.assertEqual(flush_deliveries()["cancelled"], 2)
            send.assert_not_called()

    def test_browser_requires_owner_and_csrf(self):
        browser, device = self.session(self.viewer, "web-token", browser=True)
        browser.get(API + "web/bootstrap/", secure=True)
        path = WEB + "feed/push/"
        headers = dict(
            secure=True,
            HTTP_X_CURBWATCH_OWNER=str(self.viewer.pk),
            HTTP_ORIGIN="https://testserver",
        )
        self.assertEqual(browser.post(path, {}, format="json", **headers).status_code, 403)
        headers["HTTP_X_CSRFTOKEN"] = browser.cookies["csrftoken"].value
        self.assertEqual(browser.post(path, {}, format="json", **headers).status_code, 204)
        self.assertEqual(FriendPushSubscription.objects.get().device, device)
        headers["HTTP_X_CURBWATCH_OWNER"] = str(self.other.pk)
        self.assertEqual(browser.delete(path, **headers).status_code, 403)
        self.assertTrue(FriendPushSubscription.objects.exists())
