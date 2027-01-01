"""Offline tests for the passive teams4e Microsoft Graph backend."""

from __future__ import annotations

import base64
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.parse
from pathlib import Path
from unittest import mock


BIN_DIR = Path(__file__).resolve().parents[1] / "bin"
sys.path.insert(0, str(BIN_DIR))

import teams4e_graph as backend  # noqa: E402
import teams4e_mock as mock_backend  # noqa: E402
from teams4e_cache import TeamsCache  # noqa: E402
from teams4e_mock import MockTenant  # noqa: E402


def jwt(claims: dict) -> str:
  """Create an unsigned JWT-shaped value for claim-decoding tests."""
  encoded = base64.urlsafe_b64encode(
      json.dumps(claims).encode("utf-8")
  ).rstrip(b"=").decode("ascii")
  return f"header.{encoded}.signature"


def write_credentials(
    path: Path,
    *,
    token: str = "graph-token",
    expires_at: int | None = None,
    refresh_token: str = "refresh-token",
) -> None:
  """Write one minimal shared M365 credential entry."""
  if expires_at is None:
    expires_at = int((time.time() + 3600) * 1000)
  store = {
      "m365|test": {
          "server_name": backend.SERVER_NAME,
          "server_url": backend.SERVER_URL,
          "client_id": "shared-client-id",
          "refresh_token": refresh_token,
          "graph_access_token": token,
          "graph_expires_at": expires_at,
      }
  }
  path.write_text(json.dumps(store), encoding="utf-8")


