# SPDX-License-Identifier: GPL-3.0-or-later
"""Pure validation shared by real and synthetic calendar actions."""
from datetime import datetime, timezone
import re
from uuid import UUID


def check_cancellable_meeting(event, event_id):
    """Only an organizer's individual invitation can be cancelled here."""
    if (not event_id or event.get("id") != event_id
            or event.get("isOrganizer") is not True or event.get("isCancelled")
            or not event.get("attendees")
            or event.get("type") not in {"singleInstance", "occurrence", "exception"}
            or event.get("seriesMasterId") == event_id):
        raise ValueError("Choose an active meeting you organized, not an entire series")


def calendar_draft_payload(draft):
    """Validate a timed, non-recurring draft and produce a Graph event payload."""
    if not isinstance(draft, dict):
        raise ValueError("Calendar draft must be a JSON object")
    allowed = {"subject", "start", "end", "required", "optional", "body",
               "location", "online", "showAs", "transactionId"}
    if set(draft) - allowed:
        raise ValueError("Unsupported calendar draft fields")
    subject = draft.get("subject")
    if not isinstance(subject, str) or not subject.strip():
        raise ValueError("A meeting title is required")
    if len(subject) > 255 or any(c in subject for c in "\r\n"):
        raise ValueError("Meeting title must be one line, at most 255 characters")
    times = _calendar_times(draft)
    transaction = draft.get("transactionId")
    if not isinstance(transaction, str):
        raise ValueError("A stable transactionId is required for safe retries")
    UUID(transaction)
    attendees = calendar_attendees(draft)
    online = draft.get("online", False)
    if not isinstance(online, bool):
        raise ValueError("online must be a boolean")
    show_as = draft.get("showAs", "busy")
    if show_as not in ("free", "tentative", "busy", "oof", "workingElsewhere"):
        raise ValueError("Invalid showAs value")
    for field in ("body", "location"):
        if not isinstance(draft.get(field, ""), str):
            raise ValueError(f"{field} must be text")
    result = {
        "subject": subject.strip(),
        **times,
        "attendees": attendees,
        "body": {"contentType": "HTML", "content": draft.get("body", "")},
        "location": {"displayName": draft.get("location", "")},
        "showAs": show_as,
        "isOnlineMeeting": online,
        "responseRequested": True,
        "transactionId": transaction,
    }
    if online:
        result["onlineMeetingProvider"] = "teamsForBusiness"
    return result


def _calendar_times(draft):
    times = []
    for field in ("start", "end"):
        raw = draft.get(field)
        if not isinstance(raw, str):
            raise ValueError(f"{field} must include a date, time, and UTC offset")
        value = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        if value.tzinfo is None:
            raise ValueError(f"{field} must include a UTC offset")
        times.append(value.astimezone(timezone.utc))
    if times[1] <= times[0]:
        raise ValueError("Meeting end must be after its start")
    if (times[1] - times[0]).total_seconds() > 7 * 86400:
        raise ValueError("Use Outlook for meetings longer than seven days")
    return {
        "start": {"dateTime": times[0].strftime("%Y-%m-%dT%H:%M:%S"), "timeZone": "UTC"},
        "end": {"dateTime": times[1].strftime("%Y-%m-%dT%H:%M:%S"), "timeZone": "UTC"},
    }


def check_calendar_edit(event, event_id, version, *, delete=False):
    """Fail closed on a changed occurrence, unowned invitations and series."""
    if (not event_id or event.get("id") != event_id or event.get("isOrganizer") is not True
            or event.get("isCancelled") or event.get("isAllDay")
            or event.get("type") not in {"singleInstance", "occurrence", "exception"}
            or event.get("seriesMasterId") == event_id):
        raise ValueError("Select one active timed event you organize")
    if not version or event.get("changeKey") != version:
        raise ValueError("Event changed or version unavailable; refresh the calendar and review again")
    if delete and event.get("attendees") != []:
        raise ValueError("Only an appointment without guests can be deleted; cancel meetings instead")


def calendar_edit_payload(event, changes):
    """Only update reviewed fields. Never rewrite the body, Teams link or recurrence."""
    allowed = {"subject", "showAs", "location", "start", "end", "required", "optional"}
    if not isinstance(changes, dict) or not changes or set(changes) - allowed:
        raise ValueError("Missing or unsupported calendar changes")
    patch = {}
    if "subject" in changes:
        title = changes["subject"]
        if (not isinstance(title, str) or not title.strip() or len(title) > 255
                or any(c in title for c in "\r\n")):
            raise ValueError("Enter a one-line title of up to 255 characters")
        patch["subject"] = title.strip()
    if "showAs" in changes:
        if changes["showAs"] not in ("free", "tentative", "busy", "oof", "workingElsewhere"):
            raise ValueError("Invalid showAs value")
        patch["showAs"] = changes["showAs"]
    if "location" in changes:
        if not isinstance(changes["location"], str) or len(event.get("locations") or []) > 1:
            raise ValueError("Only single locations can be edited")
        patch["location"] = {"displayName": changes["location"]}
    if "start" in changes or "end" in changes:
        patch.update(_calendar_times(changes))
    if "required" in changes or "optional" in changes:
        if not {"required", "optional"} <= set(changes):
            raise ValueError("Include both guest lists")
        attendees = calendar_attendees(changes)
        # Resource bookings cannot be edited by the guest picker. Retain them.
        for old in event.get("attendees") or []:
            address = (old.get("emailAddress") or {}).get("address")
            if not address or old.get("type") not in {"required", "optional", "resource"}:
                raise ValueError("Cannot safely edit an incomplete guest list")
            if old["type"] == "resource":
                attendees.append({"type": "resource", "emailAddress": old["emailAddress"]})
        if len(attendees) > 500:
            raise ValueError("At most 500 attendees are supported")
        patch["attendees"] = attendees
    return patch


def calendar_attendees(draft):
    """Use identical addresses and roles for free/busy and creation."""
    if not isinstance(draft, dict):
        raise ValueError("Expected required and optional attendees")
    attendees, seen = [], set()
    for field in ("required", "optional"):
        values = draft.get(field, [])
        if not isinstance(values, list):
            raise ValueError(f"{field} attendees must be an array of email addresses")
        for address in values:
            if not isinstance(address, str) or not re.fullmatch(r"[^\s<>,;@]+@[^\s<>,;@]+", address):
                raise ValueError("Attendees must be plain email addresses")
            if address.casefold() not in seen:
                attendees.append({"emailAddress": {"address": address}, "type": field})
                seen.add(address.casefold())
    if len(attendees) > 500:
        raise ValueError("At most 500 attendees are supported")
    return attendees
