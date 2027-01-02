# Changelog

## Unreleased

- Open the calendar with today and tomorrow in Compact. Switch between
  one, two and three independent day columns with `1`, `2`, `3`. Jump between
  unanswered invitations (`[` / `]`), conflicts (`{` / `}`) and openings (`p` / `n`).
  `H` / `L` page by the visible span. `=` restores aligned times; `q` returns to
  the agenda. The previous `teams4e-calendar-start-layout` value `'compact`
  still opens the single-column agenda.

- Fix HTTP 400 when accepting an invitation without notifying the organizer.
  The Graph backend now omits the comment for empty or whitespace-only notes.
  Update the installed backend; no Emacs keybinding changes are needed.

- Mark the current half hour in the week grid and show a long meeting's end
  time only on its final cell. Count additional conflicts in a narrow picker
  instead of cutting off the next person's name.

- Keep known events when the backend cannot start or a calendar page is
  incomplete. Do not infer free time from invalid responses. Handle timestamps
  with or without fractional seconds and preserve explicit offsets.

- Recheck the reviewed occurrence version before rescheduling. Never retry a
  move automatically. Update the Graph backend together with the Lisp.

- Fit the time picker to split windows. Switch between counts and individual
  columns with `M`. Move through the displayed slots without recomputing the
  full week. Treat missing participants as unknown, not free.

- Rank only future alternatives when moving a meeting. Both best and nearest
  times respect configured workdays and the whole duration in work mode.
  Label all-day events in the grid and stop offering elapsed openings.

- Use `a V` directly on an author's name in a group or a guest row in an
  invitation. Keep the selected person as the roster loads, and show only
  one presence label per person per row even in split windows.

- Keep full invitation text across calendar refreshes when the event version
  matches. Reload one invitation with `g` in its reader. Protect RSVP results
  against older reads and navigation within the same date range.

- Show existing conflicts while drafting or editing. On a shared grid cell,
  select the event directly with `a` or `r`. Avoid writing grid titles to
  the message log. Use the current pane for availability, including short frames.

- Start the calendar with a compact day plan. See now, next, time left, the
  longest gap and pending invitations. Use `D` for the detailed view, `RET`
  to book an opening and `p` in the reader for guest responses. The planning
  grid includes early and late meetings; `z` shows all hours. Refresh stale
  calendars in the background, keeping known events on partial results.
- Edit a timed occurrence you own with `e` and review before saving. Use `a x`
  to delete a personal appointment or cancel a meeting with guests. Update
  the Graph backend for version checks and the new commands.

- Toggle presence with `a S` and call one person with `a V`. In the participant
  list use `S` and `v`. Teams meeting joins prefer the desktop client.
  Update the Graph backend for the batched presence lookup.

- Show names in `Members added` notices in the reader, inbox preview and
  Markdown export. Resolve missing names from message authors and the chat
  roster, including a background roster check for named chats.

- Press `+ ?` or `- ?`, or choose **Other** below the first four reactions, to search
  Emacs's emoji catalog by name. Exact names and pasted emoji also work
  directly in the first prompt.

- Share an editable recipient picker across `N`, `f` and `a F`. Keep Done
  first, remove individual recipients, undo with `DEL` on empty input,
  and use `e` to revise the list at the delivery prompt. Forwarding no
  longer waits for the entire chat directory before showing recipients.

- In Calendar use `P` for a time grid, `i` for the invitation inbox, or `X`
  for exact conflicts. Draft from a selected free half hour and return with
  `q`. These views share the agenda snapshot and need no new backend commands.

- Use `o` for the desktop app and `O` for the browser in Teams and Calendar.
  The default Outlook desktop handler targets macOS.
- Cancel a meeting you organized with `a x` in the agenda or reader. Confirm
  before notifying attendees. Update both the Emacs package and Graph backend.

- Replace the calendar property drawer with an invitation form, guest and
  directory selection, Org agenda editing and explicit review. Check
  availability before creating an event with `f`. Update both Emacs and
  the Graph backend for the new calendar availability command.

