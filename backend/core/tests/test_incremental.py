"""Incremental public imports. All municipal inputs are synthetic."""

import uuid
from datetime import date, datetime, timedelta
from unittest.mock import Mock, patch

from django.test import SimpleTestCase, TestCase

from core.archive import synchronize
from core.import_errors import ImportValidationError
from core.models import ActivitySlice, City, PublicViolation
from core.providers import dc_source, nyc_source, syracuse
from core.providers import new_york_city as nyc
from core.providers import washington_dc as dc
from core.providers.rollups import Activity
from core.snapshots import prepare, publish

from .test_api import CODE, fixture
from .test_archive import feature, mock_feed, records
from .test_dc import MONTH, streets, ticket
from .test_nyc import END, ISSUE, ROAD, START

DAY = timedelta(days=1)


class Rollups(SimpleTestCase):
    def test_every_weekday_matches_direct_masks_counts_and_weighted_fines(self):
        for offset in range(7):
            end = END + offset * DAY
            first = end - 363 * DAY
            merged = Activity(end)
            direct = Activity(end)
            while first <= end:
                last = min(dc_source.month_end(first), end)
                piece = Activity(last)
                for i in range((last - first).days + 1):
                    day = first + i * DAY
                    for result in (piece, direct):
                        result.add(1, day, i % 24, i % 3, i if i % 2 else None)
                        result.add(1, day, i % 24, 1, 50)
                merged.include(piece.encode())
                first = last + DAY
            self.assertEqual(merged.blocks, direct.blocks)

    def test_syracuse_filters_both_count_and_membership(self):
        row = feature(8, "2026-02-02", "Paid")
        with patch.object(
            syracuse,
            "request",
            side_effect=[
                {"count": 1},
                {"objectIds": [8]},
                {"features": [row]},
                {"editingInfo": {"dataLastEditDate": 5}},
            ],
        ) as request:
            self.assertEqual(list(syracuse.fetch_tickets(date(2026, 1, 27), 5)), [row])
            for call in request.call_args_list[:2]:
                self.assertEqual(
                    call.kwargs["where"],
                    "issued_date >= TIMESTAMP '2026-01-27 00:00:00' OR issued_date IS NULL",
                )

    def test_syracuse_historical_layer_uses_its_own_object_id_and_year(self):
        row = feature(8, "2007-02-02", "Paid")
        row["attributes"]["ObjectID"] = row["attributes"].pop("ObjectId")
        with patch.object(
            syracuse,
            "request",
            side_effect=[
                {"count": 1},
                {"objectIds": [8]},
                {"features": [row]},
                {"editingInfo": {"dataLastEditDate": 5}},
            ],
        ) as request:
            self.assertEqual(list(syracuse.fetch_year(2007, 5)), [row])
            self.assertEqual(request.call_args_list[0].args[0], syracuse.HISTORICAL + "/query")
            self.assertEqual(
                request.call_args_list[0].kwargs["where"],
                "issued_date >= TIMESTAMP '2007-01-01 00:00:00' AND issued_date < TIMESTAMP '2008-01-01 00:00:00'",
            )
            request.assert_called_with(syracuse.HISTORICAL)

    def test_nyc_includes_early_and_undated_rows(self):
        early = "2012-01-01"
        expected = {early: 1, "": 1}
        with (
            patch.object(
                nyc_source,
                "query",
                return_value=[{"issue_date": early, "n": 1}, {"n": 1}],
            ),
            patch.object(
                nyc_source,
                "view",
                return_value={"columns": [{"cachedContents": {"count": "2", "null": "1"}}]},
            ),
            patch.object(nyc_source, "count", side_effect=AssertionError("redundant count")),
            patch.object(nyc_source, "extract") as download,
            patch.object(
                nyc_source,
                "verified_rows",
                return_value=[("1", early, *ISSUE[2:], "00127"), ("2", "", *ISSUE[2:], "00127")],
            ),
        ):
            inventory = nyc_source.inventory("a", nyc_source.FIRST_MONTH, END)
            self.assertEqual(inventory, expected)
            rows = list(
                nyc_source.read_issues("a", 1, date.min, nyc_source.FIRST_MONTH - DAY, inventory)
            )
            self.assertIn("IS NULL", download.call_args.args[2])
            self.assertEqual([nyc.identify(r)[1] for r in rows], [date(2012, 1, 1), None])

    def test_full_inventory_validates_total_before_excluding_future_rows(self):
        with (
            patch.object(
                nyc_source, "query", return_value=[{"n": 1}, {"issue_date": "2027-01-01", "n": 10}]
            ) as query,
            patch.object(nyc_source, "view", return_value={"columns": []}),
            patch.object(nyc_source, "count", return_value=11) as count,
        ):
            self.assertEqual(nyc_source.inventory("a", nyc_source.FIRST_MONTH, END), {"": 1})
            self.assertNotIn("$where", query.call_args.kwargs)
            self.assertEqual(query.call_args.kwargs["$order"], "issue_date")
            count.return_value = 12
            with self.assertRaisesRegex(ValueError, "inventory"):
                nyc_source.inventory("a", nyc_source.FIRST_MONTH, END)

    def test_dc_slices_require_stable_contents_and_complete_dates(self):
        first = [ticket(1, MONTH), ticket(2, MONTH + DAY)]
        with (
            patch.object(dc_source, "membership", return_value=[1, 2]),
            patch.object(dc_source, "request", return_value={"count": 2}),
            patch.object(
                dc_source, "records", side_effect=[first, first, first, first[::-1], first]
            ) as records,
        ):
            self.assertEqual(list(dc_source.ticket_days("layer", MONTH, MONTH + DAY)), first)
            self.assertIn("2026-10-03 00:00:00", records.call_args.kwargs["where"])
            with self.assertRaisesRegex(ValueError, "contents"):
                list(dc_source.ticket_days("layer", MONTH, MONTH + DAY))
            with self.assertRaisesRegex(ValueError, "Incomplete"):
                list(dc_source.ticket_days("layer", MONTH, MONTH + 2 * DAY))

    def test_nyc_rejects_wrong_dates_even_when_total_matches(self):
        path = Mock()
        with (
            patch.object(nyc_source, "extract", return_value=path),
            patch.object(nyc_source, "verified_rows", return_value=[(*ISSUE, "00127")]),
            self.assertRaisesRegex(ValueError, "daily inventory"),
        ):
            list(nyc_source.read_issues("a", 1, START, END, {str(END - DAY): 1}))
        path.unlink.assert_called_once()


