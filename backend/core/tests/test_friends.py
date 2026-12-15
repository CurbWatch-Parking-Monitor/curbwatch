"""Social actions use synthetic accounts with no vehicle or ticket permissions."""

from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from threading import Barrier
from unittest.mock import patch

from django.core.cache import cache
from django.db import IntegrityError, connections, transaction
from django.test import TransactionTestCase, override_settings
from django.utils import timezone
from rest_framework.test import APIClient, APITestCase

from core.accounts import WEB_COOKIE
from core.auth import digest
from core.friends import service
from core.friends.models import FriendBlock, FriendLink, FriendProfile, Friendship
from core.models import Session, User
from core.tasks import dispatch

from .test_api import API, CACHE, PROFILE

ROOT = API + "friends/"
WEB = API + "web/friends/"
SETTINGS = dict(CACHES=CACHE, WEB_ORIGIN="https://app.example.invalid")


def account(name):
    user = User.objects.create_user(**dict(PROFILE, email=f"{name}@example.invalid", password=None))
    FriendProfile.objects.create(
        user=user, handle=name, display_name=name.title(), allow_handle_requests=True
    )
    return user


def client_for(user):
    client = APIClient()
    client.force_authenticate(user)
    return client


def send(client, **body):
    return client.post(ROOT + "requests/", body, format="json")


def action(client, pk, verb):
    return client.post(f"{ROOT}requests/{pk}/{verb}/", {}, format="json")