- New drafts default to Markdown, with Org as a fallback. Customize
  `teams4e-compose-editor` to choose another default. `C-c e` now converts
  the draft between Org and Markdown using Pandoc.

- Open the selected invitation in Outlook with `a f` or **Respond → Follow**.
  Click Follow in Outlook to complete the action. Teams4e sends no RSVP.

- Default to one unnamed shared chat when selecting multiple people for a
  new message or forward. Press `g` for a named group or `d` for separate DMs.
  The draft records pending recipients if private delivery is interrupted.

- Keep rich message tables on the normal reader background and omit empty
  HTML headings that otherwise appear as stray `###` lines.

- Speed up the new-chat recipient picker for large directories by indexing IDs
  and email addresses and reusing candidate labels while typing.
- Bind `.` explicitly in Spacemacs's evilified state for the four chat views.

- Distinguish participant mentions from author names in the reader, including
  when the mention appears inside formatted text.

- Show chat membership from headers or the reader with `a P`.

- In a reply draft, `M-.` requests a background Codex Luna suggestion. An
  active region supplies instructions; review and insert before sending.
- Press `.` to refresh the active inbox, chat, or channel view in one keystroke.

- Copy all chat names in the filtered headers view as a comma-separated list
  with `a N`, from either the headers or the chat reader.

- Bundle downloadable inline pictures and attached images with single-thread
  Markdown exports and Agent Shell handoffs. Mark unavailable pictures in place.

- Forward a message to several people in one shared chat with `a F`, or
  choose the multi-person option from the ordinary `f` picker.

- Show who reacted beside each reaction count in chat and channel readers.
  Resolve ID-only users from the loaded conversation without network calls.

- Insert an inline image from disk (`C-c i`) or paste it from the clipboard
  (`C-c C-p`) in Org chat and channel drafts, including quoted replies.

- Overnight scheduled messages now use today's workday start if it is still
  ahead in the scheduling timezone. Already queued delivery times do not move.

- Cold chat opens show the inbox snippet while fetching the newest 20 messages
  first on the persistent backend. Fetch older pages in the same bounded
  request. Hidden readers defer transcript formatting until shown again.

- Assemble large persistent-backend responses without repeatedly copying the
  unfinished JSON line. Bound ordinary live chat loads to 30 seconds by
  default; keep visible messages and offer a manual retry after timeout.

- Choose reactions by name in chats and channels. Add fire (default),
  confetti, star and glowing star; keep direct emoji input and allow
  customization via `teams4e-reactions`.

- Open `N` immediately from loaded participants, merge the private recipient
  cache into live fuzzy completion, and add people one at a time with an explicit
  Done action. Learn prior correspondents from cached chat and channel message
  senders as well as chat membership, while retaining tenant-directory search
  and email fallback.

- Make `M` a cache-first fuzzy chooser over all existing direct, group, and
  meeting chats, with a quiet complete-directory refresh and `C-u M` forced
  refresh. Add `N` for a genuinely new one- or multi-person chat using cached
  people, tenant lookup, and exact email/UPN fallback. Move row selection to
  `m m` while retaining `T` for all visible rows.
- Let forwarding target the same all-chat directory or create/reuse a new
  multi-person destination through the shared people picker. Keep the editable
  draft and explicit-send boundary. Highlight the explicitly selected message.
  Show your Teams display name in bold without shading the message body.

- Make `b u` idempotently enable unread-only filtering instead of toggling it
  off when the overlay is already active. Keep `F`, `U`, and `M-F` as the
  reversible toggle commands, and repair legacy standalone unread-query state
  when the bookmark is used.

- Replace the former `b 2` one-day activity bookmark with numbered rolling
  windows: `b 1` through `b 6` now cover exact 24-hour multiples from 24 to 144
  hours. Keep `b t` calendar-day based and `b w` as the rolling seven-day view.
  Reload migration replaces only the old built-in definition and preserves
  personal bookmarks that already occupy a numeric key.