class FirstImport(TestCase):
    def setUp(self):
        self.enterContext(patch.object(dc_source, "status_revision", return_value=1))
        self.clock = self.enterContext(patch("core.public_imports.datetime"))
        self.clock.now.return_value = datetime(2026, 5, 26)

    def test_syracuse_finishes_every_year_then_only_checks_the_current_feed(self):
        publish(CODE, prepare(CODE, fixture()))
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)
        seed = City.objects.get().revision
        with (
            mock_feed(),
            patch.object(syracuse, "HISTORICAL_YEARS", range(2007, 2023)),
            patch.object(
                syracuse,
                "fetch_year",
                side_effect=lambda y, v: [feature(y, f"{y}-06-10", "Paid")],
            ) as fetch,
        ):
            self.assertTrue(synchronize(CODE, claim=claim)["pending"])
            city = City.objects.get()
            self.assertEqual(city.revision, seed)
            self.assertIsNone(city.last_success)
            syracuse.fetch_tickets.assert_not_called()
            result = synchronize(CODE)
            self.assertEqual(result["history"]["published"], 25)
            self.assertEqual(result["tickets"], 5)
            self.assertEqual(synchronize(CODE), result)
            syracuse.fetch_tickets.assert_called_once_with(None, 1, corrections=[])
            syracuse.revision.side_effect = lambda layer=syracuse.TICKETS: (
                1 if layer == syracuse.HISTORICAL else 2
            )
            syracuse.fetch_tickets.return_value = records()[7:]
            self.assertEqual(synchronize(CODE)["history"]["published"], 25)
            syracuse.fetch_tickets.assert_called_with(date(2026, 1, 27), 2, corrections=[])
            self.assertEqual([c.args[0] for c in fetch.call_args_list], list(range(2007, 2023)))

    def test_dc_resumes_from_oldest_missing_month_then_downloads_only_a_change(self):
        self.clock.now.return_value = datetime(2026, 12, 15)
        publish(dc.CODE, prepare(dc.CODE, fixture() | {"city": "Washington, DC"}))
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)
        layers = {date(2009, 1, 1): ("first", None), date(2009, 2, 1): ("second", 4)}
        month = MONTH
        for _ in range(13):
            layers[month] = (str(month), 4)
            month = dc_source.previous(month)

        def fetch_rows(batch, *, fresh):
            return [
                ticket(i, day, TICKET_NUMBER=f"{day}-{i}") for day in batch for i in dc.QUADRANTS
            ]

        with (
            patch.object(dc_source, "months", return_value=layers) as listing,
            patch.object(dc_source, "layer_count", return_value=4) as count,
            patch.object(dc, "fetch_streets", side_effect=streets) as roads,
            patch.object(dc, "fetch_tickets", side_effect=fetch_rows) as fetch,
        ):
            self.assertTrue(synchronize(dc.CODE, claim=claim)["pending"])
            self.assertEqual(list(fetch.call_args.args[0]), [date(2009, 1, 1)])
            count.assert_called_once_with("first")
            self.assertIsNone(City.objects.get().last_success)
            roads.assert_not_called()
            summary = synchronize(dc.CODE)
            self.assertEqual(listing.call_count, 1)
            self.assertEqual(listing.call_args.args[1], date(2009, 1, 1))
            self.assertEqual(summary["history"]["published"], 60)
            self.assertEqual(
                [day for call in fetch.call_args_list for day in call.args[0]].count(
                    date(2009, 1, 1)
                ),
                1,
            )
            fetch.reset_mock()
            self.assertEqual(synchronize(dc.CODE), summary)
            self.assertEqual(listing.call_args.args[1], date(2026, 8, 18))
            count.assert_called_once_with("first")
            fetch.assert_not_called()
            layers[MONTH] = ("changed", 4)
            self.assertEqual(synchronize(dc.CODE)["history"]["published"], 60)
            fetch.assert_called_once_with({MONTH: ("changed", 4)}, fresh=True)


