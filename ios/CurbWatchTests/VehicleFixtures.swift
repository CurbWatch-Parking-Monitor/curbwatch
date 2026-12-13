import Foundation
@testable import CurbWatch

// Generated from research/fixtures by model-tools/gen_fixtures.py: do not edit by hand.
// Byte for byte what the backend's simulation and tests produce, so the parser tests read
// exactly what the Python code read. No bundle resources are needed.

enum VehicleFixtures {
    static func text(_ name: String) -> String {
        guard let text = files[name] else { fatalError("No fixture \(name)") }
        return text
    }

    static func data(_ name: String) -> Data { Data(text(name).utf8) }

    static func json(_ name: String) throws -> JSONValue { try JSONValue(jsonData: data(name)) }

    static let files: [String: String] = [
        "derived_cents_cases.json": ##"""
[
  {
    "input": {
      "$numberDecimal": "25.00"
    },
    "output": 2500
  },
  {
    "input": {
      "$numberDecimal": "0.00"
    },
    "output": 0
  },
  {
    "input": {
      "$numberDecimal": "15"
    },
    "output": 1500
  },
  {
    "input": {
      "$numberInt": "25"
    },
    "output": 2500
  },
  {
    "input": {
      "$numberDecimal": "12.345"
    },
    "output": 1234
  },
  {
    "input": {
      "$numberDecimal": "0.005"
    },
    "output": 0
  },
  {
    "input": {
      "$numberDecimal": "0.015"
    },
    "output": 2
  },
  {
    "input": {
      "$numberDecimal": "0.025"
    },
    "output": 2
  },
  {
    "input": {
      "$numberDecimal": "-5.00"
    },
    "output": -500
  },
  {
    "input": {
      "$numberDouble": "25.0"
    },
    "output": 0
  },
  {
    "input": {},
    "output": 0
  },
  {
    "input": "25",
    "output": 2500
  },
  {
    "input": "25.5",
    "output": 2550
  },
  {
    "input": " 25 ",
    "output": 2500
  },
  {
    "input": "1e2",
    "output": 10000
  },
  {
    "input": 25,
    "output": 2500
  },
  {
    "input": 25.5,
    "output": 2550
  },
  {
    "input": 0.1,
    "output": 10
  },
  {
    "input": 0,
    "output": 0
  },
  {
    "input": null,
    "output": 0
  },
  {
    "input": "",
    "output": 0
  },
  {
    "input": "abc",
    "error": "The portal returned an invalid monetary amount"
  },
  {
    "input": "$25.00",
    "error": "The portal returned an invalid monetary amount"
  },
  {
    "input": "1,000.00",
    "error": "The portal returned an invalid monetary amount"
  },
  {
    "input": "NaN",
    "error": "The portal returned an invalid monetary amount"
  },
  {
    "input": "Infinity",
    "error": "The portal returned an invalid monetary amount"
  },
  {
    "input": true,
    "error": "The portal returned an invalid monetary amount"
  },
  {
    "input": false,
    "output": 0
  }
]

"""##,
        "derived_description_cases.json": ##"""
[
  {
    "case": "violation_type_display_text",
    "input": {
      "ticket_number": "X1",
      "violation": {
        "type": {
          "display_text": "Parking violation"
        }
      }
    },
    "description": "Parking violation",
    "fine_cents": 0
  },
  {
    "case": "violation_own_display_text_beats_type",
    "input": {
      "ticket_number": "X1",
      "violation": {
        "display_text": "OWN",
        "type": {
          "display_text": "TYPE"
        }
      }
    },
    "description": "OWN",
    "fine_cents": 0
  },
  {
    "case": "violations_deduped_in_order",
    "input": {
      "ticket_number": "X1",
      "violations": [
        {
          "type": {
            "display_text": "B"
          }
        },
        {
          "type": {
            "display_text": "A"
          }
        },
        {
          "display_text": "B"
        }
      ]
    },
    "description": "B; A",
    "fine_cents": 0
  },
  {
    "case": "violations_empty_text_dropped",
    "input": {
      "ticket_number": "X1",
      "violations": [
        {
          "type": {}
        },
        {
          "display_text": ""
        },
        {
          "display_text": "C"
        }
      ]
    },
    "description": "C",
    "fine_cents": 0
  },
  {
    "case": "no_violation_fallback",
    "input": {
      "ticket_number": "X1"
    },
    "description": "Parking violation",
    "fine_cents": 0
  },
  {
    "case": "empty_violations_array_falls_back_to_violation",
    "input": {
      "ticket_number": "X1",
      "violations": [],
      "violation": {
        "display_text": "V",
        "amount": "10"
      }
    },
    "description": "V",
    "fine_cents": 1000
  },
  {
    "case": "violations_beat_violation",
    "input": {
      "ticket_number": "X1",
      "violations": [
        {
          "display_text": "LIST",
          "amount": "10"
        }
      ],
      "violation": {
        "display_text": "SINGLE",
        "amount": "99"
      }
    },
    "description": "LIST",
    "fine_cents": 1000
  }
]

"""##,
        "derived_issue_time_cases.json": ##"""
[
  {
    "input": {
      "$date": {
        "$numberLong": "1730730600000"
      }
    },
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": {
      "$date": {
        "$numberLong": "1762266600000"
      }
    },
    "output": "2025-11-04T14:30:00+00:00"
  },
  {
    "input": {
      "$date": 1730730600000
    },
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": {
      "$date": "2024-11-04T14:30:00Z"
    },
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": {
      "$date": "2024-11-04T14:30:00.000Z"
    },
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": "1730730600000",
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": 1730730600000,
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": 1730730600000.0,
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": "2024-11-04T09:30:00",
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": "2024-11-04 09:30:00",
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": "2024-07-04T09:30:00",
    "output": "2024-07-04T13:30:00+00:00"
  },
  {
    "input": "2024-11-04",
    "output": "2024-11-04T05:00:00+00:00"
  },
  {
    "input": "2024-11-04T09:30:00-05:00",
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": "2024-11-04T14:30:00Z",
    "output": "2024-11-04T14:30:00+00:00"
  },
  {
    "input": "2024-11-04T09:30:00.123456",
    "output": "2024-11-04T14:30:00.123456+00:00"
  },
  {
    "input": "2024-11-03T01:30:00",
    "output": "2024-11-03T05:30:00+00:00"
  },
  {
    "input": "2024-03-10T02:30:00",
    "output": "2024-03-10T07:30:00+00:00"
  },
  {
    "input": null,
    "output": null
  },
  {
    "input": "",
    "output": null
  },
  {
    "input": {
      "$date": null
    },
    "error": "The portal returned an invalid issue date"
  },
  {
    "input": {
      "$date": {}
    },
    "error": "The portal returned an invalid issue date"
  },
  {
    "input": {
      "$date": {
        "$numberLong": "abc"
      }
    },
    "error": "The portal returned an invalid issue date"
  },
  {
    "input": "abc",
    "error": "The portal returned an invalid issue date"
  },
  {
    "input": "-1000",
    "error": "The portal returned an invalid issue date"
  },
  {
    "input": -1000,
    "output": "1969-12-31T23:59:59+00:00"
  },
  {
    "input": "11/04/2024 09:30 AM",
    "error": "The portal returned an invalid issue date"
  }
]