- Bound `G` status-review histories to 30 rolling days and 5,000 newest messages
  per chat by default. Customize `teams4e-view-analysis-days` and
  `teams4e-view-analysis-message-limit`. Stop actual backend pagination at the
  first bound; label omitted history and cap hits in Markdown and the index.
  Keep single-thread full exports/analysis unchanged. Retry preserves the original
  bounds; changing preferences invalidates normal reuse. Update Lisp and the
  installed backend together for the new `message snapshot` command.

- Keep `G` view analysis in one continuing Agent Shell discussion. Repeated
  invocations add timestamped context; `C-u G` starts fresh. Preserve user drafts
  and busy turns by waiting for an idle, empty prompt without stealing focus.
  Reuse complete unchanged exports for a configurable five minutes, provide
  forced refresh and retry-only-failed/unfinished histories, and keep successful
  files after cancellation. Account/agent changes require a new discussion.
- Add source-opening and draft/capture/snooze/read actions in the view discussion,
  message IDs/source links in Markdown, and an evidence-linked briefing separating
  needed responses, waiting and upcoming commitments. Inherited MCP tools remain
  untouched; actions require the user's request. Show real page/message counts,
  authentication, rate-limit waits and cache-write stages for persistent exports.

- Give view-wide agent exports a live spinner, elapsed time and completed/total
  chat counts in the progress header and mode line. `q` hides without cancelling;
  `teams4e-view-analysis-status` opens progress or the ready agent. Start the
  agent without focus (including deferred prompt insertion); auto-show it only
  when the user is still watching progress. Announce completion with a persistent
  indicator and optional content-free desktop notification. Clean up UI timers
  on completion, errors, cancellation and buffer cleanup.

- Add `teams4e-analyze-view` on `G` / `a G` in headers and their reader. Freeze
  all displayed chat rows, export complete histories serially to a private
  Markdown snapshot/index, and open one configurable Agent Shell discussion.
  Label unavailable histories, support cancellation, and stop if the configured
  account changes. No read-state changes or monitoring. `a g` retains single
  thread analysis; reader full-history loading remains on `C-u M-g` / M-x.

- Center the newest end when opening chats and channel threads, including
  cached previews, without stealing inbox focus or moving an active reader on
  refresh. Customize `teams4e-reader-center-latest` to disable centering.
- Reserve two of the existing eight backend network command workers for bounded
  chat reads, so background work cannot occupy every slot. Keep shared throttling
  and cancellation. Skip per-character Hebrew-direction analysis when no Hebrew
  is present, retaining normal Unicode bidi rendering.

- Remove SQLite writes from existing-cache opening, so previews do not wait
  behind unrelated writers. Deliver single-page live results before caching.
- Reuse verified HTTPS connections for direct persistent Graph GETs, with
  proxy fallback and unchanged mutation/retry behavior. Detect installed backend
  module updates rather than keeping an older worker alive after a live update.
- Avoid redundant plain-text rendering before rich Markdown rendering. Extend
  the content-free performance report with queue, auth, throttle, HTTP and cache
  timings to distinguish network delays from local work.

- Cancel obsolete transcript pagination and retry waits on chat switches;
  keep local cache reads independent of occupied network workers. Retain first
  live pages for immediate revisits, guard generations across reader mode changes,
  and follow cached content to the live end only when the reader is untouched.
- Keep reader requests newest-created-first even with a day cutoff; filter
  dates locally instead of letting old edits consume the newest-message limit.
- Wake expired snoozes with one timer, including after sleep/restart, and redraw
  without changing the reader. Preserve read state and the active view's filters.

- Offer explicit recovery when an orphaned compose buffer has no matching
  autosave. Restore chosen saved metadata, or retain the text as a new message
  to a user-selected and confirmed chat. Match existing drafts by stable hash
  instead of mutable chat labels. Never send during recovery, overwrite another
  draft, or silently drop a quoted reply/schedule. Add `teams4e-compose-recover`.

- Preserve Teams draft identity, reply/attachment metadata, and outbox guards
  across authoring-mode reinitialization; restore send bindings and autosave
  hooks afterward. Fix the recurrence where Org reports that `C-c C-c` can do
  nothing and direct send reports "Not in a Teams compose buffer".
  `teams4e-compose-repair` can recover already-lost metadata from a unique saved
  draft with destination confirmation, without replacing newer text or sending.