@override_settings(**SETTINGS)
class FriendsTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.tony, cls.jake, cls.third = map(account, ("tony", "jacob", "other"))

    def setUp(self):
        cache.clear()
        self.a, self.b, self.c = map(client_for, (self.tony, self.jake, self.third))

    def create_link(self, client, **data):
        response = client.post(ROOT + "links/", data, format="json")
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response["Cache-Control"], "private, no-store")
        return response.json()

    def preview(self, client, token):
        return client.post(ROOT + "links/preview/", {"token": token}, format="json")

    def test_profile_is_opt_in_and_separate_from_login(self):
        FriendProfile.objects.filter(user=self.tony).delete()
        url = ROOT + "profile/"
        self.assertEqual(self.a.get(url).json(), {"profile": None})
        self.assertEqual(self.a.post(ROOT + "links/", {}, format="json").status_code, 409)
        self.assertEqual(send(self.a, handle="jacob").json()["code"], "profile_required")
        for handle in ["no", "a@b", "@@tony", "0start", "x" * 25, "two words", "user@example.com"]:
            self.assertEqual(self.a.put(url, {"handle": handle}, format="json").status_code, 400)
        data = {"handle": "@Tony_2", "display_name": "T"}
        self.assertEqual(
            self.a.put(url, data, format="json").json(),
            {"profile": {"handle": "tony_2", "display_name": "T", "allow_handle_requests": False}},
        )
        self.assertEqual(
            self.b.put(url, {"handle": "TONY_2"}, format="json").json()["code"], "handle_taken"
        )
        self.assertEqual(send(self.b, handle="tony_2").status_code, 404)
        self.assertEqual(
            self.a.put(url, dict(data, allow_handle_requests=True), format="json").status_code, 200
        )
        self.assertEqual(send(self.b, handle="@TONY_2").status_code, 201)
        self.assertEqual(
            self.a.put(url, {"handle": "another"}, format="json").json()["code"], "pending_requests"
        )
        self.tony.refresh_from_db()
        self.assertEqual(self.tony.first_name, PROFILE["first_name"])

    def test_preview_is_read_only_and_raw_token_is_returned_once(self):
        link = self.create_link(self.a)
        token = link["token"]
        self.assertEqual(link["url"], f"https://app.example.invalid/#settings/friends/{token}")
        self.assertEqual(len(token), 43)
        record = FriendLink.objects.get()
        self.assertEqual(record.expires_at - record.created_at, timedelta(days=1))
        self.assertEqual(record.digest, digest(token.encode()))
        info = self.a.get(ROOT + "links/").json()["link"]
        self.assertEqual(set(info), {"id", "expires_at", "created_at"})
        self.assertIsNone(self.b.get(ROOT + "links/").json()["link"])
        self.assertEqual(
            self.preview(self.b, token).json(),
            {
                "owner": {"handle": "tony", "display_name": "Tony"},
                "expires_at": link["expires_at"],
            },
        )
        self.assertEqual(self.preview(self.a, token).status_code, 404)
        self.assertEqual(self.preview(APIClient(), token).status_code, 401)
        self.assertEqual(self.b.get(ROOT + "links/preview/").status_code, 405)
        self.assertEqual(self.preview(self.b, "invalid").status_code, 400)
        self.assertEqual(self.preview(self.b, "x" * 43).status_code, 404)
        self.assertFalse(Friendship.objects.exists())
        self.assertEqual(
            self.a.put(ROOT + "profile/", {"handle": "new_name"}, format="json").status_code, 200
        )
        self.assertEqual(self.preview(self.b, token).status_code, 404)

    def test_a_copied_link_cannot_approve_or_steal_a_friendship(self):
        link = self.create_link(self.a)
        token = link["token"]
        wrong = send(self.c, token=token).json()
        sent = send(self.b, token=token).json()
        pk = sent["id"]
        self.assertNotEqual(sent["phrase"], wrong["phrase"])
        self.assertEqual(sent["expires_at"], link["expires_at"])
        self.assertEqual(sent["state"], "sent")
        self.assertEqual(sent["peer"], {"handle": "tony", "display_name": "Tony"})
        self.assertEqual(
            set(sent), {"id", "state", "peer", "phrase", "created_at", "accepted_at", "expires_at"}
        )
        incoming = self.a.get(ROOT + "requests/?direction=received").json()
        self.assertEqual(incoming["count"], 2)
        self.assertEqual(incoming["results"][0]["state"], "received")
        self.assertEqual(incoming["results"][0]["phrase"], sent["phrase"])
        for client in (self.a, self.b, self.c):
            self.assertEqual(client.get(ROOT).json()["count"], 0)
            self.assertEqual(client.get(f"{ROOT}{pk}/").status_code, 404)
        self.assertEqual(action(self.c, wrong["id"], "accept").status_code, 404)
        self.assertEqual(action(self.c, pk, "accept").status_code, 404)
        self.assertEqual(action(self.b, pk, "accept").status_code, 404)
        self.assertEqual(self.c.delete(f"{ROOT}links/{link['id']}/").status_code, 404)
        accepted = action(self.a, pk, "accept").json()
        self.assertEqual(accepted["state"], "friends")
        self.assertEqual(accepted["phrase"], "")
        self.assertIsNone(accepted["expires_at"])
        self.assertEqual(accepted["peer"], {"handle": "jacob", "display_name": "Jacob"})
        self.assertEqual(action(self.a, pk, "accept").json(), accepted)
        self.assertEqual(self.a.get(ROOT).json()["results"], [accepted])
        other = self.b.get(ROOT).json()["results"]
        self.assertEqual(other, [dict(accepted, peer=sent["peer"])])
        self.assertEqual(self.b.get(f"{ROOT}{pk}/").json(), other[0])
        self.assertEqual(self.c.get(f"{ROOT}{pk}/").status_code, 404)
        self.assertEqual(self.c.delete(f"{ROOT}{pk}/").status_code, 404)
        self.assertEqual(self.c.get(ROOT).json()["count"], 0)
        self.assertEqual(send(self.c, token=token).status_code, 404)
        self.assertEqual(action(self.a, wrong["id"], "accept").status_code, 404)
        for client in (self.a, self.b, self.c):
            self.assertEqual(client.get(ROOT + "requests/").json()["count"], 0)
        self.assertFalse(FriendLink.objects.exists())
        self.assertEqual(Friendship.objects.count(), 1)

    def test_crossed_requests_require_explicit_accept_and_removal_is_mutual(self):
        first = send(self.b, handle="tony")
        self.assertEqual(first.status_code, 201)
        pk = first.json()["id"]
        self.assertEqual(send(self.b, handle="tony").json(), first.json())
        crossed = send(self.a, handle="jacob")
        self.assertEqual(crossed.status_code, 200)
        self.assertEqual(crossed.json()["id"], pk)
        self.assertEqual(crossed.json()["state"], "received")
        self.assertEqual(self.a.get(ROOT + "requests/?direction=sent").json()["count"], 0)
        self.assertEqual(self.b.get(ROOT + "requests/?direction=sent").json()["count"], 1)
        self.assertEqual(self.b.get(ROOT + "requests/?direction=other").status_code, 400)
        self.assertEqual(self.a.delete(f"{ROOT}{pk}/").status_code, 404)
        self.assertEqual(action(self.a, pk, "accept").status_code, 200)
        self.assertEqual(send(self.b, handle="tony").json()["state"], "friends")
        self.assertEqual(action(self.b, pk, "cancel").status_code, 404)
        self.assertEqual(action(self.a, pk, "decline").status_code, 404)
        self.assertEqual(self.b.delete(f"{ROOT}{pk}/").status_code, 204)
        for client in [self.a, self.b]:
            self.assertEqual(client.get(ROOT).json()["count"], 0)
        self.assertNotEqual(send(self.b, handle="tony").json()["id"], pk)
        self.assertEqual(action(self.a, pk, "accept").status_code, 404)

    def test_decline_cancel_and_input_validation(self):
        for data in [
            {},
            {"handle": "tony"},
            {"handle": "jacob", "token": "x" * 43},
            {"handle": "jacob", "sender_id": self.third.pk},
        ]:
            self.assertEqual(send(self.a, **data).status_code, 400)
        link = self.create_link(self.a)
        pk = send(self.b, token=link["token"]).json()["id"]
        self.assertEqual(action(self.a, pk, "cancel").status_code, 404)
        self.assertEqual(action(self.b, pk, "decline").status_code, 404)
        self.assertEqual(action(self.b, pk, "cancel").status_code, 204)
        self.assertEqual(action(self.a, pk, "accept").status_code, 404)
        pk = send(self.b, token=link["token"]).json()["id"]
        self.assertEqual(action(self.a, pk, "decline").status_code, 204)
        self.assertEqual(send(self.b, handle="tony").status_code, 404)
        self.assertEqual(send(self.c, token=link["token"]).status_code, 201)

    def test_owner_must_confirm_rotation_and_can_revoke(self):
        link = self.create_link(self.a)
        pk = send(self.b, token=link["token"]).json()["id"]
        response = self.a.post(ROOT + "links/", {}, format="json")
        self.assertEqual(response.json()["code"], "active_link")
        self.assertEqual(Friendship.objects.count(), 1)
        new = self.create_link(self.a, replace_id=link["id"])
        self.assertEqual(action(self.a, pk, "accept").status_code, 404)
        self.assertEqual(self.preview(self.b, link["token"]).status_code, 404)
        self.assertEqual(
            self.a.post(ROOT + "links/", {"replace_id": link["id"]}, format="json").status_code, 404
        )
        self.assertEqual(send(self.b, token=new["token"]).status_code, 201)
        self.assertEqual(self.a.delete(f"{ROOT}links/{new['id']}/").status_code, 204)
        self.assertFalse(Friendship.objects.exists())
        self.assertEqual(self.preview(self.b, new["token"]).status_code, 404)

    @override_settings(ENABLE_CHECKS=False, SYNC_PUBLIC=False)
    def test_expiry_enforced_before_dispatch_and_cleanup_spares_friends(self):
        link = self.create_link(self.a)
        request_id = send(self.b, token=link["token"]).json()["id"]
        direct = send(self.c, handle="tony").json()["id"]
        pair = send(self.b, handle="other").json()["id"]
        self.assertEqual(action(self.c, pair, "accept").status_code, 200)
        now = timezone.now()
        with patch("django.utils.timezone.now", return_value=now + timedelta(days=1)):
            self.assertEqual(self.a.get(ROOT + "links/").json(), {"link": None})
            self.assertEqual(action(self.a, request_id, "accept").status_code, 404)
            self.assertEqual(self.a.get(ROOT + "requests/").json()["count"], 1)
        with patch("django.utils.timezone.now", return_value=now + timedelta(days=7)):
            self.assertEqual(action(self.a, direct, "accept").status_code, 404)
            self.assertEqual(self.a.get(ROOT + "requests/").json()["count"], 0)
            dispatch()
        self.assertEqual(str(Friendship.objects.get().pk), pair)
        self.assertFalse(FriendLink.objects.exists())

    def test_block_either_state_unblock_never_restores(self):
        url = ROOT + "blocks/"
        for accept in [False, True]:
            pk = send(self.b, handle="tony").json()["id"]
            if accept:
                self.assertEqual(action(self.a, pk, "accept").status_code, 200)
            data = {"connection_id": pk}
            self.assertEqual(self.c.post(url, data, format="json").status_code, 404)
            record = self.a.post(url, data, format="json").json()
            self.assertEqual(record["target"], {"handle": "jacob", "display_name": "Jacob"})
            self.assertEqual(self.a.get(url).json()["results"], [record])
            self.assertEqual(self.b.get(url).json()["count"], 0)
            self.assertFalse(Friendship.objects.exists())
            self.assertEqual(send(self.b, handle="tony").status_code, 404)
            self.assertEqual(send(self.a, handle="jacob").status_code, 404)
            link, token = service.create_link(self.tony.pk)
            self.assertEqual(self.preview(self.b, token).status_code, 404)
            self.assertEqual(send(self.b, token=token).status_code, 404)
            service.revoke_link(self.tony.pk, link.pk)
            item = f"{url}{record['id']}/"
            self.assertEqual(self.b.delete(item).status_code, 404)
            self.assertEqual(self.a.delete(item).status_code, 204)
            self.assertFalse(Friendship.objects.exists())
            self.assertFalse(FriendBlock.objects.exists())

    def test_inactive_and_deleted_accounts(self):
        pk = send(self.a, handle="jacob").json()["id"]
        action(self.b, pk, "accept")
        self.create_link(self.a)
        User.objects.filter(pk=self.tony.pk).update(is_active=False)
        self.assertEqual(self.b.get(ROOT).json()["count"], 0)
        self.assertEqual(send(self.c, handle="tony").status_code, 404)
        self.tony.delete()
        self.assertFalse(Friendship.objects.exists())
        self.assertFalse(FriendLink.objects.exists())

    def test_pending_cap_and_failed_attempt_limits(self):
        with patch.object(service, "MAX_SENT", 1):
            self.assertEqual(send(self.a, handle="jacob").status_code, 201)
            self.assertEqual(send(self.a, handle="jacob").status_code, 200)
            self.assertEqual(send(self.a, handle="other").json()["code"], "pending_limit")
        for _ in range(40):
            self.assertEqual(send(self.b, handle="nobody").status_code, 404)
        limited = send(self.b, handle="other")
        self.assertEqual(limited.status_code, 429)
        self.assertIn("Retry-After", limited)

    def test_pagination_counts_only_the_viewers_accepted_friends(self):
        now = timezone.now()
        profiles = [account(f"guest{i}") for i in range(51)]
        Friendship.objects.bulk_create(
            [
                Friendship(sender_id=user.pk, recipient_id=self.tony.pk, accepted_at=now)
                for user in profiles
            ]
        )
        service.send(self.jake.pk, handle="tony")
        service.send(self.third.pk, handle="jacob")
        first = self.a.get(ROOT).json()
        second = self.a.get(ROOT + "?page=2").json()
        self.assertEqual(first["count"], 51)
        self.assertEqual(len(first["results"]), 50)
        self.assertTrue(first["next"].endswith("?page=2"))
        self.assertIsNone(second["next"])
        self.assertEqual(
            {r["peer"]["handle"] for r in first["results"] + second["results"]},
            {f"guest{i}" for i in range(51)},
        )
        self.assertEqual(self.a.get(ROOT + "requests/").json()["count"], 1)
        self.assertEqual(self.c.get(ROOT).json()["count"], 0)

    def test_db_rejects_self_reverse_and_invalid_state(self):
        row, _ = service.send(self.tony.pk, handle="jacob")
        for sender, recipient, expires in [
            (self.jake, self.tony, row.expires_at),
            (self.jake, self.jake, row.expires_at),
            (self.tony, self.third, None),
        ]:
            with self.assertRaises(IntegrityError), transaction.atomic():
                Friendship.objects.create(
                    sender_id=sender.pk,
                    recipient_id=recipient.pk,
                    expires_at=expires,
                    phrase="red panda 4567",
                )