"""##,
        "derived_location_cases.json": ##"""
[
  {
    "case": "description",
    "input": {
      "ticket_number": "X1",
      "location": {
        "locationid": 39,
        "description": "WAVERLY AVE"
      }
    },
    "location_name": "WAVERLY AVE",
    "location_id": "39",
    "street_key": "WAVERLY AVE"
  },
  {
    "case": "display_text_fallback",
    "input": {
      "ticket_number": "X1",
      "location": {
        "locationid": "7",
        "display_text": "100 BLK MARSHALL ST"
      }
    },
    "location_name": "100 BLK MARSHALL ST",
    "location_id": "7",
    "street_key": "MARSHALL ST"
  },
  {
    "case": "description_beats_display_text",
    "input": {
      "ticket_number": "X1",
      "location": {
        "description": "A ST",
        "display_text": "B ST"
      }
    },
    "location_name": "A ST",
    "location_id": "",
    "street_key": "A ST"
  },
  {
    "case": "missing",
    "input": {
      "ticket_number": "X1"
    },
    "location_name": "Unknown location",
    "location_id": "",
    "street_key": "UNKNOWN LOCATION"
  },
  {
    "case": "null",
    "input": {
      "ticket_number": "X1",
      "location": null
    },
    "location_name": "Unknown location",
    "location_id": "",
    "street_key": "UNKNOWN LOCATION"
  },
  {
    "case": "empty_object",
    "input": {
      "ticket_number": "X1",
      "location": {}
    },
    "location_name": "Unknown location",
    "location_id": "",
    "street_key": "UNKNOWN LOCATION"
  },
  {
    "case": "locationid_zero",
    "input": {
      "ticket_number": "X1",
      "location": {
        "locationid": 0,
        "description": "X ST"
      }
    },
    "location_name": "X ST",
    "location_id": "",
    "street_key": "X ST"
  }
]

"""##,
        "derived_plate_cases.json": ##"""
[
  {
    "input": "local-123",
    "plate": "LOCAL123"
  },
  {
    "input": "test-123",
    "plate": "TEST123"
  },
  {
    "input": "TEST 123",
    "plate": "TEST123"
  },
  {
    "input": "<script>",
    "error": "Value error, Enter 1–10 letters or numbers for the license plate"
  },
  {
    "input": "data-123",
    "plate": "DATA123"
  },
  {
    "input": "DATA 123",
    "plate": "DATA123"
  },
  {
    "input": "<bad>",
    "error": "Value error, Enter 1–10 letters or numbers for the license plate"
  },
  {
    "input": "LOCAL123",
    "plate": "LOCAL123"
  },
  {
    "input": "OTHER123",
    "plate": "OTHER123"
  },
  {
    "input": "MULTI123",
    "plate": "MULTI123"
  },
  {
    "input": "",
    "error": "String should have at least 1 character"
  },
  {
    "input": "ABCDEFGHIJ",
    "plate": "ABCDEFGHIJ"
  },
  {
    "input": "ABCDEFGHIJK",
    "error": "Value error, Enter 1–10 letters or numbers for the license plate"
  },
  {
    "input": "ab c-d\t1",
    "plate": "ABCD1"
  },
  {
    "input": "AB.C",
    "error": "Value error, Enter 1–10 letters or numbers for the license plate"
  },
  {
    "input": "abc–123",
    "error": "Value error, Enter 1–10 letters or numbers for the license plate"
  },
  {
    "input": "A B C D E F G H I J",
    "error": "String should have at most 18 characters"
  },
  {
    "input": "maß1",
    "plate": "MASS1"
  },
  {
    "input": "123",
    "plate": "123"
  },
  {
    "input": "A B",
    "plate": "AB"
  }
]

"""##,
        "derived_plate_state_cases.json": ##"""