- Keep Teams compose commands above Org/Evil emulation keymaps. `C-c C-c`
  submits the written draft, with `C-RET` as an alternative; Org remains the
  authoring major mode. Add `teams4e-compose-repair` and repair existing draft
  bindings when the compose module is reloaded, without sending or resetting
  draft content, recipients or attachments.

- Prefer RTL for Hebrew-dominant mixed-language prose even with a leading
  English name/URL. Add configurable contextual, Unicode, and Hebrew-preferring
  direction policies; preserve code, explicit controls, and ordinary copied text.
- Bind `f` in chat/channel readers (including Evil) to forwarding. Add a
  cache-first people/chat picker with explicit directory search, older-chat
  search, and email entry. Reuse private SQLite resources and persist directory
  results; keep draft review and explicit send. The shared new-chat picker now
  also permits an explicitly chosen new direct or group destination.

- Give Hebrew/English message lines and quoted replies independent Unicode
  paragraph direction, unaffected by sender labels. Highlight declared
  participant mentions with the customizable `teams4e-mention` face.
- Preserve cursor offsets, selections, and visible window positions across
  chat/channel redraws. Follow arrivals only at the latest boundary, not from
  anywhere inside the newest message. Retain older visible messages during
  progressive first-page updates until the authoritative response arrives.

- Apply bulk/deferred read-state changes to the entire inbox selection before
  the first server response, with a pending-sync indicator and one initial
  redraw. Keep server mutations serial and preserve existing API behavior.
- Restore failed/unprocessed actions for review/retry while keeping confirmed
  successes and their actual prior-state undo history. Guard duplicate applies
  and conflicting in-flight actions; preserve newer overrides on rollback.
  Single-chat confirmations update only status, without rebuilding inbox rows.

- Display the first live chat page while older pages load through the same
  persistent request. Keep the 100-message default and complete exports;
  do not add Graph calls or weaken pagination-error reporting. Ignore stale
  progress/cache responses after switching chats.
- Retain bounded raw-message snapshots for eight recent chats (configurable)
  while continuing to refresh live data on explicit open. Skip unchanged
  transcript rebuilds, preserving selection and images. Add first-live-page
  timing to the content-free performance report.

- Start the week agenda on the selected day (today on first open), showing
  seven days ahead instead of stopping at the calendar-week boundary. Keep
  day navigation within the snapshot local; preserve DST-aware boundaries.
  Offer traditional boundaries through `teams4e-calendar-week-start`.

- Add a compact participant day comparison (`D`), common-free stretches (`f`),
  and an old/new time review before rescheduling or proposing. `RET` stages,
  `C-c C-c` submits once, and `C-c C-k` returns; calendar context follows the
  staged time. Keep the original duration and mark out-of-range data unknown.
- Release only the positively identified own occurrence for planning, only
  with complete calendar details. Preserve other overlapping/private blocks.
  Hold failed/uncertain submissions for inspection rather than retrying them.
  Use existing work-hour/workday settings and local calendar DST boundaries.

- Add `teams4e-find-chat` (`M-f` in inbox/reader) to find existing direct,
  group, and meeting chats beyond recents by name or participant names/emails.
  Follow all metadata pages; resolve truncated expanded memberships only when
  needed. Report incomplete membership search, preserve the current inbox and
  filters, and open the chosen chat in the normal singleton reader. No new chat
  or separate persistent directory is created. Include an offline mock contract.

- Add a single-key invitation action menu (`a`) in agenda and reader: accept,
  tentative, decline, reschedule/propose, capture, chat, join, or Outlook.
  Keep `r` available directly from the agenda, including Evil normal/motion.
- Show a responsive companion calendar pane while selecting another time.
  Display the selected day's own and shared event blocks with overlap highlights;
  `C` toggles the pane. Navigation uses the loaded payload, not new requests.
  Enrich own event subjects/locations from a bounded default-calendar view;
  shared/private visibility continues to respect Exchange permissions.

