# Independent Calendar

`M-x teams4e-calendar` opens your Microsoft 365 calendar without loading Teams
chats. It includes ordinary appointments, focus blocks, all-day and multi-day
events, invitations, and each recurring occurrence in the displayed range.
`teams4e-meetings` remains the chat-oriented meeting view.

## Daily Use

The first `M-x teams4e-calendar` opens **Compact**, with today and tomorrow
side by side. Subsequent calls resume your planner. Use `1` for one full-width
day, `2` for two days or `3` for three. `t` returns to now. `?` shows available
actions and your active bindings. See [planning views](#planning-views) for
the full navigation table.

![Two compact days in Emacs with a conflict and uninterrupted openings](assets/calendar-compact.png)

This [Emacs capture](assets/calendar-compact-capture.json) uses Moe Dark
and fictional meetings. On Wednesday the 09:00 lab overlaps the 10:30
check-in, so the check-in's time is underlined when the lab is selected.

- **Answer invitations:** `]` visits the next unanswered invitation. Use `a a`
  to accept, `a t` for tentative, or `a d` to decline. An empty acceptance
  note does not notify the organizer. `a f` opens Outlook to finish Follow.
- **Resolve a clash:** `}` finds the next bracketed group. `j` and `k` select
  individual invitations. Only the clocks that overlap your selection are
  underlined. Use `r` to propose another time or reschedule your own meeting.
- **Protect an opening:** `n` goes to the next green interval. Press `B` to
  draft a focus block or `+` for a meeting draft. `/` searches by duration.

### Single-column agenda

Press `q` in the planner to return to the underlying agenda. Look for **NOW**,
**NEXT**, the unanswered count and the longest opening left today. In the
day plan, `j` and `k` include free slots. `RET` on an opening starts a draft
there. `RET` on a meeting shows
the invitation, where `p` expands guest responses. `TAB` on **Summary** shows
the action lists without folding the timeline. `D` switches to the detailed
agenda. The same snapshot drives both layouts.

![Today, the next meeting and remaining openings in the day plan](assets/calendar-day-plan.png)

For example, for a Sunday through Thursday workweek, 08:00 to 18:00 local:

```elisp
(setq teams4e-calendar-work-days '(0 1 2 3 4)
      teams4e-calendar-work-hours '(8 . 18))
```

The underlying day-grouped agenda covers seven days from
today, not the remainder of the calendar week. Thursday therefore includes the
following Monday, Tuesday, and Wednesday. `t` starts a fresh seven-day window
from today; `w` starts one from the selected date. Day navigation within the
loaded window does not fetch again. Times and day boundaries use the Emacs
machine's local timezone, including DST. Set `teams4e-calendar-week-start` to
`calendar-week` to restore boundaries based on `calendar-week-start-day`.
The time interval has its own fixed-width area, while titles and metadata wrap
rather than being squeezed into narrow columns. Dates are local calendar dates,
so moving by a day across DST does not assume every day has 24 hours.

| Default key | Action |
| --- | --- |
| `j / k`, `M-j / M-k`, `J / K`, `n / p` | Next / previous summary item or event; in the day plan also visit openings |
| `h / l`, `H / L` | Center on the previous / next highlighted day heading; no fetch inside the loaded range |
| `[ / ]` | Previous / next day, week, or month |
| `d / w / m` | Day / week / month agenda |
| `D` | Switch between the day plan and detailed agenda |
| `S` | Toggle duration scaling in the detailed agenda |
| `F` | Choose a future free slot of at least 30 minutes in this range |
| `C-u F` | Choose a different minimum free duration |
| `s` | Jump to a visible meeting through completion, without changing filters |
| `W` | Jump to the overview of the loaded range |
| `1` / `2` / `3` | Open one, two or three days around the selected invitation |
| `7` | Weekline: see seven day strips and the selected day's agenda |
| `P` | Plan on a half-hour grid, with up to seven days side by side |
| `i` | Review upcoming invitations, with conflicts first |
| `X` | See exact upcoming overlaps and act on each meeting |
| `?` | Contextual actions with your currently active bindings |
| `}` / `{` | Next / previous conflict; unfold its meeting actions |
| `B` | Draft a personal focus block in a fitting free slot |
| `!`, `C-u !` | Next / previous unanswered upcoming invitation, wrapping within visible events |
| `t` | Center on now, or the closest timed row today |
| `N` | Ongoing / next timed slot; tomorrow after today\'s last slot |
| `.`, `G` | Choose a date using Org's date reader and calendar |
| `TAB` | Fold / unfold a Summary heading or conflict group; no effect on the timeline |
| `RET` | Read an event, start a draft at a free slot, or activate a button |
| `/` | Filter subject, location, or organizer; empty input clears |
| `x` | Include / hide declined and cancelled events |
| `c` | Choose a calendar returned by Microsoft Graph |
| `+` | Draft a timed invitation, compare calendars, or save an appointment |
| `a` | Invitation action menu: `a` accept, `t` tentative, `d` decline, `f` Follow in Outlook, `r` change time |
| `e`, `a e` | Edit a timed event you own; review before saving |
| `a x` | Confirm cancellation with attendees, or delete your appointment without guests |
| `a V` | Call the guest on the current `p` row, or choose one person to call |
| `f`, `a f` | Open the invitation in Outlook; click Follow there |
| `r`, `A` | Availability workspace: propose a time, or reschedule your own event |
| `T` | Open the invite's Teams chat directly, without scanning recents |
| `v` | Join a Teams meeting in the desktop client by default |
| `o` / `O` | Open Outlook desktop / Outlook on the web |
| `C` | Org capture: title, link, time, location, and event ID |
| `g` | Refresh the displayed range, or just the open invitation in its reader |
| `q` | Quit the current pane |

### Planning Views

<!-- Weekline documentation authors: MDF, OpenAI GPT-5 (Codex) -->

All planning views share one buffer and the agenda's **unfiltered** calendar.
Press `q` to return to the agenda or `g` to refresh it. Switching between views
and moving within the loaded dates do not contact Graph. Starting from a
one-day agenda loads a week. Incomplete calendars never offer free slots.

**Compact.** `M-x teams4e-calendar-compact` opens the two-day view even if
your preferred comparison is aligned. Each column follows its own clock.
Subjects wrap inside their day. Every line of a meeting uses the same
invitation ID. `+` marks meetings you host, `~` a tentative RSVP, and `?` a
reply needed. A bracket connects a group of overlaps. For example, if A
overlaps B and B overlaps C, selecting A underlines B, not C. Empty dates
get a short separate row when there are busy dates. Narrow splits stack
days rather than dropping any meetings.

| Compact keys | Action |
| --- | --- |
| `1`, `2`, `3` | `teams4e-calendar-one-day`, `teams4e-calendar-two-days`, `teams4e-calendar-three-days` |
| `[` / `]` | Previous / next invitation awaiting a response |
| `{` / `}` | Previous / next group of overlapping meetings |
| `p` / `n` | Previous / next free interval |
| `s` | Choose a displayed invitation by title, day or time |
| `SPC` | Move between a meeting and its adjacent opening |
| `=` | Switch between Compact and Aligned without changing your preference |

The jumps wrap within the displayed dates, finishing each day in order.
`i` reviews outstanding invitations across the entire loaded range; `X`
does the same for conflicts. Customize the keys in
`teams4e-calendar-weekline-mode-map` and its parent `teams4e-calendar-plan-mode-map`.

**Aligned.** Press `=`. Start times share one axis on the left.
A long meeting takes one row, not a stack of half hours. `|` means a meeting
continues. `!` marks an overlap, `?` an unanswered invitation. Simultaneous
meetings have separate rows and actions. Select a title to see its full
name and exact interval in the header.

![Two local days with an overlapping invitation](assets/calendar-two-days.png)

The **Free** column is the time *after* the meeting. For example, if a review
ends at 10:30 and the next commitment starts at 11:00, the review shows
`30m`. Press `SPC` to select those 30 minutes. `B` drafts focus time, `+` drafts
a meeting, and `SPC` returns to the review. Green openings use your configured
working hours and days. An event marked free doesn't block them.

**Weekline.** Press `7` (`teams4e-calendar-weekline`). Each date gets one strip;
the selected date's events appear below it. Narrow splits use this layout
for Aligned comparisons too. The strips cover working hours (`z` for 24 hours);
the event list still includes appointments outside those hours. Graphical
Emacs uses SVG when available. Set `teams4e-calendar-weekline-graphics` to
`nil` for the terminal-style strips everywhere.

![Weekline with the longest opening on each day](assets/calendar-weekline.png)

The [three-day view](assets/calendar-three-days.png), two-day view and
Weekline above are [graphical Emacs captures](assets/calendar-weekline-capture.json)
of the same synthetic calendar. The example uses all seven days as workdays.

In Compact, Aligned and Weekline:

| Default key | Action |
| --- | --- |
| `h` / `l` | Change day within the loaded range, keeping the same time of day where possible |
| `j` / `k`, `M-j` / `M-k` | Move between entries on the selected day |
| `H` / `L` | Page by the visible span; outside Compact, `[` / `]` also page |
| `t` / `.` | Return to now or choose a date |
| `RET` / `a` / `r` | Open the invitation, choose an action, or check availability |
| `/` | Find uninterrupted time (default 90 minutes); repeat to clear |
| `TAB` | Preview a move for a meeting you organize; repeat to return |

**Find time without moving anything first.** Type `/ 90 RET`. Days with
room show bookable intervals. Where none fits, a `Move` row means that
relocating a meeting you own could make room. It is **not a free slot**.
`TAB` compares the closest alternative and the longest opening, when distinct.
Suggestions keep the original duration and use real gaps on the same day.
They consider only this calendar; use `r` for attendees' availability.
`RET` on a proposed alternative opens an edit form for that occurrence,
not a calendar update. Review it before sending or cancel with `C-c C-k`.

Use `M-x customize-group RET teams4e-calendar RET` or, for example:

```elisp
(setq teams4e-calendar-start-layout 'two-days ; one-day, two-days, three-days, weekline
      teams4e-calendar-weekline-layout 'compact ; or 'aligned
      teams4e-calendar-weekline-minutes 90)
```

The startup setting applies when creating the calendar buffer. For backwards
compatibility, `teams4e-calendar-start-layout` set to `'compact` or `'detailed`
still opens the single-column agenda. The comparison style is a separate
setting, `teams4e-calendar-weekline-layout`. In an existing agenda use the
corresponding key directly.

**Time grid** (`teams4e-calendar-planner`). Each column is one local day.
Use `h/l` to move between days, including beyond the visible columns on a
narrow screen, and `j/k` or `M-j/M-k` to move by half an hour. The grid uses
your configured working hours and extends to include early or late timed
commitments. `z` toggles all 24 hours. `[` / `]` move by a range, `.` goes to a
date, and `t` returns to today. The header shows exact times and full titles.
`|` continues a meeting. `!` marks an actual overlap. Two short, back-to-back
meetings in one cell count as separate events, not a clash. `RET` opens an
invitation or lets you choose which one to read. On a shared cell, `a` and
`r` ask which meeting you want before opening actions or comparing times.

Only fully free cells on workdays offer drafts. The first such cell shows
the available duration from that boundary; dots continue the opening. Select
any cell in it and press `+` or `RET` for a meeting, or `B` for a focus block.
The form starts at your selection, not the beginning of the gap. Check
guests' availability with `f` in the form. Nothing is submitted here.
Off days, clock-change cells and partial gaps are not offered as free.
Use `F` to choose an exact opening, including one between half hours.

![Week grid showing the current half hour, free time and clashes](assets/calendar-time-grid.png)

**Resolve a clash.** In this example, the [invitation inbox](assets/calendar-invitations.png)
puts Project check-in first because it overlaps another meeting for 30 minutes.
Press `X` to see [both meetings](assets/calendar-clashes.png). Prototyping lab
is already accepted. To keep that commitment, select Project check-in and
press `r`. Compare nearby times with `c` or check common openings with `f`.
`RET` stages the proposed time for review. Use `C-c C-k` to go back without
sending, or `C-c C-c` to proceed with the proposal.

These [graphical Emacs captures](assets/calendar-plan-capture.json) use one
synthetic calendar in Moe Dark. All seven days are enabled for the example;
configure `teams4e-calendar-work-days` for your own week.

**Invitations** (`teams4e-calendar-invitations`). The inbox groups upcoming
blocking invitations into unanswered with overlaps, other unanswered, and
tentative. It skips events you organized, nonblocking events and invitations
explicitly requesting no response. Each occurrence appears once. An accepted
invitation drops out on a successful response.

**Conflicts** (`teams4e-calendar-clashes`). `X` on an overlapping invitation
selects it alongside the competing events. Each group is one exact interval,
not the total duration of the meetings. A three-way clash lasting ten minutes
counts as ten overlapping minutes per invitation, not twenty. In both lists
`j/k` visit meetings and `h/l` jump to a different date in list order.
Use `a` for actions, `r` to propose or reschedule, `T` for chat, `o/O` for
Outlook app/web, or `?` to discover the commands and your effective bindings.

### Opening And Cancelling

In the agenda, invitation reader and availability picker, `o` opens Outlook
on macOS. When Outlook supports Mac automation, teams4e tries to open a
single existing event matching the subject and both timestamps. If access
is unavailable or there is no unique match, use `O` for the event's web link.
No invitation is imported. Customize `teams4e-calendar-outlook-app-function`
to provide another desktop handler. It receives the selected Graph event or
nil. Follow remains a manual web action.

On an invitation you sent, use `a x` (`teams4e-calendar-cancel-meeting`) in
the agenda or reader. Enter an optional note, then check the title and time
before confirming. The backend checks ownership again and requests
[cancellation through Graph](https://learn.microsoft.com/en-us/graph/api/event-cancel?view=graph-rest-1.0)
for that occurrence only. An empty note still notifies attendees. If the
outcome is uncertain, check Outlook before retrying. Plain `x` still only
toggles visibility of declined and cancelled events.

### Editing An Event

Refresh with `g` after upgrading both the Lisp and Graph backend. On a timed
event you organize, `e` opens the form for **that occurrence only**. Change
the title, time, guests, location or availability. Use `f` to compare
availability. Press `C-c C-c` to review the differences, `q` to revise, or
`C-c C-c` again to save. Changes may notify guests. The backend checks the
event version before writing. If another client changed it, refresh and
review the new version first. The invitation body, Teams link and recurrence
rules are not rewritten. Whole series and all-day edits are not supported.

`a x` on a timed personal appointment without guests offers to delete the
selected occurrence. It checks ownership, version and guests again. This is
separate from cancelling a meeting with attendees.

`v` uses the desktop app for supported Teams links. Set
`teams4e-meeting-join-in-app` to nil to use the browser instead. `a V` calls
one person, not the entire meeting. Follow still requires the Outlook handoff.

### Overview And Actions

`W` (`teams4e-calendar-overview`) brings the compact overview to the top of the
window. The week agenda shows seven day rows; day/month views summarize their
own loaded range, without fetching or switching to a different range. Select a
row with `RET` to jump into that day's agenda. `j/k` traverse overview rows too.
Customize `teams4e-calendar-show-overview` to hide the table by default; `W`
enables it locally. Normal opening still centers on the current time.

**Events** counts time-blocking entries, including focus and out-of-office
blocks, not only Teams meetings. **Clashes** counts the exact overlapping
intervals used by the day summary; **Reply** counts unanswered invitations.
These counts cover the whole day. **Blocked**, **Free**, and **Longest** cover
configured working hours. Overlapping occupied intervals are counted once.
Free totals include short gaps hidden by the agenda's minimum-gap setting;
Longest is the longest uninterrupted free interval. Nonworking-day durations
are `--`, not zero. The overview ignores text filters, excludes declined,
cancelled and nonblocking entries, and never estimates free time from a stale,
loading, or incomplete snapshot. It describes this calendar only.

`?` (`teams4e-calendar-actions`) opens an ordinary Emacs completion menu in the
agenda or invitation reader. It offers relevant event, free-slot, section, and
navigation actions. Organizers are not offered RSVP; entries without an online
link are not offered Join. Labels show **effective bindings in the current
buffer and Evil state**, including your customizations, or an `M-x` fallback
when no active key invokes that command. No Transient dependency is required.
Opening or cancelling the menu does not fetch or change anything; choosing an
action invokes its normal command. If the target disappears while you choose,
the menu aborts rather than acting on a different meeting.

![Calendar overview in real Emacs with Moe](assets/calendar-overview.png)

![Contextual calendar action completion in real Emacs with Moe](assets/calendar-actions.png)

These captures use synthetic appointments, Moe Dark, and ordinary Emacs
completion. Your completion frontend and customized keys determine how the
menu looks. The fixture uses a rolling week starting today and daily working
hours so it remains illustrative on weekends; those work hours are not package defaults.
See [overview and menu capture provenance](assets/calendar-ui-capture.json).

First load centers on the ongoing or nearest timed row. Explicit refreshes keep
your selected occurrence, line, column, and screen row, independently in every
agenda window. Unchanged content keeps the exact scroll position. If a summary
or conflict row disappears, its event's timeline row is preferred; otherwise
point falls back to a surviving neighboring item, then the day heading. Positions
are clamped when text shrinks or a buffer boundary prevents the old screen row.
Reopening resumes your position. A response arriving while you move through the
agenda preserves your current position, not where you were when loading began.

`t` recenters without fetching when today is already loaded. `N`
(`teams4e-calendar-next-slot`) excludes ended rows and chooses the ongoing or next
event/free slot. After today's last timed slot it visits tomorrow; an empty day
lands on its heading. When today's snapshot is not loaded, invoking `N` after
configured work hours also starts on tomorrow. Navigation reuses the loaded
range, fetching only the displayed day/week/month when necessary, not scanning
indefinitely for a future appointment.

The time and availability label use theme-aware faces: `teams4e-calendar-busy`,
`-tentative`, `-out-of-office`, `-elsewhere`, and `-free`. Actual available gaps
use the separate `teams4e-calendar-free-slot` face: bold text with a green-tinted
full-width background (including the newline) and an explicit `[FREE]` label.
Free/following invitations remain
subdued, so a non-blocking appointment cannot be mistaken for an available slot.
Free and declined/cancelled events have subdued titles. RSVP remains separate
text: accepting a "free" invitation does not make it look busy.
A `>` marks a timed row covering now when the agenda is rendered.

In the single-column agenda, `S` (`teams4e-calendar-toggle-duration`)
makes longer meetings and free intervals taller, using 30 minutes per logical
line. Customize `teams4e-calendar-duration-scaled` to start in this view, and
`teams4e-calendar-minutes-per-row` to change its scale. Blocks use at least two
and at most twelve lines; all-day entries stay compact. Event durations are
clipped to the displayed local day, with a duration label on timed meetings.
Text can still wrap. This remains a chronological agenda, **not a spatial time
grid**: overlapping meetings are separate blocks, not extra elapsed time.
Toggling does not fetch data or change your selected event.

[Duration-scaled agenda in real Emacs with Moe](assets/calendar-duration.png)
shows the same synthetic calendar with its summary folded and longer free
intervals taking more space. The day plan screenshots use unscaled rows.

Free gaps describe **this calendar only**, not all your calendars. Busy,
tentative, out-of-office, and unknown availability block time; free,
working-elsewhere, declined, and cancelled events do not. Overlapping blocks
are merged before gaps are calculated, using the complete unfiltered snapshot.
No gaps are inferred during loading or after an incomplete response.

### Plan From The Agenda

A compact **day map** sits below each working-day heading. Each pair of
characters represents thirty minutes: `..` free, `==` occupied, `!!` a real
overlap, and `??` unknown availability. The endpoints show your working hours.
Hover a cell for its interval and event titles; `RET` or a click moves to the
nearest visible agenda entry at that time. The map uses the full snapshot even
when a text filter hides events. Any occupied part marks the whole cell occupied;
two back-to-back events in one cell are not a conflict. The exact gap rows and
event times remain authoritative. Loading/incomplete snapshots never show this
map, and `teams4e-calendar-show-day-map` can disable it.

`F` (`teams4e-calendar-find-free-slot`) offers future free intervals using ordinary
Emacs completion, sorted by time. It searches only the displayed range and uses
the same working hours and minimum-gap settings as the agenda. `C-u F` asks how
many minutes you need. An ongoing gap starts at the next five-minute boundary,
not in the past. The choices state the remaining duration and timezone.

After choosing a gap, `+` starts a draft inside it. Its default
duration is shortened when needed to fit the gap, including when point is on a
scaled gap's continuation line. Elapsed slots and incomplete data are rejected.
The gap is **not reserved**; availability may change before submission. Edit the
time or people normally. Finding a gap and opening the draft make no requests.
Use `f` in the form to check other calendars.

`!` (`teams4e-calendar-next-response`) cycles through visible invitations that
have no RSVP and have not ended; `C-u !` goes backward. It skips accepted,
tentative, declined, free/following, and organizer entries, respects the text
filter, and visits each invitation's timeline row rather than its summary copy.
Respond with the existing `a` action. Navigation itself never sends a response.

`s` (`teams4e-calendar-jump-event`) offers the visible timeline occurrences
through completion, including their dates, times, titles and response states.
Duplicate titles remain individually selectable. It does not clear your filter,
include summary duplicates, or fetch another range.

`}` and `{` (`teams4e-calendar-next-conflict` / `teams4e-calendar-previous-conflict`)
cycle through exact conflict intervals in the loaded range. They open the
target day's Summary and the selected conflict so its action buttons are ready.
Other folds and your text filter are preserved. Hidden partners remain included:
a filter must not hide a scheduling collision. Browsing conflicts never responds,
reschedules, or fetches events.

`B` (`teams4e-calendar-block-time`) asks for a focus duration, initially 60 minutes
(`teams4e-calendar-focus-duration`). It uses the free slot at point when it fits;
otherwise completion offers suitable slots in the loaded range. It opens a
draft titled **Focus time**, marked Busy, with no attendees and no Teams link.
The standard meeting defaults are unchanged. Edit the title or notes as usual;
review with `C-c C-c` and repeat to save. No time is reserved while
you draft, and this still considers only the selected calendar's availability.

Overlap summaries appear just below the day heading, with exact intervals and
labels such as `C1`. The affected event titles carry matching labels. This
does not replace their busy/free colors. Back-to-back events do not conflict;
free, working-elsewhere, declined, and cancelled entries are excluded. Tentative
and unknown availability conservatively count as blocking time.

Three-way overlaps show the actual simultaneous count, not misleading pair
counts or transitive groups. Filtering cannot hide the existence of a clash:
summaries say how many affected events are filtered out.

Each day has an independently foldable **Summary**, above its chronological
timeline. It starts folded in the day plan and open in the detailed agenda.
When expanded, it shows available intervals plus their combined
duration, then **Needs response**, foldable conflicts, **Tentative**, **Accepted**,
and **Organizing**, in that order. Empty meeting groups are omitted. Within each
group, titles follow start time, without repeating time/location details. Titles
open invitations; unanswered and tentative invitations also have a Respond
button. The normal `a`, `r`, `o`, and capture commands work on these rows too.
In **Accepted**, a `[Cx]` marker means an overlap with another **accepted**
blocking meeting, even if that partner is filtered out. Tentative/unanswered-only
clashes do not add this marker to Accepted. Numbers retain their meanings in the
full day's conflict list; the timeline still marks all blocking overlaps.

Unanswered means an attendee invitation with no response, not an ordinary
appointment or an event you organize. Declined, cancelled, free/following, and
working-elsewhere entries are excluded from the summary's meeting lists, even
when `x` exposes them in the timeline. Lists respect the text filter; conflicts
and free slots continue to use the full snapshot. The free-time total sums the
shown slots within your configured working hours and minimum-gap threshold,
not every minute in a 24-hour day. Partial/loading data never claims free time.

`TAB` on the Summary heading hides only its summary; the day and timeline stay
visible. Conflicts start collapsed and keep their own expansion when the summary
is closed and reopened. On day headings, ordinary event rows (including summary
meeting lists), free gaps, or blank lines, TAB does nothing. Folding and local
filtering do not fetch anything. `H/L` reach day headings. From a day heading or
inside a summary, `j/k` visit the Summary heading, free-time summary, category
headings, meeting titles, and expanded conflict entries in display order.
Metadata and action-button lines do not create extra stops. Once in the timeline,
they visit event titles and, in the day plan only, free gaps. `M-j/M-k`
are aliases in both ordinary Emacs and Evil normal/motion states; `t` recenters
on now.

Expand a conflict to see **every involved meeting**, including filtered-out
partners, with its full interval, availability, and RSVP state. Click its title
(or use `RET` on the meeting row) to read the invitation. Use `r` for
availability/rescheduling, `a` for invitation actions (including decline), or `o` for Outlook.
The same actions are buttons under each meeting; `RET` activates a button at
point. Your own events offer rescheduling; received invitations offer time
proposals and RSVP. Folding or browsing never changes an invitation. Successful
responses and moves update the original snapshot and recompute the conflicts;
a proposal alone does not resolve a clash until the organizer changes the time.

The invite reader also links to overlap partners and their exact shared
intervals, reusing the same pane.
As with free gaps, overlap detection covers only the loaded selected calendar.

![Expanded calendar conflict with per-meeting actions in real Emacs and Moe](assets/calendar-folds.png)

The [invite detail](assets/calendar-conflicts.png) and expanded agenda above use
real Emacs with Moe and window-purpose, with synthetic appointments only.
The capture fixture uses daily working hours so the demo also shows free time
when run on a weekend; the package's default working days remain Monday-Friday.

These are ordinary, customizable Emacs keymaps:
`teams4e-calendar-mode-map` and `teams4e-calendar-event-mode-map`.
Evil uses motion state with the local calendar map taking precedence.
The event reader also provides RSVP, availability, join, Outlook, and capture
commands, plus clickable Teams-chat and availability actions. `a` opens the
invitation action menu in the reader or agenda: `a a` accepts, `a t` is tentative,
`a d` declines, and `a r` selects a new time. `a c` captures an Org action.
Organizers see reschedule, while attendees see propose time. `r` goes directly
to the time picker, without opening the reader first. These defaults work in
Evil normal/motion as well as ordinary Emacs and remain customizable.
Text selection and copying use normal Emacs behavior. The availability workspace retains its
own bindings; its existing `J` join shortcut is unchanged.

Invitations accept without notifying the organizer when the acceptance note is
empty, matching the existing meeting action. Other response types retain their
existing backend behavior. `r` or `A` opens the same day timeline, availability
ranking, proximity ranking, and participant-block sheet used by Teams meetings.
`a` ranks alternatives by required attendees free, then overall availability.
`c` puts the closest start first. Both omit elapsed starts and the unchanged
original time. In work mode the entire meeting must fit within your configured
workday. Use `w` to change the hours, or `d` to inspect the full day.
Selecting a slot with `RET` opens an old-time/new-time review, with each
participant's availability and conflicting event titles. `C-c C-c` sends the
reviewed change; `C-c C-k` returns to the times without sending. Browsing,
selecting, and repeated `RET` never send an update.

`D` shows a compact working-day comparison: one row per participant and a
common-free row. `..` means free, `##` busy, `~~` tentative, `@@` away, and `??`
unknown, using theme-aware faces and interval tooltips. Click a cell to review
a move starting there, preserving the meeting duration. The detailed timeline
(`d`) still covers the whole day; the comparison uses
`teams4e-calendar-work-hours`. `f` offers confirmed common-free stretches with
a fitting candidate; it also respects `teams4e-calendar-work-days` in work-hours
mode. `m` enters an exact date/time. All these commands use the loaded snapshot;
unknown or out-of-range availability is never treated as free.

The companion calendar pane shows the selected day's blocks, with your calendar
first. Times, subjects, and locations wrap separately so long titles do not
compress the time column. Overlapping blocks carry `!` and a selection highlight;
the participant heading shows availability for the whole selected slot. It sits
beside the picker on wide windows and below it on narrower ones. `C` toggles it;
customize `teams4e-meeting-show-calendar-context` to change the default. `q` in
the pane returns focus to the picker; `q` in the picker restores the original
layout. `b` retains the full calendar-block sheet.

When names would run off the edge of the window, the time picker shows a
count such as `5/7` and lists the people who are busy or unconfirmed. The selected
time still shows the details. Press `M` to switch between counts and a column per
person; `C-u M` restores automatic sizing. `j` and `k` reuse the rows on screen.
In ranked views, `w` cycles from workdays to the same hours every day, then all
hours. Draft invitations switch between workdays and all hours.

![Closest times for a 45-minute meeting beside the selected day's calendar](assets/availability-proximity-130.png)

Here 09:30 is closest, but only four of seven people are confirmed free.
At 10:00, the full 45 minutes fit everyone on the loaded schedules.

Shared subjects and locations come from documented
[getSchedule sharing rules](https://learn.microsoft.com/en-us/graph/outlook-get-free-busy-schedule#event-data-returned).
Your own default-calendar details additionally use
[calendarView](https://learn.microsoft.com/en-us/graph/api/calendar-list-calendarview?view=graph-rest-1.0),
which expands recurring occurrences. This is one paginated range query, capped
at 1000 events, not a request for every participant or event. Slot/day navigation
within that range is local. Denied or truncated details preserve free/busy data;
they never manufacture free time. Private/confidential subjects and locations
remain masked. Additional calendars are not merged, and no permission or token
configuration is changed by this feature. Update the backend as well as Lisp.

When the complete own-calendar query positively identifies the original event
by ID, planning releases that occurrence's block, while retaining other
overlaps. The calendar pane labels it `moving this invitation`. No subject/time
guessing is used: other participants' unidentified blocks remain busy, and
incomplete own-calendar data never releases the block. Availability is a
snapshot, not a reservation; check Outlook if a submission's outcome is
uncertain. Pending/uncertain submissions cannot be repeated in the workspace;
after checking the result, `g` reloads availability before another attempt.

For an invitation, this sends a new-time proposal (with a note to the organizer).
For an event you organize, it moves that **single occurrence**, updating only
start/end and allowing Outlook to notify attendees. The backend checks the
version you reviewed before moving it. If another client changed that event,
refresh and review the new information first. No additional yes/no prompt
follows the explicit review submission. The workspace identifies this organizer
action explicitly. Recurrence-rule
changes, all-day moves, and cancelled events remain in Outlook; a series master
cannot be moved accidentally. Outlook can reject an occurrence moved across
adjacent occurrences. Prohibited attendee proposals remain prohibited.

Reopening `teams4e-calendar` resumes the buffer. A visible or reopened agenda
refreshes in the background when the data is five minutes old by default.
Set `teams4e-calendar-refresh-interval` to nil for manual refresh only, or to
a number of seconds (minimum 60). A partial refresh keeps the existing week
visible with a warning, without claiming that any slot is free. Unchanged
invitation versions keep their full text. A changed invitation reloads its
details if its reader is visible. Use `g` in the agenda or a
prefix argument to refresh. Filtering is entirely local. Visiting a different date
range replaces the single loaded snapshot. This is not a persistent offline
calendar database: an existing buffer remains readable offline, but a new range
requires a working token and network.

## Create a Meeting

Press `+` in the agenda, ideally on a free gap, or run `M-x teams4e-calendar-create`.
The invitation form opens on the title without fetching anything. Click a
field, use `j` / `k` or `TAB` / `S-TAB` and `RET`, or use a field's shortcut.
The Calendar line checks the loaded, unfiltered agenda without a request.
It lists overlapping times, excludes the occurrence you are editing and
masks private titles. It cannot check a different calendar, an incomplete
range or dates outside the loaded range. This is separate from checking
guests with `f`.

For example, to arrange a 45-minute review, press `t` for the title, `a` for
required guests and `d` for 45 minutes. Press `f`, then `a` for the best times.
Select a row and press `RET`. The time and any conflicts appear in your draft.
No invitation has been sent and no slot has been reserved.

| Default draft key | Action |
| --- | --- |
| `t` | Title |
| `a` / `o` | Add required / optional guests from recent people, email addresses or directory names. Separate entries with commas or semicolons. |
| `x` | Remove someone. To change roles, simply add them in the other role. |
| `w` / `d` | Choose local date, time and duration / change duration only |
| `f` | Find time with participants |
| `l` / `m` / `s` | Location / toggle Teams link / show as busy, free, tentative, away or working elsewhere |
| `b` | Edit the agenda in Org. In that editor `C-c C-c` keeps the notes, `C-c C-k` discards those edits. Neither sends. |
| `C-c C-c` | Review the invitation. Press again in review to send or save. |
| `q` / `C-c C-k` | Back from review, or leave the draft in an Emacs buffer |

**Find time.** The picker uses the signed-in user's primary calendar for
personal conflicts, even when saving to another calendar. Shared calendars
show only what the service returns. Missing or denied schedules are unknown,
not free. Changing guests or times clears the previous check.

Use `[` / `]` to change day, `d` for the timeline, `f` for common free stretches,
`b` for calendar blocks and `C` for the companion pane. `a` ranks future slots by
required people available (including you), then total availability, then
distance from the draft time. `w` toggles configured work hours versus all
hours. `m` enters an exact time. `q` leaves the draft unchanged. This requires
the matching backend with `teams calendar availability`. The check does not
include the meeting title or agenda.

The default duration is 30 minutes and a Teams link is requested by default.
Customize `teams4e-calendar-new-duration`, `teams4e-calendar-new-online-meeting`,
and `teams4e-calendar-compose-mode-map`. Without attendees, the draft creates an
appointment. Turn off the Teams link with `m` for an ordinary offline event.
Agenda notes become HTML using the same restricted Org exporter as chat replies.

An in-flight draft cannot be submitted twice. Success records `CREATED_ID` and
updates the owning agenda snapshot when the event is in its loaded range.
Failures retain the draft, and retrying an unchanged draft uses the same request
and transaction ID. After an ambiguous timeout, **check Outlook before replacing
or changing the submitted draft**. Changed submissions are blocked to avoid
accidentally sending a second invitation. `C-c C-k` does not cancel a request
already in flight, nor delete an event already created.

Creation supports single timed events only: no recurrence, all-day creation,
attachments or room booking. A location is a label, not a room reservation.
Creation uses the selected user's calendar and existing token, requiring already
authorized `Calendars.ReadWrite`; teams4e does not request more permissions.
Teams-link availability depends on the account/calendar's supported providers.
See Microsoft's [create-event API](https://learn.microsoft.com/en-us/graph/api/calendar-post-events?view=graph-rest-1.0).

The calendar images use synthetic data in Emacs 29.3 with Moe Dark and Iosevka.
See [capture provenance](assets/calendar-capture.json) and the
[folded summary with its timeline still visible](assets/calendar-summary-closed.png).

## Follow: Current Limitation

Official documentation checked on 2026-10-05. Outlook's **Follow** is a distinct
response: the organizer receives a Follow notification and may receive recording
reminders, while the attendee retains meeting/chat access with free availability.
It is not simply Tentative plus Free. Availability depends on the Outlook version,
meeting settings, and rollout. See [Microsoft's Follow documentation](https://support.microsoft.com/en-us/outlook/calendar/follow-a-meeting-in-outlook).

No documented true Follow operation was found in the published Graph
[event methods (v1.0)](https://learn.microsoft.com/en-us/graph/api/resources/event?view=graph-rest-1.0)
or [beta methods](https://learn.microsoft.com/en-us/graph/api/resources/event?view=graph-rest-beta).
The [v1.0 responseStatus](https://learn.microsoft.com/en-us/graph/api/resources/responsestatus?view=graph-rest-1.0)
and [beta responseStatus](https://learn.microsoft.com/en-us/graph/api/resources/responsestatus?view=graph-rest-beta)
contracts do not include Follow either. Therefore teams4e does **not** offer
native Follow, write guessed extended properties, use private Outlook endpoints,
or infer Follow from a tentative/free event. Such events remain non-blocking
based on their reported availability, without claiming to know their Follow state.

For a received, non-cancelled invitation with a supported Outlook `webLink`,
use **Respond → Follow**, `a f`, `f` or the reader's **Follow in Outlook** button.
Each opens the selected invitation without sending an RSVP. Choose **Follow** in
Outlook yourself, then use `g` to refresh. There is no documented direct-action
deep link that follows an invitation just by opening a URL. No response or
availability changes locally when you open it. Microsoft's documented legacy
OWA item links are converted to modern calendar item links; no guessed action
parameters are appended. Missing/unsupported links fail clearly instead of
silently opening a different meeting.

`teams4e-calendar-follow-browser-command` controls opening. Its default `auto`
requests background opening with macOS `open -g`, retaining an existing
`teams4e-browser-command` that uses `open -a` (for example Arc). Otherwise macOS
uses its default browser. Other platforms use `teams4e-browser-command` or
`browse-url`. Browser focus/tab behavior is not guaranteed; no global settings,
automation permissions, or security preferences are changed. Set the option to
your own argv list for browser-specific behavior, or nil for `browse-url`.
The URL is passed as one argument, never interpolated into a shell command.

## Setup

Use the same backend, external Graph token provider, and authentication settings
as teams4e. No separate app registration or new login flow is introduced.
This does not bypass tenant permissions: calendar read access must already be
authorized for that token, and responses/proposals need calendar write access.
See [authentication](AUTHENTICATION.md).

Update **both** the Lisp package and your installed Python backend. A deployment
that copies `teams4e-graph` and its Python modules outside the checkout must
reinstall those files too, including the new `teams4e_calendar.py` sibling module.
Copy the complete `bin/` runtime, not just the launcher or `teams4e_graph.py`.
Restart the persistent backend or Emacs afterward.
An older backend will reject the new `teams calendar` commands.

Check `M-x find-library RET teams4e-calendar RET` for the Lisp installation and
`C-h v teams4e-backend-program` for a separate staged backend. Updating a source
checkout alone does not replace either running component. For Spacemacs/Quelpa,
update the installed package (retaining the recipe's `bin/*` files), run your
deployment's backend installer if it stages a separate copy, then restart Emacs.
Save drafts and wait for pending submissions before updating or stopping a backend.

For Lisp-only calendar updates in an existing session, evaluate with `M-:`:

```elisp
(progn
  (load "teams4e-calendar.el")
  (load "teams4e-calendar-ui.el")
  (load "teams4e-calendar-plan.el")
  (load "teams4e-calendar-weekline.el")
  (load "teams4e-calendar-compact.el")
  (teams4e-calendar-compact))
```

This opens Compact from the current agenda. It can reuse the existing snapshot
if the requested dates are loaded. The invite pane uses a standard
Emacs display action that is also tested with Spacemacs' window-purpose enabled.
Reopen an invitation to install the new reader binding in an existing pane.
For this creation update, reload `teams4e-calendar-create.el` as well if it was
already loaded. After staging the Python files, an in-session backend restart is
possible with `(teams4e--stop-server "Backend updated")`; this is an internal
helper and will fail any pending requests, so use it only when idle. The next
backend operation starts the updated process. A full Emacs restart is simpler.

Example optional configuration:

```elisp
(with-eval-after-load 'teams4e-calendar
  (setq teams4e-calendar-default-view 'week
        teams4e-calendar-show-declined nil
        teams4e-calendar-work-hours '(9 . 18)
        teams4e-calendar-work-days '(1 2 3 4 5) ; Mon-Fri; use 0-4 for Sun-Thu
        teams4e-calendar-free-gap-minutes 15 ; nil hides gap rows
        teams4e-calendar-capture-key "t"))

;; Optional; teams4e does not install a global calendar shortcut.
(global-set-key (kbd "M-s C") #'teams4e-calendar)
```

`teams4e-calendar-id` selects a non-default calendar on first use. Interactive
calendar selection changes only this calendar buffer. Configure
`teams4e-calendar-outlook-url` for a different Outlook deployment if needed.

For a local synthetic calendar, enable the existing mock backend and open
`teams4e-calendar`. Reset or recreate older mock state to get the newly seeded
appointments. See [local testing](LOCAL-TESTING.md); reset affects only mock data.

## Architecture and UI Choices

The calendar owns one canonical list of Graph event objects for one loaded
range. Its detail pane retains an event ID and a reference to the calendar
buffer. It neither creates artificial chat objects nor writes a synchronized
copy of the calendar into Org files. Org capture is an intentional export.

The backend uses:
- `GET /me/calendars` for explicit calendar selection.
- `GET /me/calendarView`, or a selected calendar's `calendarView`, for the
  displayed range. Graph expands recurrence, including exceptions.
- `GET /me/events/{id}` for the full description on demand.
- Existing response, availability, and proposal APIs for event actions.
- `PATCH /me/events/{id}` for explicit organizer rescheduling, with only start/end
  in the request. See [Graph event updates](https://learn.microsoft.com/en-us/graph/api/event-update?view=graph-rest-1.0).
- `GET /chats/{id}` only when explicitly opening an invite's Teams chat.
  The thread ID comes from the meeting link and preserves its case. Short links
  without a thread ID currently fall back to join/Outlook; no speculative search
  through every chat is performed. See [Graph chat lookup](https://learn.microsoft.com/en-us/graph/api/chat-get?view=graph-rest-1.0).

Only the requested range is fetched, paginated serially with 100 events per
page. There is no per-chat matching or per-event enrichment on the agenda path.
Existing shared Outlook throttling and retry handling remain in force.
A later-page failure preserves returned rows and labels the view incomplete.
Late responses cannot replace a newly selected range.

The first UI borrows the readable agenda approach from Org Agenda and
[khal](https://github.com/pimutils/khal), and explicit date/view navigation from
[calfw](https://github.com/haji-ali/emacs-calfw). It works in terminal Emacs and
with variable-width themes without a graphical dependency.

The day, week and month agendas and the optional time grid consume the
same event objects. The grid works in terminal and graphical Emacs.
[org-timeblock](https://github.com/ichernyshovvv/org-timeblock) is attractive for
Org tasks; importing Outlook events into Org solely to drive it would add the
synchronization problem this implementation deliberately avoids.

## Current Boundaries

- One selected calendar at a time; no merged multi-account calendar.
- Refresh runs only while the calendar is visible. There is no persistent
  offline event cache.
- Edit individual timed occurrences you organize with `e`. Use `a x` to cancel
  one meeting or delete one personal appointment. Recurrence rules, all-day
  moves, and changes to existing invitation bodies still require Outlook.
- No automatic export to Org Agenda or modification of Org task files.
- Validation uses unit tests and an isolated synthetic tenant, not an actual
  company account. Real tenant permissions and policy still need a user check.

See Microsoft's [calendarView API](https://learn.microsoft.com/en-us/graph/api/calendar-list-calendarview?view=graph-rest-1.0)
and [calendar listing API](https://learn.microsoft.com/en-us/graph/api/user-list-calendars?view=graph-rest-1.0).