class GraphBackendTests(unittest.TestCase):

  def test_cached_recipients_survive_reopen_and_keep_direct_chat_identity(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "teams.sqlite3"
      with TeamsCache(path) as cache:
        cache.upsert_resources("chat", [{"id": "old-direct", "chatType": "oneOnOne",
            "lastMessagePreview": {"from": {"user": {"id": "ada", "displayName": "Ada"}}}}])
        cache.upsert_resources("member", [{"id": "opaque-member-id", "userId": "ada",
            "email": "ada@example.test", "displayName": "Ada"}], parent_id="old-direct")
        cache.upsert_resources("user", [{"id": "grace", "displayName": "Grace",
            "mail": "grace@example.test"}])
      with TeamsCache(path) as cache:
        result = cache.recipient_candidates()
        users = {user["id"]: user for user in result["users"]}
        self.assertEqual({"ada", "grace"}, set(users))
        self.assertEqual("old-direct", users["ada"]["chatId"])
        self.assertEqual("ada@example.test", users["ada"]["mail"])
        cache.clear()
        self.assertEqual({"chats": [], "users": []}, cache.recipient_candidates())

  def test_cached_message_sender_becomes_a_recipient_without_member_metadata(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "teams.sqlite3"
      with TeamsCache(path) as cache:
        cache.upsert_resources("chat", [{
            "id": "old-direct", "chatType": "oneOnOne"
        }])
        cache.upsert_messages("chat", "old-direct", [{
            "id": "message-1",
            "createdDateTime": "2026-11-09T09:00:00Z",
            "from": {"user": {"id": "ada", "displayName": "Ada"}},
            "body": {"content": "Earlier conversation"},
        }])
        cache.upsert_messages("channel", "general", [{
            "id": "message-2",
            "createdDateTime": "2026-11-09T10:00:00Z",
            "from": {"user": {"id": "grace", "displayName": "Grace"}},
            "body": {"content": "Earlier channel conversation"},
        }], team_id="team-1", channel_id="general")
      with TeamsCache(path) as cache:
        users = {user["id"]: user for user in cache.recipient_candidates()["users"]}
      self.assertEqual({"ada", "grace"}, set(users))
      self.assertEqual("Ada", users["ada"]["displayName"])
      self.assertEqual("old-direct", users["ada"]["chatId"])
      self.assertNotIn("chatId", users["grace"])

  def test_cached_recipient_dispatch_is_credential_free(self) -> None:
    with tempfile.TemporaryDirectory() as directory, mock.patch.dict(
        os.environ, {"TEAMS4E_CACHE": str(Path(directory) / "teams.sqlite3")}
    ), mock.patch.object(backend, "ensure_graph_token", side_effect=AssertionError("No login")):
      result, output = backend.execute(["teams", "cache", "recipient", "list"])
      self.assertEqual({"chats": [], "users": []}, result)
      self.assertEqual("json", output)

  def test_directory_search_populates_existing_private_resource_cache(self) -> None:
    user = {"id": "ada", "displayName": "Ada", "mail": "ada@example.test"}
    with tempfile.TemporaryDirectory() as directory, mock.patch.dict(
        os.environ, {"TEAMS4E_CACHE": str(Path(directory) / "teams.sqlite3")}
    ), mock.patch.object(backend, "ensure_graph_token", return_value="synthetic"), \
        mock.patch.object(backend, "search_users", return_value=[user]):
      backend.execute(["teams", "user", "search", "--query", "Ada"])
      self.assertEqual([user], backend.dispatch_cache(["teams", "cache", "recipient", "list"])["users"])

  def setUp(self) -> None:
    backend.TOKEN_COMMAND_CACHE = None

  def test_mock_delay_simulates_backend_latency_without_network(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      tenant = MockTenant(Path(directory) / "tenant.json")
      with (
          mock.patch.dict(os.environ, {"TEAMS4E_MOCK_DELAY_MS": "125"}),
          mock.patch.object(mock_backend.time, "sleep") as sleep,
      ):
        tenant.execute(["status"])
      sleep.assert_called_once_with(0.125)

  def test_legacy_executable_maps_former_environment_names(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      state_path = Path(directory) / "legacy-mock.json"
      environment = {
          key: value
          for key, value in os.environ.items()
          if not key.startswith("TEAMS4E_")
      }
      environment.update({
          "MSTEAMS_MOCK": "1",
          "MSTEAMS_MOCK_STATE": str(state_path),
      })

      result = subprocess.run(
          [str(BIN_DIR / "msteams-graph"), "status", "--output", "json"],
          check=True,
          capture_output=True,
          text=True,
          env=environment,
      )
      payload = json.loads(result.stdout)

      self.assertEqual("MockTenant", payload["authType"])
      self.assertEqual(str(state_path), payload["mockStateFile"])

  def test_status_decodes_shared_identity_without_refreshing(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "credentials.json"
      token = jwt({
          "preferred_username": "user@example.com",
          "tid": "tenant-id",
          "oid": "user-id",
          "appid": "existing-app-id",
      })
      write_credentials(path, token=token)

      status = backend.status_payload(path)

      self.assertEqual("user@example.com", status["connectedAs"])
      self.assertEqual("tenant-id", status["appTenant"])
      self.assertEqual("user-id", status["userId"])
      self.assertEqual("SharedGraphOAuth", status["authType"])
      self.assertEqual("fresh", status["graphTokenStatus"])

  def test_status_reports_logged_out_when_store_is_absent(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "missing.json"
      self.assertEqual("Logged out", backend.status_payload(path))

  def test_external_token_command_returns_short_lived_envelope(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "credentials.json"
      expires_at = int((time.time() + 3600) * 1000)
      write_credentials(path, token="shared-graph-token", expires_at=expires_at)
      output = io.StringIO()

      with mock.patch.dict(
          os.environ, {"TEAMS4E_CREDENTIALS": str(path)}, clear=False
      ), contextlib.redirect_stdout(output):
        self.assertEqual(0, backend.dispatch(["token", "--output", "json"]))

      payload = json.loads(output.getvalue())
      self.assertEqual("shared-graph-token", payload["access_token"])
      self.assertEqual(expires_at // 1000, payload["expires_at"])
      self.assertNotIn("refresh_token", payload)

  def test_argv_token_provider_is_cached_and_exposes_no_refresh_token(self) -> None:
    expires_at = int(time.time()) + 3600
    token = jwt({
        "preferred_username": "user@example.com",
        "oid": "user-id",
        "exp": expires_at,
    })
    completed = subprocess.CompletedProcess(
        ["token-provider", "--json"],
        0,
        stdout=json.dumps({"access_token": token, "expires_at": expires_at}),
        stderr="",
    )
    environment = {
        "TEAMS4E_TOKEN_COMMAND": json.dumps(["token-provider", "--json"]),
    }
    with (
        mock.patch.dict(os.environ, environment, clear=False),
        mock.patch.object(backend.subprocess, "run", return_value=completed) as run,
    ):
      first = backend.external_token_payload(Path("unused"))
      second = backend.external_token_payload(Path("unused"))
      status = backend.status_payload(Path("unused"))
    run.assert_called_once()
    self.assertEqual(token, first["access_token"])
    self.assertEqual(first, second)
    self.assertEqual(expires_at, first["expires_at"])
    self.assertEqual("ExternalTokenCommand", status["authType"])
    self.assertEqual("user@example.com", status["connectedAs"])
    self.assertNotIn("refresh_token", first)

  def test_stale_graph_token_refreshes_only_through_bootstrap(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "credentials.json"
      write_credentials(path, token="stale", expires_at=1)

      def refresh(requested_path: Path) -> None:
        self.assertEqual(path, requested_path)
        write_credentials(path, token="fresh")

      with mock.patch.object(backend, "run_bootstrap", side_effect=refresh) as run:
        self.assertEqual("fresh", backend.ensure_graph_token(path))
      run.assert_called_once_with(path)

  def test_graph_collection_follows_next_link(self) -> None:
    next_url = "https://graph.microsoft.com/v1.0/me/chats?$skiptoken=next"
    pages = [
        {"value": [{"id": "one"}], "@odata.nextLink": next_url},
        {"value": [{"id": "two"}]},
    ]
    with mock.patch.object(backend, "graph_json", side_effect=pages) as request:
      result = backend.graph_collection("/me/chats?$top=50", "token")
    self.assertEqual([{"id": "one"}, {"id": "two"}], result)
    self.assertEqual(next_url, request.call_args_list[1].args[0])

  def test_graph_collection_metadata_proves_unbounded_exhaustion(self) -> None:
    next_url = "https://graph.microsoft.com/v1.0/chats/chat/messages?page=2"
    pages = [
        {"value": [{"id": "new"}], "@odata.nextLink": next_url},
        {"value": [{"id": "old"}]},
    ]
    with mock.patch.object(backend, "graph_json", side_effect=pages):
      items, page_count, complete = backend.graph_collection_with_metadata(
          "/chats/chat/messages?$top=50", "token"
      )
    self.assertEqual([{"id": "new"}, {"id": "old"}], items)
    self.assertEqual(2, page_count)
    self.assertTrue(complete)

  def test_graph_collection_metadata_marks_in_page_truncation_partial(self) -> None:
    page = {"value": [{"id": "one"}, {"id": "two"}]}
    with mock.patch.object(backend, "graph_json", return_value=page):
      items, page_count, complete = backend.graph_collection_with_metadata(
          "/chats/chat/messages?$top=50", "token", limit=1
      )
    self.assertEqual([{"id": "one"}], items)
    self.assertEqual(1, page_count)
    self.assertFalse(complete)

  def test_export_message_history_reports_count_range_and_pages(self) -> None:
    messages = [
        {"id": "new", "createdDateTime": "2026-08-02T11:00:00Z"},
        {"id": "old", "createdDateTime": "2026-07-01T09:00:00Z"},
    ]
    with mock.patch.object(
        backend,
        "graph_collection_with_metadata",
        return_value=(messages, 7, True),
    ) as request:
      result = backend.export_message_history("chat:id", "token")
    self.assertIn("chat%3Aid", request.call_args.args[0])
    self.assertEqual(messages, result["value"])
    self.assertEqual({
        "complete": True,
        "pageCount": 7,
        "messageCount": 2,
        "oldestDateTime": "2026-07-01T09:00:00Z",
        "newestDateTime": "2026-08-02T11:00:00Z",
    }, result["history"])

  def test_graph_collection_rejects_repeated_next_link(self) -> None:
    repeated = "https://graph.microsoft.com/v1.0/me/chats?$skiptoken=loop"
    with mock.patch.object(
        backend,
        "graph_json",
        side_effect=[
            {"value": [], "@odata.nextLink": repeated},
            {"value": [], "@odata.nextLink": repeated},
        ],
    ):
      with self.assertRaisesRegex(backend.BackendError, "repeated"):
        backend.graph_collection("/me/chats", "token")

  def test_graph_request_never_forwards_token_to_external_host(self) -> None:
    with mock.patch.object(backend.urllib.request, "urlopen") as request:
      with self.assertRaisesRegex(backend.BackendError, "non-Graph"):
        backend.graph_json("https://example.com/collect", "secret-token")
    request.assert_not_called()

  def test_message_query_pairs_filter_with_matching_order(self) -> None:
    with mock.patch.object(backend, "graph_collection", return_value=[]) as request:
      backend.list_messages(
          "19:opaque@thread.v2", "token", "2026-08-01T00:00:00Z"
      )
    path = request.call_args.args[0]
    parsed = urllib.parse.urlparse(path)
    query = urllib.parse.parse_qs(parsed.query)
    self.assertIn("19%3Aopaque%40thread.v2", path)
    self.assertEqual(["lastModifiedDateTime desc"], query["$orderby"])
    self.assertEqual(
        ["lastModifiedDateTime gt 2026-08-01T00:00:00Z"], query["$filter"]
    )

  def test_message_query_stops_at_requested_preview_limit(self) -> None:
    with mock.patch.object(backend, "graph_collection", return_value=[]) as request:
      backend.list_messages("chat-id", "token", limit=75)
    self.assertEqual(75, request.call_args.kwargs["limit"])
    query = urllib.parse.parse_qs(urllib.parse.urlparse(request.call_args.args[0]).query)
    self.assertEqual(["createdDateTime desc"], query["$orderby"])
    self.assertNotIn("$filter", query)

  def test_latest_messages_follow_two_pages_without_reordering_by_edits(self) -> None:
    with mock.patch.object(backend, "graph_json", side_effect=[
        {"value": [{"id": "newest", "createdDateTime": "2026-09-26T10:00:00Z"}],
         "@odata.nextLink": "/older"},
        {"value": [{"id": "older", "createdDateTime": "2026-09-25T10:00:00Z"}]},
    ]) as request:
      rows = backend.list_messages("chat-id", "token", limit=100)
    query = urllib.parse.parse_qs(urllib.parse.urlparse(request.call_args_list[0].args[0]).query)
    self.assertEqual(["createdDateTime desc"], query["$orderby"])
    self.assertEqual(["newest", "older"], [row["id"] for row in rows])
    self.assertEqual(2, request.call_count)

  def test_chat_list_requests_last_message_preview(self) -> None:
    with mock.patch.object(backend, "graph_collection", return_value=[]) as request:
      backend.list_chats("token")
    query = urllib.parse.parse_qs(urllib.parse.urlparse(request.call_args.args[0]).query)
    self.assertEqual(["lastMessagePreview"], query["$expand"])

  def test_message_first_page_arrives_before_second_request_without_extra_calls(self) -> None:
    newest = [{"id": str(i)} for i in range(100, 50, -1)]
    older = [{"id": str(i)} for i in range(50, 0, -1)]
    progress = []

    def request(path, token, **kwargs):
      if path == "https://graph.microsoft.com/v1.0/page2":
        self.assertEqual([newest], progress)
        return {"value": older}
      return {"value": newest, "@odata.nextLink": "https://graph.microsoft.com/v1.0/page2"}

    with mock.patch.object(backend, "graph_json", side_effect=request) as calls:
      result = backend.list_messages("chat", "token", limit=100, first_page=progress.append)
    self.assertEqual(newest + older, result)
    self.assertEqual([newest], progress)
    self.assertEqual(2, calls.call_count)

  def test_cold_reader_opens_small_then_follows_opaque_continuation(self) -> None:
    newest = [{"id": str(i)} for i in range(40, 20, -1)]
    older = [{"id": str(i)} for i in range(20, 0, -1)]
    progress = []

    def request(path, token, **kwargs):
      if path == "/opaque-next":
        self.assertEqual([newest], progress)
        return {"value": older}
      params = urllib.parse.parse_qs(urllib.parse.urlparse(path).query)
      self.assertEqual(["20"], params["$top"])
      self.assertEqual(["createdDateTime desc"], params["$orderby"])
      return {"value": newest, "@odata.nextLink": "/opaque-next"}

    with mock.patch.object(backend, "graph_json", side_effect=request) as calls:
      result = backend.list_messages("chat", "token", limit=40, page_size=20,
                                     first_page=progress.append)
    self.assertEqual(newest + older, result)
    self.assertEqual(2, calls.call_count)

  def test_first_page_for_every_bounded_request_including_single_page(self) -> None:
    for limit in (None, 1, 50):
      with self.subTest(limit=limit):
        progress = []
        pages = [
            {"value": [{"id": str(i)} for i in range(50)], "@odata.nextLink": "page2"},
            {"value": [{"id": "older"}]},
        ]
        with mock.patch.object(backend, "graph_json", side_effect=pages):
          backend.list_messages("chat", "token", limit=limit, first_page=progress.append)
        self.assertEqual([] if limit is None else [pages[0]["value"][:limit]], progress)

  def test_progress_does_not_hide_pagination_failure(self) -> None:
    progress = []
    with mock.patch.object(backend, "graph_json", side_effect=[
        {"value": [{"id": "newest"}], "@odata.nextLink": "page2"},
        backend.BackendError("page failed"),
    ]):
      with self.assertRaisesRegex(backend.BackendError, "page failed"):
        backend.list_messages("chat", "token", limit=100, first_page=progress.append)
    self.assertEqual([[{"id": "newest"}]], progress)

  def test_execute_chat_list_delivers_progress_before_final_cache_write(self) -> None:
    progress = []
    with (
        mock.patch.object(backend, "mock_enabled", return_value=False),
        mock.patch.object(backend, "ensure_graph_token", return_value="fixture-token"),
        mock.patch.object(backend, "TeamsCache") as cache,
        mock.patch.object(backend, "graph_json", side_effect=[
            {"value": [{"id": "new"}], "@odata.nextLink": "page2"},
            {"value": [{"id": "old"}]},
        ]),
    ):
      def first_page(rows):
        cache.return_value.__enter__.return_value.upsert_messages.assert_not_called()
        progress.append(rows)

      result, _ = backend.execute(
          ["teams", "chat", "message", "list", "--chatId", "fixture", "--limit", "100"],
          progress=first_page,
      )
      cache.return_value.__enter__.return_value.upsert_messages.assert_called_once_with(
          "chat", "fixture", result)
    self.assertEqual([[{"id": "new"}]], progress)
    self.assertEqual([{"id": "new"}, {"id": "old"}], result)

  def test_meeting_context_uses_linked_calendar_event_and_members(self) -> None:
    def request(path: str, token: str, **kwargs: object) -> dict[str, object]:
      self.assertEqual("token", token)
      if path.startswith("/chats/"):
        return {
            "id": "meeting-chat",
            "chatType": "meeting",
            "onlineMeetingInfo": {"calendarEventId": "event:id"},
        }
      self.assertIn("/me/events/event%3Aid", path)
      self.assertIn("%24select=", path)
      selected = urllib.parse.parse_qs(
          urllib.parse.urlparse(path).query
      )["$select"][0].split(",")
      self.assertTrue({
          "location", "locations", "isCancelled", "responseStatus", "showAs",
          "allowNewTimeProposals", "isOrganizer", "responseRequested",
      }.issubset(selected))
      self.assertEqual(
          {"Prefer": 'outlook.timezone="UTC"'}, kwargs["request_headers"]
      )
      return {
          "start": {"dateTime": "2026-08-10T07:30:00", "timeZone": "UTC"},
          "end": {"dateTime": "2026-08-10T08:15:00", "timeZone": "UTC"},
      }

    members = [{"displayName": "Ada Lovelace"}]
    with (
        mock.patch.object(backend, "graph_json", side_effect=request) as graph,
        mock.patch.object(backend, "list_members", return_value=members),
    ):
      result = backend.get_meeting_context("meeting-chat", "token")
    self.assertEqual(2, graph.call_count)
    self.assertEqual(members, result["members"])
    self.assertEqual(
        "2026-08-10T07:30:00", result["event"]["start"]["dateTime"]
    )

  def test_meeting_event_batch_is_event_only_bounded_and_ordered(self) -> None:
    meetings = [
        {"chatId": "chat-1", "eventId": "event-1"},
        {"chatId": "chat-2", "eventId": "event-2"},
    ]

    def events(
        event_ids: list[str], token: str, *, batch_concurrency: int
    ) -> dict:
      self.assertEqual("token", token)
      self.assertEqual(["event-1", "event-2"], event_ids)
      self.assertEqual(2, batch_concurrency)
      return {
          "event-1": ({"id": "event-1"}, None),
          "event-2": (None, "calendar denied"),
      }

    with mock.patch.object(
        backend, "get_calendar_events_batch", side_effect=events
    ) as request:
      result = backend.list_meeting_events_batch(
          meetings, "token", meeting_concurrency=2
      )

    request.assert_called_once()
    self.assertEqual(["chat-1", "chat-2"], [item["chatId"] for item in result])
    self.assertEqual("event-1", result[0]["event"]["id"])
    self.assertIn("denied", result[1]["eventError"])

  def test_meeting_event_batch_resolves_event_id_missing_from_chat_list(
      self,
  ) -> None:
    meetings = [
        {"chatId": "chat-1"},
        {"chatId": "chat-2", "eventId": "event-2"},
    ]

    with (
        mock.patch.object(
            backend,
            "get_meeting_chat_metadata_batch",
            return_value={
                "chat-1": (
                    {"onlineMeetingInfo": {"calendarEventId": "event-1"}},
                    None,
                )
            },
        ) as chat_request,
        mock.patch.object(
            backend,
            "get_calendar_events_batch",
            side_effect=[
                {"event-2": ({"id": "event-2"}, None)},
                {"event-1": ({"id": "event-1"}, None)},
            ],
        ) as event_request,
    ):
      result = backend.list_meeting_events_batch(
          meetings, "token", meeting_concurrency=2
      )

    chat_request.assert_called_once_with(
        ["chat-1"], "token", batch_concurrency=2
    )
    self.assertEqual(2, event_request.call_count)
    self.assertEqual(["event-2"], event_request.call_args_list[0].args[0])
    self.assertEqual(["event-1"], event_request.call_args_list[1].args[0])
    self.assertEqual(["chat-1", "chat-2"], [item["chatId"] for item in result])
    self.assertEqual("event-1", result[0]["event"]["id"])
    self.assertEqual(
        "event-1", result[0]["onlineMeetingInfo"]["calendarEventId"]
    )

  def test_meeting_event_batch_reports_chat_without_calendar_event(self) -> None:
    with mock.patch.object(
        backend,
        "get_meeting_chat_metadata_batch",
        return_value={"chat-1": ({"onlineMeetingInfo": {}}, None)},
    ):
      result = backend.list_meeting_events_batch(
          [{"chatId": "chat-1"}], "token"
      )
    self.assertIn("no linked calendar event ID", result[0]["eventError"])

  def test_meeting_event_batch_resolves_by_join_url_when_event_id_missing(
      self,
  ) -> None:
    join_url = "https://teams.microsoft.com/l/meetup-join/test"
    meetings = [{"chatId": "chat-1"}]
    calendar_event = {
        "id": "event-from-calendar",
        "onlineMeeting": {"joinUrl": join_url},
    }

    with (
        mock.patch.object(
            backend,
            "get_meeting_chat_metadata_batch",
            return_value={
                "chat-1": (
                    {"onlineMeetingInfo": {"joinWebUrl": join_url}},
                    None,
                )
            },
        ),
        mock.patch.object(
            backend,
            "calendar_events_by_join_url",
            return_value={join_url.casefold(): calendar_event},
        ),
        mock.patch.object(backend, "get_calendar_events_batch") as event_request,
    ):
      result = backend.list_meeting_events_batch(meetings, "token")

    event_request.assert_not_called()
    self.assertEqual("event-from-calendar", result[0]["event"]["id"])

  def test_meeting_event_batch_falls_back_on_stale_event_id(self) -> None:
    join_urls = {
        "chat-1": "https://teams.microsoft.com/l/meetup-join/stale-1",
        "chat-2": "https://teams.microsoft.com/l/meetup-join/stale-2",
    }
    meetings = [
        {"chatId": "chat-1", "eventId": "stale-event-1"},
        {"chatId": "chat-2", "eventId": "stale-event-2"},
    ]
    calendar_events = {
        url.casefold(): {"id": f"fresh-event-{index}"}
        for index, url in enumerate(join_urls.values(), start=1)
    }

    with (
        mock.patch.object(
            backend,
            "get_calendar_events_batch",
            side_effect=lambda event_ids, _token, **_kwargs: {
                event_id: (None, "Microsoft Graph HTTP 404: event not found")
                for event_id in event_ids
            },
        ),
        mock.patch.object(
            backend,
            "get_meeting_chat_metadata_batch",
            return_value={
                chat_id: (
                    {"onlineMeetingInfo": {"joinWebUrl": join_url}},
                    None,
                )
                for chat_id, join_url in join_urls.items()
            },
        ) as metadata_batch,
        mock.patch.object(
            backend,
            "calendar_events_by_join_url",
            return_value=calendar_events,
        ) as calendar_scan,
    ):
      result = backend.list_meeting_events_batch(
          meetings, "token", meeting_concurrency=2
      )

    calendar_scan.assert_called_once_with(
        "token", needed_join_urls=set(join_urls.values())
    )
    metadata_batch.assert_called_once_with(
        ["chat-1", "chat-2"], "token", batch_concurrency=2
    )
    self.assertEqual(
        ["fresh-event-1", "fresh-event-2"],
        [record["event"]["id"] for record in result],
    )

  def test_calendar_event_json_batch_caps_requests_and_parses_errors(self) -> None:
    event_ids = [f"event-{index}" for index in range(21)]

    def batch(_path: str, token: str, **kwargs: object) -> dict:
      self.assertEqual("token", token)
      self.assertEqual("POST", kwargs["method"])
      requests = kwargs["payload"]["requests"]  # type: ignore[index]
      self.assertLessEqual(len(requests), backend.OUTLOOK_JSON_BATCH_LIMIT)
      responses = []
      for request in requests:
        event_id = urllib.parse.unquote(
            request["url"].split("/events/", 1)[1].split("?", 1)[0]
        )
        if event_id == "event-20":
          responses.append({
              "id": request["id"],
              "status": 404,
              "body": {"error": {"message": "event not found"}},
          })
        else:
          responses.append({
              "id": request["id"], "status": 200, "body": {"id": event_id}
          })
      return {"responses": responses}

    with mock.patch.object(backend, "graph_json", side_effect=batch) as request:
      result = backend.get_calendar_events_batch(event_ids, "token")

    self.assertEqual(11, request.call_count)
    self.assertEqual("event-0", result["event-0"][0]["id"])
    self.assertIsNone(result["event-20"][0])
    self.assertIn("HTTP 404", result["event-20"][1])

  def test_meeting_chat_metadata_uses_twenty_request_json_batches(self) -> None:
    chat_ids = [f"chat-{index}" for index in range(21)]

    def batch(_path: str, _token: str, **kwargs: object) -> dict:
      requests = kwargs["payload"]["requests"]  # type: ignore[index]
      self.assertLessEqual(len(requests), backend.GRAPH_JSON_BATCH_LIMIT)
      return {
          "responses": [
              {
                  "id": request["id"],
                  "status": 200,
                  "body": {
                      "chatType": "meeting",
                      "onlineMeetingInfo": {"calendarEventId": request["id"]},
                  },
              }
              for request in requests
          ]
      }

    with mock.patch.object(backend, "graph_json", side_effect=batch) as request:
      result = backend.get_meeting_chat_metadata_batch(chat_ids, "token")

    self.assertEqual(2, request.call_count)
    self.assertEqual(chat_ids, list(result))
    self.assertTrue(
        all(metadata is not None for metadata, _error in result.values())
    )

  def test_get_meeting_context_resolves_by_join_url(self) -> None:
    join_url = "https://teams.microsoft.com/l/meetup-join/context"
    calendar_event = {
        "id": "event-context",
        "start": {"dateTime": "2026-08-10T08:30:00", "timeZone": "UTC"},
        "onlineMeeting": {"joinUrl": join_url},
    }

    with (
        mock.patch.object(
            backend,
            "graph_json",
            return_value={
                "chatType": "meeting",
                "onlineMeetingInfo": {"joinWebUrl": join_url},
            },
        ),
        mock.patch.object(backend, "list_members", return_value=[]),
        mock.patch.object(
            backend,
            "find_calendar_event_by_join_url",
            return_value=calendar_event,
        ) as lookup,
    ):
      result = backend.get_meeting_context("chat-1", "token")

    lookup.assert_called_once()
    self.assertEqual("event-context", result["event"]["id"])
    self.assertIsNone(result.get("eventError"))

  def test_calendar_events_by_join_url_exits_early_when_join_url_matches(self) -> None:
    join_url = "https://teams.microsoft.com/l/meetup-join/19%3ameeting_test%40thread.v2/0"
    matched = {
        "id": "event-1",
        "onlineMeeting": {"joinUrl": join_url},
    }

    with mock.patch.object(
        backend,
        "iterate_calendar_view_events",
        return_value=iter([matched]),
    ) as iterator:
      result = backend.calendar_events_by_join_url(
          "token",
          needed_join_urls={join_url},
      )

    self.assertGreaterEqual(iterator.call_count, 1)
    self.assertLessEqual(
        iterator.call_count, backend.CALENDAR_LOOKUP_CHUNK_PARALLEL)
    self.assertEqual("event-1", result[join_url.casefold()]["id"])

  def meeting_row(self, event_id, hours, **extra):
    start = backend.datetime.now(backend.timezone.utc) + backend.timedelta(hours=hours)
    return {
        "id": event_id,
        "start": {"dateTime": start.isoformat(), "timeZone": "UTC"},
        "end": {"dateTime": (start + backend.timedelta(hours=1)).isoformat(), "timeZone": "UTC"},
        **extra,
    }

  def test_recurring_master_uses_paginated_instances_and_exceptions(self) -> None:
    moved = self.meeting_row("moved", 3, type="exception", location={"displayName": "New room"})
    with mock.patch.object(backend, "graph_json", side_effect=[
        {"value": [
            self.meeting_row("later", 48),
            self.meeting_row("cancelled", 1, isCancelled=True),
            self.meeting_row("declined", 2, responseStatus={"response": "declined"}),
        ], "@odata.nextLink": "/instances-page-2"},
        {"value": [moved, self.meeting_row("expired", -3)]},
    ]) as request:
      event, error = backend.next_recurring_event(
          {"id": "master/id", "type": "seriesMaster"}, "token")
    self.assertIsNone(error)
    self.assertEqual("moved", event["id"])
    self.assertEqual("master/id", event["seriesMasterId"])
    self.assertEqual("New room", event["location"]["displayName"])
    self.assertIn("/master%2Fid/instances?", request.call_args_list[0].args[0])
    self.assertEqual(2, request.call_count)

  def test_old_occurrence_resolves_series_and_prefers_ongoing(self) -> None:
    with mock.patch.object(backend, "graph_collection", return_value=[
        self.meeting_row("tomorrow", 24), self.meeting_row("ongoing", -0.5),
    ]) as request:
      event, error = backend.next_recurring_event(
          self.meeting_row("old", -48, seriesMasterId="master"), "token")
    self.assertIsNone(error)
    self.assertEqual("ongoing", event["id"])
    self.assertIn("/master/instances?", request.call_args.args[0])

  def test_ended_series_has_no_upcoming_occurrence(self) -> None:
    with mock.patch.object(backend, "graph_collection", return_value=[]):
      event, error = backend.next_recurring_event(
          {"id": "master", "type": "seriesMaster"}, "token")
    self.assertIsNone(event)
    self.assertIn(f"{backend.CALENDAR_LOOKUP_FUTURE_DAYS} days", error)

  def test_series_permission_failure_does_not_return_master(self) -> None:
    with mock.patch.object(backend, "graph_collection",
                           side_effect=backend.BackendError("HTTP 403")):
      event, error = backend.next_recurring_event(
          {"id": "master", "type": "seriesMaster"}, "token")
    self.assertIsNone(event)
    self.assertIn("403", error)

  def test_single_event_needs_no_instances_request(self) -> None:
    single = self.meeting_row("single", 24, type="singleInstance")
    with mock.patch.object(backend, "graph_collection") as request:
      self.assertEqual((single, None), backend.next_recurring_event(single, "token"))
    request.assert_not_called()

  def test_recurring_batch_shares_one_instances_request_per_series(self) -> None:
    with (
        mock.patch.object(backend, "get_calendar_events_batch", return_value={
            "master": ({"id": "master", "type": "seriesMaster"}, None),
        }),
        mock.patch.object(backend, "graph_collection",
                          return_value=[self.meeting_row("next", 24)]) as request,
    ):
      rows = backend.list_meeting_events_batch([
          {"chatId": "one", "eventId": "master"},
          {"chatId": "two", "eventId": "master"},
      ], "token")
    request.assert_called_once()
    self.assertEqual(["next", "next"], [row["event"]["id"] for row in rows])

  def test_recurring_batch_clears_stale_event_when_series_ends(self) -> None:
    with (
        mock.patch.object(backend, "get_calendar_events_batch", return_value={
            "master": ({"id": "master", "type": "seriesMaster"}, None),
        }),
        mock.patch.object(backend, "graph_collection", return_value=[]),
    ):
      rows = backend.list_meeting_events_batch([
          {"chatId": "one", "eventId": "master"},
      ], "token")
    self.assertIn("event", rows[0])
    self.assertIsNone(rows[0]["event"])
    self.assertIn("No upcoming occurrence", rows[0]["eventError"])

  def test_calendar_lookup_chooses_nearest_despite_response_and_page_order(self) -> None:
    url = "https://teams.microsoft.com/l/meetup-join/demo"
    now = backend.datetime.now(backend.timezone.utc)
    late_seen = threading.Event()

    def events(_token, **kwargs):
      self.assertIsNone(kwargs["max_pages"])
      if kwargs["start"] < now + backend.timedelta(days=1):
        self.assertTrue(late_seen.wait(2))
        yield self.meeting_row("cancelled", 1, isCancelled=True, onlineMeeting={"joinUrl": url})
        yield self.meeting_row("later-on-page", 48, onlineMeeting={"joinUrl": url})
        yield self.meeting_row("nearest", 3, onlineMeeting={"joinUrl": url})
      else:
        yield self.meeting_row("later-response", 24 * 8, onlineMeeting={"joinUrl": url})
        late_seen.set()

    with mock.patch.object(backend, "iterate_calendar_view_events", side_effect=events):
      rows = backend.calendar_events_by_join_url("token", needed_join_urls={url})
    self.assertEqual("nearest", rows[url]["id"])

  def test_calendar_lookup_reaches_full_future_horizon(self) -> None:
    url = "https://teams.microsoft.com/l/meetup-join/demo"
    now = backend.datetime.now(backend.timezone.utc)

    def events(_token, **kwargs):
      self.assertIsNone(kwargs["max_pages"])
      if kwargs["start"] > now + backend.timedelta(days=48):
        yield self.meeting_row("distant", 24 * 55, onlineMeeting={"joinUrl": url})

    with mock.patch.object(backend, "iterate_calendar_view_events", side_effect=events) as request:
      rows = backend.calendar_events_by_join_url("token", needed_join_urls={url})
    self.assertEqual("distant", rows[url]["id"])
    self.assertGreater(request.call_count, 4)

  def test_meeting_suggestions_preserve_duration_and_rank_attendees(self) -> None:
    event = {
        "id": "event:id",
        "start": {"dateTime": "2026-08-10T07:30:00", "timeZone": "UTC"},
        "end": {"dateTime": "2026-08-10T08:15:00", "timeZone": "UTC"},
        "allowNewTimeProposals": True,
        "isOrganizer": False,
        "isCancelled": False,
        "organizer": {
            "emailAddress": {"name": "Grace", "address": "grace@example.test"}
        },
        "attendees": [
            {
                "type": "required",
                "emailAddress": {
                    "name": "Current User",
                    "address": "user@example.test",
                },
            },
            {
                "type": "optional",
                "emailAddress": {"name": "Ada", "address": "ada@example.test"},
            },
            {
                "type": "resource",
                "emailAddress": {"name": "Room 4", "address": "room4@example.test"},
            },
        ],
    }
    graph_result = {
        "emptySuggestionsReason": "",
        "meetingTimeSuggestions": [{
            "confidence": 100,
            "meetingTimeSlot": {
                "start": {"dateTime": "2026-08-11T07:30:00", "timeZone": "UTC"},
                "end": {"dateTime": "2026-08-11T08:15:00", "timeZone": "UTC"},
            },
        }],
    }
    with (
        mock.patch.object(backend, "get_calendar_event", return_value=event),
        mock.patch.object(
            backend,
            "graph_json",
            side_effect=[
                {"mail": "user@example.test", "userPrincipalName": "user@example.test"},
                graph_result,
            ],
        ) as request,
    ):
      result = backend.get_meeting_time_suggestions(
          "event:id",
          "2026-08-09T00:00:00Z",
          "2026-08-17T00:00:00Z",
          "token",
          max_candidates=6,
          minimum_confidence=60,
          activity_domain="work",
      )

    self.assertEqual(100, result["suggestions"][0]["confidence"])
    self.assertEqual("/me/findMeetingTimes", request.call_args_list[1].args[0])
    payload = request.call_args_list[1].kwargs["payload"]
    self.assertEqual("PT45M", payload["meetingDuration"])
    self.assertEqual(6, payload["maxCandidates"])
    self.assertEqual(60, payload["minimumAttendeePercentage"])
    self.assertEqual("work", payload["timeConstraint"]["activityDomain"])
    attendees = {
        item["emailAddress"]["address"]: item["type"]
        for item in payload["attendees"]
    }
    self.assertEqual({
        "grace@example.test": "required",
        "ada@example.test": "required",
        "room4@example.test": "resource",
    }, attendees)
    self.assertNotIn("user@example.test", attendees)

  def test_meeting_suggestions_keep_manual_fallback_on_permission_error(self) -> None:
    event = {
        "id": "event-id",
        "start": {"dateTime": "2026-08-10T07:30:00", "timeZone": "UTC"},
        "end": {"dateTime": "2026-08-10T08:00:00", "timeZone": "UTC"},
        "allowNewTimeProposals": True,
        "isOrganizer": False,
    }
    with (
        mock.patch.object(backend, "get_calendar_event", return_value=event),
        mock.patch.object(
            backend,
            "graph_json",
            side_effect=[
                {"mail": "user@example.test"},
                backend.BackendError("Microsoft Graph HTTP 403: shared calendar denied"),
            ],
        ),
    ):
      result = backend.get_meeting_time_suggestions(
          "event-id", "2026-08-09T00:00:00Z", "2026-08-17T00:00:00Z", "token"
      )
    self.assertEqual([], result["suggestions"])
    self.assertIn("403", result["suggestionError"])

  def test_meeting_participants_are_deduplicated_with_self_first(self) -> None:
    profile = {
        "displayName": "Current User",
        "mail": "user@example.test",
        "userPrincipalName": "USER@example.test",
    }
    event = {
        "isOrganizer": False,
        "responseStatus": {"response": "notResponded"},
        "organizer": {
            "emailAddress": {
                "name": "Grace Hopper",
                "address": "grace@example.test",
            }
        },
        "attendees": [
            {
                "type": "required",
                "status": {"response": "accepted"},
                "emailAddress": {
                    "name": "Current User",
                    "address": "user@example.test",
                },
            },
            {
                "type": "required",
                "status": {"response": "accepted"},
                "emailAddress": {
                    "name": "Grace Hopper",
                    "address": "GRACE@example.test",
                },
            },
            {
                "type": "optional",
                "emailAddress": {
                    "name": "Ada Lovelace",
                    "address": "ada@example.test",
                },
            },
        ],
    }

    participants = backend.meeting_schedule_participants(event, profile)

    self.assertEqual(
        ["user@example.test", "grace@example.test", "ada@example.test"],
        [participant["email"].casefold() for participant in participants],
    )
    self.assertTrue(participants[0]["isSelf"])
    self.assertTrue(participants[1]["isOrganizer"])
    self.assertEqual("accepted", participants[0]["response"])

  def test_get_schedule_posts_documented_utc_payload(self) -> None:
    graph_result = {
        "value": [{"scheduleId": "user@example.test", "scheduleItems": []}]
    }
    with mock.patch.object(
        backend, "graph_json", return_value=graph_result
    ) as request:
      result = backend.get_schedule_batch(
          ["user@example.test", "ada@example.test"],
          "2026-08-10T09:00:00+03:00",
          "2026-08-10T18:00:00+03:00",
          30,
          "token",
      )

    self.assertEqual("user@example.test", result[0]["scheduleId"])
    request.assert_called_once()
    self.assertEqual("/me/calendar/getSchedule", request.call_args.args[0])
    self.assertEqual("POST", request.call_args.kwargs["method"])
    self.assertEqual(
        {"Prefer": 'outlook.timezone="UTC"'},
        request.call_args.kwargs["request_headers"],
    )
    payload = request.call_args.kwargs["payload"]
    self.assertEqual(
        ["user@example.test", "ada@example.test"], payload["schedules"]
    )
    self.assertEqual(
        {"dateTime": "2026-08-10T06:00:00", "timeZone": "UTC"},
        payload["startTime"],
    )
    self.assertEqual(30, payload["availabilityViewInterval"])

  def test_get_schedules_batches_at_twenty_and_preserves_order(self) -> None:
    participants = [
        {"email": f"person-{index:02d}@example.test"}
        for index in range(23)
    ]
    calls: list[list[str]] = []

    def schedule_batch(
        addresses: list[str], *_args: object
    ) -> list[dict[str, object]]:
      calls.append(addresses)
      if addresses[0] == "person-20@example.test":
        raise backend.BackendError("calendar sharing denied")
      return [
          {"scheduleId": address, "scheduleItems": []}
          for address in reversed(addresses)
      ]

    with mock.patch.object(
        backend, "get_schedule_batch", side_effect=schedule_batch
    ):
      schedules, errors = backend.get_meeting_schedules(
          participants,
          "2026-08-10T00:00:00Z",
          "2026-08-12T00:00:00Z",
          30,
          "token",
      )

    self.assertEqual([3, 20], sorted(len(call) for call in calls))
    self.assertEqual(
        [participant["email"] for participant in participants],
        [schedule["scheduleId"] for schedule in schedules],
    )
    self.assertEqual(["calendar sharing denied"], errors)
    self.assertIn("denied", schedules[-1]["error"]["message"])

  def test_meeting_availability_keeps_suggestions_when_schedules_fail(self) -> None:
    event = {
        "id": "event-id",
        "start": {"dateTime": "2026-08-10T07:30:00", "timeZone": "UTC"},
        "end": {"dateTime": "2026-08-10T08:00:00", "timeZone": "UTC"},
        "allowNewTimeProposals": True,
        "isOrganizer": False,
        "isCancelled": False,
        "organizer": {
            "emailAddress": {
                "name": "Grace",
                "address": "grace@example.test",
            }
        },
    }
    suggestion_result = {
        "suggestions": [{"confidence": 90}],
        "search": {"activityDomain": "work"},
    }
    with (
        mock.patch.object(backend, "get_calendar_event", return_value=event),
        mock.patch.object(
            backend,
            "meeting_profile",
            return_value={"mail": "user@example.test"},
        ),
        mock.patch.object(
            backend,
            "find_meeting_time_suggestions",
            return_value=suggestion_result,
        ),
        mock.patch.object(
            backend,
            "get_meeting_schedules",
            return_value=(
                [{"scheduleId": "user@example.test", "error": {}}],
                ["getSchedule denied"],
            ),
        ),
        mock.patch.object(backend, "graph_json", side_effect=backend.BackendError("calendar denied")),
    ):
      result = backend.get_meeting_availability(
          "event-id",
          "2026-08-10T00:00:00Z",
          "2026-08-12T00:00:00Z",
          "token",
      )

    self.assertEqual(90, result["suggestions"][0]["confidence"])
    self.assertIn("getSchedule denied", result["scheduleError"])
    self.assertTrue(result["proposalAllowed"])

  def test_meeting_response_uses_documented_event_action(self) -> None:
    event = {"id": "event:id", "isOrganizer": False, "isCancelled": False}
    with (
        mock.patch.object(backend, "get_calendar_event", return_value=event),
        mock.patch.object(backend, "graph_json", return_value={}) as request,
    ):
      result = backend.respond_to_meeting(
          "event:id", "tentativelyAccepted", "I may be late", "token"
      )

    self.assertEqual(
        "/me/events/event%3Aid/tentativelyAccept",
        request.call_args.args[0],
    )
    self.assertEqual("POST", request.call_args.kwargs["method"])
    self.assertEqual(
        {"comment": "I may be late", "sendResponse": True},
        request.call_args.kwargs["payload"],
    )
    self.assertEqual(
        "tentativelyAccepted", result["event"]["responseStatus"]["response"]
    )

  def test_blank_acceptance_suppresses_only_the_organizer_response(self) -> None:
    for response, comment, notify in [
        ("accepted", "", False),
        ("accepted", " \t\n", False),
        ("accepted", "See you there", True),
        ("tentativelyAccepted", "", True),
        ("declined", "", True),
    ]:
      with self.subTest(response=response, comment=comment):
        event = {"id": "event-one", "isOrganizer": False, "isCancelled": False}
        with (
            mock.patch.object(backend, "get_calendar_event", return_value=event),
            mock.patch.object(backend, "graph_json", return_value={}) as request,
        ):
          result = backend.respond_to_meeting("event-one", response, comment, "token")
        expected = {"sendResponse": True, "comment": comment} if notify else {"sendResponse": False}
        self.assertEqual(expected, request.call_args.kwargs["payload"])
        self.assertEqual(response, result["event"]["responseStatus"]["response"])
        request.assert_called_once()

  def test_accept_without_note_omits_comment_on_the_wire(self) -> None:
    for extra in ([], ["--comment", ""], ["--comment", " \t\n"]):
      with (
          self.subTest(args=extra),
          mock.patch.object(backend, "mock_enabled", return_value=False),
          mock.patch.object(backend, "ensure_graph_token", return_value="token"),
          mock.patch.object(backend, "get_calendar_event", return_value={"id": "invite"}),
          mock.patch.object(backend.urllib.request, "urlopen", return_value=io.BytesIO()) as send,
      ):
        result, _ = backend.execute([
            "teams", "meeting", "respond", "--eventId", "invite",
            "--response", "accepted", *extra,
        ])
        send.assert_called_once()
        request = send.call_args.args[0]
        self.assertEqual("POST", request.get_method())
        self.assertEqual(backend.GRAPH_ROOT + "/me/events/invite/accept", request.full_url)
        self.assertEqual({"sendResponse": False}, json.loads(request.data))
        self.assertEqual("accepted", result["event"]["responseStatus"]["response"])

  def test_follow_is_not_fabricated_or_sent_to_an_undocumented_endpoint(self) -> None:
    for response in ("follow", "following"):
      with self.subTest(response=response):
        with (
            mock.patch.object(backend, "get_calendar_event") as read,
            mock.patch.object(backend, "graph_json") as request,
        ):
          with self.assertRaisesRegex(backend.BackendError, "Unsupported meeting response"):
            backend.respond_to_meeting("event-one", response, "", "token")
        read.assert_not_called()
        request.assert_not_called()

  def test_propose_new_meeting_time_posts_tentative_response(self) -> None:
    event = {
        "id": "event:id",
        "allowNewTimeProposals": True,
        "isOrganizer": False,
        "isCancelled": False,
        "responseStatus": {"response": "accepted"},
    }
    with (
        mock.patch.object(backend, "get_calendar_event", return_value=event),
        mock.patch.object(backend, "graph_json", return_value={}) as request,
    ):
      result = backend.propose_new_meeting_time(
          "event:id",
          "2026-08-11T07:30:00Z",
          "2026-08-11T08:15:00Z",
          "Could we move this?",
          "token",
      )
    self.assertEqual(
        "/me/events/event%3Aid/tentativelyAccept", request.call_args.args[0]
    )
    self.assertEqual("POST", request.call_args.kwargs["method"])
    payload = request.call_args.kwargs["payload"]
    self.assertTrue(payload["sendResponse"])
    self.assertEqual("Could we move this?", payload["comment"])
    self.assertEqual(
        "2026-08-11T07:30:00", payload["proposedNewTime"]["start"]["dateTime"]
    )
    self.assertEqual("proposed", result["status"])
    self.assertEqual("tentativelyAccepted", result["event"]["responseStatus"]["response"])

  def test_meeting_context_keeps_members_when_calendar_access_fails(self) -> None:
    with (
        mock.patch.object(
            backend,
            "graph_json",
            side_effect=[
                {
                    "chatType": "meeting",
                    "onlineMeetingInfo": {"calendarEventId": "event-id"},
                },
                backend.BackendError("Microsoft Graph HTTP 403: denied"),
            ],
        ),
        mock.patch.object(
            backend, "list_members", return_value=[{"displayName": "Ada"}]
        ),
    ):
      result = backend.get_meeting_context("meeting-chat", "token")
    self.assertEqual("Ada", result["members"][0]["displayName"])
    self.assertIn("403", result["eventError"])

  def test_meeting_transcript_resolves_join_url_and_latest_vtt(self) -> None:
    context = {
        "event": {
            "subject": "Architecture review",
            "onlineMeeting": {"joinUrl": "https://teams.test/join?id=one"},
        },
        "onlineMeetingInfo": {},
    }
    transcripts = [
        {"id": "older", "endDateTime": "2026-08-01T09:00:00Z"},
        {"id": "latest:id", "endDateTime": "2026-08-02T09:00:00Z"},
    ]
    with (
        mock.patch.object(backend, "get_meeting_context", return_value=context),
        mock.patch.object(
            backend,
            "graph_json",
            return_value={"value": [{"id": "meeting:id"}]},
        ) as graph,
        mock.patch.object(
            backend, "graph_collection", return_value=transcripts
        ) as collection,
        mock.patch.object(
            backend, "graph_text", return_value="WEBVTT\n\n<v Ada>Hello</v>"
        ) as content,
    ):
      result = backend.get_meeting_transcript("chat:id", "token")
    filter_query = urllib.parse.parse_qs(
        urllib.parse.urlparse(graph.call_args.args[0]).query
    )["$filter"][0]
    self.assertEqual("JoinWebUrl eq 'https://teams.test/join?id=one'", filter_query)
    self.assertIn("meeting%3Aid/transcripts", collection.call_args.args[0])
    self.assertIn("latest%3Aid/content", content.call_args.args[0])
    self.assertEqual("text/vtt", content.call_args.kwargs["accept"])
    self.assertEqual("latest:id", result["transcript"]["id"])
    self.assertEqual("text/vtt", result["contentType"])

  def test_meeting_transcript_falls_back_without_speaker_attribution(self) -> None:
    context = {
        "event": {
            "onlineMeeting": {"joinUrl": "https://teams.test/join?id=one"},
        },
        "onlineMeetingInfo": {},
    }
    with (
        mock.patch.object(backend, "get_meeting_context", return_value=context),
        mock.patch.object(
            backend,
            "graph_json",
            return_value={"value": [{"id": "meeting-id"}]},
        ),
        mock.patch.object(
            backend,
            "graph_collection",
            return_value=[{"id": "transcript-id"}],
        ),
        mock.patch.object(
            backend,
            "graph_text",
            side_effect=[
                backend.BackendError(
                    "Microsoft Graph transcript HTTP 403: "
                    "SpeakerAttributionNotAllowed"
                ),
                "00:00:00.000 --> 00:00:02.000\nHello",
            ],
        ) as content,
    ):
      result = backend.get_meeting_transcript("chat-id", "token")
    self.assertEqual(2, content.call_count)
    self.assertEqual("text/vtt", content.call_args_list[0].kwargs["accept"])
    self.assertEqual(
        "application/vnd.microsoft.graph.transcript+text",
        content.call_args_list[1].kwargs["accept"],
    )
    self.assertEqual(
        "application/vnd.microsoft.graph.transcript+text",
        result["contentType"],
    )
    self.assertIn("Hello", result["content"])

  def test_member_batch_uses_tui_equivalent_calls_and_preserves_order(self) -> None:
    def members(chat_id: str, token: str) -> list[dict[str, str]]:
      self.assertEqual("token", token)
      return [{"displayName": chat_id}]

    with mock.patch.object(backend, "list_members", side_effect=members) as request:
      result = backend.list_chat_members_batch(
          ["chat-2", "chat-1", "chat-2"],
          "token",
          member_concurrency=2,
      )
    self.assertEqual(2, request.call_count)
    self.assertEqual(["chat-2", "chat-1"], [item["chatId"] for item in result])
    self.assertTrue(all(item["membersLoaded"] for item in result))
    self.assertEqual("chat-2", result[0]["members"][0]["displayName"])

  def test_bounded_collection_stops_before_another_page(self) -> None:
    with mock.patch.object(
        backend,
        "graph_json",
        return_value={
            "value": [{"id": "chat-1"}, {"id": "chat-2"}],
            "@odata.nextLink": "/me/chats?page=2",
        },
    ) as request:
      result = backend.graph_collection("/me/chats", "token", limit=1)
    self.assertEqual([{"id": "chat-1"}], result)
    request.assert_called_once_with("/me/chats", "token", request_headers=None)

  def test_send_posts_plain_text_to_existing_chat(self) -> None:
    with mock.patch.object(
        backend, "graph_json", return_value={"id": "message-id"}
    ) as request:
      result = backend.send_message("chat:id", "Line one\nLine two", "token")
    self.assertEqual("message-id", result["id"])
    self.assertEqual("POST", request.call_args.kwargs["method"])
    self.assertEqual(
        {"body": {"contentType": "text", "content": "Line one\nLine two"}},
        request.call_args.kwargs["payload"],
    )

  def test_reply_uses_message_reference_attachment(self) -> None:
    with mock.patch.object(
        backend, "graph_json", return_value={"id": "message-2"}
    ) as request:
      backend.send_message(
          "chat:id",
          "Reply <safely>\nSecond line",
          "token",
          "message-1",
          reply_sender_id="ada-id",
          reply_sender_name="Ada",
          reply_preview="Original   message\nwith context",
      )
    self.assertIn("/chats/chat%3Aid/messages", request.call_args.args[0])
    self.assertNotIn("replyWithQuote", request.call_args.args[0])
    payload = request.call_args.kwargs["payload"]
    self.assertEqual("html", payload["body"]["contentType"])
    self.assertEqual(
        '<attachment id="message-1"></attachment>\n'
        "Reply &lt;safely&gt;<br>Second line",
        payload["body"]["content"],
    )
    reference = payload["attachments"][0]
    self.assertEqual("messageReference", reference["contentType"])
    self.assertEqual("message-1", reference["id"])
    content = json.loads(reference["content"])
    self.assertEqual("Original message with context", content["messagePreview"])
    self.assertEqual("ada-id", content["messageSender"]["user"]["id"])
    self.assertEqual("Ada", content["messageSender"]["user"]["displayName"])

  def test_mark_read_and_unread_use_signed_in_identity(self) -> None:
    token = jwt({"oid": "user-id", "tid": "tenant-id"})
    with mock.patch.object(backend, "graph_json", return_value={}) as request:
      backend.set_chat_read_state("chat:id", token, unread=False)
      backend.set_chat_read_state("chat:id", token, unread=True)
    read, unread = request.call_args_list
    self.assertIn("/markChatReadForUser", read.args[0])
    self.assertIn("/markChatUnreadForUser", unread.args[0])
    self.assertEqual(
        {"user": {"id": "user-id", "tenantId": "tenant-id"}},
        read.kwargs["payload"],
    )
    self.assertEqual("POST", unread.kwargs["method"])

  def test_participant_lookup_returns_existing_one_to_one_chat(self) -> None:
    token = jwt({"preferred_username": "user@example.com"})
    chats = [
        {"id": "meeting", "chatType": "meeting"},
        {"id": "direct", "chatType": "oneOnOne"},
    ]
    members = [
        {"email": "user@example.com"},
        {"email": "ada@example.com"},
    ]
    with mock.patch.object(backend, "list_chats", return_value=chats), \
         mock.patch.object(backend, "list_members", return_value=members) as request:
      chat = backend.find_chat_by_participants("ADA@example.com", token)
    self.assertEqual("direct", chat["id"])
    request.assert_called_once_with("direct", token)

  def test_server_message_search_returns_ephemeral_hydration_context(self) -> None:
    response = {
        "value": [{
            "hitsContainers": [{
                "hits": [
                    {
                        "rank": 1,
                        "summary": "Ada discussed the cache",
                        "resource": {
                            "id": "chat-message",
                            "chatId": "chat:id",
                            "body": {"contentType": "text", "content": "Cache"},
                        },
                    },
                    {
                        "rank": 2,
                        "resource": {
                            "id": "reply:id",
                            "replyToId": "root:id",
                            "channelIdentity": {
                                "teamId": "team:id",
                                "channelId": "channel:id",
                            },
                        },
                    },
                ]
            }]
        }]
    }
    with mock.patch.object(backend, "graph_json", return_value=response) as request:
      results = backend.search_messages("cache AND Graph", "token", offset=5, limit=20)
    self.assertEqual("/search/query", request.call_args.args[0])
    self.assertEqual("POST", request.call_args.kwargs["method"])
    graph_request = request.call_args.kwargs["payload"]["requests"][0]
    self.assertEqual("cache AND Graph", graph_request["query"]["queryString"])
    self.assertEqual(5, graph_request["from"])
    self.assertEqual(20, graph_request["size"])
    self.assertEqual("chat:id", results[0]["searchContext"]["scopeId"])
    self.assertEqual("root:id", results[1]["searchContext"]["rootMessageId"])

  def test_persistent_server_protocol_returns_correlated_json(self) -> None:
    input_stream = io.StringIO('{"id":7,"args":["status"]}\n')
    output = io.StringIO()
    with (
        mock.patch.object(backend.sys, "stdin", input_stream),
        mock.patch.object(backend, "execute", return_value=({"ready": True}, "json")),
        contextlib.redirect_stdout(output),
    ):
      self.assertEqual(0, backend.serve())
    response = json.loads(output.getvalue())
    self.assertEqual(7, response["id"])
    self.assertTrue(response["ok"])
    self.assertEqual({"ready": True}, response["result"])

  def test_persistent_progress_is_opt_in_and_keeps_final_result_or_error(self) -> None:
    for fail in (False, True):
      with self.subTest(fail=fail):
        def execute(args, *, progress=None):
          self.assertIsNotNone(progress)
          progress([{"id": "newest"}])
          if fail:
            raise backend.BackendError("older page failed")
          return [{"id": "newest"}, {"id": "older"}], "json"

        output = io.StringIO()
        with (
            mock.patch.object(backend.sys, "stdin", io.StringIO(
                '{"id":7,"args":[],"progress":true}\n')),
            mock.patch.object(backend, "execute", side_effect=execute),
            contextlib.redirect_stdout(output),
        ):
          backend.serve()
        first, final = map(json.loads, output.getvalue().splitlines())
        self.assertEqual({"id": 7, "ok": True, "progress": True,
                          "result": [{"id": "newest"}]}, first)
        self.assertEqual(7, final["id"])
        self.assertNotIn("progress", final)
        self.assertEqual(not fail, final["ok"])
        if not fail:
          self.assertEqual(2, len(final["result"]))

  def test_status_command_outputs_cli_compatible_json_string(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "missing.json"
      output = io.StringIO()
      with mock.patch.dict(
          backend.os.environ, {"TEAMS4E_CREDENTIALS": str(path)}, clear=False
      ), contextlib.redirect_stdout(output):
        self.assertEqual(0, backend.dispatch(["status", "--output", "json"]))
      self.assertEqual("Logged out", json.loads(output.getvalue()))

  def test_outgoing_body_builds_structured_mentions_and_html(self) -> None:
    body, mentions = backend.outgoing_body(
        "Hello @Ada Lovelace\nSecond line",
        content_type="text",
        mention_specs=["ada-id|Ada Lovelace"],
        attachment_tags=['<attachment id="file"></attachment>'],
    )
    self.assertEqual("html", body["contentType"])
    self.assertIn('<at id="0">Ada Lovelace</at>', body["content"])
    self.assertIn("Second line", body["content"])
    self.assertEqual("ada-id", mentions[0]["mentioned"]["user"]["id"])
    with self.assertRaisesRegex(backend.BackendError, "placeholder"):
      backend.outgoing_body(
          "Hello without a recipient",
          content_type="text",
          mention_specs=["ada-id|Ada Lovelace"],
          attachment_tags=[],
      )

  def test_outgoing_body_accepts_exported_html_mention_entities(self) -> None:
    for literal in ("@Ada &amp; Co", "@Ada & Co"):
      with self.subTest(literal=literal):
        body, mentions = backend.outgoing_body(
            f"<p>Hello {literal}</p>",
            content_type="html",
            mention_specs=["ada-id|Ada & Co"],
            attachment_tags=[],
        )
        self.assertEqual(
            body["content"], '<p>Hello <at id="0">Ada &amp; Co</at></p>'
        )
        self.assertEqual(mentions[0]["mentionText"], "Ada & Co")

  def test_outgoing_body_tags_every_repeated_mention_once(self) -> None:
    body, mentions = backend.outgoing_body(
        "@Ada, please pair with @Ada",
        content_type="text",
        mention_specs=["ada-id|Ada", "ada-id|Ada"],
        attachment_tags=[],
    )
    self.assertEqual(2, body["content"].count('<at id="0">Ada</at>'))
    self.assertEqual(1, len(mentions))
    self.assertEqual("ada-id", mentions[0]["mentioned"]["user"]["id"])

  def test_inline_images_use_hosted_content_for_chat_and_channel_reply(self):
    message = '<img src="../hostedContents/1/$value" />'
    with tempfile.TemporaryDirectory() as tmp, mock.patch.object(backend, "graph_json") as post:
      image = Path(tmp) / "image.png"
      image.write_bytes(b"\x89PNG\r\n\x1a\nfixture")
      opts = dict(inline_images=[str(image)], content_type="html-inline", reply_to_id="root")
      backend.send_message("chat", message, "token", **opts)
      backend.send_channel_message("team", "channel", message, "token", **opts)
      for call in post.call_args_list:
        payload = call.kwargs["payload"]
        item, = payload["hostedContents"]
        self.assertEqual("1", item["@microsoft.graph.temporaryId"])
        self.assertEqual("image/png", item["contentType"])
        self.assertEqual(image.read_bytes(), base64.b64decode(item["contentBytes"]))
        self.assertEqual("html", payload["body"]["contentType"])
        self.assertIn(message, payload["body"]["content"])
      image.write_bytes(b"not an image")
      with self.assertRaises(backend.BackendError):
        backend.send_message("chat", message, "token", **opts)
      self.assertEqual(post.call_count, 2)

  def test_channel_message_send_and_reply_use_documented_paths(self) -> None:
    with mock.patch.object(
        backend, "graph_json", return_value={"id": "result"}
    ) as request:
      backend.send_channel_message("team:id", "channel:id", "Root", "token")
      backend.send_channel_message(
          "team:id", "channel:id", "Reply", "token", reply_to_id="root:id"
      )
    root, reply = request.call_args_list
    self.assertIn("/teams/team%3Aid/channels/channel%3Aid/messages", root.args[0])
    self.assertIn("/messages/root%3Aid/replies", reply.args[0])
    self.assertEqual("POST", reply.kwargs["method"])

  def test_channel_list_expands_replies_and_follows_nested_page(self) -> None:
    next_url = (
        "https://graph.microsoft.com/v1.0/teams/team/channels/channel/"
        "messages/root/replies?$skiptoken=next"
    )
    with mock.patch.object(
        backend,
        "graph_json",
        side_effect=[
            {
                "value": [
                    {
                        "id": "root",
                        "replies": [{"id": "reply-1"}],
                        "replies@odata.nextLink": next_url,
                    }
                ]
            },
            {"value": [{"id": "reply-2"}]},
        ],
    ) as request:
      roots = backend.list_channel_messages("team", "channel", "token")
      replies = backend.expanded_channel_replies(roots[0], "token")
    first_url = request.call_args_list[0].args[0]
    self.assertIn("%24expand=replies", first_url)
    self.assertEqual(next_url, request.call_args_list[1].args[0])
    self.assertEqual(["reply-1", "reply-2"], [item["id"] for item in replies])

  def test_message_mutations_build_chat_and_channel_reply_paths(self) -> None:
    with mock.patch.object(
        backend, "graph_identity", return_value=("user:id", "tenant:id")
    ), mock.patch.object(backend, "graph_json", return_value={}) as request:
      backend.mutate_message(
          "react", "chat", "message:id", "token",
          chat_id="chat:id", reaction="👍"
      )
      backend.mutate_message(
          "restore", "channel", "reply:id", "token",
          team_id="team:id", channel_id="channel:id",
          root_message_id="root:id",
      )
    reaction, restore = request.call_args_list
    self.assertIn("/chats/chat%3Aid/messages/message%3Aid/setReaction", reaction.args[0])
    self.assertIn(
        "/messages/root%3Aid/replies/reply%3Aid/undoSoftDelete",
        restore.args[0],
    )

  def test_chat_soft_delete_uses_signed_in_user_path_and_empty_body(self) -> None:
    with mock.patch.object(
        backend, "graph_identity", return_value=("user:id", "tenant:id")
    ), mock.patch.object(backend, "graph_json", return_value={}) as request:
      backend.mutate_message(
          "delete", "chat", "message:id", "token", chat_id="chat:id"
      )
    self.assertIn(
        "/users/user%3Aid/chats/chat%3Aid/messages/message%3Aid/softDelete",
        request.call_args.args[0],
    )
    self.assertNotIn("payload", request.call_args.kwargs)

  def test_create_chat_includes_current_user_and_resolved_members(self) -> None:
    with mock.patch.object(
        backend, "graph_json", side_effect=[{"id": "me-id"}, {"id": "chat-id"}]
    ) as request, mock.patch.object(
        backend, "resolve_user_ids", return_value=["ada-id", "grace-id"]
    ):
      result = backend.create_chat(
          ["ada@example.test", "grace@example.test"], "token", topic="Group"
      )
    self.assertEqual("chat-id", result["id"])
    payload = request.call_args_list[1].kwargs["payload"]
    self.assertEqual("group", payload["chatType"])
    self.assertEqual("Group", payload["topic"])
    self.assertEqual(3, len(payload["members"]))
    self.assertIn("me-id", payload["members"][0]["user@odata.bind"])

  def test_multi_person_chat_without_topic_is_one_unnamed_conversation(self) -> None:
    with mock.patch.object(
        backend, "graph_json", side_effect=[{"id": "me-id"}, {"id": "chat-id"}]
    ) as request, mock.patch.object(
        backend, "resolve_user_ids", return_value=["ada-id", "grace-id"]
    ):
      backend.create_chat(["ada-id", "grace-id"], "token")
    self.assertEqual(2, request.call_count)  # /me, then a single chat creation.
    self.assertEqual("/chats", request.call_args.args[0])
    self.assertEqual("POST", request.call_args.kwargs["method"])
    payload = request.call_args.kwargs["payload"]
    self.assertEqual("group", payload["chatType"])
    self.assertNotIn("topic", payload)
    self.assertEqual(3, len(payload["members"]))
    for member, user_id in zip(payload["members"], ("me-id", "ada-id", "grace-id")):
      self.assertIn(user_id, member["user@odata.bind"])

  def test_sqlite_cache_round_trip_search_and_private_mode(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "nested" / "teams.sqlite3"
      message = {
          "id": "message-1",
          "createdDateTime": "2026-08-02T07:00:00Z",
          "lastModifiedDateTime": "2026-08-02T07:00:00Z",
          "from": {"user": {"displayName": "Ada"}},
          "body": {"contentType": "text", "content": "Paging model review"},
      }
      with TeamsCache(path) as cache:
        cache.upsert_resources("chat", [{"id": "chat-1", "topic": "Atlas"}])
        first = cache.upsert_messages("chat", "chat-1", [message])
        second = cache.upsert_messages("chat", "chat-1", [message])
        results = cache.search("paging review")
        status = cache.status()
      self.assertEqual(1, first["inserted"])
      self.assertEqual(1, second["unchanged"])
      self.assertEqual("message-1", results[0]["id"])
      self.assertEqual("chat-1", results[0]["cacheContext"]["scopeId"])
      self.assertEqual(1, status["messages"]["chat"])
      self.assertEqual(0o600, path.stat().st_mode & 0o777)

  def test_partial_sync_keeps_previous_watermark_for_retry(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      path = Path(directory) / "teams.sqlite3"
      previous = "2026-08-01T10:00:00Z"
      with TeamsCache(path) as cache:
        cache.set_meta("last_sync", previous)
        cache.connection.commit()
      with mock.patch.dict(
          os.environ, {"TEAMS4E_CACHE": str(path)}, clear=False
      ), mock.patch.object(
          backend,
          "list_chats",
          return_value=[
              {"id": "chat-1", "lastUpdatedDateTime": "2026-08-02T10:00:00Z"}
          ],
      ), mock.patch.object(
          backend, "list_messages", side_effect=backend.BackendError("retry me")
      ):
        result = backend.sync_cache("token")
      with TeamsCache(path) as cache:
        self.assertEqual(previous, cache.get_meta("last_sync"))
      self.assertEqual(1, len(result["errors"]))
      self.assertIn("retry me", result["errors"][0]["error"])

  def test_mock_tenant_mutations_are_persistent_and_undoable(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      state_path = Path(directory) / "tenant.json"
      tenant = MockTenant(state_path)
      sent = tenant.execute([
          "teams", "chat", "message", "send", "--chatId", "mock-chat-ada",
          "--message", "Draft to edit", "--contentType", "text",
      ])
      message_id = sent["id"]
      context = [
          "--scope", "chat", "--chatId", "mock-chat-ada",
          "--messageId", message_id,
      ]
      tenant.execute(["teams", "message", "edit", *context,
                      "--message", "Edited body"])
      tenant.execute(["teams", "message", "react", *context,
                      "--reaction", "like"])
      tenant.execute(["teams", "message", "delete", *context])
      tenant.execute(["teams", "message", "restore", *context])
      reloaded = MockTenant(state_path)
      messages = reloaded.execute([
          "teams", "chat", "message", "list", "--chatId", "mock-chat-ada"
      ])
      restored = next(item for item in messages if item["id"] == message_id)
      self.assertEqual("Edited body", restored["body"]["content"])
      self.assertIsNone(restored["deletedDateTime"])
      self.assertEqual("like", restored["reactions"][0]["reactionType"])

  def test_mock_chat_reply_contains_renderable_quote_reference(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      tenant = MockTenant(Path(directory) / "tenant.json")
      reply = tenant.execute([
          "teams", "chat", "message", "send",
          "--chatId", "mock-chat-ada",
          "--message", "Quoted reply",
          "--replyToId", "mock-chat-ada-2",
      ])
    reference = reply["attachments"][0]
    content = json.loads(reference["content"])
    self.assertEqual("messageReference", reference["contentType"])
    self.assertEqual("mock-chat-ada-2", content["messageId"])
    self.assertTrue(content["messagePreview"])

  def test_mock_sync_populates_searchable_chats_channels_and_replies(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      state_path = Path(directory) / "tenant.json"
      cache_path = Path(directory) / "teams.sqlite3"
      with mock.patch.dict(
          os.environ,
          {
              "TEAMS4E_MOCK_STATE": str(state_path),
              "TEAMS4E_CACHE": str(cache_path),
          },
          clear=False,
      ):
        tenant = MockTenant(state_path)
        summary = tenant.execute(["teams", "sync", "--scope", "all"])
        results = tenant.execute([
            "teams", "cache", "search", "--query", "native workflow"
        ])
      self.assertEqual([], summary["errors"])
      self.assertEqual(2, summary["teams"])
      self.assertTrue(results)
      self.assertEqual("channel", results[0]["cacheContext"]["scopeKind"])

  def test_mock_supports_server_search_and_meeting_transcript(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      tenant = MockTenant(Path(directory) / "tenant.json")
      results = tenant.execute([
          "teams", "search", "messages", "--query", "native Teams workflow"
      ])
      transcript = tenant.execute([
          "teams", "meeting", "transcript",
          "--chatId", "mock-chat-future-meeting",
      ])
      events = tenant.execute([
          "teams", "meeting", "event", "batch", "--meetings",
          json.dumps([{
              "chatId": "mock-chat-future-meeting",
              "eventId": "mock-event-architecture-review",
          }]),
      ])
    self.assertTrue(results)
    self.assertEqual("channel", results[0]["searchContext"]["scopeKind"])
    self.assertEqual("text/vtt", transcript["contentType"])
    self.assertIn("Graph remains authoritative", transcript["content"])
    self.assertEqual("Video room 4", events[0]["event"]["location"]["displayName"])

  def test_mock_meeting_proposal_updates_the_existing_event(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      state_path = Path(directory) / "tenant.json"
      tenant = MockTenant(state_path)
      suggestions = tenant.execute([
          "teams", "meeting", "propose", "suggest",
          "--eventId", "mock-event-architecture-review",
          "--searchStart", "2026-08-09T00:00:00Z",
          "--searchEnd", "2026-08-14T00:00:00Z",
          "--activityDomain", "work",
      ])
      slot = suggestions["suggestions"][0]["meetingTimeSlot"]
      result = tenant.execute([
          "teams", "meeting", "propose", "send",
          "--eventId", "mock-event-architecture-review",
          "--start", slot["start"]["dateTime"],
          "--end", slot["end"]["dateTime"],
          "--comment", "Mock proposal",
      ])
      context = tenant.execute([
          "teams", "meeting", "context",
          "--chatId", "mock-chat-future-meeting",
      ])
    self.assertEqual(100, suggestions["suggestions"][0]["confidence"])
    self.assertEqual("proposed", result["status"])
    self.assertEqual(
        "tentativelyAccepted", context["event"]["responseStatus"]["response"]
    )
    current = next(
        attendee
        for attendee in context["event"]["attendees"]
        if attendee["emailAddress"]["address"] == "user@example.test"
    )
    self.assertEqual(slot, current["proposedNewTime"])

  def test_mock_meeting_availability_and_response_round_trip(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      state_path = Path(directory) / "tenant.json"
      tenant = MockTenant(state_path)
      availability = tenant.execute([
          "teams", "meeting", "availability",
          "--eventId", "mock-event-architecture-review",
          "--searchStart", "2026-08-09T00:00:00Z",
          "--searchEnd", "2026-08-14T00:00:00Z",
          "--activityDomain", "work",
      ])
      response = tenant.execute([
          "teams", "meeting", "respond",
          "--eventId", "mock-event-architecture-review",
          "--response", "accepted",
          "--comment", "Works for me",
      ])
      reloaded = MockTenant(state_path)
      context = reloaded.execute([
          "teams", "meeting", "context",
          "--chatId", "mock-chat-future-meeting",
      ])

    self.assertGreaterEqual(len(availability["participants"]), 2)
    self.assertEqual(
        len(availability["participants"]), len(availability["schedules"])
    )
    self.assertTrue(availability["suggestions"])
    self.assertTrue(any(
        schedule.get("scheduleItems")
        for schedule in availability["schedules"]
    ))
    self.assertEqual("accepted", response["response"])
    self.assertEqual("accepted", context["event"]["responseStatus"]["response"])

  def test_mock_attachment_round_trip_uses_private_local_copy(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      root = Path(directory)
      state_path = root / "tenant.json"
      source = root / "notes.txt"
      source.write_text("attachment body", encoding="utf-8")
      tenant = MockTenant(state_path)
      message = tenant.execute([
          "teams", "chat", "message", "send", "--chatId", "mock-chat-ada",
          "--message", "Attached", "--attachment", str(source),
      ])
      destination = root / "downloads" / "notes.txt"
      result = tenant.execute([
          "teams", "attachment", "download",
          "--url", message["attachments"][0]["contentUrl"],
          "--destination", str(destination),
      ])
      self.assertEqual("attachment body", destination.read_text(encoding="utf-8"))
      self.assertEqual(len("attachment body"), result["bytes"])
      self.assertEqual(0o600, destination.stat().st_mode & 0o777)

  def test_mock_dispatch_reaches_send_and_cached_search_commands(self) -> None:
    with tempfile.TemporaryDirectory() as directory:
      state_path = Path(directory) / "tenant.json"
      cache_path = Path(directory) / "cache.sqlite3"
      environment = {
          "TEAMS4E_MOCK": "1",
          "TEAMS4E_MOCK_STATE": str(state_path),
          "TEAMS4E_CACHE": str(cache_path),
      }
      output = io.StringIO()
      with mock.patch.dict(os.environ, environment, clear=False), \
           contextlib.redirect_stdout(output):
        self.assertEqual(0, backend.dispatch([
            "teams", "chat", "message", "send",
            "--chatId", "mock-chat-ada", "--message", "Dispatch works",
        ]))
      self.assertEqual("Dispatch works", json.loads(output.getvalue())["body"]["content"])
      with mock.patch.dict(os.environ, environment, clear=False):
        backend.dispatch(["teams", "sync", "--scope", "all", "--output", "none"])
      output = io.StringIO()
      with mock.patch.dict(os.environ, environment, clear=False), \
           contextlib.redirect_stdout(output):
        backend.dispatch([
            "teams", "cache", "search", "--query", "Dispatch works"
        ])
      self.assertEqual(1, len(json.loads(output.getvalue())))

      def cached(args: list[str]) -> object:
        command_output = io.StringIO()
        with mock.patch.dict(os.environ, environment, clear=False), \
             contextlib.redirect_stdout(command_output):
          self.assertEqual(0, backend.dispatch(args))
        return json.loads(command_output.getvalue())

      self.assertEqual(3, len(cached(["teams", "cache", "chat", "list"])))
      self.assertGreaterEqual(
          len(cached([
              "teams", "cache", "chat", "message", "list",
              "--chatId", "mock-chat-ada", "--limit", "1000000",
          ])),
          3,
      )
      self.assertEqual(2, len(cached(["teams", "cache", "team", "list"])))
      self.assertEqual(
          2,
          len(cached([
              "teams", "cache", "channel", "list",
              "--teamId", "mock-team-engineering",
          ])),
      )
      self.assertEqual(
          1,
          len(cached([
              "teams", "cache", "channel", "message", "list",
              "--teamId", "mock-team-engineering",
              "--channelId", "mock-channel-general",
              "--limit", "1000000",
          ])),
      )
      self.assertEqual(
          2,
          len(cached([
              "teams", "cache", "channel", "reply", "list",
              "--teamId", "mock-team-engineering",
              "--channelId", "mock-channel-general",
              "--messageId", "mock-channel-general-1",
              "--limit", "1000000",
          ])),
      )


if __name__ == "__main__":
  unittest.main()
