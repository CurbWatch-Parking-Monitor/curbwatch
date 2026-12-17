from django.test import SimpleTestCase

from core.snapshots import prepare

from .test_api import fixture


class ColoradoStreetMaps(SimpleTestCase):
    def test_streets_cannot_include_ticket_or_sweeping_data(self):
        data = fixture() | dict(
            version=4, weeks=0, categories=[], city="Boulder, CO", timeZone="America/Denver"
        )
        blocks = data["streets"][0]["blocks"]
        blocks.pop(0)
        values, _ = prepare("us-co-boulder", data)
        self.assertEqual(values["summary"]["granularity"], "streets")
        for extra in [
            dict(tickets=0),
            dict(sweeping="Monday"),
            dict(weekdays=[0] * 7),
            dict(slots=[]),
        ]:
            with self.assertRaises(ValueError):
                prepare(
                    "us-co-boulder",
                    data | {"streets": [dict(name="A", blocks=[blocks[0] | extra])]},
                )