[
  {
    "input": null,
    "plate_state": null
  },
  {
    "input": "",
    "plate_state": null
  },
  {
    "input": "  ",
    "plate_state": null
  },
  {
    "input": " ny ",
    "plate_state": "NY"
  },
  {
    "input": "ma",
    "plate_state": "MA"
  },
  {
    "input": "NY",
    "plate_state": "NY"
  },
  {
    "input": "DC",
    "plate_state": "DC"
  },
  {
    "input": "PR",
    "plate_state": "PR"
  },
  {
    "input": "VI",
    "plate_state": "VI"
  },
  {
    "input": "ZZ",
    "error": "Choose a valid US plate state or territory"
  },
  {
    "input": "New York",
    "error": "Choose a valid US plate state or territory"
  },
  {
    "input": "<script>",
    "error": "Choose a valid US plate state or territory"
  },
  {
    "input": 52,
    "error": "Choose a valid US plate state or territory"
  }
]

"""##,
        "derived_quick_plate_cases.json": ##"""
[
  {
    "input": {
      "plate": "data-123"
    },
    "plate": "DATA123",
    "plate_state": "NY"
  },
  {
    "input": {
      "plate": "DATA123",
      "plate_state": null
    },
    "error": "Input should be a valid string"
  },
  {
    "input": {
      "plate": "DATA123",
      "plate_state": "ZZ"
    },
    "error": "Value error, Choose a valid US plate state or territory"
  },
  {
    "input": {
      "plate": "TEST123",
      "plate_state": "NJ"
    },
    "plate": "TEST123",
    "plate_state": "NJ"
  },
  {
    "input": {
      "plate": "DATA123",
      "plate_state": ""
    },
    "error": "Input should be a valid string"
  }
]

"""##,
        "derived_status_cases.json": ##"""
[
  {
    "case": "tstatusid_19",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 19
    },
    "status_id": 19,
    "status": "Paid in full"
  },
  {
    "case": "tstatusid_12",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 12
    },
    "status_id": 12,
    "status": "Adjudication dismissed"
  },
  {
    "case": "tstatusid_16",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 16
    },
    "status_id": 16,
    "status": "Adjudication sustained"
  },
  {
    "case": "tstatusid_19_beats_tstatus_text",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 19,
      "tstatus": "Open"
    },
    "status_id": 19,
    "status": "Paid in full"
  },
  {
    "case": "tstatusid_string_19",
    "input": {
      "ticket_number": "X1",
      "tstatusid": "19"
    },
    "status_id": "19",
    "status": "Status 19"
  },
  {
    "case": "tstatusid_19_float",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 19.0
    },
    "status_id": 19.0,
    "status": "Paid in full"
  },
  {
    "case": "tstatusid_96_no_text",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 96
    },
    "status_id": 96,
    "status": "Status 96"
  },
  {
    "case": "tstatusid_96_tstatus",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 96,
      "tstatus": "Open",
      "status": {
        "display_text": "Ignored"
      }
    },
    "status_id": 96,
    "status": "Open"
  },
  {
    "case": "status_display_text",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 96,
      "status": {
        "display_text": "Awaiting payment"
      }
    },
    "status_id": 96,
    "status": "Awaiting payment"
  },
  {
    "case": "status_description",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 96,
      "status": {
        "description": "Hearing scheduled"
      }
    },
    "status_id": 96,
    "status": "Hearing scheduled"
  },
  {
    "case": "status_display_text_beats_description",
    "input": {
      "ticket_number": "X1",
      "status": {
        "display_text": "A",
        "description": "B"
      }
    },
    "status_id": null,
    "status": "A"
  },
  {
    "case": "status_plain_string",
    "input": {
      "ticket_number": "X1",
      "status": "Open"
    },
    "status_id": null,
    "status": "Open"
  },
  {
    "case": "status_empty_object_with_id",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 5,
      "status": {}
    },
    "status_id": 5,
    "status": "Status 5"
  },
  {
    "case": "nothing",
    "input": {
      "ticket_number": "X1"
    },
    "status_id": null,
    "status": "Unknown"
  },
  {
    "case": "tstatusid_null",
    "input": {
      "ticket_number": "X1",
      "tstatusid": null
    },
    "status_id": null,
    "status": "Unknown"
  },
  {
    "case": "tstatusid_zero",
    "input": {
      "ticket_number": "X1",
      "tstatusid": 0
    },
    "status_id": 0,
    "status": "Status 0"
  }
]

"""##,
        "derived_street_key_cases.json": ##"""
