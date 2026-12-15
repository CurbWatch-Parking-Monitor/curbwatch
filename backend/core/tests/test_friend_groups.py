"""Private group and one-stay audiences on native and browser routes."""

import uuid
from datetime import timedelta
from unittest.mock import patch

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.friends import buddy, challenges, service
from core.friends.coverage import MonitoringSpan
from core.friends.group_models import BuddyTimer, FriendGroup, GroupMember
from core.friends.models import FriendSelection, FriendSharing, Friendship
from core.models import Ticket, Vehicle
from core.snapshots import prepare, publish

from .test_api import API, CACHE, CODE, fixture
from .test_friends import ROOT, WEB, account, client_for

GROUPS = ROOT + "groups/"
CHALLENGES = ROOT + "challenges/"
BUDDY = ROOT + "buddy/"


def post(client, url, **body):
    return client.post(url, body, format="json")


def connect(owner, peer):
    row, _ = service.send(owner.pk, handle=peer.friendprofile.handle)
    return service.accept(peer.pk, row.pk)


@override_settings(CACHES=CACHE)
class FriendGroups(APITestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))
        cls.tony, cls.jake, cls.third = map(account, ("tony", "jacob", "other"))
        cls.ab = connect(cls.tony, cls.jake)
        cls.ac = connect(cls.tony, cls.third)

    def setUp(self):
        cache.clear()
        self.a, self.b, self.c = map(client_for, (self.tony, self.jake, self.third))

    def group(self):
        response = post(self.a, GROUPS, name="Carpool", metrics=["counts"])
        self.assertEqual(response.status_code, 201, response.content)
        self.url = GROUPS + response.json()["id"] + "/"
        self.invite = self.url + "invitations/"
        response = post(self.a, self.invite, connection_id=self.ab.pk)
        self.assertEqual(response.status_code, 201, response.content)
        self.join = self.url + "join/"
        return response.json()

    def join_group(self, client):
        audience = client.get(self.url).json()["audience"]
        result = post(client, self.join, audience=audience, metrics=["counts"])
        self.assertEqual(result.status_code, 200, result.content)
        return result.json()

    def test_fresh_roster_required_and_membership_is_separate_from_friendship(self):
        initial = self.group()
        self.assertEqual(len(initial["invitations"]), 1)
        self.assertEqual(self.c.get(self.url).status_code, 404)
        self.assertEqual(self.c.delete(self.url).status_code, 404)
        self.assertEqual(post(self.b, self.invite, connection_id=self.ab.pk).status_code, 404)
        self.assertEqual(self.b.put(self.url + "metrics/", {}, format="json").status_code, 404)
        card = self.b.get(GROUPS).json()["results"][0]
        self.assertEqual(card["state"], "invited")
        self.assertEqual([p["profile"]["handle"] for p in card["members"]], ["tony"])
        self.assertEqual(card["choices"], {"metrics": [], "history": False})
        self.assertEqual(post(self.a, self.invite, connection_id=self.ac.pk).status_code, 201)
        self.join_group(self.c)
        stale = post(self.b, self.join, audience=card["audience"])
        self.assertEqual(stale.status_code, 409)
        data = self.join_group(self.b)
        self.assertEqual(data["state"], "joined")
        self.assertEqual(len(data["members"]), 3)
        self.assertFalse(data["invitations"])
        self.assertEqual(Friendship.objects.count(), 2)
        self.assertEqual(FriendSharing.objects.count(), 0)
        self.assertNotIn("email", str(data))
        self.assertNotIn("user_id", str(data))
        self.assertEqual(self.b.delete(self.url).status_code, 204)
        self.assertEqual(self.b.get(self.url).status_code, 404)
        self.assertEqual(self.a.delete(self.url).status_code, 204)
        self.assertEqual(self.c.get(self.url).status_code, 404)

    def test_visibility_and_cascade(self):
        self.group()
        self.join_group(self.b)
        first = FriendGroup.objects.get().revision
        post(self.a, self.invite, connection_id=self.ac.pk)
        self.join_group(self.c)
        bc = connect(self.jake, self.third)
        service.block(self.jake.pk, bc.pk)
        self.assertNotIn("other", self.b.get(self.url).content.decode())
        self.assertNotIn("jacob", self.c.get(self.url).content.decode())
        service.remove(self.tony.pk, self.ac.pk)
        self.assertNotEqual(FriendGroup.objects.get().revision, first)
        self.assertEqual(self.c.get(self.url).status_code, 404)
        self.assertEqual(len(self.b.get(self.url).json()["members"]), 2)
        service.block(self.jake.pk, self.ab.pk)
        self.assertEqual(self.b.get(self.url).status_code, 404)

    def test_owner_cancels_and_expired_invites_do_not_work(self):
        invite = self.group()["invitations"][0]["id"]
        url = self.url + "members/" + invite + "/"
        self.assertEqual(self.b.delete(url).status_code, 404)
        self.assertEqual(self.a.delete(url).status_code, 204)
        self.assertEqual(self.b.get(self.url).status_code, 404)
        post(self.a, self.invite, connection_id=self.ab.pk)
        GroupMember.objects.filter(joined_at=None).update(
            created_at=timezone.now() - timedelta(days=8)
        )
        self.assertEqual(self.b.get(self.url).status_code, 404)
        buddy.expire(timezone.now())
        self.assertEqual(GroupMember.objects.count(), 1)

    def start(self, **target):
        start = (challenges.today().replace(day=1) + timedelta(days=32)).replace(day=1)
        response = post(self.a, CHALLENGES, start=start, **target)
        self.assertEqual(response.status_code, 201, response.content)
        self.contest = CHALLENGES + response.json()["id"] + "/"
        self.day = start + timedelta(days=3)
        self.join = self.contest + "join/"
        self.review = response.json()["audience"]
        self.assertEqual(response.json()["state"], "invited")
        self.assertFalse(response.json()["progress"])
        self.assertFalse(any(p["joined"] for p in response.json()["participants"]))

    def observe(self, user):
        vehicle = Vehicle.objects.create(
            user=user, city_id=CODE, state="NY", plate="PRIVATE", last_success=timezone.now()
        )
        MonitoringSpan.objects.create(
            vehicle=vehicle, started_at=timezone.now(), through=timezone.now() + timedelta(days=80)
        )
        FriendSelection.objects.create(user=user).vehicles.add(vehicle)
        return vehicle

    def test_challenge_live_coverage_ties_corrections_and_consent(self):
        self.group()
        self.join_group(self.b)
        self.start(group_id=FriendGroup.objects.get().pk)
        self.assertEqual(self.c.get(self.contest).status_code, 404)
        self.assertEqual(post(self.a, self.join, audience=self.review).status_code, 200)
        self.assertEqual(post(self.b, self.join, audience=self.review).json()["state"], "scheduled")
        self.observe(self.tony)
        with patch.object(challenges, "today", return_value=self.day):
            self.assertEqual(post(self.a, self.join, audience=self.review).status_code, 409)
            self.assertFalse(self.a.get(self.contest).json()["progress"])
            grant = FriendSharing.objects.create(
                friendship=self.ab, owner_id=self.jake.pk, metrics=["counts"]
            )
            progress = self.a.get(self.contest).json()["progress"]
            self.assertEqual([r["rank"] for r in progress], [None, None])
            self.assertIsNone(progress[1]["ticket_free"])
            vehicle = self.observe(self.jake)
            progress = self.a.get(self.contest).json()["progress"]
            self.assertEqual([r["rank"] for r in progress], [1, 1])
            Ticket.objects.create(
                vehicle=vehicle, number="SECRET", details={"issue_day": self.day.isoformat()}
            )
            data = self.a.get(self.contest).json()
            self.assertNotIn("SECRET", str(data))
            self.assertNotIn("PRIVATE", str(data))
            self.assertEqual([r["rank"] for r in data["progress"]], [1, 2])
            self.assertFalse(data["progress"][1]["ticket_free"])
            grant.metrics = []
            grant.save()
            self.assertFalse(self.a.get(self.contest).json()["progress"])
            grant.metrics = ["counts"]
            grant.save()
            self.b.put(self.url + "metrics/", {"metrics": []}, format="json")
            self.assertFalse(self.a.get(self.contest).json()["progress"])
            self.b.delete(self.url)
            self.assertEqual(self.b.get(self.contest).status_code, 404)
            self.assertEqual(self.a.get(self.contest).json()["state"], "incomplete")
        self.assertEqual(self.a.delete(self.contest).status_code, 204)
        self.assertEqual(self.a.get(self.contest).status_code, 404)

    def test_race_requires_two_choices_and_ends_with_friendship(self):
        self.start(connection_id=self.ab.pk)
        self.assertEqual(post(self.a, self.join, audience=self.review).status_code, 409)
        for user, client in [(self.tony, self.a), (self.jake, self.b)]:
            FriendSharing.objects.create(friendship=self.ab, owner_id=user.pk, metrics=["streaks"])
            self.observe(user)
            self.assertEqual(post(client, self.join, audience=self.review).status_code, 200)
        with patch.object(challenges, "today", return_value=self.day):
            scores = self.b.get(self.contest).json()["progress"]
            self.assertEqual([row["longest_days"] for row in scores], [4, 4])
            self.assertIsNone(scores[0]["ticket_free"])
            FriendSharing.objects.filter(owner_id=self.jake.pk).update(metrics=[])
            self.assertFalse(self.a.get(self.contest).json()["progress"])
            self.assertFalse(self.b.get(self.contest).json()["progress"])
        service.remove(self.tony.pk, self.ab.pk)
        self.assertEqual(self.b.get(self.contest).status_code, 404)

    def park(self):
        self.started = timezone.now().replace(microsecond=0) - timedelta(minutes=5)
        self.stay = dict(
            city=CODE,
            client_id=str(uuid.uuid4()),
            start=self.started.isoformat(),
            hours=1,
            latitude=43,
            longitude=-76,
            location_source="gps",
            current=True,
            consent=True,
        )
        self.assertEqual(post(self.a, API + "parking/", **self.stay).status_code, 201)
        self.invitation = dict(
            connection_id=self.ab.pk,
            stay_id=self.stay["client_id"],
            ends_at=self.started + timedelta(hours=1),
        )
        response = post(self.a, BUDDY, **self.invitation)
        self.assertEqual(response.status_code, 201, response.content)
        self.timer = BUDDY + response.json()["id"] + "/"

    def test_timer_recipient_accepts_and_controls_local_reminder(self):
        self.park()
        self.assertEqual(post(self.a, BUDDY, **self.invitation).status_code, 409)
        self.assertEqual(self.c.get(BUDDY).json()["count"], 0)
        self.assertEqual(self.c.delete(self.timer).status_code, 404)
        self.assertIsNone(self.b.get(BUDDY).json()["results"][0]["ends_at"])
        for client in (self.c, self.a):
            self.assertEqual(post(client, self.timer + "accept/", minutes=10).status_code, 404)
        response = post(self.b, self.timer + "accept/", minutes=10)
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response["Cache-Control"], "private, no-store")
        self.assertIsNotNone(response.json()["remind_at"])
        for field in (
            "latitude",
            "longitude",
            "city",
            "block_key",
            "stay_id",
            "start",
            "plate",
            self.stay["client_id"],
        ):
            self.assertNotIn(field, response.content.decode())
        self.assertIsNone(self.a.get(BUDDY).json()["results"][0]["remind_at"])
        muted = self.b.put(self.timer + "reminder/", {"minutes": None}, format="json")
        self.assertIsNone(muted.json()["remind_at"])
        self.assertEqual(self.b.delete(self.timer).status_code, 204)
        self.assertEqual(self.a.get(BUDDY).json()["count"], 0)

    def test_departure_and_extension_revoke_the_original_timer(self):
        self.park()
        post(self.b, self.timer + "accept/", minutes=None)
        self.stay.update(hours=2, extend=True)
        self.assertEqual(post(self.a, API + "parking/", **self.stay).status_code, 200)
        self.assertFalse(BuddyTimer.objects.exists())
        self.assertEqual(post(self.a, BUDDY, **self.invitation).status_code, 409)
        self.invitation["ends_at"] = self.started + timedelta(hours=2)
        self.assertEqual(post(self.a, BUDDY, **self.invitation).status_code, 201)
        self.assertIsNone(self.b.get(BUDDY).json()["results"][0]["ends_at"])
        self.stay.update(left_at=timezone.now().isoformat(), current=False)
        self.assertEqual(post(self.a, API + "parking/", **self.stay).status_code, 200)
        self.assertFalse(BuddyTimer.objects.exists())

    def test_expiry_and_block_revoke_timer(self):
        self.park()
        after = timezone.now() + timedelta(hours=2)
        with patch("core.friends.buddy.timezone.now", return_value=after):
            self.assertEqual(self.b.get(BUDDY).json()["count"], 0)
            self.assertEqual(post(self.b, self.timer + "accept/", minutes=5).status_code, 404)
        service.block(self.tony.pk, self.ab.pk)
        self.assertFalse(BuddyTimer.objects.exists())

    def test_owner_replacing_parking_and_new_timer_require_new_acceptance(self):
        self.park()
        post(self.b, self.timer + "accept/", minutes=15)
        replacement = dict(self.stay, client_id=str(uuid.uuid4()), replaces=self.stay["client_id"])
        self.assertEqual(post(self.a, API + "parking/", **replacement).status_code, 201)
        self.assertFalse(BuddyTimer.objects.exists())
        self.assertEqual(post(self.a, BUDDY, **self.invitation).status_code, 404)
        self.invitation["stay_id"] = replacement["client_id"]
        self.assertEqual(post(self.a, BUDDY, **self.invitation).status_code, 201)
        self.assertEqual(post(self.b, self.timer + "accept/", minutes=10).status_code, 404)
        self.assertFalse(self.b.get(BUDDY).json()["results"][0]["accepted"])

    def test_browser_owner_required_for_all_modules(self):
        for route in ("groups/", "challenges/", "buddy/"):
            self.assertEqual(self.a.get(WEB + route).status_code, 403)
            result = self.a.get(WEB + route, HTTP_X_CURBWATCH_OWNER=str(self.tony.pk))
            self.assertEqual(result.status_code, 200, result.content)
            self.assertEqual(result["Cache-Control"], "private, no-store")
