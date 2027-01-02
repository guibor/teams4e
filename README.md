# teams4e

<img src="assets/logo.png" alt="teams4e logo" width="64" align="right">

teams4e is an Emacs client for Microsoft Teams chats, channels, and meetings.
It is inspired by [mu4e](https://www.djcbsoftware.nl/code/mu/mu4e/): use
bookmarks to select conversations, read them in a headers/message layout, and
act on them without leaving Emacs. Replies can be composed in Org mode, and
conversations can be captured into Org with links back to their source.

The package provides interactive commands, mode-local keymaps, and user
options. The bindings below are defaults, not a required workflow; use
`M-x`, bind the commands you need, and configure the views and actions to
suit your setup. mu4e, Evil, Spacemacs, and AI services are not required.

## Features

- Bookmarks defined by queries or Lisp predicates, with an unread-only filter
  that can be applied to the current view and removed again.
- Conversation actions for Org capture, Markdown export, read/unread state,
  snooze, and opening the source in Teams. Marks and bulk actions allow
  several conversations to be processed together.
- Markdown and Org composition with HTML conversion on send, recoverable
  drafts, participant mentions, and attachments. Recent messages remain
  visible while replying. A plain-text editor is also available.
- One reusable reader for chats and channel threads, with images, attachments,
  message navigation, and optional rich rendering, link-hint, and
  expand-region integration.
- A meeting view with start times, intervals, participants, location, RSVP,
  joining, and an availability workspace for proposing another time: a daily
  timeline, availability and proximity rankings, and participant calendar blocks.
  Upcoming meetings use a calendar-first lookup for the next 14 days
  (configurable), without resolving every historical meeting chat.
- Optional Agent Shell commands for analysing an exported thread or discussing
  outstanding requests. These run only when invoked.

## The mu4e Analogy

The main connection is between correspondence and the rest of an Emacs
workflow. A conversation may need a reply, a task in Org, a reference in a
project note, or no further attention. Bookmarks let you choose what to work
on; the reader and conversation actions let you deal with it in place.

Like mu4e's [bookmarks](https://www.djcbsoftware.nl/code/mu/mu4e/Bookmarks.html),
teams4e bookmarks are named queries with configurable shortcut keys.
Its Org capture actions serve a similar purpose to
[mu4e's Org integration](https://www.djcbsoftware.nl/code/mu/mu4e/Org_002dmode.html):
keep actionable material in your notes with enough context to return to the
original correspondence.

This is an independent client, not a mu4e backend or an exact keymap clone.
The usual unit of triage is a Teams conversation rather than a mail message.
Org capture uses package-provided entries, not mu4e's link types or capture
template fields. See [Org capture](#org-capture-and-conversation-actions)
and [customization](#customization) below.

## Screenshots

![Actual teams4e inbox, reader, Org reply, and meetings in Moe Dark](assets/demo.gif)

Actual graphical Emacs captures using Moe Dark, Iosevka, and synthetic Teams
data. Incoming formatting uses Agent Shell's optional Markdown renderer.
[Reader](assets/thread.png), [Org reply](assets/reply.png),
[meeting details](assets/meetings.png), [day plan](assets/calendar-day-plan.png),
[time grid](assets/calendar-time-grid.png), and
[capture instructions](tools/README.md).

## Requirements

Emacs 29.1+, Python 3.10+, and Git for installation from source. The bundled
Python backend has no third-party Python dependencies.

Live access requires a compatible, approved Microsoft 365 integration to
provide authentication, or a custom backend adapter. teams4e does not
register an Entra application or implement device-code login.
See [authentication](#reuse-the-login-you-already-have); the mock below needs
no account.

## Try It Without a Teams Account

Requirements: **Emacs 29.1+ and Python 3.10+**. The bundled backend uses only
Python's standard library. Git is needed for a source-based installation.

Evaluate this in Emacs:

```elisp
(require 'package-vc)
(package-vc-install "https://github.com/guibor/teams4e")
(require 'teams4e)
(setq teams4e-mock-mode t)
(teams4e)
```

The persistent mock has synthetic people, chats, channels, messages, and
meetings. It uses the real frontend/backend contract without reading tokens or
contacting Graph. You can send mock replies, mark, snooze, search, and export.

Run `M-x teams4e-mock-disable` before configuring a live account.
The optional Agent Shell companion still uses your selected agent, even when
Teams itself is in mock mode. See [LOCAL-TESTING.md](LOCAL-TESTING.md).

## Reuse the Login You Already Have

In a managed organization, another Microsoft 365 integration may already own
login, consent, and refresh. teams4e keeps those responsibilities there.

| Your existing integration can... | Configure... |
| --- | --- |
| Return a fresh delegated Microsoft Graph token | `teams4e-token-command`, the recommended boundary |
| Maintain a compatible credential record | A read-only `teams4e-credentials-file` |
| Expose tools but not tokens | Your own executable adapter behind `teams4e-backend-program` |

For a token helper:

```elisp
(setq teams4e-token-command '("my-token-helper" "graph-token"))
```

**That executable is a placeholder, not a bundled command.** Your helper must
reuse the approved integration and print only a raw Graph access token or:

```json
{"access_token":"REDACTED","expires_at":1786123456}
```

It is invoked as an argument list, without a shell. The external owner handles
login and refresh; teams4e consumes the short-lived token.

An existing MCP or DavMail login alone does not establish compatibility.
If a service does not export Graph tokens, an adapter must implement the needed
operations. **No universal MCP adapter is bundled.** This architecture avoids
duplicating an approved login setup; it does not expand its permissions or
bypass Entra consent or conditional access.

After configuration, run `M-x teams4e-status`, then `M-x teams4e`.
Use `M-x teams4e-login` only when an external bootstrap helper is configured.

[AUTHENTICATION.md](AUTHENTICATION.md) covers all three patterns, exact JSON
formats, helper contracts, permissions, and troubleshooting. Chat can work
without calendar access. Sovereign-cloud endpoints are not currently configurable.

## Installation

### Emacs package-vc

Use the install command above, then configure normally:

```elisp
(use-package teams4e
  :commands (teams4e teams4e-inbox teams4e-meetings teams4e-status))
```

### Spacemacs / Quelpa

Add the package recipe to your layer:

```elisp
(teams4e :location
         (recipe :fetcher git
                 :url "https://github.com/guibor/teams4e.git"
                 :files ("*.el" ("bin" "bin/*"))))
```

Keep the `bin/` directory: the package is Emacs Lisp **and** its Python backend.
This public recipe needs no private repository or personal configuration.

### Manual checkout

```sh
git clone https://github.com/guibor/teams4e.git ~/src/teams4e
```

```elisp
(add-to-list 'load-path (expand-file-name "~/src/teams4e"))
(require 'teams4e)
```

Choose your own checkout directory. Make sure `python3` is on Emacs's
executable path, especially when launching Emacs from a desktop icon.

### Updating

Update the installation Emacs actually loads:

- **package-vc:** `M-x package-vc-upgrade RET teams4e RET`.
- **Spacemacs/Quelpa:** update through the package manager that installed it,
  retaining the recipe's `bin` files.
- **Manual:** `git -C ~/src/teams4e pull --ff-only`, with your checkout path.

Restart Emacs so its Lisp and persistent backend use the same version.
The persistent worker also detects changes to its installed Python modules on
the next request, instead of silently continuing to run an older backend.
`M-x find-library RET teams4e RET` identifies the loaded installation.
Pulling an unrelated checkout does not update your installed package.

## Commands and Key Bindings

Start with `M-x teams4e`. Use `M-x customize-group RET teams4e RET` for user
options, `C-h f` for a command's documentation, and `C-h m` for the active
mode's bindings. `M-x teams4e-dispatch` provides command help.

Use `M-x teams4e-switch-to-buffer` to resume Teams without reloading. An open
draft takes precedence; otherwise it returns to the last Teams view and
restores its reading layout where possible. First use opens the inbox normally.
A prefix argument refreshes the resumed view; in a draft it refreshes the
inbox without replacing the draft. For example, choose a global binding:

```elisp
(global-set-key (kbd "M-s c") #'teams4e-switch-to-buffer)
```

The package does not install a global binding. Explicit inbox and refresh
commands retain their existing behavior. Background sync, when enabled,
remains independent of this navigation command.

The following are selected **default local bindings**, primarily in the
headers buffer. The chat reader delegates conversation actions to the linked
headers buffer. They can be changed independently of the commands.

| Command | Default binding | Purpose |
| --- | --- | --- |
| `teams4e-bookmark-jump` | `b` | Select a configured bookmark |
| `teams4e-filter` | `s` | Enter a query |
| `teams4e-toggle-unread-filter` | `F` | Toggle unread-only within the current view |
| `teams4e-recent-open` | `RET` | Open the selected conversation |
| `teams4e-reply` / `teams4e-send` | `R` / `c` | Reply / compose |
| `teams4e-find-chat` | `M` | Fuzzy-find any existing chat |
| `teams4e-new-chat` | `N` | Start a direct or multi-person chat draft |
| `teams4e-mark-read-later` | `r` or `i` | Queue mark-read |
| `teams4e-execute-marks` | `x` | Apply queued actions |
| `teams4e-snooze-quick` / `teams4e-snooze` | `z` / `Z` | Default snooze / choose a wake time |
| `teams4e-capture-current-summary` | `a a` | Start a compact Org capture |
| `teams4e-capture-current-thread` | `a A` | Capture the available transcript |
| `teams4e-jump-to-capture` | `a j` | Visit an existing capture |
| `teams4e-export-current-thread` | `a e` | Export Markdown |
| `teams4e-analyze-current-thread` | `a g` | Export for Agent Shell analysis |
| `teams4e-analyze-view` | `G` or `a G` | Discuss all chats in the current filtered view with Agent Shell |

The full [usage reference](USAGE.md) covers reader navigation, bulk actions,
snooze choices, message selection, and channel-specific commands.
See [changing bindings](#changing-bindings) for examples.

Applying read marks (`x`) or bulk "Mark read" updates the whole selection
immediately. Chats disappear from unread-only views while the header shows
that read state is syncing. Server confirmations continue in the background;
failed and unprocessed actions return for review/retry without replaying
confirmed successes. This marks conversations read, not archived or deleted
in Teams. See [read-state actions](USAGE.md#read-state-actions).

## Org Capture and Conversation Actions

`teams4e-capture-current-summary` starts an editable `org-capture` entry
containing the conversation title, source link, dates, participants when
available, and a short last/selected-message excerpt. It does not download
the whole thread. Meeting captures also include available calendar context.

Use this to turn a request into a task: capture it, give the heading a
meaningful title and a TODO keyword, and schedule or refile it using Org's
ordinary commands. The source link remains with the task. To include the
destination in your agenda, add it to `org-agenda-files` as you would any
other Org file; teams4e does not change your agenda configuration.

The destination is configurable:

```elisp
(with-eval-after-load 'teams4e
  (setq teams4e-capture-file "~/org/teams.org")) ; choose your own file
```

The default value is `nil`, which resolves to `teams.org` under
`org-directory`, or under `~/Documents` if necessary. The compact capture
opens an existing matching entry when one is found instead of creating another.
`teams4e-jump-to-capture` also returns to that entry.

For reference material, use `teams4e-capture-current-thread` to capture the
available transcript, or `teams4e-export-current-thread` to save Markdown.
`teams4e-capture-current-message` writes the selected message to the capture
file. These are separate choices: capturing an action need not copy a long
conversation into your notes.

The compact and full-thread commands supply their own editable capture
entries. They do not currently expose a user-defined capture-template option
or mu4e-compatible `org-store-link` fields. The captured entry is ordinary
Org text, not a second task database synchronized with Teams.

The `teams4e-action-map` prefix groups these commands with read/unread,
snooze, browser, and other conversation actions. You can bind its commands
directly or add bindings for your own interactive functions.

## Write in Org or Markdown

`teams4e-reply` and `teams4e-send` open new drafts in Markdown by default.
If `markdown-mode` or Pandoc is unavailable, new drafts open in Org.
Press `C-c e` to convert the draft to the other format. For example,
here is a message in Org:

```org
*Quick update*

- *Done:* the pagination fix.
- *Next:* review [[https://example.org/review][the notes]].
```

`teams4e-compose-send` (`C-c C-c`, or `C-RET`) **submits the draft you have written**;
`teams4e-send` only opens the composer. Sending exports an HTML fragment, so people
in Teams receive formatted text and clickable links, **not raw Org syntax**.
Recipients do not need Emacs or Org. Org composition uses Emacs's built-in
exporter; it does not require Pandoc or an AI service.

For an optional second draft, press **`M-.`** in a reply. Select text first
to give the agent instructions, such as “check the earlier decision and
suggest a date.” Keep editing while it works. When notified, press `M-.`
again to review; `C-c C-c` **in the preview** inserts the suggestion without
sending. See [Composition](USAGE.md#composition) for model and context settings.

In an Org draft, paste a screenshot at point with `C-c C-p`, or choose an
image file with `C-c i`. Move or remove its Org link before sending; recipients
see the image in that position. See [Composition](USAGE.md#composition) for
clipboard helpers, supported formats and scheduled-send limitations.

The major mode is intentionally `org-mode` (or `markdown-mode`):
`teams4e-compose-edit-mode` supplies the Teams commands on top. Its command
keys take precedence over Org/Evil bindings only in the draft, leaving normal
Org buffers and ordinary editing keys unchanged. If another mode takes over,
`M-x teams4e-compose-repair` restores the bindings without changing the draft
text, recipient, attachments or reply target. Reloading `teams4e-compose.el`
also repairs already-open draft bindings without sending anything; avoid a
full package unload while working on unsent drafts.

Draft identity, reply/attachment metadata, and scheduling state now survive
reinitializing the authoring major mode. Compose keys, autosave hooks, and the
header are restored afterward. Explicitly disabling the compose minor mode
still disables it; ordinary Org buffers are unaffected.

If an **older version already lost the destination**, keep the draft open and
run `M-x teams4e-compose-repair` after updating and loading the compose module.
It matches the stable draft hash even if the chat label changed, then asks you
to confirm the destination and reply. It keeps your current text, not the older
saved body, and does not send. Attachments and mentions come from saved metadata.
If no match exists, it offers an explicit recovery choice; you can also run
`M-x teams4e-compose-recover` directly if the buffer was renamed:

- Select saved metadata, then confirm the destination and reply.
- Choose **NEW message**, select a chat, and confirm. Your text stays intact,
  but old reply, attachment, mention and scheduling metadata are **not** restored.
- Cancel and leave the buffer untouched.

Recovery refuses to overwrite another draft or turn a lost scheduled draft into
an immediate message. Review the restored destination before `C-c C-c` sends.

The reply buffer opens below the reader, keeping recent exchanges visible
while you write. Recoverable drafts retain their source and editor choice.
Real Teams `@` mentions and attachments work in all three editors.

`C-c e` (`teams4e-compose-toggle-editor`) uses Pandoc to convert the whole
draft, including links, lists and emphasis. Review the result before
sending: the two formats are not exact equivalents. Keep drafts with local
image links in Org. To change the default for new drafts:

```elisp
(setq teams4e-compose-editor 'markdown)   ; default, markdown-mode + Pandoc
;; (setq teams4e-compose-editor 'org)      ; built in
;; (setq teams4e-compose-editor 'text)     ; legacy plain/direct-HTML editor
```

The default `C-c C-k` binding discards the draft; closing it does not close
your Emacs frame. Conversion errors preserve the draft instead of sending raw markup.
Org export does not execute Babel code; includes, setup files, macros, and
calls are rejected.

Markdown drafts similarly become HTML on send. They need the Emacs
`markdown-mode` package and [Pandoc](https://pandoc.org/installing.html).
The `text` option retains the original plain/direct-HTML editor.
For rich incoming-message rendering, install [Agent Shell](https://github.com/xenodium/agent-shell);
its renderer runs locally without starting an agent. Tables keep bold headers
and column borders without alternating row colors. This does not change
tables in Agent Shell sessions. Without Agent Shell, Teams4e displays plain
text. [Composition details](USAGE.md#writing-messages).

Readers use Emacs's Unicode bidirectional display, independently of sender
labels. The default `teams4e-message-direction` is `contextual`: Hebrew-dominant
prose can start RTL even when an English name or URL comes first. URLs and
inline code do not count toward language dominance; fenced code and explicit
direction controls are left alone. This is a heuristic, not language parsing.
Set it to `unicode` for first-strong-character direction, or `hebrew` to prefer
RTL whenever a prose line contains Hebrew. English runs are never reversed.
Generated display hints are stripped by ordinary region copying; source text
and exports are unchanged. In a message body, a tagged name uses a plum or
lavender accent rather than the author's header face. To change that accent,
use `M-x customize-face RET teams4e-mention RET`.

Press `f` on a message to forward it to an existing chat or one or more
people. Choose a chat to open its draft directly. Choose a person to start
a list: press `RET` again on **Done**, or type another name. `a F` opens
the same picker with people only. Pick a **Remove:** row to change your
mind. Forwarding appends the message to an editable draft without sending.
See [forwarding and recipient lookup](USAGE.md#composition).

On a chat or channel message, press `+` to react or `-` to remove a reaction.
`+ RET` picks fire by default. Press `+ ?` or `- ?` to search Emacs's emoji
catalog with previews. **Other** also appears after the first four favorites.
You can type an exact name such as
`rocket` or paste one emoji directly. Customize `teams4e-reactions` to change
the favorites and their order.
The reaction line under each chat or channel message shows who reacted,
grouped by reaction. No hover or extra command is needed.

The complete message selected by `M-h` has a high-contrast block outline.
Your messages show your Teams display name in bold. Only the name is
emphasized; the body keeps the same background as the rest of the conversation.

Background transcript updates preserve the message-relative cursor, selection,
and scroll position. Opening a chat still selects the latest message; live
updates follow new arrivals only while you remain at the latest boundary.

## Scheduled Sending

In a composer, `C-c C-s` queues the message for the **next configured workday**
at `teams4e-workday-start` (07:00 by default), including today if its start
is still ahead. `C-c C-t` chooses an explicit date/time.
`M-x teams4e-reply-next-workday` opens a scheduled reply draft, and
`M-x teams4e-outbox` lists pending deliveries with edit and cancel actions.
Workdays and timezone are customizable; Org/Markdown source and reply identity
are preserved.

This is a durable **local outbox** using the documented Graph send API, not
Teams' native scheduled-message service. Emacs must be running and authenticated.
Late jobs are held; ambiguous send outcomes are not automatically retried.
Scheduled file attachments are not yet supported.
See [scheduled sending](SCHEDULED-SEND.md) for setup, keymaps, DST behavior,
recovery, and limitations.

## Find Or Start Any Chat

To see who belongs to a group, press `a P` on its inbox row or in the open
chat (`teams4e-show-participants`). The roster includes people who have never
posted. Offline, it shows the available cached names. Press `q` to return.

Press `a V` (`teams4e-call-person`) to open a one-person audio call in the
Teams desktop client. A direct chat targets its other participant. In a
group, put point on the author's name to call that person, or elsewhere to
choose one participant. On an `a P` participant row or `M-x teams4e-user`
profile press `v`. With a prefix, choose a known person or enter one sign-in address.
Teams handles the call. Joining Teams meetings also uses the desktop app;
set `teams4e-meeting-join-in-app` to nil for the browser.

Toggle `a S` (`teams4e-presence-mode`) to show availability in place of
`Direct` in the inbox, beside message authors and on the `a P` roster.
`S` toggles it in the roster. Presence is off by default. The Graph backend
batches visible user IDs and requires
[Presence.Read.All](https://learn.microsoft.com/en-us/graph/api/cloudcommunications-getpresencesbyuserid?view=graph-rest-1.0).
Emacs keeps labels in memory for 90 seconds. Out of office takes precedence
over Available. Missing data is not interpreted
as availability. Without this permission, profile and call actions still work.

Membership notices show who joined, for example `Members added: Ada, Bea`.
The reader, inbox preview and Markdown export use the names available in the
event, chat roster and loaded messages. When Teams supplies only IDs, the
reader or inbox can refresh the roster in the background. Unidentified
members are counted rather than guessed. Set `teams4e-member-enrichment-limit`
to zero to disable automatic roster lookups.

Press **`M`** (`M-x teams4e-find-chat`) in the inbox or reader to fuzzy-select
an existing one-to-one, group, or meeting chat. The chooser appears immediately
from the private SQLite chat cache and then refreshes the complete account chat
directory quietly. It ignores the current bookmark, inbox filter, and recents
limit. `M-f` remains a compatibility binding. Use **`C-u M`** when you need to
wait for an authoritative full refresh before choosing.

The refresh follows every page of chat metadata without fetching messages or
calendars. It uses the documented
[list-chats API](https://learn.microsoft.com/en-us/graph/api/chat-list?view=graph-rest-1.0)
with bounded expanded-member hints. If a typed value is absent from a cold
cache, teams4e falls back to its exhaustive literal server search, resolving
truncated membership when needed. The session directory references canonical
chat objects and the existing SQLite resource rows; it is not another database
or synchronized inbox representation.

Press **`N`** (`M-x teams4e-new-chat`) for a genuinely new conversation. The
participant chooser opens immediately from people already represented by loaded
chats and messages, then merges the existing private SQLite recipient cache in
the background. After each selection, **Done** is first, followed by a
**Remove:** row for each person. `DEL` on empty input undoes the last addition.
Type another name to keep adding, or press `RET` on **Done**. For several
people, review the addresses and choose:

- `RET` (default): open **one shared chat** with everyone selected. No
  group name is assigned or requested. Everyone sees the same replies.
- `g`: give the shared group a name.
- `d`: send separately to each person's private one-to-one chat.
- `e`: edit the list before any chat is created.

The same choices apply to forwards. Review the draft and use `C-c C-c` to send.

A sender from any cached
chat or channel message remains discoverable even when old chat metadata lacks
membership.
Free text searches the tenant directory by name; exact email/UPN remains only a
fallback when directory search is restricted. The command creates or reuses the
conversation and opens an unsent blank draft for review.

Use `teams4e-server-search` for message contents and channel threads;
`teams4e-search` searches only cached messages. A forced directory refresh or
cold fallback requires online mode and an updated backend as well as Lisp.
`teams-find-chat` and `teams-new-chat` are aliases; both commands are also in
the `H` command palette. The lower-level `teams4e-create-chat` remains available
for scripts that already know exact identifiers.

## History and Export

Opening a chat fetches the **newest 100 messages, without a date cutoff**.
Automatic previews remain limited to 50. With the bundled persistent backend,
an empty reader asks Graph for the newest **20 messages first**. It shows
that page while the backend follows the continuation for the rest of the
configured window. Smaller pages can mean more requests in a busy chat.
When available, the inbox snippet appears immediately as a labeled preview,
not as a live message. If you hide the reader, it retains incoming data but
defers transcript formatting until you return. Full-history loads and exports
still wait for complete results. Update both Lisp and backend for smaller pages.

Opening a transcript centers its newest end in the reading pane, leaving room
below the final message in the default oldest-first order. This also works for
cached previews and channel threads, without moving focus out of the headers.
Set `teams4e-reader-center-latest` to `nil` to keep ordinary Emacs scrolling.
Background updates still preserve your position once you move or scroll away.
Very short transcripts cannot scroll above the beginning of the buffer.

The last eight opened chats retain bounded message snapshots in memory, so
reopening shows cached content immediately while refreshing from Graph. This
does not create extra reader buffers or another on-disk store. Customize
`teams4e-recent-chat-cache-size` (zero disables it), or disable all initial
cache display with `teams4e-cache-first`. For other chats, the live request
starts alongside the SQLite cache read; a late cache result cannot replace
live data. Unchanged live responses do not rebuild the transcript, preserving
selection and loaded images. A failed refresh is shown in the header, never
silently treated as fresh data.

If an ordinary live chat request is still pending after 30 seconds, the reader
stops waiting, keeps any messages already visible, and offers `M-g` to retry.
Set `teams4e-reader-timeout` to change the deadline (zero disables it). Explicit
history loads and exports do not use this deadline.

Switching away cancels obsolete transcript pagination and retry waits in the
bundled backend. An HTTP request already in flight may finish, but its result
cannot replace the selected chat. Local cache reads have their own worker, so
they do not queue behind slow network requests. The first live page is reusable
immediately when revisiting a chat, even before older history finishes loading.
Two of the backend's eight network command workers are reserved for bounded
chat reads. Calendar enrichment, synchronization and unbounded history/export
jobs cannot fill those slots; Graph's shared rate limits still apply.
Moving or scrolling away from cached content prevents a later live response
from pulling you to the end.

Existing-cache reads no longer take a SQLite write lock, and every bounded
first page is displayed before cache persistence, including single-page previews.
Direct Graph GETs reuse verified HTTPS connections in the persistent backend;
configured HTTP(S) proxies retain the previous proxy-aware transport. No new
Python dependency is required. Sends and other mutations retain their existing
transport and retry behavior.

`teams4e-chat-load-more` (default `L`) loads more;
`teams4e-chat-load-all`, or `C-u M-g` in the reader, requests complete available history.
Configure `teams4e-message-days` and `teams4e-message-limit` to change the
initial bounds; `nil` removes the respective bound.
The optional day cutoff is applied to creation dates after fetching newest-first,
so reactions or edits to old messages cannot displace the latest exchange.
With no item limit, fetching remains unbounded; keep an item limit for fast opens.

`M-x teams4e-performance-report` separates backend round-trip time from
transcript rendering and records time to the first live page when available.
Persistent responses additionally break out worker queueing, authentication,
Graph throttling waits, HTTP time/request count, and chat cache-write time.
It contains timings and counts, not message contents. Update both Lisp and
the backend to get progressive loading; older/custom backends continue to
work with their usual single final response.

Single-thread exports save pictures beside the Markdown using relative links;
keep the referenced image folder with the document when moving it.
Export and agent analysis make a separate request that follows every Graph
pagination link, records counts and the date range, and rejects incomplete
results. "Complete" means everything the API makes available to your account,
not messages deleted or unavailable under retention/access policies.

## Meetings Without Living in the Calendar

`M-x teams4e-meetings` orders upcoming/active meetings by start time, with
intervals, location, and response state. Normal message views stay ordered by last message.

Inspect participants, RSVP, join, or open the Outlook event. The availability
workspace compares returned free/busy information and calendar blocks, offers
alternate slots, and lets you propose a new time. Calendar permissions and
sharing policy determine what is visible; unavailable data is not "free."

In the time picker, `D` compares everyone's working day, `f` offers common-free
stretches, and `m` enters an exact time. `d`, `a`, and `c` select the continuous
timeline, availability ranking, and proximity-to-original ranking. `RET` reviews
the old and new times, duration, and conflicts; `C-c C-c` sends the update or
proposal, while `C-c C-k` goes back. Your own and shared calendar blocks remain
visible alongside the choice (`C` toggles that pane). These are customizable
bindings in `teams4e-availability-mode-map`, not required interaction rules.
See [calendar actions and availability](CALENDAR.md) for sharing limits and
conservative handling of the original meeting's occupied slot.

This is a useful calendar companion, not a complete replacement for Outlook.
[Meeting workflow](USAGE.md#meetings-without-living-in-the-calendar).

## Independent Calendar

<!-- Compact calendar guide: MDF, OpenAI GPT-5 (Codex) -->

`M-x teams4e-calendar` opens an event-first Outlook calendar, separate from the
Teams meeting-chat view. Ordinary appointments, focus blocks, all-day events,
and recurring occurrences appear even when there is no associated Teams chat.

The default **Compact** view puts today and tomorrow side by side. Each day
flows independently, so a long subject can wrap without pushing the other
day down. Press `1`, `2` or `3` to change the number of days around the selected
meeting. Press `=` to [align meetings by start time](assets/calendar-three-days.png).

![Compact in Emacs with Moe: two days, free intervals and a conflicting invitation](assets/calendar-compact.png)

Try `]` to visit an unanswered invitation, then `a` for its actions. If it
clashes, the other meetings it overlaps have underlined times. Press `r` to
check everyone's availability, or `n` then `B` to draft focus time in the next
opening. Moving around never sends a response.

| Default keys in Compact | Action |
| --- | --- |
| `j` / `k`, `h` / `l`, `H` / `L` | Move by entry, day, or page |
| `[` / `]`, `{` / `}`, `p` / `n` | Previous / next reply needed, conflict group, or free interval |
| `s`, `t`, `.` | Find a meeting, return to now, or choose a date |
| `RET`, `a`, `r`, `v`, `T` | Read, act, reschedule, join, or open chat |
| `SPC`, `+`, `B` | Switch to the adjacent opening, draft a meeting, or draft focus time |
| `?`, `q` | Show actions and active bindings, or return to the agenda |

In an existing session use `M-x teams4e-calendar-compact`. Customize
`teams4e-calendar-start-layout` and `teams4e-calendar-weekline-layout` for
[other defaults](CALENDAR.md#planning-views). `7` opens [Weekline](assets/calendar-weekline.png).
In both views `/` finds openings of a given length and `TAB` previews moving a
meeting you organize. Neither command sends an update.

The other [planning views](CALENDAR.md#planning-views) work from the same loaded
calendar. Press `P` for the half-hour grid. On a free half hour, `+`
starts a meeting draft and `B` drafts focus time. Press `i` to review pending
invitations, with clashes first, or `X` to see exactly which minutes overlap.
For example, on a conflicting invitation press `X` to see the other meeting,
then `r` on the one you want to move. `q` returns to your place in the agenda.

![Time grid with an out-of-office day, overlapping meetings and bookable hours](assets/calendar-time-grid.png)

Compare the [invitation inbox](assets/calendar-invitations.png) with the
[exact overlaps](assets/calendar-clashes.png) for this same week.

Press `q` from the planner for the day-grouped agenda, or `D` there to expand
the details. The agenda centers on the current or nearest time on first load.
By default it shows seven days from today, including next week's workdays even
when opened on Thursday. `t` resets that window to today; `w` starts it on the
selected date. Traditional calendar-week boundaries remain configurable with
`teams4e-calendar-week-start`.
Availability, not RSVP, drives the colors: busy, tentative, out of office,
working elsewhere, and subdued free events. Free gaps within configurable
working hours use the full snapshot, even when a text filter hides events;
incomplete loads never imply that time is free. Exact overlap intervals share
labels with the affected events; the invite reader links to conflicting events,
even when a text filter hides them from the agenda.

Each day has a foldable summary: highlighted free intervals and total available
hours, unanswered invitations first, then conflicts, tentative and accepted
meetings, and events you organize. Its compact lists omit declined, cancelled,
and free/following invitations. Actual free slots have a highlighted
`FREE` label, separate from non-blocking appointments. Accepted-summary
`[Cx]` markers flag clashes with other accepted meetings only.

`TAB` folds the Summary heading or a conflict group, never the day or timeline.
Expanding a conflict lists its meetings with actions to respond, propose another
time, reschedule your own event, or open Outlook. Summaries and actions use the
same calendar snapshot; unfolding does not fetch anything.

`j/k` (also `M-j/M-k` or `J/K`) visit summary headings and entries; in the
timeline they move between events and, in the day plan, openings. `h/l` (or `H/L`) move between
days. `t` centers on now; `N` goes to the ongoing/next slot, or tomorrow after
today\'s last slot. `.` or `G` chooses a date with Org\'s date reader,
and `d/w/m` select day/week/month. `[/]` move between whole ranges.
`RET` opens a reusable invite reader; `/` filters locally and `c` selects
another calendar. Invitation actions (`a`), availability and rescheduling (`r` or `A`),
Teams chat (`T`), Org capture (`C`), join (`v`), and Outlook (`o` app, `O` web) act
on the selected event. All bindings, faces, and working-hour defaults are
customizable. The time workspace proposes alternatives for invitations and moves
one timed occurrence for events you organize, without changing the series.

Use `e` to edit a timed event you own. `C-c C-c` shows the changes first;
press it again to save. `a x` on an appointment without guests offers to
delete just that appointment. Update the installed backend along with the Lisp
for [editing, version checks and refreshing](CALENDAR.md#editing-an-event).

In either the agenda or invitation reader, `a a` accepts, `a t` responds
tentatively, `a d` declines, and `a r` chooses a new time. For a meeting you
organized, `a x` lets you add a note and confirm cancellation. Attendees are
notified. Only the selected occurrence is affected, never an entire series.
For invitations with a
supported Outlook link, `a f` or **Respond → Follow** opens the invite in Outlook.
Click **Follow** there to finish. Teams4e sends no RSVP. The action menu also
offers Org capture, Teams chat, join, and Outlook when applicable. Accept with
an empty note to avoid notifying the organizer. `?` remains the full calendar
command menu; all these bindings are customizable.

The time picker opens a companion calendar pane: your own day's events first,
then the participants' shared blocks, with full titles, locations, and highlighted
overlaps for the selected slot. `j/k` updates it locally; `[/]` changes day.
`C` toggles the pane (`teams4e-meeting-show-calendar-context` controls its default).
The [compact picker](assets/availability-proximity-130.png) shows confirmed-free
counts and conflicts. Toggle individual columns with `M`, or use `C-u M` to fit
the current window again.
`b` still shows the full block sheet. Your own default calendar is queried for
event details once per loaded search range; shared subjects and locations depend
on Exchange sharing permissions. Private blocks remain masked, and unavailable
details are never presented as confirmed free time. No new consent is requested.

In the agenda, `S` toggles duration-scaled blocks: longer meetings and free
intervals take more vertical space. Customize
`teams4e-calendar-duration-scaled` and `teams4e-calendar-minutes-per-row` to suit
your reading preferences. This remains an agenda rather than a spatial grid;
overlapping meetings are still separate entries.

A compact working-hours map makes the day's shape visible without expanding it:
free time, occupied intervals, genuine overlaps, and unknown availability have
distinct marks. `F` finds a future free slot using completion (`C-u F` changes
the minimum duration), and `+` opens a meeting form that fits the selected
gap. `!` visits invitations still needing a response; `C-u !` goes backward.
These commands reuse the loaded calendar and never send invitations or responses
just by browsing. See [calendar planning](CALENDAR.md#plan-from-the-agenda) for
the defaults, customizations, and limits of this single-calendar view.

For quick planning, `s` jumps to a visible meeting without changing your filter;
`}` / `{` cycle through conflicts and unfold their per-meeting actions. `B`
drafts a personal focus block in a fitting free slot, with no attendees or Teams
link. Review the draft before saving it to your calendar.

`W` opens the week-at-a-glance overview: each day's blocked/free working hours,
longest free stretch, blocking-event count, conflicts, and unanswered invitations.
Overlaps count only once toward occupied time. Select a day to enter its agenda.
`?` opens context-sensitive actions in the agenda and invite reader, showing
your actual active bindings rather than hard-coded defaults. Both features reuse
the current snapshot; see [overview and actions](CALENDAR.md#overview-and-actions)
for metric definitions and customization.

`+` opens a [new invitation](CALENDAR.md#create-a-meeting). Set a title with
`t`, add required (`a`) and optional (`o`) guests, then use `f` to compare
calendars before creating anything. In the picker, `a` ranks times and `RET`
returns your choice to the form. Write the agenda in Org with `b`. In the
form, `C-c C-c` reviews the invitation; repeat to send, or `q` to edit.

It reuses your existing token provider and rate-limited backend, fetching only
the displayed range. Reopening resumes the existing view. If the data is
stale, the visible agenda refreshes in the background (five minutes by
default; customize `teams4e-calendar-refresh-interval`). Press `g` to refresh
the agenda, or just the current invitation while reading it.
Refresh preserves the selected item and each window's reading position, with a
nearby-item fallback if an event disappears. Native Follow is not supported by
the documented Graph response API; see the [Follow limitation](CALENDAR.md#follow-current-limitation).
No event-to-chat conversion or calendar-to-Org synchronization is involved.
Update the installed backend as well as the Lisp package for this feature.
Staged runtimes need all Python sibling modules, including `teams4e_calendar.py`.

![Day plan in graphical Emacs with Moe Dark and synthetic events](assets/calendar-day-plan.png)

See [Calendar setup, defaults, and boundaries](CALENDAR.md), including the
[detailed agenda](assets/calendar.png), [event reader](assets/calendar-detail.png) and
[expanded conflict actions](assets/calendar-folds.png).

## Optional Agent Workflows

- `teams4e-analyze-current-thread` exports the full available conversation,
  then opens Agent Shell with a configurable prompt and agent.
- `teams4e-analyze-view` (`G` in headers or their reader) exports every chat
  listed in the current filtered view into **one continuing Agent Shell
  discussion**. Press `G` again to add current context, keeping your corrections
  and decisions. `C-u G` explicitly starts a new discussion.
  Bookmarks, queries and unread-only filters determine the selected chats;
  scroll position and bulk marks do not. The list is frozen when invoked.
  By default each chat contributes **the last 30 days, capped at 5,000 newest
  messages**. Pagination stops at the first bound, not after downloading the
  lifetime of a busy chat. Configure `teams4e-view-analysis-days` and
  `teams4e-view-analysis-message-limit`; nil disables the respective cap.
  Bounded histories are saved as private Markdown files with an index, dates,
  source links and explicit coverage/failures. Collection is on demand, not
  automatic monitoring. Use `teams4e-thread-analysis-agent` to choose the
  agent and `teams4e-view-analysis-prompt` to customize each context update.
  Unchanged histories can reuse a successful snapshot for five minutes, with its
  original timestamp clearly labeled. `C-u C-c t r` in the agent forces fresh
  histories; `C-c t e` retries only missing/failed histories from the last view.
  Updates wait for an idle, empty prompt and never overwrite what you are typing.
  A live spinner, elapsed time and chat counts remain visible in progress and
  the mode line. `q` hides progress while collection continues; `C-c C-k` cancels.
  The bundled persistent backend also reports pages/messages, authentication,
  rate-limit waits and local cache writes. `C-c t o` opens a source; `C-c t a`
  offers draft, capture, snooze and read actions using the existing Teams UI.
  When ready, Agent Shell opens if you are still watching progress. Otherwise
  it stays in the background and completion is announced without stealing focus.
  Click the mode-line indicator or run `teams4e-view-analysis-status` to open it.
  The briefing separates requests needing your response, waiting on others,
  and upcoming commitments, with citations and explicit uncertainty. Existing
  agent tools, including Teams MCP when configured, are inherited unchanged;
  sends and other mutations require your request, not an inferred task.
  Update the installed Python backend along with the Lisp package for bounded
  snapshots. Use `C-u 7 a g` (or `C-u 7 g` with the Spacemacs shortcut) for
  the last seven days of one chat. Use `C-u 7 G` for the same rolling window
  in every chat in the current view, in a fresh discussion. Replace 7 with
  any positive number of days. The message cap still applies; these overrides
  do not change preferences. Plain `a g` and full Markdown export stay exhaustive.
  Numeric snapshots require online chat history; channel-reply exports have
  no bounded backend and will not silently download the entire channel thread.
- `teams4e-companion` opens a reusable discussion of
  open requests, commitments, and possible next actions. Monitoring starts
  when you invoke it; it is bounded, visible, and pausable.

None starts during ordinary reading. Calendar context and reference files
are opt-in. The companion does not send messages or mutate calendars itself,
but it does not restrict your agent's tools or permissions. Choose a provider
approved for the content. [Companion setup and limits](COMPANION.md).

## Customization

User options belong to the `teams4e` customization group. Use Customize or
set them in your init file after loading the package. For example:

```elisp
(with-eval-after-load 'teams4e
  ;; These values show the current defaults; change them to suit your setup.
  (setq teams4e-compose-editor 'markdown
        teams4e-mark-read-on-open nil
        teams4e-preview-on-move nil
        teams4e-message-order 'oldest-first
        teams4e-message-days nil
        teams4e-message-limit 100
        teams4e-chat-metadata-limit 300
        teams4e-default-snooze-minutes 180))
```

Authentication, paths, work hours, browser/app launchers, rendering, and agent
instructions are also configurable. Sending and applying marks do not ask for
an extra confirmation by default; set `teams4e-confirm-send` and
`teams4e-confirm-apply` to `t` to enable one.

### Bookmarks

`teams4e-bookmarks` is a list of plists with `:name`, `:query`, and
`:key`. A query can be a built-in view symbol, a query string, or a function
accepting a chat. For example, add a project view without replacing the
built-in bookmarks:

```elisp
(with-eval-after-load 'teams4e
  (add-to-list 'teams4e-bookmarks
               '(:name "Project Atlas"
                 :query "name:Atlas"
                 :key ?p)
               t))
```

With the default bookmark binding, this makes `b p` select that view.
Choose an unused shortcut of your own. Query terms include `unread`,
`favorite`, `mentioned`, `type:meeting`, `name:TEXT`, and `after:7d`.
See [query syntax](USAGE.md#views-that-compose) for combinations and predicates.
The built-in `b 1` through `b 6` bookmarks select exact rolling elapsed-time
windows of 24 through 144 hours; they do not use local calendar-day boundaries.

`teams4e-toggle-unread-filter` narrows the current view without replacing
its query; invoke it again to remove that restriction. Active snoozes stay
hidden from ordinary views, including All; the Snoozed bookmark exposes them.
Use `b u` to enable unread-only idempotently; use `F`, `U`, or `M-F` when you
want to toggle the overlay off again.
Snooze is local and does not change Teams read state.
Expiry automatically redraws the inbox without switching the reader. Overdue
snoozes are processed when local state loads after a restart. A conversation
returns only to views whose filters it still matches: a read chat does not
become unread merely because its snooze ended.
Known snoozed rows are retained across bounded recents refreshes until expiry.

### Changing Bindings

Use the package's mode maps rather than global bindings for buffer-local
actions. For example, add an alternative unread-filter binding in both the
headers and chat reader, and an Org-capture alias under the action prefix:

```elisp
(with-eval-after-load 'teams4e
  (keymap-set teams4e-recent-mode-map "C-c u"
              #'teams4e-toggle-unread-filter)
  (keymap-set teams4e-chat-mode-map "C-c u"
              #'teams4e-chat-toggle-unread-filter)
  (keymap-set teams4e-action-map "n"
              #'teams4e-capture-current-summary))
```

These are examples, not additional package defaults. By default, `a n` copies
one chat name and `a N` copies all names in the current view, separated by
commas. The last form rebinds `a n` to capture. Use `keymap-unset` if you
also want to remove an old binding. Your own interactive commands can be added
to the same prefix map; this does not add them to the separate dispatcher menu.

With Evil, state-specific maps may take precedence over ordinary mode maps.
For example, add the same reader binding in Normal and Motion states from
your init file:

```elisp
(with-eval-after-load 'teams4e
  (with-eval-after-load 'evil
    (evil-define-key* '(normal motion) teams4e-chat-mode-map
      (kbd "C-c u") #'teams4e-chat-toggle-unread-filter)))
```

The package refreshes some built-in Evil bindings when its modes start. When
overriding those keys, put your customization in a mode hook registered after
loading teams4e. Ordinary mode hooks can also configure buffer-local settings;
no Evil or Spacemacs configuration is needed for non-modal use.

## Privacy and Public Use

The package ships no organization-specific login owner, tenant ID, credentials,
private-repository dependency, or required agent skill. Demos and fixtures use
synthetic data. Ordinary use does not require AI services.

**Your runtime data is still sensitive.** Caches, drafts, images, downloads,
exports, captures, and agent snapshots may contain workplace information.
Local storage is not an encrypted vault; keep it outside Git and use suitable
device protections. Redact diagnostics before sharing them.

[SECURITY.md](SECURITY.md) describes data boundaries and safe reporting.
[PUBLIC-READINESS.md](PUBLIC-READINESS.md) records the publication audit and its
limits; a clean secret scan is not a guarantee of security.

## Development and Documentation

The Emacs frontend owns views, composition, capture, and navigation. The bundled
Python adapter owns Graph requests, pagination, retries, caching, and the mock.
An external provider owns authentication. See [DESIGN.md](DESIGN.md).

```sh
make test
make compile
git diff --check
```

No account is needed for the test suite. CI also exercises real Evil,
link-hint, expand-region, and Org/Markdown composition. Live tenant behavior
still needs live validation.

| Guide | What it covers |
| --- | --- |
| [Authentication](AUTHENTICATION.md) | Token helpers, credential files, adapters, and permissions |
| [Usage](USAGE.md) | All keys, views, snooze, composition, meetings, capture, and exports |
| [Local testing](LOCAL-TESTING.md) | Synthetic tenant, latency simulation, fixtures, and integration testing |
| [Companion](COMPANION.md) | Optional ongoing agent discussion and its data scope |
| [Contributing](CONTRIBUTING.md) | Portable changes and reproducible, redacted reports |
| [Changelog](CHANGELOG.md) | Changes and compatibility notes |

Feedback and focused PRs are welcome, especially on accessibility, plain-Emacs
workflows, and adapters for approved integrations. Please use synthetic examples
in public reports. An [r/emacs announcement draft](ANNOUNCEMENT.md) is included.

## Compatibility and License

`M-x teams4e`, `M-x teams`, and `M-x teams4e-inbox` open the same inbox.
The former `msteams` Lisp package and executable remain compatibility shims;
new configuration should use `teams4e`. Microsoft's `msteams://` URL scheme
is unrelated to that rename.

GNU General Public License version 3 or later. See [LICENSE](LICENSE).