[
  {
    "input": "WAVERLY AVE",
    "backend_street_key": "WAVERLY AVE",
    "snapshot_key": "WAVERLY AVE",
    "resolved_key": "WAVERLY AVE",
    "street_name": "Waverly Ave",
    "block": null
  },
  {
    "input": "Unknown location",
    "backend_street_key": "UNKNOWN LOCATION",
    "snapshot_key": "UNKNOWN LOCATION",
    "resolved_key": null,
    "street_name": null,
    "block": null
  },
  {
    "input": "100 BLK OF S SALINA ST",
    "backend_street_key": "S SALINA ST",
    "snapshot_key": "SALINA ST|S",
    "resolved_key": "SALINA ST|S",
    "street_name": "S Salina St",
    "block": 100
  },
  {
    "input": "100 BLOCK S SALINA STREET",
    "backend_street_key": "S SALINA ST",
    "snapshot_key": "SALINA ST|S",
    "resolved_key": "SALINA ST|S",
    "street_name": "S Salina St",
    "block": 100
  },
  {
    "input": "123-125 E. WATER STREET",
    "backend_street_key": "E WATER ST",
    "snapshot_key": "WATER ST|E",
    "resolved_key": "WATER ST|E",
    "street_name": "E Water St",
    "block": 100
  },
  {
    "input": "123–125 E WATER ST",
    "backend_street_key": "E WATER ST",
    "snapshot_key": "WATER ST|E",
    "resolved_key": "WATER ST|E",
    "street_name": "E Water St",
    "block": 100
  },
  {
    "input": "500 W GENESEE ST",
    "backend_street_key": "W GENESEE ST",
    "snapshot_key": "GENESEE ST|W",
    "resolved_key": "GENESEE ST|W",
    "street_name": "W Genesee St",
    "block": 500
  },
  {
    "input": "WATER ST E",
    "backend_street_key": "WATER ST E",
    "snapshot_key": "WATER ST|E",
    "resolved_key": "WATER ST|E",
    "street_name": "E Water St",
    "block": null
  },
  {
    "input": "REAR 400 WESTCOTT ST",
    "backend_street_key": "REAR WESTCOTT ST",
    "snapshot_key": "WESTCOTT ST",
    "resolved_key": "WESTCOTT ST",
    "street_name": "Westcott St",
    "block": null
  },
  {
    "input": "1ST NORTH ST",
    "backend_street_key": "1ST N ST",
    "snapshot_key": "1ST N ST",
    "resolved_key": null,
    "street_name": null,
    "block": null
  },
  {
    "input": "N SALINA ST",
    "backend_street_key": "N SALINA ST",
    "snapshot_key": "SALINA ST|N",
    "resolved_key": "SALINA ST|N",
    "street_name": "N Salina St",
    "block": null
  },
  {
    "input": "NORTH SALINA STREET",
    "backend_street_key": "N SALINA ST",
    "snapshot_key": "SALINA ST|N",
    "resolved_key": "SALINA ST|N",
    "street_name": "N Salina St",
    "block": null
  },
  {
    "input": "S CROUSE AV",
    "backend_street_key": "S CROUSE AVE",
    "snapshot_key": "CROUSE AVE|S",
    "resolved_key": "CROUSE AVE|S",
    "street_name": "S Crouse Ave",
    "block": null
  },
  {
    "input": "UNIVERSITY PL",
    "backend_street_key": "UNIVERSITY PL",
    "snapshot_key": "UNIVERSITY PL",
    "resolved_key": "UNIVERSITY PL",
    "street_name": "University Pl",
    "block": null
  },
  {
    "input": "MARSHALL ST.",
    "backend_street_key": "MARSHALL ST",
    "snapshot_key": "MARSHALL ST",
    "resolved_key": "MARSHALL ST",
    "street_name": "Marshall St",
    "block": null
  },
  {
    "input": "300 BLK OF EUCLID AVENUE",
    "backend_street_key": "EUCLID AVE",
    "snapshot_key": "EUCLID AVE",
    "resolved_key": "EUCLID AVE",
    "street_name": "Euclid Ave",
    "block": 300
  },
  {
    "input": "JAMES ST & N STATE ST",
    "backend_street_key": "JAMES ST N STATE ST",
    "snapshot_key": "JAMES ST N STATE ST",
    "resolved_key": null,
    "street_name": null,
    "block": null
  },
  {
    "input": "Comstock Ave",
    "backend_street_key": "COMSTOCK AVE",
    "snapshot_key": "COMSTOCK AVE",
    "resolved_key": "COMSTOCK AVE",
    "street_name": "Comstock Ave",
    "block": null
  },
  {
    "input": "  ",
    "backend_street_key": "",
    "snapshot_key": "",
    "resolved_key": null,
    "street_name": null,
    "block": null
  },
  {
    "input": "100 ABERDEEN TERRACE",
    "backend_street_key": "ABERDEEN TER",
    "snapshot_key": "ABERDEEN TER",
    "resolved_key": null,
    "street_name": null,
    "block": null
  },
  {
    "input": "E ADAMS ST",
    "backend_street_key": "E ADAMS ST",
    "snapshot_key": "ADAMS ST|E",
    "resolved_key": "ADAMS ST|E",
    "street_name": "E Adams St",
    "block": null
  },
  {
    "input": "UNIVERSITY AVENUE",
    "backend_street_key": "UNIVERSITY AVE",
    "snapshot_key": "UNIVERSITY AVE",
    "resolved_key": "UNIVERSITY AVE",
    "street_name": "University Ave",
    "block": null
  },
  {
    "input": "UNIVERSITY AVE",
    "backend_street_key": "UNIVERSITY AVE",
    "snapshot_key": "UNIVERSITY AVE",
    "resolved_key": "UNIVERSITY AVE",
    "street_name": "University Ave",
    "block": null
  }
]

"""##,
        "derived_ticket_plate_check_cases.json": ##"""
[
  {
    "case": "match",
    "plate_number": "TEST123",
    "expected_plate": "TEST123",
    "error": null
  },
  {
    "case": "match_after_cleanup",
    "plate_number": "test-123",
    "expected_plate": "TEST123",
    "error": null
  },
  {
    "case": "match_spaces",
    "plate_number": "TEST 123",
    "expected_plate": "TEST123",
    "error": null
  },
  {
    "case": "mismatch",
    "plate_number": "OTHER1",
    "expected_plate": "TEST123",
    "error": "The portal returned a ticket for a different license plate"
  },
  {
    "case": "missing_allowed_by_normalize",
    "plate_number": null,
    "expected_plate": "TEST123",
    "error": null
  },
  {
    "case": "no_expected_plate",
    "plate_number": "ANY1",
    "expected_plate": null,
    "error": null
  }
]

