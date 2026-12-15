"""The only public data is a projection of one currently accepted grant."""

import json
from datetime import timedelta
from unittest.mock import patch

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.friends import awards, feed
from core.friends.coverage import MonitoringSpan
from core.friends.models import FriendEvent, FriendSelection, FriendSharing, Friendship
from core.models import AbuseReport, City, Ticket, Vehicle
from core.tasks import reconcile, social_activity

from .test_api import CACHE
from .test_friends import ROOT, account, action, client_for, send


@override_settings(CACHES=CACHE)
class SharingTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.users = list(map(account, ("tony", "jacob", "other")))
        self.tony, self.jake, self.other = self.users
        self.a, self.b, self.c = map(client_for, self.users)
        self.today = awards.today()
        self.now = timezone.now()
        self.old = self.now - timedelta(days=8)
        self.city = City.objects.create(
            code="us-ny-syracuse",
            state="NY",
            name="City",
            timezone="America/New_York",
            coverage_start=self.old.date(),
            coverage_end=self.today,
            weeks=1,
            generated_at=self.now,
            revision="1",
            summary={},
            snapshot=b"",
        )
        self.car = Vehicle.objects.create(
            city=self.city,
            plate="TOPSECRET",
            user=self.tony,
            state="NY",
            last_success=self.now,
            notifications_enabled=False,
        )
        self.foreign = Vehicle.objects.create(
            city=self.city, plate="FOREIGN", user=self.jake, state="NY"
        )
        self.select = {"vehicles": [str(self.car.pk)], "excluded": []}
        self.url = ROOT + "selection/"
        self.assertEqual(self.a.put(self.url, self.select, format="json").status_code, 200)
        self.ticket = Ticket.objects.create(
            vehicle=self.car,
            number="SECRET-123",
            details={
                "issue_day": (self.today - timedelta(days=10)).isoformat(),
                "fine_cents": 3500,
                "description": "hydrant 123 Private Street",
            },
        )
        self.grant = dict(metrics=["counts"], history=True)
        self.pk = send(self.a, handle="jacob", sharing=self.grant).json()["id"]
        self.base = f"{ROOT}{self.pk}/"
        self.settings_url = self.base + "sharing/"
        self.stats = self.base + "stats/"

    def accept(self):
        self.assertEqual(action(self.b, self.pk, "accept").status_code, 200)

    def change(self, **values):
        response = self.a.put(self.settings_url, values, format="json")
        self.assertEqual(response.status_code, 200, response.content)

    def test_pending_grants_preview_direction_and_explicit_acceptance(self):
        for client in [self.a, self.b, self.c]:
            self.assertEqual(client.get(self.stats).status_code, 404)
        self.assertEqual(self.b.get(self.settings_url).json()["metrics"], [])
        self.assertEqual(self.c.put(self.settings_url, self.grant, format="json").status_code, 404)
        self.assertEqual(self.c.get(self.settings_url).status_code, 404)
        self.assertEqual(
            self.a.post(self.settings_url + "preview/", self.grant, format="json").json()["counts"][
                "total"
            ],
            1,
        )
        acceptance = f"{ROOT}requests/{self.pk}/accept/"
        response = self.b.post(acceptance, {"sharing": {"metrics": ["fines"]}}, format="json")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(set(self.a.get(self.stats).json()), {"fines", "window"})
        visible = self.b.get(self.stats).json()
        self.assertEqual(set(visible), {"counts", "window"})
        self.assertEqual(visible["counts"]["total"], 1)
        for forbidden in [
            "SECRET",
            str(self.ticket.public_id),
            str(self.car.pk),
            "3500",
            "hydrant",
            "Street",
            "example.invalid",
        ]:
            self.assertNotIn(forbidden, json.dumps(visible))
        self.assertEqual(
            self.a.post(self.settings_url + "preview/", self.grant, format="json").json(), visible
        )
        self.assertEqual(self.c.get(self.stats).status_code, 404)
        result = self.b.get(self.base + "compare/").json()
        self.assertEqual(result["peer"], visible)
        self.assertEqual(set(result["me"]), {"counts"})
        # A replay cannot override a decision made on a later visit.
        self.b.post(acceptance, {"sharing": {}}, format="json")
        self.assertIn("fines", self.a.get(self.stats).json())
        self.change(metrics=["counts"])
        self.assertEqual(self.b.get(self.stats).json()["counts"]["total"], 0)
        self.change()
        self.assertEqual(self.b.get(self.stats).json(), {})
        self.assertIn("fines", self.a.get(self.stats).json())

    def test_private_selection_exclusion_and_reconnect(self):
        self.accept()
        self.assertEqual(self.b.get(self.url).json(), {"vehicles": [], "excluded": []})
        for changes in ({"vehicles": [str(self.foreign.pk)]}, {"excluded": [str(self.car.pk)]}):
            self.assertEqual(
                self.a.put(self.url, self.select | changes, format="json").status_code, 400
            )
        self.assertEqual(self.a.get(self.url).json(), self.select)
        self.assertEqual(
            self.a.put(
                self.url, self.select | {"excluded": [str(self.ticket.public_id)]}, format="json"
            ).status_code,
            200,
        )
        self.assertEqual(self.b.get(self.stats).json()["counts"]["total"], 0)
        self.assertEqual(self.a.delete(self.base).status_code, 204)
        self.assertFalse(FriendSharing.objects.exists())
        new = send(self.b, handle="tony").json()["id"]
        self.assertEqual(action(self.a, new, "accept").status_code, 200)
        self.assertEqual(self.b.get(f"{ROOT}{new}/stats/").json(), {})

    def test_unshared_metrics_cannot_be_inferred_from_extra_grants(self):
        self.accept()
        for bad in [
            {"metrics": ["counts"], "boards": ["most_paid"]},
            {"metrics": ["rank"]},
            {"extra_badges": ["tourist"]},
            {"history": True, "total": 0},
        ]:
            self.assertEqual(self.a.put(self.settings_url, bad, format="json").status_code, 400)
        self.change(metrics=["badges"], history=True)
        self.assertEqual(self.b.get(self.stats).json(), {"badges": [], "equipped": None})

    def prepare_feed(self):
        self.accept()
        self.change(metrics=["activity", "counts"], history=True)
        Friendship.objects.update(accepted_at=self.old)
        FriendSelection.objects.update(updated_at=self.old)
        FriendSharing.objects.update(updated_at=self.old)
        self.car.last_success = self.now - timedelta(hours=1)

    def post_ticket(self):
        row = {
            "ticket_number": "PRIVATE-234",
            "issue_day": self.today.isoformat(),
            "fine_cents": 1000,
        }
        with patch("core.tasks.hooks.emit"):
            reconcile(self.car, [row])
            reconcile(self.car, [row])
        self.assertEqual(FriendEvent.objects.count(), 1)
        return FriendEvent.objects.get()

    def test_no_initial_history_retroactive_or_duplicate_events(self):
        self.prepare_feed()
        with patch("core.tasks.hooks.emit"):
            previous = self.car.last_success
            self.car.last_success = None
            reconcile(self.car, [{"ticket_number": "first", "issue_day": self.today.isoformat()}])
            self.car.last_success = previous
            reconcile(
                self.car,
                [
                    {
                        "ticket_number": "backfill",
                        "issue_day": (self.today - timedelta(days=3)).isoformat(),
                    }
                ],
            )
        self.assertFalse(FriendEvent.objects.exists())
        event = self.post_ticket()
        feed.new_ticket(self.car, event.ticket)
        self.assertEqual(FriendEvent.objects.count(), 1)
        event.ticket.details["issue_day"] = timezone.localdate(self.old, awards.ZONE).isoformat()
        event.ticket.save()
        self.assertEqual(self.b.get(ROOT + "feed/").json()["count"], 0)

    def test_event_visibility_reactions_mute_reporting_and_revocation(self):
        self.prepare_feed()
        event = self.post_ticket()
        url = ROOT + "feed/"
        reaction = f"{url}{event.pk}/reaction/"
        report = f"{url}{event.pk}/report/"
        data = self.b.get(url).json()
        self.assertEqual(data["count"], 1)
        self.assertNotIn("PRIVATE", str(data))
        for client in [self.c, self.a]:
            self.assertEqual(client.get(url).json()["count"], 0)
            self.assertEqual(
                client.put(reaction, {"reaction": "😂"}, format="json").status_code, 404
            )
        self.assertEqual(self.b.put(reaction, {"reaction": "text"}, format="json").status_code, 400)
        self.assertEqual(self.b.put(reaction, {"reaction": "😂"}, format="json").status_code, 204)
        self.assertEqual(self.a.get(url + "?sent=true").json()["results"][0]["reaction"], "😂")
        self.assertEqual(self.b.delete(reaction).status_code, 204)
        self.assertEqual(
            self.b.post(report, {"message": "Please review."}, format="json").status_code, 201
        )
        self.assertEqual(AbuseReport.objects.count(), 1)
        for muted, count in [(True, 0), (False, 1)]:
            self.assertEqual(
                self.b.put(self.base + "mute/", {"muted": muted}, format="json").status_code, 200
            )
            self.assertEqual(self.b.get(url).json()["count"], count)
        self.change(metrics=["activity"])
        self.assertFalse(FriendEvent.objects.exists())
        self.assertEqual(self.b.delete(reaction).status_code, 404)
        self.assertEqual(self.b.get(url).json()["count"], 0)

    def test_streak_crossing_and_badge_are_rechecked_for_late_corrections(self):
        self.prepare_feed()
        self.change(metrics=["badges", "activity", "counts", "streaks"], history=True)
        self.ticket.delete()
        FriendSharing.objects.update(updated_at=self.old)
        MonitoringSpan.objects.create(
            vehicle=self.car, started_at=self.now - timedelta(days=5), through=self.now
        )
        social_activity()
        self.assertFalse(FriendEvent.objects.exists())
        MonitoringSpan.objects.update(started_at=self.now - timedelta(days=6))
        social_activity()
        social_activity()
        self.assertEqual(FriendEvent.objects.get().kind, "streak")
        ticket = Ticket.objects.create(
            vehicle=self.car, number="new", details={"issue_day": self.today.isoformat()}
        )
        self.assertEqual(self.b.get(ROOT + "feed/").json()["count"], 0)
        feed.new_ticket(self.car, ticket)
        social_activity()
        self.assertEqual(self.b.get(ROOT + "feed/").json()["results"][0]["value"], "first_offense")
        self.assertEqual(
            self.b.post(ROOT + "blocks/", {"connection_id": self.pk}, format="json").status_code,
            201,
        )
        self.assertFalse(FriendEvent.objects.exists())
        self.assertEqual(self.b.get(ROOT + "feed/").json()["count"], 0)

    def test_backfill_after_first_tick_cannot_generate_badge_posts(self):
        self.prepare_feed()
        self.change(metrics=["badges", "activity", "counts"], history=True)
        self.ticket.delete()
        social_activity()
        self.car.last_success = None
        reconcile(
            self.car, [{"ticket_number": "initial", "issue_day": self.old.date().isoformat()}]
        )
        social_activity()
        self.assertFalse(FriendEvent.objects.exists())

    def test_reader_private_standings_never_exposed_in_authors_feed(self):
        self.prepare_feed()
        share = FriendSharing.objects.get()
        for kind in ["rank", "award"]:
            event = share.events.create(key=kind, kind=kind, value="most_wanted:1")
            self.assertFalse(feed.audience(self.tony.pk, True).filter(pk=event.pk).exists())
            event.reaction = "🎉"
            event.save()
            row = feed.payload(event, True)
            self.assertEqual((row["event"], row["value"], row["reaction"]), ("reaction", "", "🎉"))