class SyracuseIncremental(TestCase):
    def setUp(self):
        self.clock = self.enterContext(patch("core.public_imports.datetime"))
        self.clock.now.return_value = datetime(2026, 5, 26)
        publish(CODE, prepare(CODE, fixture()))
        with mock_feed():
            synchronize(CODE)

    def test_null_preserves_outcomes_and_accepts_late_new_and_undated_tickets(self):
        City.objects.update(ticket_status_lookback_days=None)
        before = PublicViolation.objects.get(ticket_number="TEST-8")
        rows = [
            feature(1, "2023-01-01", "Cancelled"),
            feature(11, "2023-01-15", "Paid"),
            feature(8, "2026-02-02", "Paid"),
            feature(9, None, "Paid"),
            feature(12, "2026-02-03", "Issued"),
        ]
        with mock_feed(rows, version=2):
            syracuse.older_counts.return_value[date(2023, 1, 1)] = 2
            synchronize(CODE)
            self.assertEqual(syracuse.fetch_tickets.call_args.args[0], date(2026, 2, 2))
        statuses = dict(PublicViolation.objects.values_list("ticket_number", "status"))
        self.assertEqual(statuses["TEST-1"], "Paid")
        self.assertEqual(statuses["TEST-8"], "Issued")
        self.assertIsNone(statuses["TEST-9"])
        self.assertEqual(statuses["TEST-11"], "Paid")
        self.assertEqual(statuses["TEST-12"], "Issued")
        after = PublicViolation.objects.get(pk=before.pk)
        self.assertEqual((after.feature, after.updated_at), (before.feature, before.updated_at))
        self.assertIsNone(City.objects.get().ticket_status_lookback_days)

    def test_inclusive_boundary_and_outage_do_not_truncate_discovery(self):
        self.assertEqual(City.objects.get().ticket_status_lookback_days, 120)
        self.clock.now.return_value = datetime(2026, 6, 1)
        with mock_feed([feature(8, "2026-02-02", "Paid"), records()[-1]], version=2):
            synchronize(CODE)
        self.assertEqual(PublicViolation.objects.get(ticket_number="TEST-8").status, "Paid")
        self.clock.now.return_value = datetime(2026, 7, 1)
        with mock_feed(
            [
                feature(8, "2026-02-02", "Cancelled"),
                feature(10, "2026-02-05", "Issued"),
                feature(11, "2026-06-30", "Paid"),
                records()[-1],
            ],
            version=3,
        ):
            synchronize(CODE)
            self.assertEqual(syracuse.fetch_tickets.call_args.args[0], date(2026, 2, 2))
        self.assertEqual(PublicViolation.objects.get(ticket_number="TEST-8").status, "Paid")
        self.assertEqual(PublicViolation.objects.get(ticket_number="TEST-10").status, "Issued")
        self.assertEqual(PublicViolation.objects.get(ticket_number="TEST-11").status, "Paid")

    def test_noop_does_not_fetch_or_rebuild(self):
        city = City.objects.get()
        with mock_feed():
            self.assertEqual(synchronize(CODE), city.summary)
            syracuse.fetch_tickets.assert_not_called()
            syracuse.fetch_streets.assert_not_called()
        self.assertEqual(City.objects.get().revision, city.revision)

    def test_catchup_withdrawal_and_cross_month_move(self):
        old = PublicViolation.objects.get(ticket_number="TEST-2")
        untouched = PublicViolation.objects.get(ticket_number="TEST-1")
        # TEST-8 disappears within the overlap. TEST-2 moves into it from an older day.
        rows = [
            feature(2, "2026-02-02", "Paid"),
            feature(10, "2026-02-04", "Issued"),
            records()[-1],
        ]
        with (
            mock_feed(rows, version=2),
            patch.object(syracuse, "summarize", wraps=syracuse.summarize) as roll,
        ):
            result = synchronize(CODE)
            syracuse.fetch_tickets.assert_called_once_with(date(2026, 1, 27), 2, corrections=[])
            self.assertLessEqual(roll.call_count, 3)
        old.refresh_from_db()
        self.assertEqual(str(old.issued_on), "2026-02-02")
        self.assertEqual(old.status, "Paid")
        self.assertEqual(
            PublicViolation.objects.get(pk=untouched.pk).updated_at, untouched.updated_at
        )
        self.assertFalse(PublicViolation.objects.get(ticket_number="TEST-8").in_feed)
        self.assertEqual(result["history"]["retained"], 10)
        self.assertEqual(result["history"]["published"], 9)
        self.assertEqual(result["tickets"], 5)
        self.assertEqual(City.objects.get().archive_state["through"], "2026-02-04")

    def test_older_count_change_refetches_only_that_month_and_the_tail(self):
        rows = [records()[0], feature(11, "2023-01-15", "Paid"), *records()[7:]]
        with mock_feed(rows, version=2):
            syracuse.older_counts.return_value[date(2023, 1, 1)] = 2
            result = synchronize(CODE)
            self.assertEqual(
                syracuse.fetch_tickets.call_args.kwargs["corrections"],
                [(date(2023, 1, 1), date(2023, 1, 31))],
            )
        self.assertEqual(result["history"]["published"], 10)
        self.assertEqual(result["tickets"], 5)

    def test_interrupted_download_does_not_advance_and_retries_from_same_day(self):
        def interrupted():
            yield records()[7]
            raise RuntimeError("Source changed during download")

        state = City.objects.get().archive_state
        with mock_feed(interrupted(), version=2), self.assertRaisesRegex(RuntimeError, "changed"):
            synchronize(CODE)
        self.assertEqual(City.objects.get().archive_state, state)
        with mock_feed(records()[7:], version=2):
            synchronize(CODE)
            syracuse.fetch_tickets.assert_called_once_with(date(2026, 1, 27), 2, corrections=[])
        self.assertEqual(City.objects.get().archive_state["version"], 2)

    def test_bad_scope_cannot_advance_progress_or_discard_the_archive(self):
        state = City.objects.get().archive_state
        with mock_feed([records()[0]], version=2), self.assertRaisesRegex(ValueError, "outside"):
            synchronize(CODE)
        self.assertEqual(City.objects.get().archive_state, state)
        self.assertEqual(PublicViolation.objects.filter(in_feed=True).count(), 9)

    def test_withdrawal_outside_the_overlap_requires_full_reconciliation(self):
        with mock_feed(records()[7:], version=2):
            synchronize(CODE)
        self.assertTrue(PublicViolation.objects.get(ticket_number="TEST-3").in_feed)
        with mock_feed([r for i, r in enumerate(records()) if i != 2], version=2):
            synchronize(CODE, full=True)
        self.assertFalse(PublicViolation.objects.get(ticket_number="TEST-3").in_feed)