"""##,
        "expected/search_result_paid_unpaid_dismissed.aggregates.json": ##"""
{
  "ticket_count": 3,
  "balance_cents": 4500,
  "cost_cents": 13500,
  "total_spent_cents": 4500,
  "paid_ticket_count": 1,
  "outstanding_ticket_count": 1,
  "streets": 1
}

"""##,
        "expected/ticket_conftest_raw_ticket.as_OTHER123.normalized.json": ##"""
{
  "error": "The portal returned a ticket for a different license plate"
}

"""##,
        "expected/ticket_conftest_raw_ticket.normalized.json": ##"""
{
  "ticket_number": "TEST001",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 0,
  "surcharge_cents": 0,
  "additional_fees_cents": 0,
  "status_id": 19,
  "status": "Paid in full",
  "raw_payload": "{\"ticket_number\":\"TEST001\",\"plate_number\":\"TEST123\",\"tstatusid\":19,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0.00\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[]}"
}

"""##,
        "expected/ticket_missing_plate_number.normalized.json": ##"""
{
  "ticket_number": "TEST001",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 0,
  "surcharge_cents": 0,
  "additional_fees_cents": 0,
  "status_id": 19,
  "status": "Paid in full",
  "raw_payload": "{\"ticket_number\":\"TEST001\",\"tstatusid\":19,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0.00\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[]}"
}

"""##,
        "expected/ticket_missing_ticket_number.normalized.json": ##"""
{
  "error": "A ticket response is missing its ticket number"
}

"""##,
        "expected/ticket_multiple_violations_source_status.normalized.json": ##"""
{
  "ticket_number": "TEST001",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 8500,
  "balance_cents": 0,
  "surcharge_cents": 0,
  "additional_fees_cents": 0,
  "status_id": 96,
  "status": "Awaiting payment",
  "raw_payload": "{\"ticket_number\":\"TEST001\",\"plate_number\":\"TEST123\",\"tstatusid\":96,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0.00\"},\"surcharges\":[],\"violations\":[{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},{\"amount\":{\"$numberDecimal\":\"60.00\"},\"type\":{\"display_text\":\"Parking violation\"}}],\"status\":{\"display_text\":\"Awaiting payment\"}}"
}

"""##,
        "expected/ticket_new_data_ticket.normalized.json": ##"""
{
  "ticket_number": "NEW-DATA-TICKET",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 0,
  "surcharge_cents": 0,
  "additional_fees_cents": 0,
  "status_id": 19,
  "status": "Paid in full",
  "raw_payload": "{\"ticket_number\":\"NEW-DATA-TICKET\",\"plate_number\":\"TEST123\",\"tstatusid\":19,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0.00\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[]}"
}

"""##,
        "expected/ticket_paid_totals_dismissed_status12.normalized.json": ##"""
{
  "ticket_number": "DISMISSED",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 0,
  "surcharge_cents": 1500,
  "additional_fees_cents": 500,
  "status_id": 12,
  "status": "Adjudication dismissed",
  "raw_payload": "{\"ticket_number\":\"DISMISSED\",\"plate_number\":\"TEST123\",\"tstatusid\":12,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0.00\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[{\"amount\":{\"$numberDecimal\":\"15.00\"}}],\"uplifts\":[{\"amount\":{\"$numberDecimal\":\"5.00\"}}]}"
}

"""##,
        "expected/ticket_paid_totals_paid_with_surcharge_and_uplift.normalized.json": ##"""
{
  "ticket_number": "TEST001",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 0,
  "surcharge_cents": 1500,
  "additional_fees_cents": 500,
  "status_id": 19,
  "status": "Paid in full",
  "raw_payload": "{\"ticket_number\":\"TEST001\",\"plate_number\":\"TEST123\",\"tstatusid\":19,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0.00\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[{\"amount\":{\"$numberDecimal\":\"15.00\"}}],\"uplifts\":[{\"amount\":{\"$numberDecimal\":\"5.00\"}}]}"
}

