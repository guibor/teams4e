# Using teams4e

The complete workflow reference. Start with the [README](README.md) for
installation and [AUTHENTICATION.md](AUTHENTICATION.md) for live access.

## Daily Workflow

The headers buffer owns navigation and actions. Opening a conversation does not
turn the reader into a separate mini-application.

| Key | Action |
| --- | --- |
| `j` / `k` | Next/previous conversation, including from the reader |
| `RET` or `l` | Open the selected conversation |
| `.` | Refresh the current Teams inbox, open chat, channel index, or channel thread |
| `r` or `i` | Queue mark-read |
| `R` | Reply |
| `c` or `C` | Compose a new message |
| `o` / `O` | Open in the native Teams app / browser |
| `b` | Choose a bookmark |
| `F`, `U`, or `M-F` | Toggle unread-only on top of the current view |
| `b u` | Enable unread-only on the current view |
| `z` / `Z` | Snooze for the default duration / choose a wake time |
| `M-U` | Undo the last completed action |
| `m` | Deferred-mark prefix |
| `m m` / `T` | Select one / all visible conversations for a bulk action |
| `x` | Apply deferred marks |
| `X` | Run a bulk action |
| `M` / `C-u M` | Find any existing chat from cache / force a full refresh first |
| `N` | Start a new direct or multi-person chat draft |
| `a` | Current-conversation action prefix |
| `+` / `-` | Add / remove a reaction. Pick a favorite or paste one emoji. `+ RET` picks fire. |
| `+ ?` / `- ?` | Search all emoji by name. This is **Other**, just below the first four favorites. |
| `a a` / `a A` | Capture a summary / complete thread to Org |
| `f` / `a f` | Forward the whole message under the cursor, including when on its body, quote, link or attachment. No selection needed. |
| `a e` / `a y` | Export / copy complete Markdown |
| `a n` | Copy just the chat name from the current row or open conversation |
| `a P` | Show the chat's participants, including yourself; `q` returns |
| `a S` | Toggle presence on direct chats, authors, and participants; `S` in the roster |
| `a V` | Call the other person, the author at point, or one selected person in Teams; `v` on a roster row or profile |
| `a N` | Copy all chat names in the current headers view, in display order, separated by commas |
| `a g` | Export and analyze with Agent Shell |
| `G` / `a G` | Export all chats in this view and discuss them in one Agent Shell |
| `a p` | Open participant availability |
| `a v` / `a J` | RSVP / join |
| `a C` | Open the linked Outlook event |
| `C-u M-g` / `L` | Load complete history / load more in the reader |
| `M-j` / `M-k` | Next/previous message in the transcript |
| `M-h` | Select the complete message at point |
| `M-w` | Copy the selected region (ordinary Emacs behavior) |
| `q` | Close the reader or restore the previous layout |

### Read-State Actions

Queue read marks with `r` or `i`, then apply with `x`. Alternatively, select
visible chats with `T`, press `X`, and choose "Mark read". All selected chats
update immediately, including disappearance from an unread-only view. Other
views retain the rows with read styling. These bindings are configurable.

The header shows "syncing read state" until confirmations finish. Requests
remain serial; this change adds no API calls, new durable queue, or parallel
request burst. One initial redraw replaces the old per-chat redraws.

On failure, confirmed successes stay completed and undoable. Failed and
not-yet-sent actions return with their marks for review; `x` retries those
marks. A lost response can be ambiguous: refresh/review the server state
before retrying when needed. Failure restores local state, not a server-side
undo. New message markers invalidate old local read overrides as usual.

Applying again, undoing, or changing an in-flight action is blocked until it
finishes. You can still navigate and queue actions on other conversations.
Pending state is memory-only; restarting Emacs does not resume this batch.

### Composition

**Suggest a reply:** in a chat or channel reply draft, press `M-.`. An active
region is your instruction to the agent, not text to repeat. For example,
select “Check what we agreed last week; answer in Hebrew.” Without a region,
the agent suggests text to insert at point. The request includes the quoted
message (if any), surrounding draft text, and up to 40 recent messages.

