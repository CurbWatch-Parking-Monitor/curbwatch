"""Verify image identity, metric boundaries and fresh, unanimous approval."""

from datetime import UTC, datetime
from xml.etree import ElementTree

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APIClient, APITestCase

from core.friends import service, wrapped
from core.friends.coverage import MonitoringSpan
from core.friends.group_models import FriendGroup, GroupMember
from core.friends.models import FriendSelection, FriendSharing, Friendship
from core.friends.receipt_models import ReceiptConsent
from core.models import City, Ticket, Vehicle
from core.providers.new_york_city import CODE

from .test_friends import ROOT, SETTINGS, WEB, account, client_for

PERSONAL = ROOT + "wrapped/2024/"
PERMISSIONS = ["counts", "payments", "fines"]


@override_settings(**SETTINGS)
class WrappedTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.tony, cls.jake, cls.third = map(account, ["tony", "jacob", "stranger"])
        cls.group = FriendGroup.objects.create(owner_id=cls.tony.pk, name="<Secret Group>")
        cls.url = ROOT + f"groups/{cls.group.pk}/wrapped/2024/"
        cls.link = Friendship.objects.create(
            sender_id=cls.tony.pk, recipient_id=cls.jake.pk, accepted_at=timezone.now()
        )
        start = datetime(2023, 12, 28, tzinfo=UTC)
        end = datetime(2025, 1, 5, tzinfo=UTC)
        city = City.objects.create(
            code=CODE,
            name="Hidden City",
            timezone="America/New_York",
            state="NY",
            coverage_start=start.date(),
            coverage_end=end.date(),
            generated_at=end,
            snapshot=b"",
            weeks=52,
            summary={},
        )
        for user in [cls.tony, cls.jake]:
            GroupMember.objects.create(
                group=cls.group,
                profile_id=user.pk,
                joined_at=timezone.now(),
                friendship=None if user == cls.tony else cls.link,
                metrics=PERMISSIONS,
                history=True,
            )
            FriendSharing.objects.create(
                friendship=cls.link, owner_id=user.pk, metrics=PERMISSIONS, history=True
            )
            vehicle = Vehicle.objects.create(
                user=user, city=city, plate="PRIVATE123", state="NY", last_success=end
            )
            FriendSelection.objects.create(user=user).vehicles.add(vehicle)
            MonitoringSpan.objects.create(vehicle=vehicle, started_at=start, through=end)
            Ticket.objects.create(
                vehicle=vehicle,
                number="SHARED-987",
                details=dict(
                    issued_on="2024-02-15",
                    description="Meter by private location",
                    fine_cents=12345,
                    paid_cents=3200,
                ),
            )
        cls.extra = Ticket.objects.create(
            vehicle=vehicle,
            number="JACOB-777",
            details=dict(
                issued_on="2024-02-17", description="Hydrant", fine_cents=10000, paid_cents=0
            ),
        )

    def setUp(self):
        cache.clear()
        self.a, self.b, self.c = map(client_for, (self.tony, self.jake, self.third))

    def preview(self, path=None):
        response = self.a.get(path or self.url)
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response["Cache-Control"], "private, no-store")
        preview = response.json()
        ElementTree.fromstring(preview["svg"])
        for secret in [
            "PRIVATE123",
            "SHARED-987",
            "JACOB-777",
            "Secret Group",
            "Hidden City",
            "private location",
            "@example.invalid",
        ]:
            self.assertNotContains(response, secret)
        return preview

    def approve(self, client, version):
        result = client.post(self.url + "approval/", {"version": version}, format="json")
        self.assertEqual(result.status_code, 204, result.content)

    def export(self, version, client=None, path=None):
        return (client or self.a).post(
            (path or self.url) + "export/",
            {"version": version},
            format="json",
            HTTP_ACCEPT="image/svg+xml",
        )

    def test_personal_stats_preview_is_exact_and_owner_bound(self):
        personal = self.preview(PERSONAL)
        summary = personal["summary"]
        self.assertEqual(summary["tickets"], 1)
        self.assertEqual(summary["fines_cents"], 12345)
        self.assertEqual(summary["payments_cents"], 3200)
        self.assertEqual(summary["worst_month"], 2)
        self.assertEqual(summary["common_category"], "meter")
        self.assertGreater(summary["longest_streak_days"], 300)
        self.assertIn("01 ticket_free_month", summary["awards"])
        self.assertFalse(summary["partial"])
        result = self.export(personal["version"], path=PERSONAL)
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.content.decode(), personal["svg"])
        self.assertEqual(result["Content-Type"], "image/svg+xml")
        self.assertIn("attachment", result["Content-Disposition"])
        self.assertEqual(self.export(personal["version"], self.b, PERSONAL).status_code, 409)
        self.assertEqual(self.a.get(ROOT + "wrapped/9999/").status_code, 400)
        self.assertEqual(APIClient().get(PERSONAL).status_code, 401)
        self.assertEqual(APIClient().get(WEB + "wrapped/2024/").status_code, 401)
        self.assertTrue(self.c.get(PERSONAL).json()["summary"]["partial"])

    def test_anonymous_aggregate_dedup_and_unanimous_export(self):
        preview = self.preview()
        self.assertEqual(
            preview["summary"],
            dict(tickets=2, fines_cents=22345, payments_cents=3200, partial=False, contributors=[]),
        )
        self.assertNotIn("tony", preview["svg"])
        self.assertNotIn("jacob", preview["svg"])
        version = preview["version"]
        self.assertEqual(self.c.get(self.url).status_code, 404)
        self.assertEqual(self.export(version, self.c).status_code, 404)
        self.assertEqual(self.export(version).status_code, 409)
        self.approve(self.a, version)
        self.approve(self.a, version)
        self.assertEqual(self.preview()["approvals"], 1)
        self.assertEqual(self.export(version).status_code, 409)
        self.assertEqual(
            self.b.post(self.url + "approval/", {"version": version}, format="json").status_code,
            409,
        )
        own = self.b.get(self.url).json()
        self.assertEqual(own["svg"], preview["svg"])
        self.assertNotEqual(own["version"], version)
        self.approve(self.b, own["version"])
        self.assertEqual(self.export(own["version"], self.b).content.decode(), preview["svg"])
        self.assertEqual(self.b.delete(self.url + "approval/").status_code, 204)
        self.assertEqual(self.export(version).status_code, 409)

    def test_can_withdraw_while_group_owner_is_inactive(self):
        version = self.preview()["version"]
        self.approve(self.a, version)
        self.approve(self.b, self.b.get(self.url).json()["version"])
        self.tony.is_active = False
        self.tony.save()
        self.assertEqual(self.b.get(self.url).status_code, 404)
        self.assertEqual(self.c.delete(self.url + "approval/").status_code, 404)
        self.assertEqual(self.b.delete(self.url + "approval/").status_code, 204)
        self.tony.is_active = True
        self.tony.save()
        self.assertEqual(self.preview()["approvals"], 1)
        self.assertEqual(self.export(version).json()["code"], "approval_required")

    def test_can_withdraw_attribution_while_peer_is_inactive(self):
        path = self.url + "attribution/"
        version = self.preview()["version"]
        result = self.a.put(
            path, dict(version=version, show_handle=True, show_percentage=False), format="json"
        )
        self.approve(self.a, result.json()["version"])
        self.approve(self.b, self.b.get(self.url).json()["version"])
        self.jake.is_active = False
        self.jake.save()
        self.assertEqual(self.c.delete(path).status_code, 404)
        self.assertEqual(self.a.delete(path).status_code, 204)
        self.jake.is_active = True
        self.jake.save()
        current = self.preview()
        self.assertNotIn("@tony", current["svg"])
        self.assertEqual(current["approvals"], 0)
        self.assertNotEqual(current["version"], version)

    def test_attribution_is_personal_and_resets_approval(self):
        version = self.preview()["version"]
        self.approve(self.a, version)
        attrs = dict(version=version, show_handle=True, show_percentage=False)
        path = self.url + "attribution/"
        self.assertEqual(
            self.a.put(path, dict(attrs, member="other"), format="json").status_code, 400
        )
        current = self.a.put(path, attrs, format="json").json()
        self.assertEqual(current["summary"]["contributors"], [{"handle": "tony"}])
        self.assertEqual(current["approvals"], 0)
        self.assertEqual(self.export(version).status_code, 409)
        self.assertEqual(self.b.put(path, attrs, format="json").status_code, 409)
        attrs.update(
            version=self.b.get(self.url).json()["version"], show_handle=False, show_percentage=True
        )
        new = self.b.put(path, attrs, format="json").json()
        self.assertTrue(new["show_percentage"])
        self.assertEqual(new["summary"]["contributors"], [{"handle": "tony"}])
        self.assertNotIn("% of tickets", new["svg"])
        self.assertNotIn("jacob", new["svg"])
        self.assertNotEqual(new["version"], current["version"])

    def test_percentage_order_does_not_encode_membership_or_roster_order(self):
        copy = Ticket.objects.get(vehicle__user=self.jake, number="SHARED-987")
        copy.number = "UNIQUE"
        copy.save()
        members = list(GroupMember.objects.order_by("-profile_id"))
        choices = {m.pk: ReceiptConsent(member=m, show_percentage=True) for m in members}
        start, end = wrapped._year(2024)
        for order in (members, list(reversed(members))):
            summary = wrapped._group_summary(order, start, end, {"counts"}, choices)
            self.assertEqual(summary["contributors"], [{"percentage": 33.3}, {"percentage": 66.7}])
        for member in members:
            choices[member.pk].show_handle = True
        summary = wrapped._group_summary(list(reversed(members)), start, end, {"counts"}, choices)
        self.assertEqual(
            summary["contributors"],
            [
                {"handle": "jacob", "percentage": 66.7},
                {"handle": "tony", "percentage": 33.3},
            ],
        )

    def test_correction_and_sharing_revision_invalidate_approvals(self):
        version = self.preview()["version"]
        self.approve(self.a, version)
        self.approve(self.b, self.b.get(self.url).json()["version"])
        self.extra.details["paid_cents"] = 101
        self.extra.save()
        self.assertEqual(self.export(version).status_code, 409)
        current = self.preview()
        self.assertEqual(current["approvals"], 0)
        self.assertEqual(current["summary"]["payments_cents"], 3301)
        self.approve(self.a, current["version"])
        grant = FriendSharing.objects.get(owner_id=self.jake.pk)
        grant.metrics = ["counts"]
        grant.save()
        restricted = self.preview()
        self.assertEqual(restricted["approvals"], 0)
        self.assertNotIn("fines_cents", restricted["summary"])
        self.assertNotIn("payments_cents", restricted["summary"])
        self.assertNotIn("Fines", restricted["svg"])
        grant.metrics = PERMISSIONS
        grant.save()
        self.assertEqual(self.preview()["approvals"], 0)
        member = GroupMember.objects.get(profile_id=self.tony.pk)
        member.history = False
        member.save()
        self.assertEqual(self.a.get(self.url).status_code, 409)
        self.assertEqual(self.a.get(PERSONAL).status_code, 200)

    def test_missing_and_conflicting_copies_do_not_inflate_amounts(self):
        copy = Ticket.objects.get(vehicle__user=self.tony)
        copy.details["fine_cents"] += 1
        copy.details.pop("paid_cents")
        copy.save()
        summary = self.preview()["summary"]
        self.assertTrue(summary["partial"])
        self.assertEqual(summary["payments_cents"], 3200)
        self.assertEqual(summary["fines_cents"], 10000)
        self.extra.details.pop("fine_cents")
        self.extra.save()
        self.assertIsNone(self.preview()["summary"]["fines_cents"])
        self.assertIsNone(self.preview(PERSONAL)["summary"]["payments_cents"])

    def test_join_leave_block_and_selection_changes_cancel_exports(self):
        version = self.preview()["version"]
        self.approve(self.a, version)
        self.approve(self.b, self.b.get(self.url).json()["version"])
        link = Friendship.objects.create(
            sender_id=self.tony.pk, recipient_id=self.third.pk, accepted_at=timezone.now()
        )
        extra = GroupMember.objects.create(
            group=self.group,
            profile_id=self.third.pk,
            friendship=link,
            joined_at=timezone.now(),
            metrics=PERMISSIONS,
            history=True,
        )
        self.assertEqual(self.c.get(self.url).status_code, 409)
        self.assertEqual(self.export(version).status_code, 409)
        extra.delete()
        preview = self.preview()
        self.assertNotEqual(preview["version"], version)
        self.assertEqual(preview["approvals"], 0)
        self.approve(self.b, self.b.get(self.url).json()["version"])
        FriendSelection.objects.get(user=self.tony).save()
        self.assertEqual(self.preview()["approvals"], 0)
        service.block(self.tony.pk, self.link.pk)
        self.assertEqual(self.b.get(self.url).status_code, 404)
        self.assertEqual(self.export(version).status_code, 409)
        self.assertFalse(ReceiptConsent.objects.filter(member__profile_id=self.jake.pk).exists())