"""##,
        "expected/ticket_paid_totals_unpaid_status96.normalized.json": ##"""
{
  "ticket_number": "UNPAID",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 4500,
  "surcharge_cents": 1500,
  "additional_fees_cents": 500,
  "status_id": 96,
  "status": "Status 96",
  "raw_payload": "{\"ticket_number\":\"UNPAID\",\"plate_number\":\"TEST123\",\"tstatusid\":96,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"45.00\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[{\"amount\":{\"$numberDecimal\":\"15.00\"}}],\"uplifts\":[{\"amount\":{\"$numberDecimal\":\"5.00\"}}]}"
}

"""##,
        "expected/ticket_repeated_check_updated_status16.normalized.json": ##"""
{
  "ticket_number": "TEST001",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 3000,
  "balance_cents": 4500,
  "surcharge_cents": 1500,
  "additional_fees_cents": 0,
  "status_id": 16,
  "status": "Adjudication sustained",
  "raw_payload": "{\"ticket_number\":\"TEST001\",\"plate_number\":\"TEST123\",\"tstatusid\":16,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"45.00\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"30.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[{\"amount\":{\"$numberDecimal\":\"15.00\"}}]}"
}

"""##,
        "expected/ticket_sim003_detail_violations_array.normalized.json": ##"""
{
  "ticket_number": "SIM003",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 0,
  "surcharge_cents": 0,
  "additional_fees_cents": 0,
  "status_id": 19,
  "status": "Paid in full",
  "raw_payload": "{\"ticket_number\":\"SIM003\",\"plate_number\":\"SINGLE123\",\"tstatusid\":19,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0.00\"},\"surcharges\":[],\"violations\":[{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}}]}"
}

"""##,
        "expected/ticket_surcharge_has_its_own_issue_date.normalized.json": ##"""
{
  "ticket_number": "TEST001",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 0,
  "surcharge_cents": 1500,
  "additional_fees_cents": 0,
  "status_id": 19,
  "status": "Paid in full",
  "raw_payload": "{\"ticket_number\":\"TEST001\",\"plate_number\":\"TEST123\",\"tstatusid\":19,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0.00\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[{\"issue_date\":{\"$date\":{\"$numberLong\":\"1762266600000\"}},\"amount\":{\"$numberDecimal\":\"15\"}}]}"
}

"""##,
        "expected/ticket_sustained_balance_0.normalized.json": ##"""
{
  "ticket_number": "TEST001",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 0,
  "surcharge_cents": 0,
  "additional_fees_cents": 0,
  "status_id": 16,
  "status": "Adjudication sustained",
  "raw_payload": "{\"ticket_number\":\"TEST001\",\"plate_number\":\"TEST123\",\"tstatusid\":16,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"0\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[]}"
}

"""##,
        "expected/ticket_sustained_balance_35.normalized.json": ##"""
{
  "ticket_number": "TEST001",
  "issued_at": "2024-11-04T14:30:00+00:00",
  "time_source": "ticket_issue_date",
  "description": "Parking violation",
  "location_name": "WAVERLY AVE",
  "location_id": "39",
  "street_key": "WAVERLY AVE",
  "fine_cents": 2500,
  "balance_cents": 3500,
  "surcharge_cents": 0,
  "additional_fees_cents": 0,
  "status_id": 16,
  "status": "Adjudication sustained",
  "raw_payload": "{\"ticket_number\":\"TEST001\",\"plate_number\":\"TEST123\",\"tstatusid\":16,\"issue_date\":{\"$date\":{\"$numberLong\":\"1730730600000\"}},\"location\":{\"locationid\":39,\"description\":\"WAVERLY AVE\"},\"balance\":{\"$numberDecimal\":\"35\"},\"violation\":{\"amount\":{\"$numberDecimal\":\"25.00\"},\"type\":{\"display_text\":\"Parking violation\"}},\"surcharges\":[]}"
}

"""##,
        "mock_http/detail_get_ticket_detail.body.txt": ##"""
{"ticket":{"ticket_number":"SIM003","plate_number":"SINGLE123","tstatusid":19,"issue_date":{"$date":{"$numberLong":"1730730600000"}},"location":{"locationid":39,"description":"WAVERLY AVE"},"balance":{"$numberDecimal":"0.00"},"surcharges":[],"violations":[{"amount":{"$numberDecimal":"25.00"},"type":{"display_text":"Parking violation"}}]}}
"""##,
        "mock_http/search_bad_csrf_403.body.txt": ##"""
{"error":"Session token or cookie missing"}
"""##,
        "mock_http/search_empty_modal.body.txt": ##"""
$("#no_tickets_found").modal();
"""##,
        "mock_http/search_http_500.body.txt": ##"""
<html>Temporarily unavailable</html>
"""##,
        "mock_http/search_json_error_mentions_no_tickets.body.txt": ##"""
{"type":"error","message":"No tickets found because the database is unavailable"}
"""##,
        "mock_http/search_multi_list.body.txt": ##"""
{"tickets":[{"ticket_number":"SIM001","plate_number":"MULTI123","tstatusid":19,"issue_date":{"$date":{"$numberLong":"1730730600000"}},"location":{"locationid":39,"description":"WAVERLY AVE"},"balance":{"$numberDecimal":"0.00"},"violation":{"amount":{"$numberDecimal":"25.00"},"type":{"display_text":"Parking violation"}},"surcharges":[]},{"ticket_number":"SIM002","plate_number":"MULTI123","tstatusid":19,"issue_date":{"$date":{"$numberLong":"1730730600000"}},"location":{"locationid":39,"description":"WAVERLY AVE"},"balance":{"$numberDecimal":"0.00"},"violation":{"amount":{"$numberDecimal":"25.00"},"type":{"display_text":"Parking violation"}},"surcharges":[]}]}
"""##,
        "mock_http/search_no_session_cookie_403.body.txt": ##"""
{"error":"Session token or cookie missing"}
"""##,
        "mock_http/search_not_multipart_400.body.txt": ##"""
{"error":"Expected multipart search form"}
"""##,
        "mock_http/search_single_redirect.body.txt": ##"""
redirect("https:\/\/mvb.syr.gov\/tickets\/index.php?cmd=detail&ticketid=123");
"""##,
        "mock_http/search_unknown_html.body.txt": ##"""
<html>Unexpected upstream page</html>
"""##,
        "mock_http/session_get_tickets.body.html": ##"""
<html>Ticket search simulation</html>
"""##,
        "plate-states.json": ##"""
{
  "AL": "Alabama",
  "AK": "Alaska",
  "AZ": "Arizona",
  "AR": "Arkansas",
  "CA": "California",
  "CO": "Colorado",
  "CT": "Connecticut",
  "DE": "Delaware",
  "DC": "District of Columbia",
  "FL": "Florida",
  "GA": "Georgia",
  "HI": "Hawaii",
  "ID": "Idaho",
  "IL": "Illinois",
  "IN": "Indiana",
  "IA": "Iowa",
  "KS": "Kansas",
  "KY": "Kentucky",
  "LA": "Louisiana",
  "ME": "Maine",
  "MD": "Maryland",
  "MA": "Massachusetts",
  "MI": "Michigan",
  "MN": "Minnesota",
  "MS": "Mississippi",
  "MO": "Missouri",
  "MT": "Montana",
  "NE": "Nebraska",
  "NV": "Nevada",
  "NH": "New Hampshire",
  "NJ": "New Jersey",
  "NM": "New Mexico",
  "NY": "New York",
  "NC": "North Carolina",
  "ND": "North Dakota",
  "OH": "Ohio",
  "OK": "Oklahoma",
  "OR": "Oregon",
  "PA": "Pennsylvania",
  "RI": "Rhode Island",
  "SC": "South Carolina",
  "SD": "South Dakota",
  "TN": "Tennessee",
  "TX": "Texas",
  "UT": "Utah",
  "VT": "Vermont",
  "VA": "Virginia",
  "WA": "Washington",
  "WV": "West Virginia",
  "WI": "Wisconsin",
  "WY": "Wyoming",
  "AS": "American Samoa",
  "GU": "Guam",
  "MP": "Northern Mariana Islands",
  "PR": "Puerto Rico",
  "VI": "U.S. Virgin Islands"
}

"""##,
        "portal_detail_single_ticket.json": ##"""
{"ticket":{"ticket_number":"SIM003","plate_number":"SINGLE123","tstatusid":19,"issue_date":{"$date":{"$numberLong":"1730730600000"}},"location":{"locationid":39,"description":"WAVERLY AVE"},"balance":{"$numberDecimal":"0.00"},"surcharges":[],"violations":[{"amount":{"$numberDecimal":"25.00"},"type":{"display_text":"Parking violation"}}]}}
"""##,
        "portal_search_http_500.txt": ##"""
<html>Temporarily unavailable</html>
"""##,
        "portal_search_json_error_mentions_no_tickets.json": ##"""
{"type":"error","message":"No tickets found because the database is unavailable"}
"""##,
        "portal_search_multi_list.json": ##"""
{"tickets":[{"ticket_number":"SIM001","plate_number":"MULTI123","tstatusid":19,"issue_date":{"$date":{"$numberLong":"1730730600000"}},"location":{"locationid":39,"description":"WAVERLY AVE"},"balance":{"$numberDecimal":"0.00"},"violation":{"amount":{"$numberDecimal":"25.00"},"type":{"display_text":"Parking violation"}},"surcharges":[]},{"ticket_number":"SIM002","plate_number":"MULTI123","tstatusid":19,"issue_date":{"$date":{"$numberLong":"1730730600000"}},"location":{"locationid":39,"description":"WAVERLY AVE"},"balance":{"$numberDecimal":"0.00"},"violation":{"amount":{"$numberDecimal":"25.00"},"type":{"display_text":"Parking violation"}},"surcharges":[]}]}
"""##,
        "portal_search_no_tickets_modal.txt": ##"""
$("#no_tickets_found").modal();
"""##,
        "portal_search_not_multipart_400.json": ##"""
{"error":"Expected multipart search form"}
"""##,
        "portal_search_session_rejected_403.json": ##"""
{"error":"Session token or cookie missing"}
"""##,
        "portal_search_single_redirect.txt": ##"""
redirect("https:\/\/mvb.syr.gov\/tickets\/index.php?cmd=detail&ticketid=123");
"""##,
        "portal_search_unknown_html.txt": ##"""
<html>Unexpected upstream page</html>
"""##,
        "portal_session_tickets_page.txt": ##"""
<html>Ticket search simulation</html>
"""##,
        "search_result_bad_ticket_rolls_back.json": ##"""
[
  {
    "ticket_number": "TEST001",
    "plate_number": "TEST123",
    "tstatusid": 19,
    "issue_date": {
      "$date": {
        "$numberLong": "1730730600000"
      }
    },
    "location": {
      "locationid": 39,
      "description": "WAVERLY AVE"
    },
    "balance": {
      "$numberDecimal": "0.00"
    },
    "violation": {
      "amount": {
        "$numberDecimal": "25.00"
      },
      "type": {
        "display_text": "Parking violation"
      }
    },
    "surcharges": []
  },
  {
    "plate_number": "TEST123"
  }
]

"""##,
        "search_result_paid_unpaid_dismissed.json": ##"""
[
  {
    "ticket_number": "TEST001",
    "plate_number": "TEST123",
    "tstatusid": 19,
    "issue_date": {
      "$date": {
        "$numberLong": "1730730600000"
      }
    },
    "location": {
      "locationid": 39,
      "description": "WAVERLY AVE"
    },
    "balance": {
      "$numberDecimal": "0.00"
    },
    "violation": {
      "amount": {
        "$numberDecimal": "25.00"
      },
      "type": {
        "display_text": "Parking violation"
      }
    },
    "surcharges": [
      {
        "amount": {
          "$numberDecimal": "15.00"
        }
      }
    ],
    "uplifts": [
      {
        "amount": {
          "$numberDecimal": "5.00"
        }
      }
    ]
  },
  {
    "ticket_number": "UNPAID",
    "plate_number": "TEST123",
    "tstatusid": 96,
    "issue_date": {
      "$date": {
        "$numberLong": "1730730600000"
      }
    },
    "location": {
      "locationid": 39,
      "description": "WAVERLY AVE"
    },
    "balance": {
      "$numberDecimal": "45.00"
    },
    "violation": {
      "amount": {
        "$numberDecimal": "25.00"
      },
      "type": {
        "display_text": "Parking violation"
      }
    },
    "surcharges": [
      {
        "amount": {
          "$numberDecimal": "15.00"
        }
      }
    ],
    "uplifts": [
      {
        "amount": {
          "$numberDecimal": "5.00"
        }
      }
    ]
  },
  {
    "ticket_number": "DISMISSED",
    "plate_number": "TEST123",
    "tstatusid": 12,
    "issue_date": {
      "$date": {
        "$numberLong": "1730730600000"
      }
    },
    "location": {
      "locationid": 39,
      "description": "WAVERLY AVE"
    },
    "balance": {
      "$numberDecimal": "0.00"
    },
    "violation": {
      "amount": {
        "$numberDecimal": "25.00"
      },
      "type": {
        "display_text": "Parking violation"
      }
    },
    "surcharges": [
      {
        "amount": {
          "$numberDecimal": "15.00"
        }
      }
    ],
    "uplifts": [
      {
        "amount": {
          "$numberDecimal": "5.00"
        }
      }
    ]
  }
]

"""##,
        "ticket_conftest_raw_ticket.json": ##"""
{
  "ticket_number": "TEST001",
  "plate_number": "TEST123",
  "tstatusid": 19,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0.00"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": []
}

"""##,
        "ticket_missing_plate_number.json": ##"""
{
  "ticket_number": "TEST001",
  "tstatusid": 19,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0.00"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": []
}

"""##,
        "ticket_missing_ticket_number.json": ##"""
{
  "plate_number": "TEST123"
}

"""##,
        "ticket_multiple_violations_source_status.json": ##"""
{
  "ticket_number": "TEST001",
  "plate_number": "TEST123",
  "tstatusid": 96,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0.00"
  },
  "surcharges": [],
  "violations": [
    {
      "amount": {
        "$numberDecimal": "25.00"
      },
      "type": {
        "display_text": "Parking violation"
      }
    },
    {
      "amount": {
        "$numberDecimal": "60.00"
      },
      "type": {
        "display_text": "Parking violation"
      }
    }
  ],
  "status": {
    "display_text": "Awaiting payment"
  }
}