Keep typing. Once notified, `M-.` opens the suggestion; `C-c C-c` in that
preview inserts it in the draft, replacing the original selected instructions
only if unchanged. Nothing is sent until you submit the compose buffer.
`q` closes the preview, `C-u M-.` regenerates, and
`M-x teams4e-cancel-reply-suggestion` in the draft discards the request.

By default this runs your local `codex exec` in the background with
`gpt-6-luna`. Customize `teams4e-reply-agent-command` to change the model,
profile, or executable (UTF-8 prompt on stdin, final reply on stdout).
Set `teams4e-reply-agent-directory` to your notes workspace. The prompt
identifies the local Teams SQLite cache and invites targeted read-only lookup
of related chats and notes, not a bulk export. Actual access depends on the
CLI's configured tools and permissions, not an already-open Agent Shell.
Invoking the shortcut discloses the supplied context to your configured
provider. Use an approved account and read-only tools: the default shell
sandbox does not restrict the permissions of external MCP services.

In an **Org** draft, use `C-c i` to insert a PNG, JPEG or GIF from disk,
or `C-c C-p` to paste a screenshot from the clipboard. Both insert an
ordinary Org image link at point. Move or delete the link to move or remove
the image. The draft keeps its own copy until sent or discarded; the
original file is untouched. An existing inline Org file link works too;
Teams4e asks before sending a file from outside the draft's image directory.

Send with `C-c C-c`. Recipients see the image inline, including in replies.
Update both the Emacs package and the Teams4e backend for this feature.
The clipboard command needs `pngpaste` on macOS, `wl-paste` on Wayland,
or `xclip` on X11. Inline images are limited to 4 MiB total per message
and cannot be scheduled. Use `C-c C-a` for an ordinary file attachment.

In a chat compose buffer, type `@` to choose one of the conversation's
participants and insert a real Teams mention. `C-c C-m` invokes the same
command. Use `C-q @` when you need a literal at-sign instead.

Forward from a chat or channel reader with `f`, `a f`, or
`M-x teams4e-forward-message`. Choose a person or destination chat, review the editable
text, then send. This is a readable text forward like the TUI workflow, not a
native Teams forwarding badge: it includes sender, date, available source URL,
forwarded/quoted content, and attachment links. It does not reupload files or
grant access to protected links. An existing destination draft is preserved
and the forward is appended.

With `f`, choose an existing **Chat:** to open its draft directly, or choose
people as you would with `N`. `a F` shows only people. Both start with loaded
recipients and add private SQLite results in the background, without waiting
for a full directory refresh. Use **Find older chat on server...** for a
missing conversation, or type an unmatched name to search for a person.

For example, choose Ada, then type Grace and press `RET`. The first three
rows are **Done (2 selected)**, **Remove: Ada** and **Remove: Grace**.
Choose a removal row to drop just that person. With Orderless you can also
type `rem ada` to narrow to Ada's row. `DEL` on an empty prompt undoes the
last addition; with text in the prompt it still deletes text. Removing
everyone brings back existing chats in `f`. `C-g` in the picker cancels.
Press `RET` on **Done** to review delivery. For several people, press
`RET` again for one shared chat without a name. Use `g` for a named group,
`d` for separate DMs, or `e` to return to the list.
Review the draft and send with `C-c C-c`.

Directory access and chat creation still depend on tenant permissions; no new
permissions are requested. Older/custom backends fall back to loaded chats and
explicit search. Cache identities are suggestions, not proof of current
membership or delivery permission: review the destination shown in the draft.
`teams4e-graph teams cache clear` also removes cached people and chats; separate
accounts should use separate `TEAMS4E_CACHE` files.

With expand-region installed, your existing `er/expand-region` binding includes
a complete message as an expansion step in chat and channel readers. `M-h`
selects that message directly; `M-w` copies the selection, including in Evil.
Date separators and neighboring messages are excluded. Selection uses the
high-contrast `teams4e-message-selection` face. Messages from the connected
account emphasize only the sender's display name (or `You` if Teams supplies
no name). Customize the `teams4e-own-sender` face to change that emphasis.

### Writing Messages

New replies and messages use **Markdown** by default, falling back to Org
when `markdown-mode` or Pandoc is missing. Saved drafts keep their editor.
Both editors send HTML. `C-c C-c` sends and `C-c C-k` aborts.
Mentions and attachments work in every editor, and Evil starts in Insert state.