@override_settings(**SETTINGS)
class FriendsSessionTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.tony = account("tony")
        self.jake = account("jacob")
        self.browser = APIClient(enforce_csrf_checks=True)
        self.native = APIClient()
        self.browser.get(API + "web/bootstrap/", secure=True)
        for user, token, browser in [
            (self.tony, "browser-token", True),
            (self.jake, "native-token", False),
        ]:
            Session.objects.create(
                user=user,
                browser=browser,
                digest=digest(token.encode()),
                expires_at=timezone.now() + timedelta(hours=1),
                password_tag=user.get_session_auth_hash(),
            )
        self.browser.cookies[WEB_COOKIE] = "browser-token"
        self.headers = dict(
            secure=True,
            HTTP_X_CURBWATCH_OWNER=str(self.tony.pk),
            HTTP_X_CSRFTOKEN=self.browser.cookies["csrftoken"].value,
            HTTP_ORIGIN="https://testserver",
        )
        self.native.credentials(HTTP_AUTHORIZATION="Bearer native-token")

    def post(self, path, **body):
        return self.browser.post(WEB + path, body, format="json", **self.headers)

    def test_friends_is_available_before_profile_setup(self):
        FriendProfile.objects.all().delete()
        for response in (
            self.native.get(ROOT + "profile/"),
            self.browser.get(WEB + "profile/", **self.headers),
        ):
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.json(), {"profile": None})

    def test_browser_and_native_work_in_both_directions(self):
        link = self.post("links/").json()
        sent = send(self.native, token=link["token"]).json()
        incoming = self.browser.get(WEB + "requests/?direction=received", **self.headers)
        self.assertEqual(incoming.json()["results"][0]["id"], sent["id"])
        pk = sent["id"]
        self.assertEqual(self.post(f"requests/{pk}/accept/").status_code, 200)
        self.assertEqual(self.native.get(ROOT).json()["count"], 1)
        self.assertEqual(self.browser.get(WEB, **self.headers).json()["count"], 1)
        self.assertEqual(self.browser.delete(f"{WEB}{pk}/", **self.headers).status_code, 204)
        token = self.native.post(ROOT + "links/", {}, format="json").json()["token"]
        self.assertEqual(
            self.post("links/preview/", token=token).json()["owner"]["handle"], "jacob"
        )
        pk = self.post("requests/", token=token).json()["id"]
        self.assertEqual(action(self.native, pk, "accept").status_code, 200)
        self.assertEqual(self.browser.get(WEB, **self.headers).json()["count"], 1)
        self.assertEqual(self.native.get(ROOT).json()["count"], 1)

    def test_authentication_csrf_cache_and_owner_checks(self):
        for path in [ROOT, WEB]:
            for method in ["get", "post"]:
                response = getattr(APIClient(), method)(path)
                self.assertEqual(response.status_code, 401)
                self.assertEqual(response["Cache-Control"], "private, no-store")
        self.assertEqual(self.browser.get(ROOT).status_code, 401)
        self.assertEqual(self.native.get(WEB, **self.headers).status_code, 401)
        self.assertEqual(self.browser.get(WEB).status_code, 403)
        self.assertEqual(
            self.browser.get(WEB, HTTP_X_CURBWATCH_OWNER=str(self.jake.pk)).status_code, 403
        )
        for wrong in [
            {"HTTP_X_CSRFTOKEN": ""},
            {"HTTP_ORIGIN": "https://untrusted.invalid"},
            {"HTTP_X_CURBWATCH_OWNER": str(self.jake.pk)},
            {"HTTP_X_CURBWATCH_OWNER": ""},
        ]:
            response = self.browser.post(
                WEB + "links/", {}, format="json", **(self.headers | wrong)
            )
            self.assertEqual(response.status_code, 403)
            self.assertEqual(response["Cache-Control"], "private, no-store")
        self.assertFalse(FriendLink.objects.exists())
        self.browser.cookies[WEB_COOKIE] = "native-token"
        self.assertEqual(self.browser.get(WEB, **self.headers).status_code, 401)
        self.native.credentials(HTTP_AUTHORIZATION="Bearer browser-token")
        self.assertEqual(self.native.get(ROOT).status_code, 401)
        self.native.credentials(HTTP_X_API_KEY="not-an-app-login")
        self.assertEqual(self.native.get(ROOT).status_code, 401)
        self.native.credentials(HTTP_AUTHORIZATION="Bearer native-token")
        Session.objects.update(expires_at=timezone.now())
        self.assertEqual(self.native.get(ROOT).status_code, 401)

    def test_action_limits_follow_the_account_across_transports(self):
        for _ in range(10):
            self.browser.put(WEB + "profile/", {"handle": "tony"}, format="json", **self.headers)
        alternate = client_for(self.tony)
        self.assertEqual(
            alternate.put(ROOT + "profile/", {"handle": "tony"}, format="json").status_code, 429
        )
        self.assertEqual(
            self.native.put(ROOT + "profile/", {"handle": "jacob"}, format="json").status_code, 200
        )