"""##,
        "ticket_new_data_ticket.json": ##"""
{
  "ticket_number": "NEW-DATA-TICKET",
  "plate_number": "TEST123",
  "tstatusid": 19,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0.00"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": []
}

"""##,
        "ticket_paid_totals_dismissed_status12.json": ##"""
{
  "ticket_number": "DISMISSED",
  "plate_number": "TEST123",
  "tstatusid": 12,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0.00"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": [
    {
      "amount": {
        "$numberDecimal": "15.00"
      }
    }
  ],
  "uplifts": [
    {
      "amount": {
        "$numberDecimal": "5.00"
      }
    }
  ]
}

"""##,
        "ticket_paid_totals_paid_with_surcharge_and_uplift.json": ##"""
{
  "ticket_number": "TEST001",
  "plate_number": "TEST123",
  "tstatusid": 19,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0.00"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": [
    {
      "amount": {
        "$numberDecimal": "15.00"
      }
    }
  ],
  "uplifts": [
    {
      "amount": {
        "$numberDecimal": "5.00"
      }
    }
  ]
}

"""##,
        "ticket_paid_totals_unpaid_status96.json": ##"""
{
  "ticket_number": "UNPAID",
  "plate_number": "TEST123",
  "tstatusid": 96,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "45.00"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": [
    {
      "amount": {
        "$numberDecimal": "15.00"
      }
    }
  ],
  "uplifts": [
    {
      "amount": {
        "$numberDecimal": "5.00"
      }
    }
  ]
}