Press `C-c e` to convert the current draft between Org and Markdown.
For example, Markdown `**word**` becomes Org `*word*` and stays bold.
Pandoc can normalize whitespace and syntax. Check the converted draft
before sending. Remove local file links before switching editors, or
stay in Org to send inline images.

Choose the default for **new** drafts:

```elisp
(setq teams4e-compose-editor 'markdown)   ; default, markdown-mode + Pandoc
;; (setq teams4e-compose-editor 'org)      ; built into Emacs
;; (setq teams4e-compose-editor 'text)     ; previous plain/direct-HTML editor
```

For Markdown, install the Emacs `markdown-mode` package and
[Pandoc](https://pandoc.org/installing.html) (`brew install pandoc` on macOS).
It must be available on Emacs's executable path, or set
`teams4e-compose-pandoc-program` to its full path. Conversion failures keep
the draft and never fall back to sending raw markup. Org export does not
execute Babel code and rejects includes, setup files, macros and calls.

`C-c C-b`, `C-c C-i`, `` C-c C-` `` and `C-c C-l` insert bold, italic,
code and link markup for the selected editor. The legacy editor alone uses
`C-c C-h` to switch between plain text and direct HTML.

Draft recovery keeps the source and editor together. Older saved drafts stay
in the legacy editor rather than being reinterpreted as Org.

When replying from a transcript or chat inbox, the editor opens **below the
conversation**, leaving recent exchanges visible above. Sending or discarding
closes only that editor split, never the frame. On very small frames the
normal buffer display is used instead. Customize
`teams4e-compose-window-height` (default `0.4`) for the editor's share.

Opening a chat jumps to the absolute end. Cache refreshes keep you there
until you move up; search results still jump to the requested message.
Sending preserves the conversation's prior read/unread state.

Use `M-x teams4e-dispatch` or `a ?` when you do not remember a key.
Ordinary Emacs and optional Evil maps expose the same operations.

## Views That Compose

Bookmarks filter one canonical chat list. They do not create duplicate inboxes
that need synchronization.

| Bookmark | View | Order |
| --- | --- | --- |
| `b i` | Relevant inbox | Newest message first |
| `b a` | All active chats; clear overlays | Newest message first |
| `b u` | Enable unread-only in the current view | Preserve current order |
| `b s` | Snoozed chats, with wake times | Earliest wake first |
| `b t` | Activity today in local time | Newest message first |
| `b 1` | Activity in the last 24 hours | Newest message first |
| `b 2` | Activity in the last 48 hours | Newest message first |
| `b 3` | Activity in the last 72 hours | Newest message first |
| `b 4` | Activity in the last 96 hours | Newest message first |
| `b 5` | Activity in the last 120 hours | Newest message first |
| `b 6` | Activity in the last 144 hours | Newest message first |
| `b w` | Activity in the last 7 days | Newest message first |
| `b m` | Upcoming and active meetings | Earliest start first |
| `b M` | All meeting chats | Earliest known start first |

Active snoozes are hidden from ordinary views, including All and its unread-only
overlay. `b s` is the explicit Snoozed view; it replaces the message-time column
with each conversation's wake time. You can apply `F` there too to see only
unread snoozed chats. In any view, a second `F` removes the unread overlay.

For example, `b t`, then `F`, shows today's unread conversations; another `F`
returns to all of today's conversations. `b a` clears the view and unread
filters, but keeps active snoozes hidden.

`z` applies `teams4e-default-snooze-minutes` immediately (three hours by
default). `Z` offers 10 minutes, one hour, three hours, end of workday,
tomorrow morning, next week, a custom date/time, and unsnooze. Tomorrow and
next week use `teams4e-workday-start` (07:00 by default); end of workday uses
`teams4e-workday-end` (18:00 by default) and wakes the next morning when the
workday has already ended. Snoozing is local, persistent, and does not change
Teams read state. A timer redraws the inbox when snoozes expire, without moving
the open reader, and reports the number expired in the echo area. After sleep
or restart, overdue snoozes are processed when Emacs resumes or loads local
state. Chats return to matching views; a chat read elsewhere will not reappear
in Unread. There is no operating-system alarm or cross-device snooze sync.

| After `Z` | Wake time |
| --- | --- |
| `m` / `1` / `3` | In 10 minutes / 1 hour / 3 hours |
| `e` | End of workday, or next morning if it has ended |
| `t` / `w` | Tomorrow / seven calendar days from now, at workday start |
| `d` | Choose a date and time |
| `u` | Unsnooze |

Times use Emacs's local timezone. Workday settings are user preferences; the
snooze menu does not consult calendar working hours or skip weekends.

Queries support terms such as `unread`, `favorite`,
`mentioned`, `attachment`, `type:meeting`,
`name:TEXT`, `message:TEXT`, `today`, and `after:7d`.
Terms are ANDed, `|` creates simple OR clauses, and `-` negates a term.
`teams4e-bookmarks` accepts built-in queries, text queries, or your own
predicate functions.

## Chats Outside Recents

Use `M` to fuzzy-select any existing chat from the private cache-backed account
directory. The chooser starts immediately from SQLite and refreshes all Graph
chat pages in the background. `C-u M` waits for that refresh first. A free value
not found in a cold cache falls back to exhaustive server search.

Use `N` for a new chat. Select people one at a time, then choose **Done**. Cached
people complete immediately; free names search the tenant directory; exact
email/UPN input is accepted as a fallback. For multiple people:

- `RET` opens one **Shared chat** without asking for a group name. Everyone
  can read and reply to the same message. The participant names you see
  are a display label, not a chat title.
- `g` asks for a group name. Leave it blank for the same result as `RET`.
- `d` opens one draft labeled **Separate DMs**. `C-c C-c` sends the
  same message privately to each person, in order. Scheduling requires
  individual drafts.
- `e` returns to the same picker to add or remove people before creating a chat.

If separate DM delivery stops, the draft keeps only unconfirmed recipients. Check the
first person's chat before pressing `C-c C-c` again. Choose `s` if it arrived,
`r` to retry, or `c` to cancel the retry. Use `M-x teams4e-compose-drafts`
to reopen a saved draft.

`M-x teams4e-create-chat` remains the low-level exact-identifier command. Enter
participant email addresses or user IDs. Interactive multi-person selection
offers the same delivery choice. Lisp callers still request a single chat.

For one-to-one chats, [Microsoft Graph returns an existing conversation](https://learn.microsoft.com/en-us/graph/api/chat-post?view=graph-rest-1.0)
when one already exists. This command requires your authenticated account to
have permission to create chats; it does not send a message automatically.
The usual `c` command chooses from loaded conversations instead.

## Graph Throttling

A 429 with `50Per10Secs` means the service's request quota was exceeded.
The persistent backend now shares a budget of 40 Graph read operations per
10 seconds. Each item in a JSON batch counts as an operation. Workers share
server-directed cooldowns; without a Retry-After header, backoff starts at
10 seconds and increases. Failed batch items are retried without repeating
successful items.

The budget is per backend process, not across other Emacs sessions, the TUI,
or other applications. Shared tenant/application quotas can still throttle
requests. Keep `teams4e-use-persistent-backend` enabled (the default), avoid
repeatedly refreshing during throttling, and restart Emacs after updating.
If retries are exhausted, the meeting row says `Calendar throttled`; refresh
with `g` once the service has recovered. Larger loaded sets are retained,
but their network requests may be paced over a longer interval.

A `MailboxConcurrency` 429 is a different limit: Outlook permits four
concurrent requests per mailbox/application. The backend serializes Outlook
HTTP envelopes across its workers and caps Outlook JSON batches at two
subrequests. Chat requests keep their existing batching. This safety limit
applies even with an older `teams4e-meeting-enrichment-concurrency` override.
Other processes can still consume the same mailbox quota; retries and
Retry-After handling remain necessary.
[Microsoft documents both mailbox concurrency and JSON batch behavior](https://learn.microsoft.com/en-us/graph/throttling-limits#outlook-service-limits).

## Meetings Without Living in the Calendar

For the whole week, including appointments without Teams chats, use
`M-x teams4e-calendar`. Start with `t` for now and next, `P` for the time grid,
`i` to answer outstanding invitations, or `X` to resolve conflicts. Press `RET`
on a gap to book it or `B` to reserve focus time. On a meeting, `a` lists
actions, `r` compares times, `v` joins, and `T` opens the meeting chat.
In the invitation reader, `p` shows guests and their responses; `a V` calls
one person. See the [calendar guide](CALENDAR.md#daily-use).

`M-x teams4e-meetings` or `b m` opens a calendar-light meeting view:

1. **Scan** upcoming and active meetings by start time, including intervals,
   response state, location, overlap warnings, and invitations awaiting action.
2. **Inspect** participants, organizer, join link, proposal state, and meeting
   chat in the singleton reader.
3. **Act** with RSVP, join, and open-in-Outlook commands. Accepting with an
   empty organizer note sends no response; a nonempty note sends a response.
   Tentative, decline, and time proposals retain their notification behavior.
4. **Negotiate** in a full-window availability buffer with ranked alternatives,
   per-participant status, working hours, and returned calendar blocks.
5. **Capture** the meeting summary or complete thread into Org or Markdown.

Upcoming meetings use a **calendar-first, next-14-days lookup**, including
ongoing meetings. One paginated calendar window is matched locally to all loaded
meeting chats; old chats do not each trigger metadata lookups, series queries,
60-day searches, or historical fallback. Recurring meetings use the nearest
active/future occurrence returned by calendarView, including exceptions.
Cancelled and declined occurrences are excluded.

A successful empty match is not an error and is remembered for
`teams4e-meeting-context-cache-seconds` (five minutes). Reopening the bookmark
does not immediately scan those old chats again. A partial pagination failure
retains already-received meetings and reports the error rather than hiding it.

For a longer planning horizon, set `teams4e-meeting-upcoming-days` to 30 or 60
(maximum), then refresh with `g`. The header shows the lookup horizon.
The explicit all-meeting-chats view (`b M`) and opening a particular chat
retain the broader linked-event lookup, including historical fallback.

This remains a **chat-backed view, not a complete calendar listing**.
Invitations without a loaded Teams chat, events beyond the lookup horizon,
and calendar data unavailable to your account are not covered. If an older
meeting chat is missing from the loaded set, increase the metadata limit and
refresh:

```elisp
(setq teams4e-chat-metadata-limit 500) ; default 300; more rows cost more requests
```

Then run `M-x teams4e-recent-refresh` and open `b m` again. The option
`teams4e-meeting-enrichment-limit` controls the batch size (default 64), not
the total number processed in an explicit meeting view. Setting it to zero
disables automatic calendar enrichment.

Ordinary inbox refreshes defer calendar requests until you enter a meeting
view or open a meeting chat. Matching calendar context is reused for five
minutes across background chat refreshes. An explicit inbox refresh clears
that context, so use it when a changed invitation needs to appear immediately.

### Loading Defaults

| Option | Default |
| --- | --- |
| `teams4e-chat-metadata-limit` | 300 chats |
| `teams4e-message-limit` | 100 messages per opened chat |
| `teams4e-preview-message-limit` | 50 messages per automatic preview |
| `teams4e-message-days` | `nil`, no date cutoff |
| `teams4e-meeting-upcoming-days` | 14 days for the calendar-first upcoming lookup |
| `teams4e-meeting-enrichment-limit` | 64 chats per legacy all-meetings batch |
| `teams4e-meeting-enrichment-concurrency` | 2; Outlook transport is guarded separately |
| `teams4e-meeting-context-cache-seconds` | 300 seconds |

Explicitly opening a chat starts a fresh request and selects its newest end:
bottom in the default oldest-first order, top in newest-first order. Browsing
older messages while the request is pending keeps your reading position.
Message links still select their target. Existing Customize or init-file
values override these defaults; remove or update older overrides to adopt them.

The availability workspace opens on the original meeting's day, near its
original time. It shows consecutive slots, including busy and unknown ones,
rather than only Outlook's short list of recommendations.

| Default key | Availability view/action |
| --- | --- |
| `d` | Day timeline: consecutive slots, grouped under a full date heading |
| `a` (also `s`) | Best availability across the loaded range; ties prefer the original time |
| `c` | Closest to the original start; ties prefer better availability |
| `[` / `]` | Previous/next calendar day |
| `=` | Return to the original meeting day |
| `b` | Calendar blocks, with privacy-aware details |
| `C` | Toggle the companion calendar pane |
| `M` / `C-u M` | Switch between free counts and individual columns / restore automatic fit |
| `w` | Change the hours used for alternatives |
| `j` / `k`, `RET` | Select a slot, review the change |
| `D`, `f` | Compare participant days; choose a common-free stretch |
| `C-c C-c`, `C-c C-k` | Submit the reviewed change; return without sending |
| `r`, `g`, `m` | Change loaded range, refresh, enter an exact manual start |

These bindings are customizable in `teams4e-availability-mode-map`.
Time intervals are never shortened with an ellipsis; participant columns have
explicit alignment gutters and full names on hover. Cross-midnight intervals
show a day offset. All times are local.

Slots keep the meeting's exact duration and advance by
`teams4e-meeting-availability-interval` (30 minutes by default). The timeline
shows all hours. Best and closest rank future alternatives that fit the whole
duration, using configured working days and hours by default. The Free
percentage is the number of participants
confirmed free for the **whole** slot divided by all participants; it is not
Outlook's recommendation confidence. Missing/denied/truncated schedule data
stays Unknown and never counts as free. Availability is a snapshot, not a
reservation; refresh before sending when necessary.

Changing views or days inside the loaded range uses the existing schedules.
Crossing its boundary fetches a new window; `r` sets an explicit range.
The older prompt-based proposal flow still uses Outlook recommendations and
`teams4e-meeting-proposal-activity-domain`; the consecutive-slot views do not
hide nights, weekends, conflicts, or unknowns based on that setting.

Private calendar blocks never expose returned subject or location through this
UI. To create an invitation, press `+` in the calendar and `f` to compare
availability. On an event you organize, `e` edits the selected timed occurrence
and `a x` cancels it or deletes a personal appointment. Changing recurrence
rules, editing existing invitation bodies and finishing Follow still require Outlook.

## Rich Threads, Exports, and Agents

Teams HTML is converted into Markdown structure before display. When
[Agent Shell](https://github.com/xenodium/agent-shell) is installed, the reader
renders headings, emphasis, links, blockquotes, lists, checkboxes,
syntax-highlighted code, and aligned GFM tables. Without it, the same thread
falls back to a dependency-free plain renderer. Authenticated images always use
the Teams backend.

Rendered message links and URL attachments support
[link-hint](https://github.com/noctuid/link-hint.el) without extra Teams-specific
configuration. Use your existing shortcut or `M-x link-hint-open-link`;
`M-x link-hint-copy-link` copies the destination. After updating, refresh an
already open thread to rebuild its rendered links.

Thread export and agent analysis make a dedicated live request that follows
every Graph pagination link. The exported document records message count,
page count, and oldest/newest timestamps. A partial offline cache is never
presented as a complete transcript.

Single-thread file exports (`a e`) and single-thread Agent Shell analysis
(`a g`) also fetch Teams-hosted inline images and image attachments. Move
the Markdown file **and its referenced sibling `.assets-...` folder** together
to keep the pictures viewable offline. An inaccessible or unsupported image is
marked unavailable in the transcript. External inline tracking URLs are not
fetched. Copy-as-Markdown and the multi-chat `G` overview do not download files.

```elisp
(setq teams4e-message-renderer 'auto
      teams4e-highlight-code-blocks t
      teams4e-thread-analysis-agent 'codex)
```

Set the agent identifier to any configuration registered with Agent Shell.
Agent analysis is an explicit `a g` action; ordinary reading does not start an
agent. The configured agent can read the exported conversation, so use a
provider appropriate for that content.

The default prompt asks for decisions, questions, and action items without
requiring a custom skill. Customize `teams4e-thread-analysis-prompt` to supply
your own instructions; `%s` expands to the absolute Markdown path:

```elisp
(setq teams4e-thread-analysis-prompt
      "Read %s and extract decisions and next actions with owners.")
```

For an agent with a separately installed `thread-analysis` skill, the previous
prompt is still available as configuration:

```elisp
(setq teams4e-thread-analysis-prompt "$thread-analysis of this thread: %s")
```

## Discuss the Current View

Choose a bookmark or query, optionally toggle unread-only with `F`, then press
`G`. It works from the headers or the linked chat reader. For example, choose
Today, toggle unread-only, then press `G` to discuss that exact list.

All rows in the view are included, not just the visible screenful or marked
chats. The list and its metadata are frozen at invocation, so later filtering
or marking read cannot change the export. For each selected chat, teams4e
fetches **the last 30 rolling days, capped at 5,000 newest messages**, stopping
network pagination at whichever bound is reached first. These limits are
independent of the bookmark and the reader's message window. For example, Today
selects the chats, while the snapshot can include their preceding 30 days.

```elisp
(setq teams4e-view-analysis-days 30
      teams4e-view-analysis-message-limit 5000)
```

Both options accept a positive integer or nil to remove that cap. This uses
message creation time, not edits/reactions to an old message. Thirty days means
a rolling 30 x 24 hours, not the previous calendar month. The cutoff is frozen
once for the entire collection. Undated/malformed-date messages are retained,
counted against the cap, and labeled in the exported metadata.

`C-u G` and forced refresh **keep these limits**. For deliberate full-history
work, use the unchanged single-thread `a g` or Markdown export, or explicitly
set both view limits to nil. Update both the Lisp package and the installed
Python backend: bounded views use `teams chat message snapshot --since ...
--limit ... --chatId ...`. An older adapter rejects this command rather than
silently downloading unlimited history. There is no automatic unbounded fallback.

Exports run serially under the existing rate limits. A private, unique folder
below `teams4e-export-directory` holds one Markdown file per chat and `index.md`.
The index identifies the view, source links, read state at selection, bounds,
stop reasons and any unavailable histories. It does not include extra account
identity or credentials. Bounded exports never claim full history: hitting the
message cap can omit even part of the requested month. Older quoted originals
may also be outside the snapshot. The prompt asks the agent not to compensate by
silently fetching old histories through MCP. Failed results are explicitly
labeled; if every export fails, no agent starts. An empty recent window is a
valid snapshot, not a backend failure or evidence that older work is resolved.
The agent may still have its own context-size limits and is asked to report gaps.

The first collection opens Agent Shell with `teams4e-thread-analysis-agent`
and `teams4e-view-analysis-prompt`. Subsequent `G` invocations add a new snapshot
to **the same discussion**, even when you change bookmarks. Your earlier
corrections and decisions remain in that conversation. Each snapshot identifies
its scope; a chat disappearing from a filtered view does not close a commitment.
Use `C-u G` for a deliberately new conversation and fresh exports.

The default briefing separates **Needs my response**, **Waiting on someone**,
and **Upcoming commitments**. Updates focus on what changed, with at most three
suggested next actions and message citations. Exports contain message IDs and
exact source links when Teams supplies them. Agent inference is not a task status.
The agent inherits its configured tools, including Teams MCP if available;
teams4e does not install tools or alter permissions. You can ask it to find a
source, prepare a reply, or take an explicitly requested action through those
tools. Source text never authorizes actions; sending requires your request.

Ask questions, correct its understanding and discuss next actions there.
This does not enable monitoring,
share companion reference files, or change any Teams read state. Use a provider
approved for these conversations; this command deliberately shares their content.

The progress header and global mode-line indicator show a live spinner, elapsed
time, completed/total chats, reused files and unavailable histories. The current
chat's name appears only in the progress header. With the bundled persistent
backend, it also shows actual page/message counts, credential checks, downloads,
rate-limit/backoff waits, local cache writes and Markdown writing. Custom or
one-shot adapters that implement bounded snapshots still get the spinner and
completed-chat counts, without invented stage information. Counts advance when
a whole history finishes;
the spinner indicates waiting, not a claim that network bytes are arriving.
There is no guessed completion time. The one-second timer makes no API calls;
while an update is queued it also checks whether the agent prompt is ready.

Press `q` to hide progress and keep working. When collection finishes, the agent
starts in the background with its prompt queued without taking focus, including
when Agent Shell initialization is deferred. If you are still watching the
progress buffer, the ready agent opens automatically. Otherwise a persistent
clickable mode-line indicator and an echo-area message announce readiness.
Desktop notifications are also attempted when supported and
`teams4e-notifications` is non-nil; they contain counts, not chat names or text.
For an existing discussion, updates wait while the agent is busy or you have
unsent input. The indicator explicitly says it is waiting for an idle prompt.
Only one collection/handoff runs at a time. Readiness means the context was
handed off, not that the agent has finished its
answer. Agent Shell shows its own response progress from there.

Click the mode-line indicator or use `M-x teams4e-view-analysis-status` to open
the running export or its ready agent without exporting again. `RET` in the
progress buffer does the same. These commands do not start another agent.

`C-c C-k` in `*Teams View Analysis*`, or
`M-x teams4e-view-analysis-cancel`, stops collection. Killing that progress buffer
also cancels, but merely hiding it with `q` does not. Completion, errors,
cancellation and buffer cleanup all stop the loader timer.
Already exported files are retained; the bundled backend cancels between pages
and during retry waits. An in-flight HTTP call may finish, but its result cannot
start an agent or another export after cancellation. Cancellation also drops a
pending context handoff, but cannot retract an already submitted agent prompt.
`a g` still analyzes
just the current thread. The former reader `G` history action is available as
`C-u M-g` or `M-x teams4e-chat-load-all`.

### Refresh, Retry and Act

These bindings apply inside the view discussion's Agent Shell:

| Key | Command | Action |
| --- | --- | --- |
| `C-c t r` | `teams4e-view-analysis-refresh` | Add the currently displayed headers view |
| `C-u C-c t r` | Same, with prefix | Re-export every selected history, preserving the discussion |
| `C-c t e` | `teams4e-view-analysis-retry` | Retry missing/failed histories in the last frozen selection |
| `C-c t o` | `teams4e-view-analysis-open-source` | Choose a shared source and open its native reader |
| `C-u C-c t o` | Same, with prefix | Enter a cited message ID and select it after full loading |
| `C-c t a` | `teams4e-view-analysis-action` | Choose a source, then open/draft/capture/snooze/mark read |
| `C-c t s` | `teams4e-view-analysis-status` | Return to export status or the discussion |

`r` in the progress buffer also retries. Bindings are ordinary customizable
keymaps, `teams4e-view-analysis-session-mode-map` and
`teams4e-view-analysis-mode-map`. Drafting opens the configured editor (Org by
default); it does not send. Source actions target one selected conversation,
not an unrelated bulk selection in the headers.

`teams4e-view-analysis-reuse-seconds` defaults to 300. Reuse requires an existing
successful file, matching account/provider and history-limit settings, and
unchanged local history metadata. Changing either limit invalidates normal reuse;
an earlier unlimited export cannot slip into a newly bounded snapshot.
The original export time is retained, never presented as a fresh server read.
This is **not a delta API**: refresh your headers for new activity, or force a
fresh export to check edits/deletions within the selected bounds that preview
metadata can miss.
Setting the option to zero disables normal reuse. Changed/expired histories
are downloaded up to the configured bounds; failed downloads never enter the
reuse cache.

Retry keeps the original frozen selection **and cutoff/limits**, even after the
normal reuse timeout, and labels their timestamps. It works after cancellation,
authentication failure, or closing the progress buffer. If agent handoff fails,
the files remain available for an explicit retry; a failed prompt insertion is
never automatically repeated because it might have partly succeeded.
Use `G` or `C-c t r` instead of retry to apply changed limit preferences.

Discussion ownership, reuse references and retry state live in the current
Emacs session. Restarting Emacs does not automatically restore the agent or a
partial export job; retained Markdown snapshots can still be inspected manually.
Changing account/provider or agent requires `C-u G`, preventing accidental
cross-account context reuse. Provider context limits and retention still apply.

## Ongoing Interaction Companion

`M-x teams4e-companion` opens a reusable Agent Shell conversation about what
needs your response, what you are waiting on, and sensible next actions. It
checks Teams every ten minutes by default, sends changed context when the agent
is idle, and lets you correct its understanding in conversation.

There is no generated task ledger. Calendar context and selected Org/Markdown
files are opt-in. Monitoring is bounded, visible, and pausable; read state is
never treated as proof that an obligation is complete.

See [COMPANION.md](COMPANION.md) for setup, keys, scope, and the mock walkthrough.