@override_settings(**SETTINGS)
class ConcurrentFriendsTests(TransactionTestCase):
    # Cascade the test flush through the archive's SQL-only foreign keys.
    available_apps = ["core"]

    def setUp(self):
        cache.clear()
        self.a, self.b, self.c = map(account, ("tony", "jacob", "other"))

    def race(self, first, second):
        barrier = Barrier(2)

        def execute(operation):
            try:
                barrier.wait(timeout=5)
                return operation()
            finally:
                connections.close_all()

        with ThreadPoolExecutor(max_workers=2) as pool:
            return list(pool.map(execute, [first, second], timeout=15))

    def test_simultaneous_sends_have_one_pending_pair(self):
        responses = self.race(
            lambda: send(client_for(self.a), handle="jacob"),
            lambda: send(client_for(self.b), handle="tony"),
        )
        self.assertCountEqual([r.status_code for r in responses], [200, 201])
        self.assertCountEqual([r.json()["state"] for r in responses], ["received", "sent"])
        self.assertIsNone(Friendship.objects.get().accepted_at)

    def test_two_accepts_on_one_link_have_one_winner(self):
        _, token = service.create_link(self.a.pk)
        b, _ = service.send(self.b.pk, token=token)
        c, _ = service.send(self.c.pk, token=token)
        responses = self.race(
            lambda: action(client_for(self.a), b.pk, "accept"),
            lambda: action(client_for(self.a), c.pk, "accept"),
        )
        self.assertCountEqual([r.status_code for r in responses], [200, 404])
        self.assertIsNotNone(Friendship.objects.get().accepted_at)
        self.assertFalse(FriendLink.objects.exists())

    def test_block_always_wins_against_accept(self):
        row, _ = service.send(self.b.pk, handle="tony")
        blocked, accepted = self.race(
            lambda: client_for(self.b).post(
                ROOT + "blocks/", {"connection_id": str(row.pk)}, format="json"
            ),
            lambda: action(client_for(self.a), row.pk, "accept"),
        )
        self.assertEqual(blocked.status_code, 201)
        self.assertIn(accepted.status_code, [200, 404])
        self.assertFalse(Friendship.objects.exists())
        self.assertEqual(FriendBlock.objects.get().owner_id, self.b.pk)

    def test_link_revocation_and_acceptance_cannot_both_succeed(self):
        link, token = service.create_link(self.a.pk)
        row, _ = service.send(self.b.pk, token=token)
        revoked, accepted = self.race(
            lambda: client_for(self.a).delete(f"{ROOT}links/{link.pk}/"),
            lambda: action(client_for(self.a), row.pk, "accept"),
        )
        self.assertIn((revoked.status_code, accepted.status_code), [(204, 404), (404, 200)])
        self.assertFalse(FriendLink.objects.exists())
        self.assertFalse(Friendship.objects.filter(accepted_at=None).exists())
        self.assertEqual(Friendship.objects.exists(), accepted.status_code == 200)