"""##,
        "ticket_repeated_check_updated_status16.json": ##"""
{
  "ticket_number": "TEST001",
  "plate_number": "TEST123",
  "tstatusid": 16,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "45.00"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "30.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": [
    {
      "amount": {
        "$numberDecimal": "15.00"
      }
    }
  ]
}

"""##,
        "ticket_sim003_detail_violations_array.json": ##"""
{
  "ticket_number": "SIM003",
  "plate_number": "SINGLE123",
  "tstatusid": 19,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0.00"
  },
  "surcharges": [],
  "violations": [
    {
      "amount": {
        "$numberDecimal": "25.00"
      },
      "type": {
        "display_text": "Parking violation"
      }
    }
  ]
}

"""##,
        "ticket_surcharge_has_its_own_issue_date.json": ##"""
{
  "ticket_number": "TEST001",
  "plate_number": "TEST123",
  "tstatusid": 19,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0.00"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": [
    {
      "issue_date": {
        "$date": {
          "$numberLong": "1762266600000"
        }
      },
      "amount": {
        "$numberDecimal": "15"
      }
    }
  ]
}

"""##,
        "ticket_sustained_balance_0.json": ##"""
{
  "ticket_number": "TEST001",
  "plate_number": "TEST123",
  "tstatusid": 16,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "0"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": []
}

"""##,
        "ticket_sustained_balance_35.json": ##"""
{
  "ticket_number": "TEST001",
  "plate_number": "TEST123",
  "tstatusid": 16,
  "issue_date": {
    "$date": {
      "$numberLong": "1730730600000"
    }
  },
  "location": {
    "locationid": 39,
    "description": "WAVERLY AVE"
  },
  "balance": {
    "$numberDecimal": "35"
  },
  "violation": {
    "amount": {
      "$numberDecimal": "25.00"
    },
    "type": {
      "display_text": "Parking violation"
    }
  },
  "surcharges": []
}

"""##,
    ]
}