- Add local scheduled sending: `C-c C-s` for the next configured workday,
  `C-c C-t` for explicit date/time, and compose/reply-next-workday commands.
  Reuse snooze start time and calendar workdays, with timezone/DST handling.
- Preserve source and immutable delivery metadata in a private SQLite outbox.
  Support holding/editing/cancelling, durable claims, account checks, bounded
  429 retries, and conservative handling of late or ambiguous deliveries.
  No native Teams scheduling endpoint, credentials store, or OS service is added.

- Add a local week/range overview (`W`) with per-day working-time totals, longest
  free intervals, blocking-event counts, conflicts, and unanswered invitations.
  Union overlaps once, include short free gaps, distinguish nonworking days,
  and suppress metrics on incomplete data. Day rows open their agenda headings.
- Add contextual calendar actions (`?`) through ordinary Emacs completion in
  agenda and invite buffers. Display effective customized bindings, respect
  Evil shadowing, and reject stale targets before invoking an action.

- Add event completion (`s`) that preserves filters and distinguishes duplicate
  titles. Add conflict cycling (`}` / `{`) that unfolds actionable groups without
  fetching or hiding filtered-out partners.
- Draft personal focus blocks with `B`: ask for a duration, reuse a fitting free
  slot or offer alternatives, and open an Org draft with no attendees or Teams
  link. Never save automatically or change ordinary meeting defaults.

- Add a compact working-hours day map using the complete local snapshot, with
  conservative occupancy, exact conflict markers, interval tooltips, and local
  navigation. Hide it when data is incomplete; make it optional.
- Find future free slots with `F` / `C-u F`, ignoring text filters for occupancy.
  Starting a draft with `+` on a free slot now rounds past time forward and fits
  the default duration inside the gap. No booking happens until explicit send.
- Cycle through unanswered, not-yet-ended visible invitations with `!` / `C-u !`,
  skipping duplicate summary rows and never sending a response during navigation.

- Calendar `j/k` now traverse summary headings and entries in summary areas;
  timeline navigation still skips gaps and metadata. Add `M-j/M-k` aliases,
  including Evil normal/motion states and Lisp-only updates.
- Paint actual free intervals as full-width green bands. Add an optional,
  locally toggled duration-scaled agenda (`S`), with configurable minutes per
  row and bounded block heights; compact layout remains the default.

- Create single timed calendar events from editable Org drafts (`+`). Support
  required/optional attendees, directory search, explicit-offset times, location,
  availability state, safe Org-to-HTML descriptions, and optional Teams links.
  Only explicit `C-c C-c` submission sends invitations. Validate before posting,
  retain stable transaction IDs for retries, prevent concurrent/different repeated
  submissions, and test persistence with the offline tenant. Staged backends must
  include the new `teams4e_calendar.py` module.

- Mark accepted-summary conflicts only when another accepted meeting overlaps.
  Preserve semantic point, line/column, and each window's screen position across
  calendar refreshes, with a surviving-item fallback when an event disappears.
  Add `N` for ongoing/next slots and tomorrow after today's last slot. Document
  why native Follow is unsupported by the published Graph contract; do not fake
  it with Tentative + Free. Add an explicit `f` / Follow in Outlook handoff,
  requesting background opening on macOS and requiring the user to choose Follow
  in Outlook. Merely opening the invitation does not change its response.

- Highlight real free slots separately from free/following invitations. Add a
  foldable day summary with free intervals and total duration, unanswered
  invitations, conflicts, tentative/accepted meetings, and organizer events.
  Compact lists exclude non-attending entries; RSVP actions reuse canonical
  events. Folding a summary never hides its day's timeline.

- Remove calendar day folding. TAB now toggles conflict groups only and does
  nothing elsewhere in the agenda. Ignore old day-fold state during live updates;
  keep all days visible and preserve conflict actions and `t` recentering.

- Fold calendar days and conflict groups with `TAB`. Expanded conflicts show
  each meeting with direct invite, RSVP, availability/rescheduling, and Outlook
  actions using canonical event IDs. Retain expansion through redraws and filters;
  keep conflict counts visible on closed days. `t` unfolds today and recenters
  without refreshing a loaded range; TAB/RET/t work in Evil normal and motion.

