import json
import uuid
from datetime import timedelta
from unittest.mock import patch

from django.contrib.admin.models import LogEntry
from django.contrib.auth.models import Group, Permission
from django.core.files.uploadedfile import SimpleUploadedFile
from django.db import connection
from django.test import TestCase
from django.urls import reverse
from django.utils import timezone

from core.developer.models import DeveloperKey, RequestedCheck, Usage
from core.models import (
    Block,
    City,
    Delivery,
    DriverSettings,
    GarageCar,
    Notification,
    PasswordChallenge,
    PlateActivity,
    PublicViolation,
    PushDevice,
    Session,
    Stay,
    TaskRun,
    Ticket,
    User,
    Vehicle,
)
from core.providers import new_york_city, washington_dc
from core.snapshots import prepare, publish
from core.tasks import reconcile

from .test_api import CODE, PROFILE, fixture
from .test_archive import feature


def url(model, action, pk=None):
    name = f"admin:core_{model._meta.model_name}_{action}"
    return reverse(name, args=[pk] if pk is not None else [])


def timestamp(field):
    return {f"{field}_0": "2026-05-05", f"{field}_1": "12:00:00"}


class AdminWrites(TestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))
        cls.admin = User.objects.create_superuser(**PROFILE)
        cls.owner = User.objects.create_user(**dict(PROFILE, email="owner@example.invalid"))
        cls.other = User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        cls.monitor = Vehicle.objects.create(
            user=cls.owner, city_id=CODE, state="NY", plate="DEMO1"
        )
        cls.account = url(User, "change", cls.owner.pk)
        cls.payload = {
            "user": cls.owner.pk,
            "city": CODE,
            "plate": "DEMO1",
            "state": "NY",
            "license_type": "",
            "notifications_enabled": "on",
        }
        cls.session = Session.objects.create(
            user=cls.owner,
            digest="sensitive-session-id",
            expires_at=timezone.now() + timedelta(days=1),
            password_tag=cls.owner.get_session_auth_hash(),
        )

    def setUp(self):
        self.client.force_login(self.admin)

    def staff(self, *names):
        group = Group.objects.create(name="Support")
        group.permissions.add(
            *Permission.objects.filter(codename__in=names, content_type__app_label="core")
        )
        self.other.groups.add(group)
        self.other.is_staff = True
        self.other.save()
        self.client.force_login(self.other)

    def submit(self, link, data):
        result = self.client.post(link, data)
        if result.status_code == 200 and "adminform" in result.context:
            self.fail(str(result.context["adminform"].form.errors))
        self.assertEqual(result.status_code, 302)
        return result

    def remove(self, obj):
        link = url(type(obj), "delete", obj.pk)
        self.assertContains(self.client.get(link), 'name="post"')
        self.submit(link, {"post": "yes"})
        self.assertFalse(type(obj).objects.filter(pk=obj.pk).exists())

    def ticket(self):
        return Ticket.objects.create(vehicle=self.monitor, number="T1", details={"status": "Open"})

    def test_account_preselects_owner_and_returns_after_each_action(self):
        self.staff("view_user", "view_vehicle", "add_vehicle", "change_vehicle", "delete_vehicle")
        page = self.client.get(self.account)
        query = f"?user={self.owner.pk}"
        add = url(Vehicle, "add") + query
        self.assertContains(page, add)
        self.assertContains(page, "DEMO1")
        self.assertContains(page, url(Vehicle, "change", self.monitor.pk) + query)
        self.assertContains(page, url(Vehicle, "delete", self.monitor.pk) + query)
        self.assertEqual(self.client.post(self.account, {}).status_code, 403)
        self.assertEqual(
            str(self.client.get(add).context["adminform"].form.initial["user"]), str(self.owner.pk)
        )
        payload = dict(
            self.payload, plate=" 00-t 3 ", state="ny", confirmed="on", user=self.other.pk
        )
        self.assertEqual(self.submit(add, payload).url, self.account)
        obj = Vehicle.objects.get(plate="00T3")
        self.assertEqual(obj.user, self.owner)
        edit = url(Vehicle, "change", obj.pk) + query
        payload.update(plate="000Z", user=self.other.pk)
        self.assertEqual(self.submit(edit, payload).url, self.account)
        obj.refresh_from_db()
        self.assertEqual((obj.plate, obj.user), ("000Z", self.owner))
        link = url(Vehicle, "delete", obj.pk) + query
        self.assertContains(self.client.get(link), "000Z")
        self.assertEqual(self.submit(link, {"post": "yes"}).url, self.account)
        self.assertQuerySetEqual(Vehicle.objects.all(), [self.monitor])
        self.assertEqual(LogEntry.objects.filter(user=self.other).count(), 3)

    def test_saved_cars_are_independent_of_city_monitoring(self):
        add = url(GarageCar, "add") + f"?user={self.owner.pk}"
        self.assertContains(self.client.get(self.account), add)
        data = dict(user=self.other.pk, name="Daily", plate="Demo-1", state="NY")
        self.submit(add, data)
        car = GarageCar.objects.get()
        self.assertEqual((car.user, car.plate), (self.owner, "DEMO1"))
        car.snapshot = {"tickets": [{"number": "private-ticket"}]}
        car.save()
        edit = url(GarageCar, "change", car.pk)
        self.assertNotContains(self.client.get(edit), "private-ticket")
        self.submit(edit, dict(data, name="Renamed"))
        car.refresh_from_db()
        self.assertEqual((car.revision, car.name), (2, "Renamed"))
        self.assertTrue(car.snapshot["tickets"])
        data["plate"] = "new-1"
        self.assertContains(self.client.post(edit, data), "Confirm the saved lookup history reset")
        self.submit(edit, dict(data, reset_history="on"))
        car.refresh_from_db()
        self.assertEqual((car.revision, car.plate, car.snapshot), (3, "NEW1", {}))
        self.remove(car)
        self.assertEqual(Vehicle.objects.get().plate, "DEMO1")

    def test_profile_edits_preserve_server_managed_preferences(self):
        data = dict(user=self.owner.pk, profile='{"theme": "dark"}')
        self.submit(url(DriverSettings, "add"), data)
        profile = DriverSettings.objects.get()
        self.assertEqual(profile.preferences, {"theme": "dark"})
        profile.preferences["acceptance"] = {"date": "private-receipt"}
        profile.save()
        edit = url(DriverSettings, "change", profile.pk)
        self.assertNotContains(self.client.get(edit), "private-receipt")
        for invalid in ['{"acceptance": {}}', '{"lead": 300}', '["dark"]']:
            self.assertEqual(self.client.post(edit, dict(data, profile=invalid)).status_code, 200)
        self.submit(edit, dict(data, profile='{"lead": 15}', user=self.other.pk))
        profile.refresh_from_db()
        self.assertEqual(profile.user, self.owner)
        self.assertEqual(
            profile.preferences, {"lead": 15, "acceptance": {"date": "private-receipt"}}
        )
        self.remove(profile)

    def test_admin_changes_respect_capacity_without_counting_as_driver_activity(self):
        for i in range(4):
            Vehicle.objects.create(user=self.owner, city_id=CODE, plate=f"OTHER{i}", state="NY")
        payload = dict(self.payload, plate="REPLACE", confirmed="on")
        self.assertContains(self.client.post(url(Vehicle, "add"), payload), "up to 5 plates")
        self.submit(url(Vehicle, "change", self.monitor.pk), payload)
        self.assertEqual(self.owner.vehicle_set.count(), 5)
        self.assertFalse(PlateActivity.objects.exists())

    def test_staff_cannot_exceed_the_garage_limit(self):
        for i in range(5):
            GarageCar.objects.create(user=self.owner, plate=f"CAR{i}", state="NY")
        response = self.client.post(
            url(GarageCar, "add"), dict(user=self.owner.pk, plate="MISSING", state="NY")
        )
        self.assertContains(response, "garage holds five vehicles")
        self.assertEqual(GarageCar.objects.count(), 5)

    def test_admin_add_pages_render(self):
        for model in (
            User,
            Stay,
            Vehicle,
            Ticket,
            Notification,
            GarageCar,
            DriverSettings,
            Delivery,
            TaskRun,
            City,
            Block,
            PublicViolation,
        ):
            with self.subTest(model=model):
                self.assertEqual(self.client.get(url(model, "add")).status_code, 200)

    def test_ticket_and_notification_can_be_created_from_parent_record(self):
        monitor_url = url(Vehicle, "change", self.monitor.pk)
        ticket_url = url(Ticket, "add") + f"?vehicle={self.monitor.pk}"
        self.assertContains(self.client.get(monitor_url), ticket_url)
        self.submit(
            ticket_url,
            {
                "number": "001",
                "ticket_status": "Open",
                "balance_cents": 304,
                "description": "Meter",
            },
        )
        ticket = Ticket.objects.get()
        self.assertEqual(
            ticket.details,
            {
                "ticket_number": "001",
                "status": "Open",
                "balance_cents": 304,
                "description": "Meter",
            },
        )
        page = self.client.get(url(Ticket, "change", ticket.pk))
        self.assertContains(page, 'value="Open"')
        notice_url = url(Notification, "add") + f"?ticket={ticket.pk}"
        self.assertContains(page, notice_url)
        self.submit(notice_url, {"event": "new"})
        self.assertEqual(Notification.objects.get().ticket, ticket)

    def test_group_editor_cannot_grant_permissions_to_self(self):
        self.staff("view_user")
        self.other.user_permissions.add(Permission.objects.get(codename="change_group"))
        group = self.other.groups.get()
        change = reverse("admin:auth_group_change", args=[group.pk])
        self.assertNotContains(self.client.get(change), 'name="permissions"')
        self.submit(
            change,
            {"name": "Support", "permissions": Permission.objects.get(codename="delete_user").pk},
        )
        self.assertEqual(group.permissions.get().codename, "view_user")

    def test_status_window_is_per_city_and_survives_publication(self):
        self.staff("change_city")
        city = City.objects.get()
        edit = url(City, "change", CODE)
        data = dict(name=city.name, timezone=city.timezone, **timestamp("next_check"))
        self.assertContains(self.client.get(edit), 'name="ticket_status_lookback_days"')
        for value in ("0", "-1"):
            self.assertEqual(
                self.client.post(edit, data | {"ticket_status_lookback_days": value}).status_code,
                200,
            )
        for value in (30, None):
            self.submit(edit, data | {"ticket_status_lookback_days": value or ""})
            publish(CODE, prepare(CODE, fixture()))
            self.assertEqual(City.objects.get().ticket_status_lookback_days, value)

    def test_city_editor_cannot_replace_map_without_block_permissions(self):
        self.staff("change_city", "add_city")
        self.assertEqual(self.client.get(url(City, "add")).status_code, 403)
        edit = url(City, "change", CODE)
        self.assertNotContains(self.client.get(edit), 'name="map_file"')
        city = City.objects.get()
        data = dict(name=city.name, timezone=city.timezone, **timestamp("next_check"))
        self.submit(
            edit,
            dict(
                data,
                map_file=SimpleUploadedFile(
                    "map.json", json.dumps(dict(fixture(), city="Other, NY")).encode()
                ),
            ),
        )
        city.refresh_from_db()
        self.assertEqual(city.name, "Syracuse, NY")

    def test_separate_add_permission_does_not_allow_edit_or_delete(self):
        self.staff("view_user", "add_vehicle")
        page = self.client.get(self.account)
        self.assertNotContains(page, "DEMO1")
        self.assertContains(page, "Add monitored vehicle")
        self.submit(url(Vehicle, "add"), dict(self.payload, plate="NEW", confirmed="on"))
        for action in ("change", "delete"):
            self.assertEqual(
                self.client.post(
                    url(Vehicle, action, self.monitor.pk), {"post": "yes"}
                ).status_code,
                403,
            )
        self.assertEqual(self.client.post(url(City, "change", CODE)).status_code, 403)
        self.assertEqual(self.client.post(url(TaskRun, "add")).status_code, 403)

    def test_new_user_and_staff_privilege_boundaries(self):
        link = url(User, "add")
        data = dict(
            PROFILE,
            email="new@example.invalid",
            password1=PROFILE["password"],
            password2=PROFILE["password"],
            usable_password="true",
        )
        self.submit(link, data)
        user = User.objects.get(email=data["email"])
        self.assertTrue(user.check_password(PROFILE["password"]))
        self.staff("view_user", "change_user", "delete_user")
        for account in (self.other, self.admin):
            self.assertEqual(
                self.client.post(url(User, "change", account.pk), data).status_code, 403
            )
            self.assertEqual(
                self.client.post(url(User, "delete", account.pk), {"post": "yes"}).status_code, 403
            )
            self.assertEqual(
                self.client.post(f"/admin/core/user/{account.pk}/password/", data).status_code, 403
            )
        self.assertNotContains(self.client.get(self.account), 'name="is_superuser"')
        self.submit(
            self.account,
            dict(
                email=self.owner.email,
                first_name="Corrected",
                last_name="Owner",
                is_staff="on",
                is_superuser="on",
                is_active="on",
                user_permissions=Permission.objects.first().pk,
                **timestamp("date_joined"),
            ),
        )
        self.owner.refresh_from_db()
        self.assertEqual(self.owner.first_name, "Corrected")
        self.assertFalse(
            self.owner.is_staff or self.owner.is_superuser or self.owner.user_permissions.exists()
        )
        self.remove(user)

    def test_registration_errors_leave_monitor_and_history_intact(self):
        ticket = self.ticket()
        publish(new_york_city.CODE, prepare(new_york_city.CODE, fixture()))
        for changes in [
            {"plate": "DE-MO1"},
            {"plate": "BAD?"},
            {"state": "AAA"},
            {"license_type": "COM"},
            {"city": new_york_city.CODE, "plate": "NEW"},
            {"plate": "NEW", "confirmed": ""},
        ]:
            result = self.client.post(
                url(Vehicle, "add"), dict(self.payload, confirmed="on") | changes
            )
            self.assertEqual(result.status_code, 200)
            self.assertTrue(result.context["adminform"].form.errors)
        edit = url(Vehicle, "change", self.monitor.pk)
        self.assertContains(
            self.client.post(edit, dict(self.payload, plate="CHANGE")), "history reset"
        )
        self.assertEqual(Vehicle.objects.get().plate, "DEMO1")
        self.assertEqual(Ticket.objects.get(), ticket)
        with patch.dict("core.providers.CHECKERS", {}, clear=True):
            self.assertContains(
                self.client.post(
                    url(Vehicle, "add"), dict(self.payload, plate="NEW", confirmed="on")
                ),
                "unavailable",
            )

    def test_alert_changes_share_preference_and_cancel_only_owner_deliveries(self):
        ticket = self.ticket()
        notification = Notification.objects.create(ticket=ticket, event="new")
        delivery = Delivery.objects.create(
            user=self.owner, event="new_ticket", notification=notification
        )
        publish(
            washington_dc.CODE, prepare(washington_dc.CODE, dict(fixture(), city="Washington, DC"))
        )
        other = Vehicle.objects.create(user=self.other, city_id=CODE, state="NY", plate="DEMO1")
        edit = url(Vehicle, "change", self.monitor.pk)
        self.submit(edit, dict(self.payload, notifications_enabled=""))
        self.submit(
            url(Vehicle, "add"), dict(self.payload, city=washington_dc.CODE, confirmed="on")
        )
        self.assertEqual(
            Vehicle.objects.filter(user=self.owner, notifications_enabled=False).count(), 2
        )
        delivery.refresh_from_db()
        self.assertEqual(delivery.state, "cancelled")
        self.assertEqual(Ticket.objects.get(), ticket)
        self.monitor.refresh_from_db()
        self.monitor.last_success = timezone.now()
        reconcile(self.monitor, [{"ticket_number": "NEW"}])
        self.assertEqual(Ticket.objects.count(), 2)
        self.assertEqual(Notification.objects.count(), 1)
        self.assertFalse(Delivery.objects.filter(state="pending").exists())
        other.refresh_from_db()
        self.assertTrue(other.notifications_enabled)
        self.submit(edit, self.payload)
        self.assertFalse(Vehicle.objects.filter(notifications_enabled=False).exists())

    def test_new_registration_drops_stale_claim_history_and_access(self):
        ticket = self.ticket()
        notification = Notification.objects.create(ticket=ticket, event="new")
        Delivery.objects.create(user=self.owner, event="new_ticket", notification=notification)
        key = DeveloperKey.objects.create(user=self.owner, digest="dummy")
        key.vehicles.add(self.monitor)
        usage = Usage.objects.create(user=self.owner, month="2026-05-01", pending=1)
        job = RequestedCheck.objects.create(
            usage=usage,
            key=key,
            vehicle=self.monitor,
            previous_due=timezone.now(),
            result={"old": True},
        )
        Vehicle.objects.update(
            last_success=timezone.now(), failures=2, source_updated_at=timezone.now(), lease=job.pk
        )
        self.submit(
            url(Vehicle, "change", self.monitor.pk), dict(self.payload, plate="NEW", confirmed="on")
        )
        self.monitor.refresh_from_db()
        self.assertIsNone(self.monitor.last_success)
        self.assertIsNone(self.monitor.lease)
        self.assertIsNone(self.monitor.source_updated_at)
        self.assertEqual(self.monitor.failures, 0)
        for model in (Ticket, Notification, Delivery):
            self.assertFalse(model.objects.exists())
        job.refresh_from_db()
        usage.refresh_from_db()
        self.assertEqual(
            (job.state, job.vehicle, job.result, usage.pending), ("cancelled", None, {}, 0)
        )
        self.assertFalse(key.vehicles.exists())

    def test_cannot_use_registration_change_to_bypass_history_permissions(self):
        ticket = self.ticket()
        self.staff("view_user", "change_vehicle", "delete_vehicle")
        self.assertEqual(
            self.client.post(
                url(Vehicle, "change", self.monitor.pk),
                dict(self.payload, plate="NEW", confirmed="on"),
            ).status_code,
            403,
        )
        self.assertEqual(
            self.client.post(url(Vehicle, "delete", self.monitor.pk), {"post": "yes"}).status_code,
            403,
        )
        self.assertEqual(Ticket.objects.get(), ticket)

    def test_ticket_notification_and_delivery(self):
        payload = dict(
            vehicle=self.monitor.pk,
            number="T1",
            details=json.dumps({"status": "Open", "balance_cents": 1234}),
        )
        for bad in ['["status"]', '{"balance_cents":"abc"}', '{"officer_id":"x"}']:
            self.assertEqual(
                self.client.post(url(Ticket, "add"), dict(payload, details=bad)).status_code, 200
            )
        self.submit(url(Ticket, "add"), payload)
        ticket = Ticket.objects.get()
        self.submit(url(Ticket, "change", ticket.pk), dict(payload, number="T2"))
        ticket.refresh_from_db()
        self.assertEqual(ticket.details["ticket_number"], "T2")
        self.submit(url(Notification, "add"), dict(ticket=ticket.pk, event="new"))
        n = Notification.objects.get()
        self.submit(url(Notification, "change", n.pk), {"event": "changed", **timestamp("read_at")})
        n.refresh_from_db()
        self.assertIsNotNone(n.read_at)
        self.assertFalse(Delivery.objects.exists())
        data = dict(
            user=self.owner.pk,
            notification=n.pk,
            event="ticket_status",
            state="cancelled",
            attempts=0,
            **timestamp("due"),
        )
        self.assertContains(
            self.client.post(url(Delivery, "add"), dict(data, user=self.other.pk)), "this recipient"
        )
        self.submit(url(Delivery, "add"), data)
        delivery = Delivery.objects.get()
        self.submit(url(Delivery, "change", delivery.pk), dict(data, state="failed"))
        self.assertEqual(Delivery.objects.get().state, "failed")
        self.remove(delivery)
        self.remove(n)
        self.remove(ticket)

    def test_stay_validation_and_crud(self):
        payload = dict(
            user=self.owner.pk,
            client_id=uuid.uuid4(),
            city=CODE,
            latitude=43,
            longitude=-76,
            location_source="gps",
            hours=1,
            **timestamp("start"),
        )
        for changes in [
            dict(hours=25),
            dict(latitude=92),
            dict(block_key="bad"),
            dict(left_at_0="2022-01-03", left_at_1="00:00"),
        ]:
            self.assertEqual(self.client.post(url(Stay, "add"), payload | changes).status_code, 200)
        self.submit(url(Stay, "add"), payload)
        stay = Stay.objects.get()
        self.submit(url(Stay, "change", stay.pk), dict(payload, hours=4))
        self.assertEqual(Stay.objects.get().hours, 4)
        self.remove(stay)

    def test_device_secrets_hidden_in_forms_errors_filters_and_delete_preview(self):
        self.assertRedirects(self.client.get(url(PushDevice, "add")), url(User, "changelist"))
        add = url(PushDevice, "add") + f"?user={self.owner.pk}"
        page = self.client.get(add)
        session = page.context["adminform"].form.fields["active_session"].choices[0][0]
        data = dict(platform="ios", active_session=session, registration="AB" * 32)
        self.submit(add, data)
        device = PushDevice.objects.get()
        edit = url(PushDevice, "change", device.pk)
        bad = self.client.post(edit, dict(platform="ios", registration="invalid-secret"))
        self.assertContains(bad, "Invalid device")
        for response in (
            page,
            self.client.get(edit),
            bad,
            self.client.get(url(User, "delete", self.owner.pk)),
        ):
            for secret in (
                self.session.digest,
                self.session.password_tag,
                device.token,
                "invalid-secret",
            ):
                self.assertNotContains(response, secret)
        self.submit(edit, dict(platform="ios", registration="CD" * 32))
        self.assertEqual(PushDevice.objects.get().token, "cd" * 32)
        self.remove(device)
        self.assertEqual(
            self.client.get(url(PushDevice, "changelist"), {"token__startswith": "x"}).status_code,
            400,
        )

    def test_password_challenges_stay_private(self):
        challenge = PasswordChallenge.objects.create(
            user=self.owner, expires_at=timezone.now(), password_tag="secret"
        )
        obj = Delivery.objects.create(user=self.owner, challenge=challenge, event="reset")
        page = self.client.get(url(Delivery, "change", obj.pk))
        self.assertNotContains(page, str(challenge.nonce))
        self.assertNotContains(page, 'name="state"')
        self.assertEqual(
            self.client.post(url(Delivery, "change", obj.pk), {"state": "pending"}).status_code, 403
        )

    def test_task_run_history(self):
        data = dict(
            task_id="abc",
            task="fixture",
            worker="demo",
            queue="checks",
            state="running",
            **timestamp("started_at"),
        )
        self.submit(url(TaskRun, "add"), data)
        run = TaskRun.objects.get()
        self.submit(
            url(TaskRun, "change", run.pk), dict(data, state="success", **timestamp("finished_at"))
        )
        self.assertEqual(TaskRun.objects.get().state, "success")
        self.remove(run)

    def test_city_and_street_block_update_published_map(self):
        code = "us-ny-example"
        add = url(City, "add")
        data = dict(code=code, **timestamp("next_check"))
        self.assertContains(
            self.client.post(add, dict(data, map_file=SimpleUploadedFile("bad.json", b"no"))),
            "Invalid public map",
        )
        self.submit(
            add, dict(data, map_file=SimpleUploadedFile("map.json", json.dumps(fixture()).encode()))
        )
        city = City.objects.get(pk=code)
        self.submit(
            url(City, "change", code), dict(data, name="Example, NY", timezone="America/New_York")
        )
        item = fixture()["streets"][0]["blocks"][0]
        block_data = dict(city=code, street="Side St", block_data=json.dumps(item))
        self.submit(url(Block, "add"), block_data)
        block = Block.objects.get(city=city, street="Side St")
        self.assertContains(self.client.get(url(Block, "change", block.pk)), "Side St")
        self.submit(url(Block, "change", block.pk), dict(block_data, street="Hill Rd"))
        city.refresh_from_db()
        snapshot = json.loads(bytes(city.snapshot))
        self.assertEqual(snapshot["city"], "Example, NY")
        self.assertEqual(snapshot["streets"][-1]["name"], "Hill Rd")
        self.assertEqual(city.summary, prepare(code, snapshot)[0]["summary"])
        self.assertEqual(city.summary["tickets"], 12)
        self.remove(block)
        city.refresh_from_db()
        self.assertEqual(city.summary["tickets"], 6)
        self.remove(city)

    def test_public_archive_create_move_and_delete_keeps_partition_identity(self):
        add = url(PublicViolation, "add")
        data = dict(city=CODE, feature=json.dumps(feature(7, "2026-02-05", "Issued")), in_feed="on")
        self.submit(add, data)
        obj = PublicViolation.objects.get()
        self.assertContains(self.client.post(add, data), "already exists")
        self.submit(
            url(PublicViolation, "change", obj.pk),
            dict(data, feature=json.dumps(feature(7, "2017-01-02", "Paid"))),
        )
        obj.refresh_from_db()
        self.assertEqual((str(obj.issued_on), obj.status), ("2017-01-02", "Paid"))
        self.remove(obj)
        with connection.cursor() as cursor:
            for name in ("core_violationkey", "core_ticket_daily", "core_ticket_totals"):
                cursor.execute(f"SELECT count(*) FROM {name}")
                self.assertEqual(cursor.fetchone()[0], 0)
        self.submit(add, data)