class DCIncremental(TestCase):
    def setUp(self):
        self.revision = self.enterContext(
            patch.object(dc_source, "status_revision", return_value=1)
        )
        self.clock = self.enterContext(patch("core.public_imports.datetime"))
        self.clock.now.return_value = datetime(2026, 12, 15)

    def test_status_change_with_stable_month_count_and_partial_window(self):
        publish(dc.CODE, prepare(dc.CODE, fixture() | {"city": "Washington, DC"}))
        # Oct 30 and 31 are the only published dates inside this window.
        City.objects.update(ticket_status_lookback_days=47)
        data = [ticket(i, MONTH.replace(day=27 + i)) for i in dc.QUADRANTS]
        with (
            patch.object(dc_source, "months", return_value={MONTH: ("october", 4)}),
            patch.object(dc, "fetch_streets", side_effect=streets),
            patch.object(dc, "fetch_tickets", return_value=data) as full_layer,
            patch.object(
                dc_source,
                "ticket_days",
                return_value=[
                    ticket(i, MONTH.replace(day=27 + i), DISPOSITION_DESC="Pending") for i in (3, 4)
                ],
            ) as read,
        ):
            synchronize(dc.CODE)
            synchronize(dc.CODE)
            read.assert_not_called()
            self.revision.return_value = 2
            synchronize(dc.CODE)
            read.assert_called_once_with("october", date(2026, 10, 30), date(2026, 10, 31))
            self.assertEqual(PublicViolation.objects.filter(status="Pending").count(), 2)
            self.assertEqual(full_layer.call_count, 1)
            self.revision.reset_mock()
            City.objects.update(ticket_status_lookback_days=None)
            synchronize(dc.CODE)
            self.revision.assert_not_called()

    @patch("core.public_imports.BATCH_ROWS", 20)
    def test_dc_partial_month_retries_without_retiring_other_dates(self):
        publish(dc.CODE, prepare(dc.CODE, fixture() | {"city": "Washington, DC"}))
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)

        def fetch(url, first, last):
            return [
                ticket(day % 4 + 1, MONTH.replace(day=day), TICKET_NUMBER=str(day))
                for day in range(first.day, last.day + 1)
            ]

        with (
            patch.object(dc_source, "months", return_value={MONTH: ("layer", 31)}),
            patch.object(dc_source, "ticket_days", side_effect=fetch) as read,
            patch.object(dc, "fetch_streets", side_effect=streets),
        ):
            self.assertTrue(synchronize(dc.CODE, claim=claim, full=True)["pending"])
            self.assertEqual(PublicViolation.objects.count(), 3)
            self.assertNotIn(str(MONTH), City.objects.get().archive_state["months"])
            with (
                patch.object(dc_source, "ticket_days", side_effect=TimeoutError),
                self.assertRaises(TimeoutError),
            ):
                synchronize(dc.CODE, full=True)
            self.assertEqual(synchronize(dc.CODE, full=True)["history"]["published"], 31)
            self.assertEqual(read.call_args_list[1].args[1], MONTH + 3 * DAY)
            self.assertEqual(City.objects.get().archive_state["months"][str(MONTH)], ["layer", 31])

    def test_changed_month_only_and_archive_survives_window_advance(self):
        publish(dc.CODE, prepare(dc.CODE, fixture() | {"city": "Washington, DC"}))
        old = date(2025, 10, 1)
        layers = {MONTH: ("october", 4), old: ("old", 1)}
        with (
            patch.object(dc_source, "months", return_value=layers),
            patch.object(dc, "fetch_streets", side_effect=streets) as roads,
            patch.object(
                dc,
                "fetch_tickets",
                return_value=[ticket(i) for i in dc.QUADRANTS]
                + [ticket(1, old, TICKET_NUMBER="old")],
            ) as fetch,
        ):
            synchronize(dc.CODE)
            synchronize(dc.CODE)
            self.assertEqual((fetch.call_count, roads.call_count), (1, 1))
            november = date(2026, 11, 1)
            layers[november] = ("november", 1)
            fetch.return_value = [ticket(1, november, TICKET_NUMBER="new")]
            result = synchronize(dc.CODE)
            fetch.assert_called_with({november: ("november", 1)}, fresh=True)
            self.assertTrue(PublicViolation.objects.get(ticket_number="old").in_feed)
            self.assertEqual(result["history"]["retained"], 6)
            self.assertEqual(result["tickets"], 5)
            layers[november] = ("november", 2)
            fetch.return_value = [ticket(1, november, TICKET_NUMBER=k) for k in ("new", "late")]
            self.assertEqual(synchronize(dc.CODE)["tickets"], 6)
            fetch.assert_called_with({november: ("november", 2)}, fresh=True)