- Fix calendar invite display with Spacemacs/window-purpose by passing a correctly
  structured display action; test opening and reusing the reader with Purpose.
  Make H/L navigation explicit in Evil normal/motion states, center on highlighted
  day headings, and use stored calendar dates rather than Org date-reader calls.
- Show exact calendar overlap intervals and matching event labels, including
  filtered-out conflicts. Exclude free/declined/cancelled time and touching
  endpoints; link directly between overlapping invites in the reusable reader.

- Center the independent agenda on now; add event/day navigation and Org date
  selection (`j/k`, `h/l`, uppercase aliases, `t`, `.`). Color availability
  independently of RSVP, subdue free events, and derive conservative working-hour
  gaps from the complete unfiltered snapshot. Preserve selected multi-day rows.
  Add direct invite-to-chat lookup (`T`) and time-proposal access (`r`); move the
  agenda/reader join binding from `J` to `v`. All faces and work hours are options.
  Reuse the availability workspace to reschedule an organizer's timed occurrence
  with a start/end-only PATCH; block whole-series and all-day changes.

- Add an independent calendar workspace with day/week/month agendas, calendar
  selection, on-demand event details, RSVP, availability/time proposals, and Org
  capture. Load calendarView occurrences directly with the existing credentials
  and Outlook request guard, without enumerating or synthesizing Teams chats.
  Add synthetic appointments and all-day/recurring events for offline testing.

- Add `teams4e-switch-to-buffer` to resume existing Teams buffers without
  fetching data, preserving filters, positions and a saved reading layout.
  Prefer unfinished drafts; prefix refresh keeps draft text intact. First
  use opens the inbox normally, and navigation does not trigger auto-preview.

- Load upcoming meetings from one next-14-days calendarView projection matched
  to loaded chats, avoiding per-chat metadata and historical scans. Keep nearest
  recurring occurrences, briefly remember empty matches, and preserve partial
  results on pagination errors. Configure the horizon with
  `teams4e-meeting-upcoming-days` (up to 60).
- Coordinate Outlook envelopes across backend workers and cap their JSON batches
  at two items to reduce MailboxConcurrency throttling. Older concurrency
  overrides cannot bypass this guard; Teams chat batching stays unchanged.

- Open meeting availability on the original day with consecutive, duration-preserving
  slots. Add availability and proximity rankings, local previous/next-day navigation,
  full time intervals, and aligned participant gutters. Unknown schedules never count
  as free; day/view changes reuse the loaded schedules.

- Anchor every inbox column boundary, including exactly full and truncated
  cells, and widen meeting-column separators to keep unread bold rows aligned.

- Pace persistent-backend Graph reads with a shared 40-operation/10-second
  budget, counting individual JSON batch items. Share 429 cooldowns across
  workers, honor Retry-After seconds and dates, and retry only throttled
  batch items. Report exhausted calendar throttling as retriable.
- Accept meetings without an organizer response when the note is blank,
  including whitespace-only notes. Notes still send a response; tentative,
  decline, and propose-new-time behavior is unchanged.

- Raise default chat coverage to 300, opened-thread history to 100 messages,
  meeting batches to 64, and calendar lookahead to 60 days. Keep automatic
  previews at 50 and remove the default message date cutoff.
- Read newest-created messages by default, matching the terminal client;
  retain modified-date ordering for explicit date-window and sync requests.
- Start the live thread request alongside its SQLite cache read. Ignore
  late cache results after a live response or a chat switch.
- Select the latest end immediately on explicit reopen, respecting display
  order. Defer calendar enrichment outside meeting views/readers and retain
  matching calendar context for five minutes.

- Resolve recurring calendar links to the current or nearest future occurrence,
  including rescheduled exceptions; skip cancelled and declined occurrences.
- Choose the nearest calendar match independently of parallel response order,
  follow future calendar pages, and search the full 45-day lookup window.
- Continue explicit meeting enrichment through all loaded chats in bounded
  batches; clear stale occurrences when a series has no upcoming instance.
