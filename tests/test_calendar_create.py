"""Offline regressions for explicit calendar creation."""
import copy
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bin"))
import teams4e_graph as backend
from teams4e_calendar import calendar_draft_payload
from teams4e_mock import MockTenant


def draft():
    return {
        "subject": "Synthetic planning",
        "start": "2026-10-06T10:00:00+03:00",
        "end": "2026-10-06T10:30:00+03:00",
        "required": ["one@example.test"],
        "optional": ["ONE@example.test", "two@example.test"],
        "online": True,
        "location": "Demo room",
        "body": "<p><b>Agenda</b></p>",
        "transactionId": "88f06b7f-f43e-42e8-8e98-a4fdc7ca0b34",
    }


class CalendarCancelTests(unittest.TestCase):
    event = {"id": "item/1", "isOrganizer": True, "type": "occurrence",
             "seriesMasterId": "parent", "attendees": [{"type": "required"}]}

    def test_cancels_exact_occurrence_and_never_retries(self):
        with mock.patch.object(backend, "mock_enabled", return_value=False), \
             mock.patch.object(backend, "ensure_graph_token", return_value="token"), \
             mock.patch.object(backend, "graph_json", side_effect=[self.event, {}]) as api:
            result, _ = backend.execute(["teams", "calendar", "event", "cancel",
                                         "--eventId", "item/1", "--comment", "Postponed"])
        self.assertEqual({"status": "accepted", "eventId": "item/1"}, result)
        self.assertTrue(api.call_args_list[0].args[0].startswith("/me/events/item%2F1?"))
        api.assert_called_with("/me/events/item%2F1/cancel", "token", method="POST",
                               payload={"comment": "Postponed"}, retry=False)

    def test_rechecks_organizer_and_target_before_writing(self):
        for change in ({"id": "other"}, {"type": "seriesMaster"}, {"type": None},
                       {"isCancelled": True}, {"attendees": []}, {"isOrganizer": False},
                       {"seriesMasterId": "item/1"}):
            with self.subTest(change=change), \
                 mock.patch.object(backend, "get_calendar_event", return_value={**self.event, **change}), \
                 mock.patch.object(backend, "graph_json") as post:
                with self.assertRaises(backend.BackendError):
                    backend.cancel_calendar_event("item/1", "", "token")
                post.assert_not_called()

    def test_transport_error_does_not_replay_cancellation(self):
        with mock.patch.object(backend, "get_calendar_event", return_value=self.event), \
             mock.patch.object(backend.urllib.request, "urlopen", side_effect=TimeoutError) as post:
            with self.assertRaises(backend.BackendError):
                backend.cancel_calendar_event("item/1", "", "token")
            self.assertEqual(1, post.call_count)

    def test_mock_cancel_persists_and_rejects_duplicate(self):
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.dict("os.environ", {"TEAMS4E_MOCK_STATE": str(Path(directory) / "mock.json")}):
            tenant = MockTenant()
            event = tenant.execute(["teams", "calendar", "event", "create",
                                    "--draft", json.dumps(draft())])["event"]
            args = ["teams", "calendar", "event", "cancel", "--eventId", event["id"]]
            self.assertEqual("accepted", tenant.execute(args)["status"])
            reloaded = MockTenant()
            self.assertTrue(reloaded._meeting_event(event["id"])["isCancelled"])
            with self.assertRaises(ValueError):
                reloaded.execute(args)