class NYCIncremental(TestCase):
    def setUp(self):
        publish(nyc.CODE, prepare(nyc.CODE, fixture() | {"city": "New York City, NY"}))
        self.versions = {nyc_source.STREETS: 1, "issues": 1, "next": 1}
        self.counts = {"issues": {str(START + i * DAY): 5000 for i in range(364)}, "next": {}}
        self.enterContext(
            patch.object(
                nyc_source, "release", side_effect=lambda today: (START, END, self.versions.copy())
            )
        )
        self.enterContext(
            patch.object(nyc_source, "versions", side_effect=lambda ds: self.versions.copy())
        )
        self.enterContext(patch.object(nyc_source, "fiscal_file", return_value="issues"))
        self.inventory = self.enterContext(
            patch.object(
                nyc_source, "inventory", side_effect=lambda ds, *args: self.counts[ds].copy()
            )
        )
        self.enterContext(patch.object(nyc_source, "extract", return_value="roads"))
        self.enterContext(patch.object(nyc_source, "count", return_value=1))
        self.enterContext(patch.object(nyc_source, "verified_rows", return_value=[ROAD]))
        self.enterContext(patch.object(nyc, "validate_release"))
        self.read = self.enterContext(
            patch.object(nyc_source, "read_issues", side_effect=self.issues)
        )

    def issues(self, dataset, version, start, end, counts):
        for key in counts:
            day = date.fromisoformat(key) if key else date.min
            if start <= day <= end:
                yield ("1" + key.replace("-", "") + str(int(dataset == "next")), key, *ISSUE[2:])
                yield ("2" + key.replace("-", ""), key, "36", *ISSUE[3:])

    def test_first_sync_discovers_every_fiscal_file_including_pre_collection_records(
        self,
    ):
        oldest = nyc_source.FISCAL[2014]
        self.versions[oldest] = 1
        self.counts[oldest] = {"2013-07-01": 1, "2012-01-01": 1, "": 1}
        with (
            patch.object(
                nyc_source,
                "fiscal_file",
                side_effect=lambda y: oldest if y == 2014 else "issues",
            ) as fiscal,
            patch.object(
                nyc_source,
                "release",
                return_value=(
                    START,
                    END,
                    {nyc_source.STREETS: 1, "issues": 1, "next": 1},
                ),
            ),
        ):
            result = synchronize(nyc.CODE)
            self.assertIn(2014, [c.args[0] for c in fiscal.call_args_list])
            self.assertEqual(result["history"]["retained"], 367)
            self.assertEqual(result["tickets"], 364)
            self.assertTrue(PublicViolation.objects.filter(issued_on=None).exists())
            self.assertEqual(result["history"]["first_issued"], "2012-01-01")
            self.assertEqual(self.inventory.call_count, 3)
            self.read.reset_mock()
            self.assertEqual(synchronize(nyc.CODE), result)
            self.read.assert_not_called()

    def test_quiet_days_resume_completed_inventory_and_recount_each_contributing_file(self):
        self.versions.update({"a": 1, "b": 1})
        self.counts.update({"a": {}, "b": {}})
        self.counts["issues"].update({"2026-01-25": 3451, "2026-01-26": 4131, "2026-02-23": 2407})
        self.counts["next"].update({"2026-01-25": 3, "2026-01-26": 3, "2026-02-23": 1})
        plan = dict(versions=self.versions, target=self.counts, end=str(END), through=str(END))
        claim = str(uuid.uuid4())
        City.objects.update(
            lease=claim, failures=6, archive_state=dict(nyc_inventory=plan, full=True, pending=True)
        )

        def recount(dataset, where):
            return self.counts[dataset][where.split("'")[1]]

        with patch.object(nyc_source, "count", side_effect=recount) as count:
            self.assertTrue(synchronize(nyc.CODE, claim=claim, full=True)["pending"])
            self.assertEqual(count.call_count, 6)
            day = date(2026, 1, 25)
            count.assert_any_call("issues", nyc_source.period(day, day))
            count.assert_any_call("next", nyc_source.period(day, day))
            next_claim = str(uuid.uuid4())
            City.objects.update(lease=next_claim)
            self.assertTrue(synchronize(nyc.CODE, claim=next_claim, full=True)["pending"])
        self.inventory.assert_not_called()
        city = City.objects.get()
        self.assertEqual(city.failures, 0)
        self.assertNotIn("nyc_inventory", city.archive_state)
        self.assertTrue(city.archive_state["remaining_dates"])

    def test_missing_and_inconsistent_days_stop_before_writing(self):
        key = "2026-02-23"
        del self.counts["issues"][key]
        with self.assertRaisesRegex(ImportValidationError, "Missing NYC issue day 2026-02-23"):
            synchronize(nyc.CODE)
        self.counts["next"][key] = 1
        with self.assertRaisesRegex(ImportValidationError, "Missing NYC 2026-02-23 in FY2026"):
            synchronize(nyc.CODE)
        self.counts["issues"][key] = 2407
        with (
            patch.object(nyc_source, "count", side_effect=[2407, 2]),
            self.assertRaisesRegex(ImportValidationError, "2026-02-23 .*inventory 1, source 2"),
        ):
            synchronize(nyc.CODE)
        self.read.assert_not_called()
        self.assertFalse(City.objects.get().archive_state)
        self.assertFalse(PublicViolation.objects.exists())

    def test_previous_map_only_checkpoint_cannot_skip_history(self):
        synchronize(nyc.CODE)
        city = City.objects.get()
        del city.archive_state["history_origin"]
        city.save(update_fields=["archive_state"])
        self.counts["issues"]["2013-07-01"] = 1
        self.read.reset_mock()
        self.assertEqual(synchronize(nyc.CODE)["history"]["published"], 365)
        self.assertEqual({c.args[2] for c in self.read.call_args_list}, {date(2013, 7, 1)})

    def test_overlap_prefers_newer_fiscal_file_and_rejects_conflicts_within_one(self):
        self.counts["issues"][""] = self.counts["next"][""] = 1
        self.versions = {nyc_source.STREETS: 1, "next": 1, "issues": 1}
        old = (ISSUE[0], "", "21", *ISSUE[3:])
        new = (ISSUE[0], "", "40", *ISSUE[3:])
        self.read.side_effect = lambda dataset, *_: [new] if dataset == "next" else [old, new]
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)
        with patch.object(
            nyc_source, "fiscal_file", side_effect=lambda y: "next" if y >= 2026 else "issues"
        ):
            with self.assertRaisesRegex(ImportValidationError, "Conflicting NYC summons"):
                synchronize(nyc.CODE, claim=claim)
            self.assertFalse(PublicViolation.objects.exists())
            self.read.side_effect = lambda dataset, *_: [new] if dataset == "next" else [old]
            result = synchronize(nyc.CODE, claim=claim)
        self.assertEqual(result["batch"], "undated")
        self.assertEqual(PublicViolation.objects.get().feature, list(new))
        self.assertEqual(City.objects.get().archive_state["counts"]["issues"][""], 1)
        self.assertEqual(City.objects.get().archive_state["counts"]["next"][""], 1)

    def test_identical_dated_repeats_validate_raw_volume_but_stage_one_summons(self):
        self.counts["issues"]["1988-12-21"] = 2
        row = (ISSUE[0], "1988-12-21", *ISSUE[2:])
        self.read.side_effect = lambda dataset, *_: [row, row] if dataset == "issues" else []
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)
        result = synchronize(nyc.CODE, claim=claim)
        self.assertTrue(result["pending"])
        self.assertEqual(PublicViolation.objects.get().feature, list(row))
        self.assertEqual(City.objects.get().archive_state["counts"]["issues"]["1988-12-21"], 2)

    def test_fiscal_inventories_checkpoint_and_full_replay_revisits_unchanged_dates(self):
        self.versions.update({"a": 1, "b": 1})
        self.counts.update({"a": {}, "b": {}})
        synchronize(nyc.CODE)
        self.inventory.reset_mock()
        self.read.reset_mock()
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)
        self.assertTrue(synchronize(nyc.CODE, claim=claim, full=True)["pending"])
        self.assertEqual(self.inventory.call_count, 1)
        self.read.assert_not_called()
        self.assertEqual(synchronize(nyc.CODE, full=True)["tickets"], 364)
        self.assertEqual(self.inventory.call_count, 4)
        self.assertEqual(self.read.call_args_list[0].args[2], START)
        self.assertLessEqual(
            max((c.args[3] - c.args[2]).days for c in self.read.call_args_list), 11
        )
        self.assertNotIn("nyc_inventory", City.objects.get().archive_state)

    def test_resume_and_late_fiscal_posting(self):
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)
        seed = City.objects.get().revision
        self.assertTrue(synchronize(nyc.CODE, claim=claim)["pending"])
        self.assertEqual(City.objects.get().revision, seed)
        # No partial month is published or cached as a complete activity slice.
        self.assertEqual(ActivitySlice.objects.count(), 0)
        self.assertIsNone(City.objects.get().last_success)
        count = PublicViolation.objects.count()
        self.assertGreater(count, 0)
        self.assertLess(count, 32)
        self.read.reset_mock()
        first = synchronize(nyc.CODE)
        self.assertGreater(self.read.call_args_list[0].args[2], START)
        self.assertEqual(self.inventory.call_count, 2)
        self.assertEqual(first["tickets"], 364)
        self.assertEqual(PublicViolation.objects.count(), 364)
        self.assertEqual(ActivitySlice.objects.count(), 12)
        self.assertNotIn(b"1200P", bytes(City.objects.get().snapshot))
        self.read.reset_mock()
        self.assertEqual(synchronize(nyc.CODE), first)
        self.read.assert_not_called()
        late = START + 45 * DAY
        self.counts["next"][str(late)] = 1
        self.versions["next"] += 1
        with patch.object(nyc, "summarize", wraps=nyc.summarize) as roll:
            result = synchronize(nyc.CODE)
            self.assertEqual(roll.call_count, 1)
        self.assertEqual(result["tickets"], 365)
        self.assertEqual(result["history"]["retained"], 365)
        self.assertEqual({c.args[2:4] for c in self.read.call_args_list}, {(late, late)})
        self.assertEqual({c.args[0] for c in self.read.call_args_list}, {"issues", "next"})
        self.assertEqual(PublicViolation.objects.filter(in_feed=True).count(), 365)

    def test_historic_backfill_retains_the_published_map(self):
        synchronize(nyc.CODE)
        first = City.objects.get()
        earlier = date(2025, 9, 1)
        self.counts["issues"][str(earlier)] = 1
        with patch.object(nyc, "summarize", wraps=nyc.summarize) as roll:
            summary = synchronize(nyc.CODE, since=earlier)
            roll.assert_not_called()
        current = City.objects.get()
        self.assertEqual(current.revision, first.revision)
        self.assertEqual(current.summary, summary)
        self.assertEqual(summary["tickets"], 364)
        self.assertEqual(summary["history"]["retained"], 365)
        self.assertTrue(PublicViolation.objects.filter(issued_on=earlier).exists())

    def test_failed_batch_will_be_retried_and_previous_coverage_survives(self):
        self.read.side_effect = ValueError("broken export")
        with self.assertRaisesRegex(ValueError, "broken export"):
            synchronize(nyc.CODE)
        self.assertFalse(City.objects.get().archive_state)
        self.assertFalse(PublicViolation.objects.exists())