- Document opening chats outside recents and the meeting view's coverage limits.

- Make Org the default compose editor, with Markdown and legacy text options;
  send rendered HTML while preserving source-format drafts and native mentions.
- Keep the transcript visible above replies and preserve the reader's end
  position across cache, network, and meeting-context refreshes.
- Restructure the README around evaluation, approved authentication, and daily
  use; move the complete workflow reference to `USAGE.md`.
- Add security/data-handling guidance and a scoped public-readiness review;
  refresh the draft r/emacs announcement with composition and agent workflows.

- Render native forwarded-message attachments using their original content,
  sender, and date; include every reference in reader, copy, and Markdown export.
- Restore editable message forwarding with `a f`, preserving destination drafts,
  source links, and attachment links; sending remains explicit.
- Add complete-message expand-region selection and `M-h` in both readers.
  Restore `M-w` to normal region copying instead of Org capture, including Evil.
- Add account-free forwarding, expand-region, and Evil copy regression tests.

- Made rendered message links discoverable by link-hint, including older
  Agent Shell renderers, and exposed attachment/card URLs for link copying.
- Fixed complete thread export and agent analysis rejecting duplicate message
  IDs across history pages: validate the backend's raw row count before
  deduplicating, while still rejecting missing rows and incomplete pagination.

- Added an optional ongoing Agent Shell companion with bounded change detection,
  draft/busy protection, pause/resume, source-linked conversation evidence,
  opt-in linked meeting context, and explicitly selected reference files.
- Added account-free companion regression tests and byte compilation to CI.

- Made the agent-analysis prompt configurable, with a general default that
  requires no separately installed skill. Existing skill prompts remain usable
  through `teams4e-thread-analysis-prompt`.
- Expanded public installation/update instructions, snooze examples, account-free
  walkthroughs, contribution guidance, and an r/emacs announcement draft.

- Matched the terminal client's snooze workflow: `z` uses a configurable
  default duration, `Z` offers short/workday/custom choices, and `b s` shows
  wake-sorted snoozed chats that stay out of every ordinary and unread view.
- Added `F` as the direct unread-only toggle while retaining `U`, `b u`, and
  `M-F` as compatibility aliases.
- Made read/unread actions optimistic: the inbox updates immediately while
  Graph reconciles in the background, with race-safe rollback on failure.
- Removed the unused message-forwarding command and its keybindings.
- Added chat-aware mention completion: typing `@` in compose lazily loads and
  chooses a current participant, while repeated occurrences use one valid
  Graph mention payload.
- Documented the primary deployment model: reuse an already approved Microsoft
  365 OAuth owner through a token command, read-only credential record, or
  custom MCP/broker backend adapter, without claiming to bypass tenant consent.
- Added optional Agent Shell Markdown rendering for rich message bodies, including
  lists, checkboxes, syntax-highlighted code, and aligned GFM tables.
- Reworked the public README around account-free evaluation, portable
  configuration, authentication boundaries, daily workflows, and limitations.
- Replaced the remaining personal test and demo identity with reserved synthetic
  example data.
- Reduced the initial focused-chat request to one 50-message Graph page, kept
  deeper history behind `L` and `G`, and added transcript-render timing to the
  redacted performance report.
- Made chat replies use the same explicit `messageReference` attachment flow as
  the TUI, with a bounded plain-text quote preview, avoiding malformed quote
  payloads from the previous reply action.
- Added distinct activity bookmarks for the local calendar day (`b t`), the
  rolling last 24 hours (`b 2`), and the rolling last 7 days (`b w`).
- Preserved a conversation's read/unread state across sending, while retaining
  `C-c C-c` as the native compose-buffer send binding.
- Added a redacted in-memory `teams4e-performance-report` covering backend
  operations and Emacs inbox and transcript rendering, with configurable
  artificial mock latency for account-free responsiveness testing.
- Removed the duplicate cache-first inbox redraw, coalesced adjacent member and
  calendar completion redraws, and reused canonical chat objects across fresh
  list responses.
- Preserved matching linked meeting context briefly across cache/live chat
  replacement, while explicit refresh, expiry, or changed event linkage still
  invalidates it.
