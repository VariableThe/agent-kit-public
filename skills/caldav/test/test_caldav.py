#!/usr/bin/env python3
"""Tests for skills/caldav/scripts/caldav.py.

Runs a real http.server thread as the CalDAV backend and drives the CLI
via subprocess so exit codes and stderr are asserted for real.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import threading
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "caldav.py"

# Minimal ICS fixture for one event
EVENT_ICS = (
    "BEGIN:VCALENDAR\r\n"
    "VERSION:2.0\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:test-event-1@agentkit\r\n"
    "SUMMARY:Math Class\r\n"
    "DTSTART;TZID=Asia/Kolkata:20261030T090000\r\n"
    "DTEND;TZID=Asia/Kolkata:20261030T100000\r\n"
    "DTSTAMP:20261030T000000Z\r\n"
    "LOCATION:Room 101\r\n"
    "END:VEVENT\r\n"
    "END:VCALENDAR\r\n"
)

EVENT_ICS_2 = (
    "BEGIN:VCALENDAR\r\n"
    "VERSION:2.0\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:test-event-2@agentkit\r\n"
    "SUMMARY:Physics Lab\r\n"
    "DTSTART;TZID=Asia/Kolkata:20261030T140000\r\n"
    "DTEND;TZID=Asia/Kolkata:20261030T160000\r\n"
    "DTSTAMP:20261030T000000Z\r\n"
    "END:VEVENT\r\n"
    "END:VCALENDAR\r\n"
)

# Stored in UTC with no TZID parameter, as many clients write events.
# 03:30-04:30 UTC is 09:00-10:00 in Asia/Kolkata.
EVENT_ICS_UTC = (
    "BEGIN:VCALENDAR\r\n"
    "VERSION:2.0\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:utc-event@agentkit\r\n"
    "SUMMARY:UTC Standup\r\n"
    "DTSTART:20261030T033000Z\r\n"
    "DTEND:20261030T043000Z\r\n"
    "DTSTAMP:20261030T000000Z\r\n"
    "END:VEVENT\r\n"
    "END:VCALENDAR\r\n"
)

# 09:00-10:00 in London on 2026-10-30 (GMT) is 14:30-15:30 in Asia/Kolkata.
EVENT_ICS_LONDON = (
    "BEGIN:VCALENDAR\r\n"
    "VERSION:2.0\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:london-event@agentkit\r\n"
    "SUMMARY:London Sync\r\n"
    "DTSTART;TZID=Europe/London:20261030T090000\r\n"
    "DTEND;TZID=Europe/London:20261030T100000\r\n"
    "DTSTAMP:20261030T000000Z\r\n"
    "END:VEVENT\r\n"
    "END:VCALENDAR\r\n"
)

# The VTIMEZONE follows the VEVENT, and its STANDARD part has a DTSTART of
# its own that is not the event's start (15:00-16:00 in Asia/Kolkata).
EVENT_ICS_TZ_AFTER = (
    "BEGIN:VCALENDAR\r\n"
    "VERSION:2.0\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:tz-after-event@agentkit\r\n"
    "SUMMARY:Lab Review\r\n"
    "DTSTART;TZID=Asia/Kolkata:20261030T150000\r\n"
    "DTEND;TZID=Asia/Kolkata:20261030T160000\r\n"
    "DTSTAMP:20261030T000000Z\r\n"
    "END:VEVENT\r\n"
    "BEGIN:VTIMEZONE\r\n"
    "TZID:Asia/Kolkata\r\n"
    "BEGIN:STANDARD\r\n"
    "TZNAME:IST\r\n"
    "TZOFFSETFROM:+0530\r\n"
    "TZOFFSETTO:+0530\r\n"
    "DTSTART:19700101T000000\r\n"
    "END:STANDARD\r\n"
    "END:VTIMEZONE\r\n"
    "END:VCALENDAR\r\n"
)

# An all-day event; its start has no time zone.
EVENT_ICS_ALL_DAY = (
    "BEGIN:VCALENDAR\r\n"
    "VERSION:2.0\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:all-day-event@agentkit\r\n"
    "SUMMARY:Holiday\r\n"
    "DTSTART;VALUE=DATE:20261030\r\n"
    "DTEND;VALUE=DATE:20261031\r\n"
    "DTSTAMP:20261030T000000Z\r\n"
    "END:VEVENT\r\n"
    "END:VCALENDAR\r\n"
)


class _CaldavHandler(BaseHTTPRequestHandler):
    events: dict[str, bytes] = {}

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, body=b"", ctype="text/plain"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_PROPFIND(self):
        if self.path.endswith("/"):
            # calendar home listing
            body = (
                '<?xml version="1.0"?>'
                '<d:multistatus xmlns:d="DAV:">'
                '<d:response><d:href>/cal/personal/</d:href></d:response>'
                + "".join(
                    f'<d:response><d:href>/cal/personal/{uid}.ics</d:href></d:response>'
                    for uid in _CaldavHandler.events
                )
                + '</d:multistatus>'
            ).encode("utf-8")
            self._send(207, body, "application/xml; charset=utf-8")
        else:
            self._send(404)

    def do_GET(self):
        uid = self.path.rsplit("/", 1)[-1].replace(".ics", "")
        data = _CaldavHandler.events.get(uid)
        if data:
            self._send(200, data, "text/calendar; charset=utf-8")
        else:
            self._send(404)

    def do_PUT(self):
        length = int(self.headers.get("Content-Length", 0))
        data = self.rfile.read(length)
        uid = self.path.rsplit("/", 1)[-1].replace(".ics", "")
        _CaldavHandler.events[uid] = data
        self._send(201)

    def do_DELETE(self):
        uid = self.path.rsplit("/", 1)[-1].replace(".ics", "")
        if uid in _CaldavHandler.events:
            del _CaldavHandler.events[uid]
            self._send(204)
        else:
            self._send(404)


def _run_server():
    srv = HTTPServer(("127.0.0.1", 0), _CaldavHandler)
    _, port = srv.server_address
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    return srv, port


def _env(port: int) -> dict[str, str]:
    return {
        "CALDAV_URL": f"http://127.0.0.1:{port}/cal/personal/",
        "CALDAV_USER": "testuser",
        "CALDAV_PASS": "testpass",
        "PYTHONDONTWRITEBYTECODE": "1",
    }


def _run(args: list[str], port: int, check: bool = True) -> subprocess.CompletedProcess:
    env = {**os.environ, **_env(port)}
    cp = subprocess.run(
        [sys.executable, str(SCRIPT)] + args,
        capture_output=True,
        text=True,
        env=env,
    )
    if check and cp.returncode != 0:
        raise AssertionError(f"exit {cp.returncode}\nstdout: {cp.stdout}\nstderr: {cp.stderr}")
    return cp


class TestCaldavSkill(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv, cls.port = _run_server()

    def setUp(self):
        _CaldavHandler.events.clear()
        _CaldavHandler.events["test-event-1"] = EVENT_ICS.encode("utf-8")
        _CaldavHandler.events["test-event-2"] = EVENT_ICS_2.encode("utf-8")

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def test_today_lists_events(self):
        # Force "today" to 2026-10-30 by patching is hard; instead list --from/--to
        cp = _run(["list", "--from", "2026-10-30T00:00:00+05:30", "--to", "2026-10-30T23:59:59+05:30"], self.port)
        self.assertIn("Math Class", cp.stdout)
        self.assertIn("Physics Lab", cp.stdout)
        self.assertIn("Events: 2", cp.stdout)

    def test_list_date_range(self):
        cp = _run(["list", "--from", "2026-10-30", "--to", "2026-10-31"], self.port)
        self.assertIn("Math Class", cp.stdout)
        self.assertIn("Physics Lab", cp.stdout)

    def test_freebusy_conflicts(self):
        cp = _run(["freebusy", "--from", "2026-10-30T08:00:00+05:30", "--to", "2026-10-30T10:00:00+05:30"], self.port)
        self.assertIn("free: no", cp.stdout)
        self.assertIn("Math Class", cp.stdout)

    def test_freebusy_free(self):
        cp = _run(["freebusy", "--from", "2026-10-30T11:00:00+05:30", "--to", "2026-10-30T12:00:00+05:30"], self.port)
        self.assertIn("free: yes", cp.stdout)

    def test_create_event(self):
        _CaldavHandler.events.clear()
        cp = _run(["create", "--summary", "History", "--start", "2026-11-01T09:00:00+05:30",
                   "--end", "2026-11-01T10:00:00+05:30", "--location", "Room 303"], self.port)
        self.assertIn("Created History", cp.stdout)
        self.assertEqual(len(_CaldavHandler.events), 1)
        ics = list(_CaldavHandler.events.values())[0].decode("utf-8")
        self.assertIn("SUMMARY:History", ics)
        self.assertIn("LOCATION:Room 303", ics)

    def test_delete_event(self):
        cp = _run(["delete", "--uid", "test-event-1"], self.port)
        self.assertIn("Deleted test-event-1", cp.stdout)
        self.assertNotIn("test-event-1", _CaldavHandler.events)

    def test_update_event(self):
        cp = _run(["update", "--uid", "test-event-1", "--summary", "Advanced Math"], self.port)
        self.assertIn("Updated test-event-1", cp.stdout)
        ics = _CaldavHandler.events["test-event-1"].decode("utf-8")
        self.assertIn("SUMMARY:Advanced Math", ics)
        self.assertIn("Room 101", ics)  # location preserved

    def test_missing_creds(self):
        env = {**os.environ, "PYTHONDONTWRITEBYTECODE": "1"}
        cp = subprocess.run([sys.executable, str(SCRIPT), "today"], capture_output=True, text=True, env=env)
        self.assertEqual(cp.returncode, 1)
        self.assertIn("Error:", cp.stderr)

    def test_invalid_flags(self):
        cp = subprocess.run([sys.executable, str(SCRIPT), "create"], capture_output=True, text=True)
        self.assertEqual(cp.returncode, 2)

    def _only(self, uid, ics):
        _CaldavHandler.events.clear()
        _CaldavHandler.events[uid] = ics.encode("utf-8")

    def test_utc_event_is_listed(self):
        self._only("utc-event", EVENT_ICS_UTC)
        cp = _run(["list", "--from", "2026-10-30T00:00:00+05:30", "--to", "2026-10-30T23:59:59+05:30"], self.port)
        self.assertIn("UTC Standup", cp.stdout)
        self.assertIn("Events: 1", cp.stdout)

    def test_freebusy_sees_utc_event(self):
        self._only("utc-event", EVENT_ICS_UTC)
        cp = _run(["freebusy", "--from", "2026-10-30T09:30:00+05:30", "--to", "2026-10-30T10:30:00+05:30"], self.port)
        self.assertIn("free: no", cp.stdout)
        self.assertIn("UTC Standup", cp.stdout)

    def test_create_converts_offset_to_kolkata(self):
        _CaldavHandler.events.clear()
        _run(["create", "--uid", "offset-event", "--summary", "Call",
              "--start", "2026-11-01T09:00:00+00:00", "--end", "2026-11-01T10:00:00+00:00"], self.port)
        ics = _CaldavHandler.events["offset-event"].decode("utf-8")
        self.assertIn("DTSTART;TZID=Asia/Kolkata:20261101T143000", ics)
        self.assertIn("DTEND;TZID=Asia/Kolkata:20261101T153000", ics)

    def test_update_keeps_utc_event_time(self):
        self._only("utc-event", EVENT_ICS_UTC)
        _run(["update", "--uid", "utc-event", "--summary", "Renamed"], self.port)
        ics = _CaldavHandler.events["utc-event"].decode("utf-8")
        self.assertIn("SUMMARY:Renamed", ics)
        self.assertEqual(ics, EVENT_ICS_UTC.replace("UTC Standup", "Renamed"))

    def test_update_keeps_other_zone_time(self):
        try:
            import zoneinfo
            zoneinfo.ZoneInfo("Europe/London")
        except Exception:
            self.skipTest("no time zone database")
        self._only("london-event", EVENT_ICS_LONDON)
        _run(["update", "--uid", "london-event", "--summary", "Renamed"], self.port)
        ics = _CaldavHandler.events["london-event"].decode("utf-8")
        self.assertEqual(ics, EVENT_ICS_LONDON.replace("London Sync", "Renamed"))

    def test_update_preserves_every_untouched_property_and_override(self):
        alarm = (
            "BEGIN:VALARM\r\nACTION:DISPLAY\r\n"
            "SUMMARY:Alarm title\r\nDESCRIPTION:Reminder\r\n"
            "TRIGGER:-PT5M\r\nEND:VALARM\r\n"
        )
        master = EVENT_ICS_UTC.replace("SUMMARY:UTC Standup\r\n", "SUMMARY:UTC\r\n\t Standup\r\n")
        master = master.replace(
            "END:VEVENT\r\n",
            "RRULE:FREQ=WEEKLY;COUNT=10\r\n"
            "EXDATE:20261106T033000Z\r\n"
            "DESCRIPTION:Retain this folded\r\n note.\r\n"
            + alarm + "END:VEVENT\r\n",
        )
        override = (
            "BEGIN:VEVENT\r\nUID:utc-event@agentkit\r\n"
            "RECURRENCE-ID:20261113T033000Z\r\n"
            "SUMMARY:Override title\r\nDTSTART:20261113T050000Z\r\n"
            "DTEND:20261113T060000Z\r\nEND:VEVENT\r\n"
        )
        old = master.replace("END:VCALENDAR", override + "END:VCALENDAR")
        self._only("utc-event", old)
        _run(["update", "--uid", "utc-event", "--summary", "Renamed, still recurring"], self.port)
        saved = _CaldavHandler.events["utc-event"].decode("utf-8")
        self.assertEqual(saved, old.replace("SUMMARY:UTC\r\n\t Standup", r"SUMMARY:Renamed\, still recurring"))

    def test_refuses_recurring_reschedule_without_replacing_resource(self):
        old = EVENT_ICS_UTC.replace("END:VEVENT", "RRULE:FREQ=WEEKLY\r\nEND:VEVENT")
        self._only("utc-event", old)
        cp = _run(["update", "--uid", "utc-event", "--start", "2026-10-30T09:45:00+05:30"], self.port, check=False)
        self.assertEqual(cp.returncode, 1)
        self.assertIn("cannot reschedule a recurring event", cp.stderr)
        self.assertEqual(_CaldavHandler.events["utc-event"], old.encode("utf-8"))

    def test_update_all_day_title_preserves_date_properties(self):
        self._only("all-day-event", EVENT_ICS_ALL_DAY)
        _run(["update", "--uid", "all-day-event", "--summary", "Day off"], self.port)
        self.assertEqual(_CaldavHandler.events["all-day-event"], EVENT_ICS_ALL_DAY.replace("Holiday", "Day off").encode())

    def test_update_explicit_start_preserves_utc_representation(self):
        self._only("utc-event", EVENT_ICS_UTC)
        _run(["update", "--uid", "utc-event", "--start", "2026-10-30T09:15:00+05:30"], self.port)
        self.assertEqual(_CaldavHandler.events["utc-event"], EVENT_ICS_UTC.replace("T033000Z", "T034500Z").encode())

    def test_vtimezone_after_event_keeps_event_time(self):
        self._only("tz-after-event", EVENT_ICS_TZ_AFTER)
        cp = _run(["list", "--from", "2026-10-30T00:00:00+05:30", "--to", "2026-10-30T23:59:59+05:30"], self.port)
        self.assertIn("2026-10-30T15:00:00", cp.stdout)
        self.assertIn("Events: 1", cp.stdout)
        cp = _run(["freebusy", "--from", "2026-10-30T09:00:00+05:30", "--to", "2026-10-30T10:00:00+05:30"], self.port)
        self.assertIn("free: yes", cp.stdout)
        _run(["update", "--uid", "tz-after-event", "--summary", "Renamed"], self.port)
        ics = _CaldavHandler.events["tz-after-event"].decode("utf-8")
        self.assertIn("DTSTART;TZID=Asia/Kolkata:20261030T150000", ics)

    def test_list_utc_and_all_day_events(self):
        self._only("utc-event", EVENT_ICS_UTC)
        _CaldavHandler.events["all-day-event"] = EVENT_ICS_ALL_DAY.encode("utf-8")
        cp = _run(["list"], self.port)
        self.assertIn("UTC Standup", cp.stdout)
        self.assertIn("Holiday", cp.stdout)
        self.assertIn("Events: 2", cp.stdout)

    def test_list_tzid_and_all_day_events(self):
        _CaldavHandler.events["all-day-event"] = EVENT_ICS_ALL_DAY.encode("utf-8")
        cp = _run(["list"], self.port)
        self.assertIn("Math Class", cp.stdout)
        self.assertIn("Holiday", cp.stdout)
        self.assertIn("Events: 3", cp.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