class CalendarEditTests(unittest.TestCase):
    event = {"id": "item/1", "isOrganizer": True, "type": "occurrence",
             "seriesMasterId": "parent", "changeKey": "v1", "@odata.etag": 'W/"v1"',
             "attendees": [], "body": {"content": "Original Teams information"}}

    def test_edit_is_conditional_and_only_changes_reviewed_fields(self):
        with mock.patch.object(backend, "mock_enabled", return_value=False), \
             mock.patch.object(backend, "ensure_graph_token", return_value="token"), \
             mock.patch.object(backend, "graph_json", side_effect=[self.event, self.event]) as api:
            backend.execute(["teams", "calendar", "event", "edit", "--eventId", "item/1",
                             "--changeKey", "v1", "--draft", '{"subject":"Design review"}'])
        api.assert_called_with("/me/events/item%2F1", "token", method="PATCH",
                               payload={"subject": "Design review"}, retry=False,
                               request_headers={"Prefer": 'outlook.timezone="UTC"', "If-Match": 'W/"v1"'})

    def test_stale_unowned_series_and_unsupported_changes_never_write(self):
        for fields, changes in [
                ({"type": "seriesMaster"}, {"subject": "Title"}),
                ({"changeKey": "v2"}, {"subject": "Title"}),
                ({"isOrganizer": False}, {"showAs": "busy"}),
                ({"isCancelled": True}, {"showAs": "free"}),
                ({"id": "different"}, {"showAs": "free"}),
                ({"locations": [{}, {}]}, {"location": "New room"}),
                ({}, {"body": ""}), ({}, {"required": []}), ({}, {"start": draft()["start"]}),
                ({}, {"optional": ["bad"], "required": []}), ({}, {})]:
            with self.subTest(fields=fields, changes=changes), \
                 mock.patch.object(backend, "get_calendar_event", return_value={**self.event, **fields}), \
                 mock.patch.object(backend, "graph_json") as api:
                with self.assertRaises(backend.BackendError):
                    backend.edit_calendar_event("item/1", "v1", changes, "token")
                api.assert_not_called()

    def test_guest_edits_retain_rooms_and_skip_original_body(self):
        room = {"type": "resource", "emailAddress": {"address": "blue@example.test"}}
        event = {**self.event, "attendees": [room]}
        with mock.patch.object(backend, "get_calendar_event", return_value=event), \
             mock.patch.object(backend, "graph_json", return_value=event) as api:
            backend.edit_calendar_event("item/1", "v1", {"required": ["pat@example.test"],
                                                       "optional": []}, "token")
            self.assertEqual({"attendees": [{"type": "required",
                                            "emailAddress": {"address": "pat@example.test"}}, room]},
                             api.call_args.kwargs["payload"])

    def test_delete_cannot_notify_guests_even_if_the_row_was_personal(self):
        for guests in (None, [{}]):
            with mock.patch.object(backend, "get_calendar_event",
                                   return_value={**self.event, "attendees": guests}), \
                 mock.patch.object(backend, "graph_json") as api:
                with self.assertRaises(backend.BackendError):
                    backend.edit_calendar_event("item/1", "v1", None, "token", delete=True)
                api.assert_not_called()
        with mock.patch.object(backend, "get_calendar_event", return_value=self.event), \
             mock.patch.object(backend, "graph_json", return_value={}) as api:
            result = backend.edit_calendar_event("item/1", "v1", None, "token", delete=True)
            self.assertEqual("deleted", result["status"])
            self.assertEqual("DELETE", api.call_args.kwargs["method"])
            self.assertFalse(api.call_args.kwargs["retry"])

    def test_mock_edit_and_delete_persist_across_sessions(self):
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.dict("os.environ", {"TEAMS4E_MOCK_STATE": str(Path(directory) / "mock.json")}):
            args = ["teams", "calendar", "event", "edit", "--eventId", "mock-calendar-0",
                    "--changeKey", "initial", "--draft", '{"subject":"Write","showAs":"oof"}']
            updated = MockTenant().execute(args)["event"]
            self.assertEqual("Write", MockTenant()._meeting_event("mock-calendar-0")["subject"])
            with self.assertRaises(ValueError):
                MockTenant().execute(args)
            MockTenant().execute(["teams", "calendar", "event", "delete", "--eventId",
                                  "mock-calendar-0", "--changeKey", updated["changeKey"]])
            with self.assertRaises(ValueError):
                MockTenant()._meeting_event("mock-calendar-0")