- Made `U`, `b u`, and `M-F` reversibly toggle the composable unread
  overlay without replacing the active bookmark or query; `b a` remains the
  explicit reset. Sessions left in the former standalone unread-query state can
  exit it with the same toggle.
- Batched missing/stale meeting chat metadata reads in groups of 20 and split
  meeting headers into fixed When, Conversation, Response, and Location
  columns with stable left-to-right table layout.
- Batched direct calendar-event reads through Microsoft Graph JSON batches of
  at most 20 requests, collapsed stale or missing event fallbacks into one
  shared bounded `calendarView` scan, and stopped retrying failed enrichment
  rows recursively within the same Emacs refresh.
- Made chat export and agent analysis use a dedicated live history operation
  that exhausts Graph pagination, verifies returned count/completion metadata,
  records page count and oldest/newest timestamps in Markdown, and refuses to
  describe a partial offline cache as complete.
- Grouped reader and Markdown messages by the displayed local date instead of
  the raw UTC date. Reader day rules are stronger, message headers use compact
  local times, bodies have a consistent inset, and Markdown has readable day
  headings plus export count/range metadata.
- Replaced the generic calendar-unavailable label with actionable login,
  permission, missing-event-link, or diagnostic states while retaining the
  redacted backend detail in `*M365 Errors*`.
- Repaired `b`/`B` after live Evil Collection reloads and made `b a` return to
  an unfiltered All Chats view by clearing the unread-only overlay.
- Resolved built-in bookmark symbols before callable symbols, preventing
  Emacs/compat's two-argument `all` function from intercepting `b a` while
  retaining symbol-function predicates for custom bookmarks.
- Based unread detection and local read-override expiry on the actual last
  message rather than `lastUpdatedDateTime`, so calendar, membership, and topic
  changes do not create false unread rows.
- Required a complete last-message preview before a calendar-created meeting
  chat may appear in message or unread views.
- Made logged-out OAuth and calendar-enrichment failures visible in headers and
  `*M365 Errors*` instead of leaving an unexplained empty meeting view.
- Recovered automatically when a live Quelpa upgrade removes the versioned
  package directory still referenced by `teams4e-backend-program`, without
  masking unrelated invalid custom backend paths.

## 0.1.0 - 2026-08-08

- Initial standalone package extraction.
- Renamed the project and public Lisp namespace from `msteams` to `teams4e`
  before public release, with Lisp, executable, and environment compatibility
  entry points for private configs.
- Mu4e-style headers, singleton reader, compose, bookmarks, marks, and bulk
  actions for Teams chats and channels.
- External short-lived-token command and read-only credential-store adapters.
- SQLite cache, offline search, background sync, and persistent mock tenant.
- Inline images, attachments, Org capture, complete Markdown export, and
  optional `agent-shell` analysis.
- Linked calendar event metadata and an upcoming-meetings view.
- Meeting-only `a p` flow with availability-ranked alternatives, custom and
  unrestricted search windows, manual fallback, and real Outlook new-time
  proposals without a duplicate calendar model.
- Expanded meetings into a calendar-light daily workspace: next-meeting and
  overlap summaries, response-needed state, RSVP/join/calendar actions, a
  participant availability matrix, working hours, and a complete returned
  calendar-block sheet with private subject/location masking.
- Added `getSchedule` batching for up to 20 participants per Graph request,
  soft partial-permission failures, and one-shot accept/tentative/decline
  mutations.
- Message views now order by the actual last-message timestamp and omit the
  meeting interval column; meeting-only views add that column, order by event
  start, and show complete start/end intervals.
- Message views omit meeting chat stubs with no usable last message, while
  meeting-only views retain them and resolve missing calendar event IDs through
  a bounded chat-metadata fallback.
- Lowercase `r` and `i` both queue mark-read; reply remains uppercase `R`.
- Deferred Evil bindings use the runtime `evil-define-key*` API so compiled
  package startup does not call a macro as a function.
- Added a minimal chat/cursor logo and an account-free Moe Dark README demo.