class CalendarCreateTests(unittest.TestCase):
    def availability_args(self):
        return ["teams", "calendar", "availability",
                "--payload", json.dumps({k: draft()[k] for k in ("required", "optional")}),
                "--searchStart", "2026-10-06T00:00:00Z", "--searchEnd", "2026-10-13T00:00:00Z",
                "--availabilityInterval", "15"]

    def test_draft_availability_uses_only_read_services_without_event_id(self):
        profile = {"mail": "me@example.test"}
        with mock.patch.object(backend, "mock_enabled", return_value=False), \
             mock.patch.object(backend, "ensure_graph_token", return_value="token"), \
             mock.patch.object(backend, "meeting_profile", return_value=profile), \
             mock.patch.object(backend, "graph_json", return_value={"value": []}) as request, \
             mock.patch.object(backend, "graph_collection_with_metadata",
                               return_value=([], None, True)) as own:
            result, _ = backend.execute(self.availability_args())
        self.assertEqual(1, request.call_count)
        self.assertEqual("/me/calendar/getSchedule", request.call_args.args[0])
        self.assertEqual(15, request.call_args.kwargs["payload"]["availabilityViewInterval"])
        self.assertTrue(own.call_args.args[0].startswith("/me/calendarView?"))
        self.assertEqual(["me@example.test", "one@example.test", "two@example.test"],
                         [p["email"] for p in result["participants"]])
        self.assertEqual("optional", result["participants"][-1]["type"])
        self.assertTrue(result["schedules"][0]["detailsComplete"])
        self.assertIn("error", result["schedules"][1])

    def test_mock_availability_never_creates_an_invitation(self):
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.dict("os.environ", {"TEAMS4E_MOCK_STATE": str(Path(directory) / "mock.json")}):
            tenant = MockTenant()
            before = copy.deepcopy(tenant.state)
            result = tenant.execute(self.availability_args())
            self.assertEqual(before, tenant.state)
            self.assertEqual(3, len(result["schedules"]))
            self.assertTrue(result["participants"][0]["isSelf"])

    def test_explicit_create_targets_selected_calendar_and_normalizes_dates(self):
        with mock.patch.object(backend, "graph_json", return_value={"id": "created"}) as post:
            result = backend.create_calendar_event(draft(), "token", "cal/id")
        self.assertEqual("created", result["status"])
        self.assertEqual("/me/calendars/cal%2Fid/events", post.call_args.args[0])
        self.assertEqual("POST", post.call_args.kwargs["method"])
        payload = post.call_args.kwargs["payload"]
        self.assertEqual("2026-10-06T07:00:00", payload["start"]["dateTime"])
        self.assertEqual("teamsForBusiness", payload["onlineMeetingProvider"])
        self.assertEqual(["required", "optional"], [a["type"] for a in payload["attendees"]])
        self.assertEqual(draft()["transactionId"], payload["transactionId"])
        self.assertEqual("<p><b>Agenda</b></p>", payload["body"]["content"])

    def test_non_online_appointment_needs_no_attendees_or_online_permission(self):
        data = {**draft(), "online": False, "required": [], "optional": []}
        with mock.patch.object(backend, "graph_json", return_value={"id": "created"}) as post:
            backend.create_calendar_event(data, "token")
        self.assertEqual("/me/calendar/events", post.call_args.args[0])
        self.assertNotIn("onlineMeetingProvider", post.call_args.kwargs["payload"])

    def test_bad_drafts_never_reach_graph(self):
        bad = [None, [], {}, {**draft(), "subject": ""},
               {**draft(), "start": "2026-10-06T10:00:00"},
               {**draft(), "end": "2026-10-06T07:00:00Z"},
               {**draft(), "end": "2026-10-20T07:00:00Z"},
               {**draft(), "transactionId": "not-a-uuid"},
               {**draft(), "online": "yes"},
               {**draft(), "required": ["not-an-address"]},
               {**draft(), "required": "one@example.test"},
               {**draft(), "showAs": "follow"},
               {**draft(), "recurrence": {}},
               {**draft(), "isAllDay": True},
               {**draft(), "body": {}}]
        with mock.patch.object(backend, "graph_json") as post:
            for item in bad:
                with self.subTest(item=item), self.assertRaises(backend.BackendError):
                    backend.create_calendar_event(item, "token")
            post.assert_not_called()

    def test_validation_does_not_modify_the_editable_source(self):
        data = draft()
        before = copy.deepcopy(data)
        calendar_draft_payload(data)
        self.assertEqual(before, data)

    def test_cli_creation_is_explicit_and_uses_existing_token(self):
        with mock.patch.object(backend, "mock_enabled", return_value=False), \
             mock.patch.object(backend, "ensure_graph_token", return_value="token"), \
             mock.patch.object(backend, "create_calendar_event", return_value={}) as create:
            backend.execute(["teams", "calendar", "event", "create", "--draft",
                             json.dumps(draft()), "--calendarId", "chosen"])
        create.assert_called_once_with(draft(), "token", calendar_id="chosen")

    def test_mock_create_persists_and_identical_retries_do_not_duplicate(self):
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.dict("os.environ", {"TEAMS4E_MOCK_STATE": str(Path(directory) / "mock.json")}):
            tenant = MockTenant()
            initial = len(tenant.state["calendarEvents"])
            args = ["teams", "calendar", "event", "create", "--draft", json.dumps(draft())]
            created = tenant.execute(args)["event"]
            again = MockTenant().execute(args)["event"]
            self.assertEqual(created["id"], again["id"])
            self.assertEqual(initial + 1, len(MockTenant().state["calendarEvents"]))
            self.assertEqual("organizer", created["responseStatus"]["response"])
            self.assertIn("onlineMeeting", created)
            read = MockTenant().execute(["teams", "calendar", "event", "get", "--eventId", created["id"]])
            self.assertEqual(created["body"], read["body"])


if __name__ == "__main__":
    unittest.main()
