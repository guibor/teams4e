;;; teams4e-calendar.el --- Independent Outlook calendar -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; A range-bounded, event-first agenda.  The buffer owns one Graph snapshot;
;; details and actions refer to event IDs in that snapshot, never synthetic chats.

;;; Code:
(require 'teams4e-meetings)
(require 'calendar)
(require 'org)
(require 'shr)
(require 'url-parse)
(require 'url-util)
(require 'hl-line)

(autoload 'teams4e-calendar-create "teams4e-calendar-create" nil t)
(autoload 'teams4e-calendar-edit "teams4e-calendar-create" nil t)
(autoload 'teams4e-calendar-block-time "teams4e-calendar-create" nil t)
(autoload 'teams4e-calendar-ui--insert-overview "teams4e-calendar-ui")
(autoload 'teams4e-calendar-overview "teams4e-calendar-ui" nil t)
(autoload 'teams4e-calendar-actions "teams4e-calendar-ui" nil t)
(autoload 'teams4e-calendar-event-actions "teams4e-calendar-ui" nil t)
(autoload 'teams4e-calendar-planner "teams4e-calendar-plan" nil t)
(autoload 'teams4e-calendar-invitations "teams4e-calendar-plan" nil t)
(autoload 'teams4e-calendar-clashes "teams4e-calendar-plan" nil t)
(autoload 'teams4e-calendar-compact "teams4e-calendar-weekline" nil t)
(autoload 'teams4e-calendar-one-day "teams4e-calendar-weekline" nil t)
(autoload 'teams4e-calendar-two-days "teams4e-calendar-weekline" nil t)
(autoload 'teams4e-calendar-three-days "teams4e-calendar-weekline" nil t)
(autoload 'teams4e-calendar-weekline "teams4e-calendar-weekline" nil t)
(declare-function teams4e-calendar-plan--choose-id "teams4e-calendar-plan" ())
(autoload 'teams4e-people-call-invite "teams4e-people")

(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function evil-local-set-key "evil-core" (state key def))
(declare-function evil-make-overriding-map "evil-core" (keymap &optional state copy))

(defgroup teams4e-calendar nil
  "Independent Microsoft 365 calendar."
  :group 'teams4e)

(defcustom teams4e-calendar-default-view 'week
  "Initial agenda range."
  :type '(choice (const day) (const week) (const month))
  :group 'teams4e-calendar)

(defcustom teams4e-calendar-start-layout 'two-days
  "Layout for a new calendar.  The default compares today and tomorrow.
One, two or three days and Weekline share the underlying agenda.
The older `compact' and `detailed' choices open that agenda directly."
  :type '(choice (const one-day) (const two-days) (const three-days)
                 (const weekline) (const :tag "Single-column agenda" compact)
                 (const :tag "Detailed agenda" detailed))
  :group 'teams4e-calendar)

(defcustom teams4e-calendar-refresh-interval 300
  "Refresh a visible calendar after this many seconds, or nil for manual only.
Reopening a stale view uses the same rule.  Hidden calendars do not poll."
  :type '(choice (const :tag "Manual only" nil) (integer :tag "Seconds (minimum 60)"))
  :group 'teams4e-calendar)

(defcustom teams4e-calendar-week-start 'selected-day
  "Where the week agenda starts.
`selected-day' shows seven days starting on the selected date (today on
first open).  `calendar-week' uses `calendar-week-start-day' instead."
  :type '(choice (const selected-day) (const calendar-week))
  :group 'teams4e-calendar)

(defcustom teams4e-calendar-id nil
  "Calendar ID to open by default, or nil for the primary calendar."
  :type '(choice (const :tag "Primary calendar" nil) string)
  :group 'teams4e-calendar)

(defcustom teams4e-calendar-show-declined nil
  "Whether the agenda includes cancelled and declined events."
  :type 'boolean :group 'teams4e-calendar)

(defcustom teams4e-calendar-capture-key nil
  "Org capture template key for calendar actions, or nil to choose a template."
  :type '(choice (const nil) string) :group 'teams4e-calendar)

(defcustom teams4e-calendar-outlook-url "https://outlook.office.com/calendar/"
  "Calendar URL used when no individual event link is available."
  :type 'string :group 'teams4e-calendar)

(defcustom teams4e-calendar-follow-browser-command 'auto
  "Browser argv for Follow handoff, or auto for best-effort background opening.
Auto uses macOS open -g (preserving an existing open -a browser choice);
elsewhere it uses `teams4e-browser-command'.  Nil delegates to `browse-url'.
The URL is appended as one argument.  No background-tab guarantee is possible."
  :type '(choice (const auto) (const nil) (repeat string))
  :group 'teams4e-calendar)

(defconst teams4e-calendar--buffer-name "*Teams Calendar*")
(defconst teams4e-calendar--detail-name "*Teams Calendar Event*")
(defvar-local teams4e-calendar--events nil)
(defvar-local teams4e-calendar--compact-p nil)
(defvar-local teams4e-calendar--loaded-at nil)
(defvar-local teams4e-calendar--attempted-at nil)
(defvar-local teams4e-calendar--timer nil)
(defvar-local teams4e-calendar--overview-visible nil)
(defvar-local teams4e-calendar--pending-writes nil)
(defvar teams4e-calendar--parsed-times nil
  "Ephemeral index of parsed event times during one render.")
(defvar-local teams4e-calendar--date nil)
(defvar-local teams4e-calendar--week-anchor nil
  "Start of the rolling week, kept stable while navigating its days.")
(defvar-local teams4e-calendar--view nil)
(defvar-local teams4e-calendar--id nil)
(defvar-local teams4e-calendar--name "Primary calendar")
(defvar-local teams4e-calendar--filter "")
(defvar-local teams4e-calendar--show-declined nil)
(defvar-local teams4e-calendar--loaded-key nil)
(defvar-local teams4e-calendar--request nil)
(defvar-local teams4e-calendar--request-key nil)
(defvar-local teams4e-calendar--generation 0)
(defvar-local teams4e-calendar--error nil)
(defvar-local teams4e-calendar--loading nil)
(defvar-local teams4e-calendar--owner nil)
(defvar-local teams4e-calendar--active-plan nil
  "Last planning buffer for this agenda, cleared when returning with q.")
(defvar-local teams4e-calendar--event-id nil)
(defvar-local teams4e-calendar--guests-open nil)
(defvar-local teams4e-calendar--after-render-hook nil)
(defvar-local teams4e-calendar--focus nil)
(defvar-local teams4e-calendar--focus-day-heading nil)
(defvar-local teams4e-calendar--fold-state nil
  "Summary and conflict expansion overrides, keyed by calendar and event IDs.")

(defun teams4e-calendar--midnight (time &optional days)
  "Return local midnight at TIME plus calendar DAYS, including across DST."
  (let ((parts (decode-time time)))
    (encode-time 0 0 0 (+ (nth 3 parts) (or days 0))
                 (nth 4 parts) (nth 5 parts))))

(defun teams4e-calendar--range ()
  "Return the current half-open local calendar range."
  (let* ((date (or teams4e-calendar--date (current-time)))
         (parts (decode-time date))
         (day (teams4e-calendar--midnight date)))
    (pcase teams4e-calendar--view
      ('day (list day (teams4e-calendar--midnight day 1)))
      ('month (list (encode-time 0 0 0 1 (nth 4 parts) (nth 5 parts))
                    (encode-time 0 0 0 1 (1+ (nth 4 parts)) (nth 5 parts))))
      (_ (let ((start
                (if (eq teams4e-calendar-week-start 'calendar-week)
                    (teams4e-calendar--midnight
                     day (- (mod (- (nth 6 parts) calendar-week-start-day) 7)))
                  (if (and teams4e-calendar--week-anchor
                           (not (time-less-p day teams4e-calendar--week-anchor))
                           (time-less-p day (teams4e-calendar--midnight
                                             teams4e-calendar--week-anchor 7)))
                      teams4e-calendar--week-anchor
                    day))))
           (list start (teams4e-calendar--midnight start 7)))))))

(defun teams4e-calendar--key ()
  "Return the identity of the current calendar viewport."
  (cons teams4e-calendar--id
        (mapcar (lambda (time) (format-time-string "%Y-%m-%dT%H:%M:%SZ" time t))
                (teams4e-calendar--range))))

(defun teams4e-calendar--parse-time (event field)
  (when-let ((value (teams4e--event-date-time event field)))
    (condition-case nil (date-to-time value) (error nil))))

(defun teams4e-calendar--time (event field)
  "Read EVENT FIELD as an absolute instant, parsing once per render."
  (if (and teams4e-calendar--parsed-times (memq field '(start end)))
      (let ((pair (or (gethash event teams4e-calendar--parsed-times)
                      (puthash event (cons (teams4e-calendar--parse-time event 'start)
                                          (teams4e-calendar--parse-time event 'end))
                               teams4e-calendar--parsed-times))))
        (if (eq field 'start) (car pair) (cdr pair)))
    (teams4e-calendar--parse-time event field)))

(defun teams4e-calendar--line (text)
  "Make untrusted calendar TEXT a single display line."
  (replace-regexp-in-string "[\n\r\t]+" " " (or text "")))

(defun teams4e-calendar--status (event)
  "Return a concise status for EVENT."
  (cond
   ((teams4e--get event 'isCancelled) "Cancelled")
   ((teams4e--get event 'isOrganizer) "Organizer")
   (t (pcase (teams4e--dig event 'responseStatus 'response)
        ("accepted" "Accepted") ("tentativelyAccepted" "Tentative")
        ("declined" "Declined") ("notResponded" "Needs response")
        (_ (or (teams4e--get event 'showAs) ""))))))

(defun teams4e-calendar--visible-p (event)
  "Return non-nil if EVENT passes the local agenda filters."
  (and (or teams4e-calendar--show-declined
           (not (or (teams4e--get event 'isCancelled)
                    (equal (teams4e--dig event 'responseStatus 'response) "declined"))))
       (let ((case-fold-search t))
         (string-match-p
          (regexp-quote teams4e-calendar--filter)
          (mapconcat #'identity
                     (list (or (teams4e--get event 'subject) "")
                           (or (teams4e--dig event 'location 'displayName) "")
                           (or (teams4e--dig event 'organizer 'emailAddress 'name) ""))
                     " ")))))

(defun teams4e-calendar--day-events (day)
  "Return visible events overlapping local DAY, with exclusive end dates."
  (let ((next (teams4e-calendar--midnight day 1)))
    (seq-filter
     (lambda (event)
       (let ((start (teams4e-calendar--time event 'start))
             (end (teams4e-calendar--time event 'end)))
         (and start end (teams4e-calendar--visible-p event)
              (time-less-p start next)
              (or (time-less-p day end) (and (equal start day) (equal end day))))))
     teams4e-calendar--events)))

(defun teams4e-calendar--time-label (event day)
  "Return a spacious time interval for EVENT on DAY."
  (let ((start (teams4e-calendar--time event 'start))
        (end (teams4e-calendar--time event 'end))
        (next (teams4e-calendar--midnight day 1)))
    (if (teams4e--get event 'isAllDay) "All day"
      (format "%s - %s"
              (if (time-less-p start day) "..." (format-time-string "%H:%M" start))
              (cond ((time-less-p next end) "...")
                    ((equal next end) "24:00")
                    (t (format-time-string "%H:%M" end)))))))

(defcustom teams4e-calendar-work-hours '(9 . 18)
  "Local working hours used to display free gaps, as (START . END).
Hours are integers from 0 to 24.  This does not change Outlook working hours."
  :type '(cons integer integer) :group 'teams4e-calendar)

(defcustom teams4e-calendar-work-days '(1 2 3 4 5)
  "Weekdays on which to show free gaps: Sunday is 0, Saturday is 6."
  :type '(repeat integer) :group 'teams4e-calendar)

(defcustom teams4e-calendar-free-gap-minutes 15
  "Smallest free gap to display, in minutes; nil disables gap rows.
Gaps describe only the selected calendar, not all calendars or participants."
  :type '(choice (const nil) (integer :tag "Minutes"))
  :group 'teams4e-calendar)

(defcustom teams4e-calendar-duration-scaled nil
  "Whether agenda blocks grow with their duration.
This is an agenda, not a spatial grid: overlapping events remain separate
blocks.  All-day events stay compact.  Toggle locally with `S'."
  :type 'boolean :group 'teams4e-calendar)

(defcustom teams4e-calendar-show-day-map t
  "Show a compact working-hours map above each day's summary.
Each pair of characters covers thirty minutes: . free, = occupied,
! overlap, and ? unknown availability.  Any blocked part occupies a cell.
The map uses the unfiltered snapshot of this calendar, not other calendars."
  :type 'boolean :group 'teams4e-calendar)

(defcustom teams4e-calendar-minutes-per-row 30
  "Minutes represented by a row in the duration-scaled agenda.
Blocks have at least two and at most twelve lines, excluding text wrapping.
Durations are clipped to the displayed day."
  :type 'natnum :group 'teams4e-calendar)

(defface teams4e-calendar-busy
  '((((class color) (background dark)) :foreground "#9bcaff")
    (((class color) (background light)) :foreground "#164e86")
    (t :inherit font-lock-keyword-face))
  "Busy event times." :group 'teams4e-calendar)
(defface teams4e-calendar-tentative
  '((((class color) (background dark)) :foreground "#e7bcff")
    (((class color) (background light)) :foreground "#76418b")
    (t :inherit font-lock-constant-face))
  "Tentative availability, independent of RSVP." :group 'teams4e-calendar)
(defface teams4e-calendar-out-of-office '((t :inherit font-lock-warning-face))
  "Out-of-office event times." :group 'teams4e-calendar)
(defface teams4e-calendar-free '((t :inherit shadow))
  "Non-blocking events, distinct from actual free time." :group 'teams4e-calendar)
(defface teams4e-calendar-free-slot
  '((((class color) (min-colors 88) (background dark))
     :foreground "#c8ffe1" :background "#244d3b" :weight bold :extend t)
    (((class color) (min-colors 88) (background light))
     :foreground "#14532d" :background "#c7efd5" :weight bold :extend t)
    (t :inherit success :weight bold))
  "Actual available slots and their summary, not free/following invitations."
  :group 'teams4e-calendar)
(defface teams4e-calendar-elsewhere '((t :inherit font-lock-type-face))
  "Working-elsewhere event times." :group 'teams4e-calendar)

(defun teams4e-calendar--availability (event)
  "Return (LABEL FACE BLOCKS-TIME) for EVENT's availability, not its RSVP."
  (cond
   ((or (teams4e--get event 'isCancelled)
        (equal (teams4e--dig event 'responseStatus 'response) "declined"))
    '("Not attending" teams4e-calendar-free nil))
   (t (pcase (teams4e--get event 'showAs)
        ("free" '("Free" teams4e-calendar-free nil))
        ("busy" '("Busy" teams4e-calendar-busy t))
        ("tentative" '("Tentative" teams4e-calendar-tentative t))
        ("oof" '("Out of office" teams4e-calendar-out-of-office t))
        ("workingElsewhere" '("Working elsewhere" teams4e-calendar-elsewhere nil))
        (_ '("Availability unknown" shadow t))))))

(defface teams4e-calendar-conflict
  '((((class color) (background dark)) :foreground "#ffba88" :weight bold)
    (((class color) (background light)) :foreground "#9c3717" :weight bold)
    (t :inherit warning :weight bold))
  "Overlap labels, separate from an event's availability color."
  :group 'teams4e-calendar)

(defface teams4e-calendar-opening
  '((((class color) (background dark)) :foreground "#9bdfbc")
    (((class color) (background light)) :foreground "#176040")
    (t :inherit success))
  "Free time totals and other availability text." :group 'teams4e-calendar)

(defun teams4e-calendar--busy-intervals (start end)
  "Return (START END EVENT) intervals blocking the range START to END.
Use the unfiltered snapshot; cancelled, declined and free events do not block."
  (let ((first (float-time start)) (last (float-time end)) result)
    (dolist (event teams4e-calendar--events)
      (when (nth 2 (teams4e-calendar--availability event))
        (let ((a (teams4e-calendar--time event 'start))
              (b (teams4e-calendar--time event 'end)))
          (when (and a b (< (float-time a) (float-time b))
                     (< (float-time a) last) (> (float-time b) first))
            (push (list (max first (float-time a)) (min last (float-time b)) event)
                  result)))))
    (nreverse result)))

(defun teams4e-calendar--conflicts (day)
  "Return exact simultaneous-overlap segments on local DAY.
Each segment is (START END EVENTS).  Touching endpoints do not conflict.
Do not group transitive overlaps: A/B followed by B/C is not an A/C clash."
  (when (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
    (let* ((blocks (teams4e-calendar--busy-intervals
                    day (teams4e-calendar--midnight day 1)))
           (boundaries (sort (delete-dups
                              (apply #'append (mapcar (lambda (row) (seq-take row 2)) blocks)))
                             #'<))
           result)
      (while (cdr boundaries)
        (let* ((start (car boundaries)) (end (cadr boundaries))
               (active (seq-filter (lambda (row)
                                     (and (< (car row) end) (> (cadr row) start)))
                                   blocks)))
          (when (> (length active) 1)
            (push (list start end (mapcar (lambda (row) (nth 2 row)) active)) result)))
        (setq boundaries (cdr boundaries)))
      (nreverse result))))

(defun teams4e-calendar--conflict-labels (event conflicts &optional accepted-only)
  "Return day-local overlap labels for EVENT in CONFLICTS.
With ACCEPTED-ONLY, require another accepted event in the same segment.
Keep original segment numbers so labels still refer to the conflict details."
  (let ((id (teams4e--get event 'id)) (index 0) result)
    (dolist (segment conflicts)
      (cl-incf index)
      (when (and (seq-some (lambda (other) (equal id (teams4e--get other 'id))) (nth 2 segment))
                 (or (not accepted-only)
                     (and (equal (teams4e--dig event 'responseStatus 'response) "accepted")
                          (seq-some
                           (lambda (other)
                             (and (not (equal id (teams4e--get other 'id)))
                                  (equal (teams4e--dig other 'responseStatus 'response) "accepted")))
                           (nth 2 segment)))))
        (push (format "C%d" index) result)))
    (nreverse result)))

(defun teams4e-calendar--day-key (day)
  "Return a calendar-qualified row identity for DAY."
  (list 'day teams4e-calendar--id (format-time-string "%Y-%m-%d" day)))

(defun teams4e-calendar--section-open-p (key)
  "Whether summary or conflict KEY is expanded.
Summaries open and conflicts close by default.  Day folding is not supported."
  (when (memq (car-safe key) '(summary conflict))
    (let ((state (assoc key teams4e-calendar--fold-state)))
      (if state (eq (cdr state) 'open)
        (and (eq (car key) 'summary) (not teams4e-calendar--compact-p))))))

(defun teams4e-calendar--find-item (key)
  "Find the rendered row identified by KEY, without relying on its position."
  (when key
    (let ((position (point-min)))
      (while (and (< position (point-max))
                  (not (equal key (get-text-property position 'teams4e-calendar-item))))
        (setq position (next-single-property-change
                        position 'teams4e-calendar-item nil (point-max))))
      (when (< position (point-max)) position))))

(defun teams4e-calendar-toggle-section ()
  "Toggle a summary heading or enclosing conflict group without fetching.
Elsewhere do nothing; days and their timelines are never folded."
  (interactive)
  (let ((key (get-text-property (point) 'teams4e-calendar-section)))
    (when (memq (car-safe key) '(summary conflict))
      (setf (alist-get key teams4e-calendar--fold-state nil nil #'equal)
            (if (teams4e-calendar--section-open-p key) 'closed 'open))
      (setq teams4e-calendar--focus nil teams4e-calendar--focus-day-heading nil)
      (goto-char (or (teams4e-calendar--find-item key) (point)))
      (teams4e-calendar--render))))

(defun teams4e-calendar-activate ()
  "Open the invitation, draft at a free time or expand the selected section."
  (interactive)
  (cond ((button-at (point)) (button-activate (button-at (point))))
        ((eq (car-safe (get-text-property (point) 'teams4e-calendar-item)) 'slot)
         (teams4e-calendar-create))
        ((get-text-property (point) 'teams4e-calendar-section)
         (teams4e-calendar-toggle-section))
        (t (teams4e-calendar-open-event))))

(defun teams4e-calendar-toggle-layout ()
  "Switch between the day plan and detailed agenda without fetching."
  (interactive)
  (setq teams4e-calendar--compact-p (not teams4e-calendar--compact-p)
        teams4e-calendar--focus nil)
  (teams4e-calendar--render))

(defun teams4e-calendar--action-button (label command id)
  "Insert LABEL invoking COMMAND for canonical event ID in this agenda."
  (let ((owner (current-buffer)))
    (insert-text-button
     label 'follow-link t 'action
     (lambda (_)
       (unless (buffer-live-p owner) (user-error "Calendar buffer was closed"))
       (with-current-buffer owner
         (let ((teams4e-calendar--event-id id))
           (call-interactively command)))))))

(defun teams4e-calendar--insert-conflict-event (event day key)
  "Insert actionable EVENT under conflict KEY on DAY, retaining only its ID."
  (let* ((start (point))
         (id (teams4e--get event 'id))
         (availability (teams4e-calendar--availability event)))
    (insert (propertize (format "      %-15s " (teams4e-calendar--time-label event day))
                        'face (cadr availability)))
    (teams4e-calendar--action-button
     (teams4e-calendar--line (or (teams4e--get event 'subject) "(Untitled event)"))
     #'teams4e-calendar-open-event id)
    (insert "\n")
    (add-text-properties start (point) '(teams4e-calendar-event-start t))
    (insert "      " (propertize (car availability) 'face (cadr availability))
            (propertize (concat " | " (teams4e-calendar--status event)
                                (unless (teams4e-calendar--visible-p event) " | Filtered out"))
                        'face 'shadow)
            "\n      ")
    (teams4e-calendar--action-button
     (if (teams4e--get event 'isOrganizer)
         "Availability / reschedule" "Availability / propose time")
     #'teams4e-calendar-availability id)
    (when (and (not (teams4e--get event 'isOrganizer)) (teams4e--get event 'attendees))
      (insert "   ")
      (teams4e-calendar--action-button "Respond" #'teams4e-calendar-respond id))
    (insert "   ")
    (teams4e-calendar--action-button "Outlook app" #'teams4e-calendar-open-outlook id)
    (insert "   ")
    (teams4e-calendar--action-button "Web" #'teams4e-calendar-open-outlook-web id)
    (insert "\n")
    (add-text-properties start (point)
                         (list 'teams4e-calendar-event id
                               'teams4e-calendar-item (list 'conflict-event key id)))))

(defun teams4e-calendar--conflict-key (day segment)
  "Return the stable identity of conflict SEGMENT on DAY."
  (list 'conflict (teams4e-calendar--day-key day) (car segment) (cadr segment)
        (sort (mapcar (lambda (event) (teams4e--get event 'id)) (nth 2 segment))
              #'string-lessp)))

(defun teams4e-calendar--insert-conflicts (conflicts day)
  "Insert foldable overlap groups for CONFLICTS on DAY."
  (let ((index 0))
    (dolist (segment conflicts)
      (cl-incf index)
      (let* ((start (point))
             (events (nth 2 segment))
             (key (teams4e-calendar--conflict-key day segment))
             (open (teams4e-calendar--section-open-p key))
             (hidden (seq-count (lambda (event) (not (teams4e-calendar--visible-p event))) events))
             (titles (mapconcat (lambda (event)
                                 (teams4e-calendar--line (teams4e--get event 'subject)))
                               events "; ")))
        (insert (propertize
                 (format "    C%d [%s]  %s - %s  |  %d overlapping events%s\n"
                         index (if open "-" "+") (format-time-string "%H:%M" (car segment))
                         (if (equal (format-time-string "%H:%M" (cadr segment)) "00:00")
                             "24:00" (format-time-string "%H:%M" (cadr segment)))
                         (length events)
                         (if (> hidden 0) (format " (%d filtered out)" hidden) ""))
                 'face 'teams4e-calendar-conflict 'help-echo titles
                 'teams4e-calendar-item key))
        (when open
          (dolist (event events)
            (teams4e-calendar--insert-conflict-event event day key)))
        (add-text-properties start (point) (list 'teams4e-calendar-section key))))))

(defun teams4e-calendar--summary-group (event)
  "Return EVENT's day-summary group, excluding non-attending entries."
  (let ((response (teams4e--dig event 'responseStatus 'response)))
    (when (and (nth 2 (teams4e-calendar--availability event))
               (not (member response '("declined" "follow" "following"))))
      (cond ((teams4e--get event 'isOrganizer) 'organizing)
            ((equal response "accepted") 'accepted)
            ((equal response "tentativelyAccepted") 'tentative)
            ((and (teams4e--get event 'attendees)
                  (member response '(nil "" "none" "notResponded")))
             'unanswered)))))

(defun teams4e-calendar--insert-summary-group (label events key &optional respond conflicts)
  "Insert compact LABEL rows for EVENTS under summary KEY.
Offer RESPOND buttons for invitations, and accepted-only labels from CONFLICTS."
  (when events
    (insert (propertize (format "    %s (%d)\n" label (length events))
                        'face (if respond 'warning 'bold)
                        'teams4e-calendar-item (list 'summary-group key label)))
    (dolist (event events)
      (let ((start (point)) (id (teams4e--get event 'id)))
        (insert "      - ")
        (teams4e-calendar--action-button
         (teams4e-calendar--line (or (teams4e--get event 'subject) "(Untitled event)"))
         #'teams4e-calendar-open-event id)
        (when-let ((labels (teams4e-calendar--conflict-labels event conflicts t)))
          (insert (propertize (concat "  [" (string-join labels ", ") "]")
                              'face 'teams4e-calendar-conflict)))
        (when (and respond (teams4e--get event 'attendees))
          (insert "   ")
          (teams4e-calendar--action-button "Respond" #'teams4e-calendar-respond id))
        (insert "\n")
        (add-text-properties start (point)
                             (list 'teams4e-calendar-event id
                                   'teams4e-calendar-item (list 'summary-event key id)))))))

(defun teams4e-calendar--insert-day-summary (day events gaps conflicts)
  "Insert a foldable summary from DAY's EVENTS, GAPS and CONFLICTS.
Only the summary heading folds the summary; the timeline always stays visible."
  (let* ((summary-start (point))
         (key (list 'summary (teams4e-calendar--day-key day)))
         (open (teams4e-calendar--section-open-p key))
         (minutes (/ (floor (apply #'+ (mapcar (lambda (gap) (- (cadr gap) (car gap))) gaps))) 60))
         (duration (format "%dh %02dm" (/ minutes 60) (% minutes 60)))
         (sorted (sort (copy-sequence events)
                       (lambda (a b) (time-less-p (teams4e-calendar--time a 'start)
                                                  (teams4e-calendar--time b 'start)))))
         groups)
    (dolist (event sorted)
      (when-let ((group (teams4e-calendar--summary-group event)))
        (push event (alist-get group groups))))
    (setq groups (mapcar (lambda (entry) (cons (car entry) (nreverse (cdr entry)))) groups))
    (let ((start (point)))
      (if teams4e-calendar--compact-p
          (teams4e-calendar--plan-summary day open gaps (length (alist-get 'unanswered groups)))
        (insert (propertize (format "  Summary [%s]  |  %d need response  |  %d conflicts"
                                    (if open "-" "+") (length (alist-get 'unanswered groups))
                                    (length conflicts))
                            'face 'bold)
                (if gaps (propertize (concat "  |  FREE " duration)
                                     'face 'teams4e-calendar-free-slot) "")
                "\n"))
      (add-text-properties start (point)
                           (list 'teams4e-calendar-item key 'teams4e-calendar-section key)))
    (when open
      (let ((free-start (point)))
        (cond
         (gaps
          (insert (propertize
                   (concat "    FREE " duration "  |  "
                           (mapconcat (lambda (gap)
                                        (format "%s - %s"
                                                (format-time-string "%H:%M" (car gap))
                                                (if (equal (format-time-string "%H:%M" (cadr gap)) "00:00")
                                                    "24:00"
                                                  (format-time-string "%H:%M" (cadr gap)))))
                                      gaps "  |  ")
                           "\n")
                   'face 'teams4e-calendar-free-slot)))
         ((or teams4e-calendar--loading teams4e-calendar--error)
          (insert (propertize "    Free time unavailable\n" 'face 'shadow)))
         ((teams4e-calendar--free-gaps-available-p day)
          (insert (propertize
                   (format "    No free slots of at least %d min\n" teams4e-calendar-free-gap-minutes)
                   'face 'shadow))))
        (put-text-property free-start (point) 'teams4e-calendar-item
                           (list 'summary-free key)))
      (teams4e-calendar--insert-summary-group "Needs response" (alist-get 'unanswered groups) key t)
      (teams4e-calendar--insert-conflicts conflicts day)
      (teams4e-calendar--insert-summary-group "Tentative" (alist-get 'tentative groups) key t)
      (teams4e-calendar--insert-summary-group "Accepted" (alist-get 'accepted groups) key nil conflicts)
      (teams4e-calendar--insert-summary-group "Organizing" (alist-get 'organizing groups) key))
    (put-text-property summary-start (point) 'teams4e-calendar-summary t)
    (when (or open (not teams4e-calendar--compact-p)) (insert "\n"))))

(defun teams4e-calendar--duration-label (seconds)
  "Format a positive duration for narrow rows."
  (let ((minutes (floor (/ seconds 60))))
    (cond ((< minutes 60) (format "%dm" minutes))
          ((zerop (% minutes 60)) (format "%dh" (/ minutes 60)))
          (t (format "%dh%02dm" (/ minutes 60) (% minutes 60))))))

(defun teams4e-calendar--plan-summary (day open gaps unanswered)
  "Show usable time left on DAY, not free minutes already in the past."
  (let* ((now (float-time))
         (future (cl-loop for (start end) in gaps
                          for usable = (teams4e-calendar--usable-slot-start start)
                          when (> end usable) collect (cons usable end)))
         (longest (car (sort future (lambda (a b) (> (- (cdr a) (car a))
                                                    (- (cdr b) (car b))))))))
    (insert (propertize (if open "  [-] Summary" "  [+] Summary") 'face 'shadow))
    (when (> unanswered 0)
      (insert (propertize (format "    %d to reply" unanswered) 'face 'warning)))
    (cond
     (longest
      (insert (propertize
               (format "    %s free    Longest %s-%s"
                       (teams4e-calendar--duration-label
                        (cl-loop for (a . b) in future sum (- b a)))
                       (format-time-string "%H:%M" (car longest))
                       (format-time-string "%H:%M" (cdr longest)))
               'face 'teams4e-calendar-opening)))
     ((and (> (float-time (teams4e-calendar--midnight day 1)) now)
           (teams4e-calendar--free-gaps-available-p day))
      (insert (propertize "    No remaining openings" 'face 'shadow))))
    (insert "\n")))

(defun teams4e-calendar--duration-minutes (start end day)
  "Return duration of START to END clipped to local DAY, in minutes."
  (max 0 (/ (- (min end (float-time (teams4e-calendar--midnight day 1)))
                (max start (float-time day)))
             60.0)))

(defun teams4e-calendar-toggle-duration ()
  "Toggle duration-scaled blocks locally without fetching calendar data."
  (interactive)
  (setq teams4e-calendar--compact-p nil)
  (setq-local teams4e-calendar-duration-scaled (not teams4e-calendar-duration-scaled))
  (teams4e-calendar--render))

(defun teams4e-calendar--insert-event-conflicts (owner event)
  "Insert clickable overlap partners for EVENT from OWNER's snapshot."
  (let* ((start (teams4e-calendar--time event 'start))
         (end (teams4e-calendar--time event 'end))
         (others (and start end (nth 2 (teams4e-calendar--availability event))
                      (with-current-buffer owner
                        (seq-remove
                         (lambda (row) (equal (teams4e--get event 'id)
                                             (teams4e--get (nth 2 row) 'id)))
                         (teams4e-calendar--busy-intervals start end))))))
    (when others
      (insert (propertize "Overlapping events\n" 'face 'teams4e-calendar-conflict))
      (dolist (row others)
        (let* ((other (nth 2 row)) (id (teams4e--get other 'id)))
          (insert (format "  %s - %s  "
                          (format-time-string "%a %d %b %H:%M" (car row))
                          (format-time-string "%a %d %b %H:%M" (cadr row))))
          (insert-text-button
           (teams4e-calendar--line (or (teams4e--get other 'subject) "(Untitled event)"))
           'follow-link t 'action
           (lambda (_)
             (with-current-buffer owner
               (let ((teams4e-calendar--event-id id))
                 (teams4e-calendar-open-event)))))
          (insert (format " [%s]\n" (car (teams4e-calendar--availability other))))))
      (insert "\n"))))

(defun teams4e-calendar--free-gaps-available-p (day)
  "Whether the snapshot and working-hour settings support free slots on DAY."
  (and teams4e-calendar-free-gap-minutes
       (> teams4e-calendar-free-gap-minutes 0)
       (not teams4e-calendar--error) (not teams4e-calendar--loading)
       (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
       (memq (nth 6 (decode-time day)) teams4e-calendar-work-days)
       (<= 0 (car teams4e-calendar-work-hours))
       (< (car teams4e-calendar-work-hours) (cdr teams4e-calendar-work-hours))
       (<= (cdr teams4e-calendar-work-hours) 24)))

(defun teams4e-calendar--free-gaps (day)
  "Derive free intervals on DAY from the full snapshot, ignoring text filters.
Never infer free time from an incomplete, stale, or loading snapshot."
  (when (teams4e-calendar--free-gaps-available-p day)
    (let* ((parts (decode-time day))
           (start (float-time (encode-time 0 0 (car teams4e-calendar-work-hours)
                                           (nth 3 parts) (nth 4 parts) (nth 5 parts))))
           (end (float-time (encode-time 0 0 (cdr teams4e-calendar-work-hours)
                                         (nth 3 parts) (nth 4 parts) (nth 5 parts))))
           (cursor start) intervals gaps)
      (setq intervals (mapcar (lambda (row) (cons (car row) (cadr row)))
                              (teams4e-calendar--busy-intervals start end)))
      ;; Union overlapping blocks before calculating their complement.
      (dolist (block (sort intervals (lambda (a b) (< (car a) (car b)))))
        (when (>= (- (car block) cursor) (* 60 teams4e-calendar-free-gap-minutes))
          (push (list cursor (car block) nil) gaps))
        (setq cursor (max cursor (cdr block))))
      (when (>= (- end cursor) (* 60 teams4e-calendar-free-gap-minutes))
        (push (list cursor end nil) gaps))
      (nreverse gaps))))

(defun teams4e-calendar--insert-day-map (day conflicts)
  "Insert a working-hours map for DAY using exact CONFLICTS.
Never label partial or stale data as free.  Cells are navigation buttons."
  (when (and teams4e-calendar-show-day-map
             (teams4e-calendar--free-gaps-available-p day))
    (let* ((parts (decode-time day))
           (start (float-time (encode-time 0 0 (car teams4e-calendar-work-hours)
                                          (nth 3 parts) (nth 4 parts) (nth 5 parts))))
           (end (float-time (encode-time 0 0 (cdr teams4e-calendar-work-hours)
                                        (nth 3 parts) (nth 4 parts) (nth 5 parts))))
           (blocks (teams4e-calendar--busy-intervals start end))
           (owner (current-buffer))
           (begin (point)))
      (insert (format "    %02d:00  " (car teams4e-calendar-work-hours)))
      (while (< start end)
        (let* ((until (min end (+ start 1800)))
               (active (seq-filter (lambda (row) (and (< (car row) until)
                                                      (> (cadr row) start))) blocks))
               (overlap (seq-some (lambda (row) (and (< (car row) until)
                                                    (> (cadr row) start))) conflicts))
               (unknown (seq-some
                         (lambda (row)
                           (equal (car (teams4e-calendar--availability (nth 2 row)))
                                  "Availability unknown")) active))
               (glyph (cond (overlap "!!") (unknown "??") (active "==") (t "..")))
               (face (cond (overlap 'teams4e-calendar-conflict) (unknown 'warning)
                           (active 'teams4e-calendar-busy) (t 'teams4e-calendar-free-slot)))
               (time start))
          (insert-text-button
           glyph 'face face 'mouse-face 'highlight 'follow-link t
           'help-echo
           (concat (format "%s - %s: %s"
                           (format-time-string "%H:%M %z" start)
                           (format-time-string "%H:%M %z" until)
                           (cond (overlap "Overlapping events")
                                 (unknown "Unknown availability")
                                 (active "Occupied") (t "Free in this calendar")))
                   (mapconcat (lambda (row)
                                (concat "\n" (teams4e-calendar--line
                                              (teams4e--get (nth 2 row) 'subject)))) active ""))
           'action (lambda (_)
                     (when (buffer-live-p owner)
                       (with-current-buffer owner
                         (setq teams4e-calendar--focus nil
                               teams4e-calendar--date time)
                         (teams4e-calendar--focus-time time)))))
          (setq start until)))
      (insert (format "  %02d:00\n" (cdr teams4e-calendar-work-hours)))
      (put-text-property begin (point) 'teams4e-calendar-item
                         (list 'day-map (teams4e-calendar--day-key day))))))

(defun teams4e-calendar--usable-slot-start (start)
  "Return START or the next five-minute boundary from now, whichever is later."
  (max start (* 300 (ceiling (/ (float-time (current-time)) 300)))))

(defun teams4e-calendar-find-free-slot (&optional minutes)
  "Choose a future free slot of at least MINUTES in the loaded range.
Default to thirty minutes; with a prefix, ask for a minimum duration.
Use only displayed gaps in this calendar, never fetching more dates."
  (interactive (list (if current-prefix-arg (read-number "Minimum free minutes: " 30) 30)))
  (setq minutes (or minutes 30))
  (unless (and (numberp minutes) (> minutes 0)) (user-error "Duration must be positive"))
  (unless (and (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
               (not teams4e-calendar--loading) (not teams4e-calendar--error))
    (user-error "Wait for a complete calendar range before finding free time"))
  (let* ((range (teams4e-calendar--range)) (day (car range)) choices)
    (while (time-less-p day (cadr range))
      (dolist (gap (teams4e-calendar--free-gaps day))
        (let ((start (teams4e-calendar--usable-slot-start (car gap))))
          (when (>= (- (cadr gap) start) (* 60 minutes))
            (push (cons (format "%s - %s  (%d min)"
                                (format-time-string "%a %d %b %H:%M" start)
                                (format-time-string "%H:%M %z" (cadr gap))
                                (floor (/ (- (cadr gap) start) 60)))
                        (list 'slot (teams4e-calendar--day-key day) (car gap) (cadr gap)))
                  choices))))
      (setq day (teams4e-calendar--midnight day 1)))
    (unless choices (user-error "No displayed future free slot of %s min in this range" minutes))
    (setq choices (nreverse choices))
    (let* ((choice (completing-read "Free slot: " choices nil t))
           (key (cdr (assoc choice choices)))
           (position (teams4e-calendar--find-item key)))
      (unless position (user-error "Calendar changed; choose a slot again"))
      (goto-char position)
      (setq teams4e-calendar--date (get-text-property position 'teams4e-calendar-day-time)
            teams4e-calendar--focus nil teams4e-calendar--focus-day-heading nil)
      (teams4e-calendar--center))))

(defun teams4e-calendar-next-response (&optional backward)
  "Visit the next visible unanswered invitation that has not ended.
Wrap within the loaded range.  With a prefix, go BACKWARD.
Never send a response."
  (interactive "P")
  (let* ((item (get-text-property (point) 'teams4e-calendar-item))
         (origin (if (eq (car-safe item) 'event)
                     (or (teams4e-calendar--find-item item) (point))
                   (point)))
         (now (float-time (current-time))) positions)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when (and (get-text-property (point) 'teams4e-calendar-event-start)
                   (eq (car-safe (get-text-property (point) 'teams4e-calendar-item)) 'event))
          (let ((event (cadr (teams4e-calendar--context))))
            (when (and (eq (teams4e-calendar--summary-group event) 'unanswered)
                       (> (float-time (teams4e-calendar--time event 'end)) now))
              (push (point) positions))))
        (forward-line 1)))
    (unless positions (user-error "No visible upcoming invitations need a response"))
    (unless backward (setq positions (nreverse positions)))
    (goto-char (or (seq-find (lambda (position) (if backward (< position origin) (> position origin)))
                            positions)
                   (car positions)))
    (setq teams4e-calendar--date (get-text-property (point) 'teams4e-calendar-day-time)
          teams4e-calendar--focus nil teams4e-calendar--focus-day-heading nil)
    (teams4e-calendar--center)))

(defun teams4e-calendar-jump-event ()
  "Jump to a visible event using completion, without changing the filter.
Include each timeline occurrence once; summaries are not separate choices."
  (interactive)
  (let (choices)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((key (get-text-property (point) 'teams4e-calendar-item)))
          (when (and (eq (car-safe key) 'event)
                     (get-text-property (point) 'teams4e-calendar-event-start))
            (let* ((event (cadr (teams4e-calendar--context)))
                   (day (get-text-property (point) 'teams4e-calendar-day-time)))
              (push (cons (format "%s %s | %s | %s [%d]"
                                  (format-time-string "%a %d %b" day)
                                  (teams4e-calendar--time-label event day)
                                  (teams4e-calendar--line (teams4e--get event 'subject))
                                  (teams4e-calendar--status event) (1+ (length choices)))
                          key) choices))))
        (forward-line 1)))
    (unless choices (user-error "No visible events in this range"))
    (setq choices (nreverse choices))
    (let* ((choice (completing-read "Jump to event: " choices nil t))
           (position (teams4e-calendar--find-item (cdr (assoc choice choices)))))
      (unless position (user-error "Calendar changed; choose an event again"))
      (goto-char position)
      (setq teams4e-calendar--date (get-text-property position 'teams4e-calendar-day-time)
            teams4e-calendar--focus nil teams4e-calendar--focus-day-heading nil)
      (teams4e-calendar--center))))

(defun teams4e-calendar-next-conflict (&optional backward)
  "Open the next conflict and its actions, wrapping within the loaded range.
Include filtered-out partners.  With a prefix go BACKWARD.  Never fetch."
  (interactive "P")
  (unless (and (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
               (not teams4e-calendar--loading) (not teams4e-calendar--error))
    (user-error "Wait for a complete calendar range before browsing conflicts"))
  (let* ((section (get-text-property (point) 'teams4e-calendar-section))
         (current (and (eq (car-safe section) 'conflict) section))
         (cursor (or (nth 2 current)
                     (get-text-property (point) 'teams4e-calendar-row-start)
                     (float-time (or (get-text-property (point) 'teams4e-calendar-day-time)
                                     teams4e-calendar--date))))
         (range (teams4e-calendar--range)) (day (car range)) keys)
    (while (time-less-p day (cadr range))
      (dolist (segment (teams4e-calendar--conflicts day))
        (push (teams4e-calendar--conflict-key day segment) keys))
      (setq day (teams4e-calendar--midnight day 1)))
    (unless keys (user-error "No conflicts in the loaded calendar range"))
    (unless backward (setq keys (nreverse keys)))
    (let* ((key (or (seq-find (lambda (key)
                               (if current
                                   (if backward (< (nth 2 key) cursor) (> (nth 2 key) cursor))
                                 (if backward (<= (nth 2 key) cursor) (> (nth 3 key) cursor)))) keys)
                    (car keys)))
           (summary (list 'summary (nth 1 key))))
      (setf (alist-get summary teams4e-calendar--fold-state nil nil #'equal) 'open
            (alist-get key teams4e-calendar--fold-state nil nil #'equal) 'open)
      (setq teams4e-calendar--focus nil teams4e-calendar--focus-day-heading nil)
      (teams4e-calendar--render)
      (goto-char (teams4e-calendar--find-item key))
      (setq teams4e-calendar--date (get-text-property (point) 'teams4e-calendar-day-time))
      (teams4e-calendar--center))))

(defun teams4e-calendar-previous-conflict ()
  "Open the previous conflict and its actions in the loaded range."
  (interactive)
  (teams4e-calendar-next-conflict t))

(defun teams4e-calendar--center ()
  "Center point in every window displaying this agenda without stealing focus."
  (dolist (window (get-buffer-window-list (current-buffer) nil t))
    (set-window-point window (point))
    (with-selected-window window (recenter))))

(defun teams4e-calendar--focus-time (time &optional day-heading)
  "Center on TIME, or its day heading when DAY-HEADING is t.
When DAY-HEADING is `upcoming', exclude ended timed rows."
  (let* ((day (format-time-string "%Y-%m-%d" time))
         (target (float-time time))
         (heading (save-excursion
                    (goto-char (point-min))
                    (while (and (not (eobp))
                                (not (equal day (get-text-property (point) 'teams4e-calendar-day))))
                      (forward-line 1))
                    (unless (eobp) (point))))
         best score)
    (save-excursion
      (goto-char (or heading (point-min)))
      (while (and (< (point) (point-max))
                  (equal day (get-text-property (point) 'teams4e-calendar-day)))
        (when-let ((start (get-text-property (point) 'teams4e-calendar-row-start)))
          (let* ((end (get-text-property (point) 'teams4e-calendar-row-end))
                 (distance (cond ((< target start) (- start target))
                                 ((>= target end) (+ 1 (- target end)))
                                 (t 0))))
            (unless (or (get-text-property (point) 'teams4e-calendar-all-day)
                        (and (eq day-heading 'upcoming) (<= end target)))
              (when (or (null score) (< distance score))
                (setq best (point) score distance)))))
        (forward-line 1)))
    (goto-char (or (and (eq day-heading t) heading) best heading (point-min)))
    (teams4e-calendar--center)))

(defun teams4e-calendar--position-anchor (position)
  "Capture a semantic anchor for POSITION before replacing the rendered text."
  (save-excursion
    (goto-char position)
    (let* ((direct (get-text-property position 'teams4e-calendar-item))
           (item (or direct
                     (save-excursion
                       (beginning-of-line)
                       (while (and (> (point) (point-min))
                                   (not (get-text-property (point) 'teams4e-calendar-item)))
                         (forward-line -1))
                       (get-text-property (point) 'teams4e-calendar-item))))
           (day (get-text-property position 'teams4e-calendar-day))
           (start (and item (teams4e-calendar--find-item item)))
           (line (if start (count-lines start (line-beginning-position)) 0))
           (column (current-column))
           (event (get-text-property position 'teams4e-calendar-event))
           before after last)
      (save-excursion
        (goto-char (point-min))
        (while (< (point) (point-max))
          (let ((key (get-text-property (point) 'teams4e-calendar-item)))
            (when (and key (not (equal key last)) (not (equal key item)))
              (if (< (point) position) (push key before) (push key after)))
            (setq last key))
          (forward-line 1)))
      (list :item item :gap (not direct) :day day :event event :line line :column column
            :fallback (and item (append (nreverse after) before)) :position position))))

(defun teams4e-calendar--anchor-position (anchor)
  "Resolve ANCHOR in the new render, preferring its event and surviving neighbors."
  (let* ((item (plist-get anchor :item))
         (exact (teams4e-calendar--find-item item))
         (event (plist-get anchor :event))
         (day-key (list 'day teams4e-calendar--id (plist-get anchor :day)))
         (start (or exact
                    (and event (teams4e-calendar--find-item (list 'event day-key event)))
                    (seq-some #'teams4e-calendar--find-item (plist-get anchor :fallback))
                    (teams4e-calendar--find-item day-key)
                    (min (or (plist-get anchor :position) 1) (point-max)))))
    (save-excursion
      (goto-char start)
      (when exact
        (let ((remaining (plist-get anchor :line)))
          (while (and (> remaining 0)
                      (save-excursion
                        (forward-line 1)
                        (let ((next (get-text-property (point) 'teams4e-calendar-item)))
                          (or (equal item next) (and (plist-get anchor :gap) (null next))))))
            (forward-line 1)
            (setq remaining (1- remaining)))))
      (move-to-column (or (plist-get anchor :column) 0))
      (point))))

(defun teams4e-calendar--screen-row (window)
  "Return point's visual row in WINDOW, accounting for wrapped lines."
  (save-excursion
    (goto-char (window-point window))
    (vertical-motion 0 window)
    (count-screen-lines (window-start window) (point) nil window)))

(defun teams4e-calendar--window-anchors ()
  "Capture independent point and viewport anchors for each agenda window."
  (mapcar
   (lambda (window)
     (with-selected-window window
       (list :window window
             :point (teams4e-calendar--position-anchor (window-point window))
             :start (teams4e-calendar--position-anchor (window-start window))
             :row (teams4e-calendar--screen-row window)
             :vscroll (window-vscroll window t)
             :hscroll (window-hscroll window))))
   (get-buffer-window-list (current-buffer) nil t)))

(defun teams4e-calendar--restore-window-anchors (anchors)
  "Restore ANCHORS without stealing focus or recentering ordinary refreshes."
  (dolist (state anchors)
    (let ((window (plist-get state :window)))
      (when (and (window-live-p window) (eq (window-buffer window) (current-buffer)))
        (let ((position (teams4e-calendar--anchor-position (plist-get state :point)))
              (start (teams4e-calendar--anchor-position (plist-get state :start)))
              (row (plist-get state :row)))
          (set-window-start window start t)
          (set-window-point window position)
          (with-selected-window window
            ;; Keep an unchanged viewport exactly; compensate only for changed rows.
            (when (and (<= 0 row) (< row (window-body-height window))
                       (/= row (teams4e-calendar--screen-row window)))
              (goto-char position)
              (recenter row)))
          (set-window-hscroll window (plist-get state :hscroll))
          (set-window-vscroll window (plist-get state :vscroll) t))))))

(defun teams4e-calendar--compact-row (event day start end availability conflicts ongoing next)
  "Insert a single timeline row.  NEXT marks the next blocking appointment."
  (let* ((now (float-time))
         (elapsed (<= end now))
         (personal (teams4e--get event 'isOrganizer))
         (location (teams4e--dig event 'location 'displayName))
         (blocks (nth 2 availability))
         (unanswered (eq (teams4e-calendar--summary-group event) 'unanswered))
         (face (cond (elapsed 'shadow) ((not event) 'success)
                     (t (cadr availability))))
         (status (cond ((not event) (if elapsed "Past" "FREE"))
                       ((not blocks) (car availability))
                       ((equal (teams4e--get event 'showAs) "oof") "OOO")
                       (unanswered "Reply")
                       ((and personal (not (teams4e--get event 'attendees))) "Personal")
                       (t (teams4e-calendar--status event))))
         (time (if event (teams4e-calendar--time-label event day)
                 (format "%s - %s" (format-time-string "%H:%M" start)
                         (if (equal "00:00" (format-time-string "%H:%M" end))
                             "24:00" (format-time-string "%H:%M" end))))))
    (insert (propertize (cond ((and ongoing (or blocks (not event))) " NOW  ")
                              (next " NEXT ") (t "      "))
                        'face '(:inherit teams4e-calendar-busy :weight bold))
            (propertize (format "%-15s" time) 'face face)
            (propertize (format "%-13s " status)
                        'face (cond (elapsed 'shadow) (unanswered 'teams4e-calendar-conflict)
                                    ((and event blocks) 'shadow) (t face))))
    (when conflicts
      (insert (propertize (concat "[" (string-join conflicts ",") "] ")
                          'face 'teams4e-calendar-conflict)))
    (if event
        (progn
          (insert (propertize (teams4e-calendar--line (or (teams4e--get event 'subject) "(Untitled)"))
                              'face (cond ((or elapsed (not blocks)) 'shadow)
                                          ((or ongoing next) 'bold) (t 'default))))
          (when (and location (not (string-blank-p location))
                     (not (string-match-p "\\`\\(?:Microsoft \\)?Teams \\(?:Meeting\\|Call\\)\\'" location)))
            (insert (propertize (concat "   " (teams4e-calendar--line location)) 'face 'shadow))))
      (insert (propertize
               (concat (teams4e-calendar--duration-label (- end (if ongoing now start)))
                       (if ongoing " left" ""))
               'face face)))
    (insert "\n")))

(defun teams4e-calendar--header ()
  "Describe the selected day, server freshness and primary views."
  (concat " Calendar   "
          (format-time-string "%a %d %b"
                              (or (get-text-property (point) 'teams4e-calendar-day-time)
                                  teams4e-calendar--date))
          (cond (teams4e-calendar--loading "   Updating...")
                (teams4e-calendar--error "   Incomplete")
                (teams4e-calendar--loaded-at
                 (format-time-string "   Updated %H:%M" teams4e-calendar--loaded-at)))
          (unless (string-empty-p teams4e-calendar--filter) (concat "   /" teams4e-calendar--filter))
          (when teams4e-calendar--id (concat "   " teams4e-calendar--name))
          "     t Now    2/3 Days    7 Weekline    P Grid    i Invites    X Clashes    + New    ? More"))

(defun teams4e-calendar--render ()
  "Render the snapshot, preserving the selected occurrence and day."
  (let* ((inhibit-read-only t)
         (teams4e-calendar--parsed-times (make-hash-table :test #'eq))
         (anchor (teams4e-calendar--position-anchor (point)))
         (windows (teams4e-calendar--window-anchors))
         (range (teams4e-calendar--range))
         (day (car range))
         (loaded (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)))
    (erase-buffer)
    (setq header-line-format
          (list " Calendar | " teams4e-calendar--name " | "
                (symbol-name teams4e-calendar--view)
                (if teams4e-calendar-duration-scaled " | Duration-scaled" "")
                " | " '(:eval (format-time-string "%a %d %b" teams4e-calendar--date))
                (if teams4e-calendar--loading " | Loading..." "")
                (if teams4e-calendar--error " | Incomplete" "")
                (unless (string-empty-p teams4e-calendar--filter)
                  (concat " | " teams4e-calendar--filter))))
    (when teams4e-calendar--compact-p
      (setq header-line-format '(:eval (teams4e-calendar--header))))
    (insert (propertize
             (format "%s - %s  (%s)\n\n"
                     (format-time-string "%a %d %b %Y" day)
                     (format-time-string "%a %d %b %Y"
                                         (time-subtract (cadr range) (seconds-to-time 1)))
                     (format-time-string "%Z" day))
             'face 'bold))
    (when teams4e-calendar--error
      (insert (propertize (concat teams4e-calendar--error "\n\n") 'face 'warning)))
    (when (or (not teams4e-calendar--compact-p) teams4e-calendar--overview-visible)
      (teams4e-calendar-ui--insert-overview))
    (while (time-less-p day (cadr range))
      (let* ((day-start (point))
             (section (teams4e-calendar--day-key day))
             (day-key (format-time-string "%Y-%m-%d" day))
             (today (equal day-key (format-time-string "%Y-%m-%d")))
             (events (and loaded (teams4e-calendar--day-events day)))
             (gaps (teams4e-calendar--free-gaps day))
             (conflicts (teams4e-calendar--conflicts day))
             next-shown
             (rows (append
                    (mapcar (lambda (event)
                              (list (float-time (teams4e-calendar--time event 'start))
                                    (float-time (teams4e-calendar--time event 'end)) event))
                            events)
                    gaps)))
        (insert (propertize (concat (format-time-string "%A, %d %B" day)
                                    (if today "  TODAY" "")
                                    (if loaded
                                        (format "  |  %d event%s%s" (length events)
                                                (if (= (length events) 1) "" "s")
                                                (if teams4e-calendar--error " returned" ""))
                                      "  |  Not loaded")
                                    (if conflicts (format "  |  %d conflict%s" (length conflicts)
                                                          (if (= (length conflicts) 1) "" "s")) "")
                                    "\n")
                            'teams4e-calendar-item section
                            'face '(:inherit teams4e-calendar-busy :weight bold)))
        (when (and loaded (or rows (not teams4e-calendar--compact-p)))
          (unless teams4e-calendar--compact-p (teams4e-calendar--insert-day-map day conflicts))
          (teams4e-calendar--insert-day-summary day events gaps conflicts))
        (dolist (row (sort rows (lambda (a b) (< (car a) (car b)))))
          (pcase-let* ((`(,start-time ,end-time ,event) row)
                       (start (point))
                       (availability (if event (teams4e-calendar--availability event)
                                       '("Free" teams4e-calendar-free-slot nil)))
                       (face (nth 1 availability))
                       (conflict-labels (and event (teams4e-calendar--conflict-labels event conflicts)))
                       (location (teams4e--dig event 'location 'displayName))
                       (ongoing (and today (not (teams4e--get event 'isAllDay))
                                     (<= start-time (float-time))
                                     (< (float-time) end-time))))
            (if teams4e-calendar--compact-p
                (teams4e-calendar--compact-row
                 event day start-time end-time availability conflict-labels ongoing
                 (and today event (not next-shown) (nth 2 availability)
                      (not (teams4e--get event 'isAllDay))
                      (> start-time (float-time)) (setq next-shown t)))
              (insert (propertize
                     (format "%s %-15s "
                             (if ongoing ">" " ")
                             (if event (teams4e-calendar--time-label event day)
                               (format "%s - %s" (format-time-string "%H:%M" start-time)
                                       (format-time-string "%H:%M" end-time))))
                     'face face)
                    (propertize
                     (if event
                         (teams4e-calendar--line (or (teams4e--get event 'subject) "(Untitled event)"))
                       (format "[FREE] Free in this calendar (%d min)" (/ (- end-time start-time) 60)))
                     'face (if (nth 2 availability) 'bold face))
                    (if conflict-labels
                        (propertize (concat "  [" (string-join conflict-labels ", ") "]")
                                    'face 'teams4e-calendar-conflict)
                      "")
                    "\n"))
            (add-text-properties start (point)
                                 (list 'teams4e-calendar-row-start start-time
                                       'teams4e-calendar-row-end end-time
                                       'teams4e-calendar-all-day (teams4e--get event 'isAllDay)
                                       'teams4e-calendar-event-start (and event t)))
            (when (and event (not teams4e-calendar--compact-p))
              (insert "                  "
                      (propertize (car availability) 'face face)
                      (propertize
                       (concat " | "
                               (string-join
                                (delq nil (list (teams4e-calendar--status event)
                                                (and (not (string-empty-p (or location "")))
                                                     (teams4e-calendar--line location))
                                                (when (member (teams4e--get event 'type)
                                                              '("occurrence" "exception"))
                                                  "Recurring")))
                                " | ")
                               (when (and teams4e-calendar-duration-scaled
                                          (not (teams4e--get event 'isAllDay)))
                                 (format " | %d min this day"
                                         (ceiling (teams4e-calendar--duration-minutes
                                                   start-time end-time day)))))
                       'face 'shadow)
                      "\n"))
            (when (and teams4e-calendar-duration-scaled (not teams4e-calendar--compact-p)
                       (not (teams4e--get event 'isAllDay)))
              (let ((height (min 12 (max 2 (ceiling
                                            (/ (teams4e-calendar--duration-minutes
                                                start-time end-time day)
                                               (max 1 teams4e-calendar-minutes-per-row)))))))
                (dotimes (_ (max 0 (- height (if event 2 1))))
                  (insert (propertize "                  |\n" 'face face)))))
            (if event
              (add-text-properties start (point)
                                   (list 'teams4e-calendar-event (teams4e--get event 'id)
                                         'teams4e-calendar-item
                                         (list 'event section (teams4e--get event 'id))
                                         'mouse-face 'highlight))
              ;; Include the newline: :extend then paints the whole available band.
              (add-text-properties start (point)
                                   (list 'face (if (and teams4e-calendar--compact-p
                                                        (<= end-time (float-time)))
                                                   'shadow 'teams4e-calendar-free-slot)
                                         'teams4e-calendar-item
                                         (list 'slot section start-time end-time))))))
        (unless (or rows (and teams4e-calendar--compact-p loaded
                              (not teams4e-calendar--error) (string-empty-p teams4e-calendar--filter)))
          (insert (propertize
                   (cond ((not loaded) "  Not loaded\n")
                         (teams4e-calendar--error "  No events returned (incomplete)\n")
                         (t "  No matching events\n"))
                   'face 'shadow)))
        (insert "\n")
        (add-text-properties day-start (point)
                             (list 'teams4e-calendar-day day-key 'teams4e-calendar-day-time day
                                   'rear-nonsticky t)))
      (setq day (teams4e-calendar--midnight day 1)))
    (let ((position (teams4e-calendar--anchor-position anchor)))
      (teams4e-calendar--restore-window-anchors windows)
      (goto-char position))
    (when teams4e-calendar--focus
      (teams4e-calendar--focus-time teams4e-calendar--focus teams4e-calendar--focus-day-heading)
      (when (and loaded (not teams4e-calendar--loading))
        (setq teams4e-calendar--focus nil teams4e-calendar--focus-day-heading nil)))
    (run-hooks 'teams4e-calendar--after-render-hook)))

(defun teams4e-calendar--cancel (&optional for-write)
  "Cancel a range read.  FOR-WRITE keeps the selected event context valid."
  (unless for-write (cl-incf teams4e-calendar--generation))
  (setq teams4e-calendar--request-key nil teams4e-calendar--loading nil)
  (teams4e--cancel-process teams4e-calendar--request)
  (setq teams4e-calendar--request nil))

(defun teams4e-calendar--stop ()
  "Stop only this agenda's reads and clock."
  (when (timerp teams4e-calendar--timer) (cancel-timer teams4e-calendar--timer))
  (setq teams4e-calendar--timer nil)
  (teams4e-calendar--cancel))

(defun teams4e-calendar--due-p ()
  "Refresh on demand, with a cooldown even for failed requests."
  (and teams4e-calendar-refresh-interval teams4e-calendar--attempted-at
       (not teams4e-offline-mode) (not teams4e-calendar--loading)
       (not teams4e-calendar--pending-writes)
       (>= (- (float-time) (float-time teams4e-calendar--attempted-at))
           (max 60 teams4e-calendar-refresh-interval))))

(defun teams4e-calendar--tick (owner)
  "Update time labels and stale data only for a visible OWNER or planning view."
  (when (and (buffer-live-p owner) (not (active-minibuffer-window))
             (or (get-buffer-window owner 'visible)
                 (seq-some (lambda (window)
                             (with-current-buffer (window-buffer window)
                               (and (derived-mode-p 'teams4e-calendar-plan-mode)
                                    (eq teams4e-calendar--owner owner))))
                           (window-list nil 'nomini))))
    (with-current-buffer owner
      (when (and (derived-mode-p 'teams4e-calendar-mode)
                 (not (or teams4e-calendar--loading (use-region-p))))
        (cond ((teams4e-calendar--due-p) (teams4e-calendar-refresh t))
              ((and teams4e-calendar--compact-p teams4e-calendar--loaded-at
                    (let ((range (teams4e-calendar--range)) (now (current-time)))
                      (and (not (time-less-p now (car range))) (time-less-p now (cadr range)))))
               (teams4e-calendar--render)))))))

(defun teams4e-calendar--snapshot (key events)
  "Retain full invitation bodies only for unchanged versions in KEY."
  (if (not (equal key teams4e-calendar--loaded-key)) events
    (let ((bodies (make-hash-table :test #'equal)))
      (dolist (event teams4e-calendar--events)
        (when-let ((version (teams4e--get event 'changeKey))
                   (body (assq 'body event)))
          (puthash (cons (teams4e--get event 'id) version) body bodies)))
      (mapcar
       (lambda (event)
         (let ((body (gethash (cons (teams4e--get event 'id) (teams4e--get event 'changeKey))
                              bodies)))
           (if (and body (not (assq 'body event))) (cons body event) event)))
       events))))

(defun teams4e-calendar--fetch-range (args success failure)
  "Handle local launch failures like asynchronous range failures."
  (condition-case err
      (teams4e--run-json args success failure)
    (error
     ;; A synchronous callback may itself signal after it cleared loading.
     (unless teams4e-calendar--loading (signal (car err) (cdr err)))
     (funcall failure "launch" (error-message-string err))
     nil)))

(defun teams4e-calendar-refresh (&optional background)
  "Fetch the displayed range only.  BACKGROUND keeps the last view on screen."
  (interactive)
  (teams4e--require-online)
  (when (and teams4e-calendar--pending-writes
             (equal (teams4e-calendar--key) teams4e-calendar--loaded-key))
    (user-error "A calendar change is still being saved; refresh after confirmation"))
  (teams4e-calendar--cancel)
  ;; Roll a previous day's live agenda forward, never an explicitly browsed date.
  (when (and background teams4e-calendar--loaded-at
             (eq teams4e-calendar--view 'week)
             (eq teams4e-calendar-week-start 'selected-day)
             (equal teams4e-calendar--week-anchor
                    (teams4e-calendar--midnight teams4e-calendar--loaded-at))
             (equal teams4e-calendar--week-anchor (teams4e-calendar--midnight teams4e-calendar--date))
             (not (equal teams4e-calendar--week-anchor (teams4e-calendar--midnight (current-time)))))
    (setq teams4e-calendar--week-anchor nil teams4e-calendar--date (current-time)
          teams4e-calendar--focus teams4e-calendar--date))
  (when (eq teams4e-calendar--view 'week)
    (setq teams4e-calendar--week-anchor (car (teams4e-calendar--range))))
  (let* ((buffer (current-buffer))
         (generation teams4e-calendar--generation)
         (key (teams4e-calendar--key))
         (args (append (list "teams" "calendar" "view"
                             "--start" (nth 1 key) "--end" (nth 2 key))
                       (when (car key) (list "--calendarId" (car key))))))
    (setq teams4e-calendar--loading t
          teams4e-calendar--request-key key
          teams4e-calendar--attempted-at (current-time))
    (if (and background (equal key teams4e-calendar--loaded-key))
        (force-mode-line-update)
      (teams4e-calendar--render))
    (setq teams4e-calendar--request
          (teams4e-calendar--fetch-range
           args
           (lambda (payload)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (when (and (= generation teams4e-calendar--generation)
                            (equal key teams4e-calendar--request-key))
                   (let ((complete (eq t (teams4e--get payload 'complete))))
                     ;; A failed second page must not erase the rest of a known week.
                     (when (or complete (not (equal key teams4e-calendar--loaded-key))
                               (null teams4e-calendar--events))
                       (setq teams4e-calendar--events
                             (teams4e-calendar--snapshot key (teams4e--get payload 'events))))
                     (setq teams4e-calendar--loaded-at (when complete (current-time))
                           teams4e-calendar--loaded-key key
                           teams4e-calendar--request nil teams4e-calendar--request-key nil
                           teams4e-calendar--loading nil
                           teams4e-calendar--error
                           (unless complete
                             (concat "Incomplete calendar; events may be stale. "
                                     (or (teams4e--get payload 'error) "Refresh with g.")))))
                   (teams4e-calendar--render)
                   (teams4e-calendar--refresh-reader buffer t)))))
           (lambda (status detail)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (when (and (= generation teams4e-calendar--generation)
                            (equal key teams4e-calendar--request-key))
                   (setq teams4e-calendar--request nil teams4e-calendar--request-key nil
                         teams4e-calendar--loading nil
                         teams4e-calendar--error
                         (format "Calendar unavailable: %s" (or detail status "request failed")))
                   (teams4e-calendar--render)
                   (teams4e--report-error args status detail background)))))))))

(defun teams4e-calendar--show-range ()
  "Reuse the loaded range or request the newly selected one."
  (when (eq teams4e-calendar--view 'week)
    (setq teams4e-calendar--week-anchor (car (teams4e-calendar--range))))
  (let ((key (teams4e-calendar--key)))
    (cond
     ((and teams4e-calendar--loading (equal key teams4e-calendar--request-key))
      (teams4e-calendar--render))
     ((equal key teams4e-calendar--loaded-key)
      (when teams4e-calendar--loading (teams4e-calendar--cancel))
      (teams4e-calendar--render))
     (t (teams4e-calendar-refresh)))))

(defun teams4e-calendar-set-view (view)
  "Display a day, week or month agenda VIEW."
  (interactive (list (intern (completing-read "Calendar view: " '("day" "week" "month") nil t))))
  (setq teams4e-calendar--view view
        teams4e-calendar--week-anchor nil
        teams4e-calendar--focus teams4e-calendar--date
        teams4e-calendar--focus-day-heading nil)
  (teams4e-calendar--show-range))

(defun teams4e-calendar-day ()
  "Display the day agenda."
  (interactive) (teams4e-calendar-set-view 'day))
(defun teams4e-calendar-week ()
  "Display seven days from the selected date, unless configured otherwise."
  (interactive) (teams4e-calendar-set-view 'week))
(defun teams4e-calendar-month ()
  "Display the month agenda."
  (interactive) (teams4e-calendar-set-view 'month))

(defun teams4e-calendar-next-period (&optional count)
  "Move COUNT periods forward without changing the view."
  (interactive "p")
  (let* ((count (or count 1))
         (date (car (teams4e-calendar--range)))
         (parts (decode-time date)))
    (setq teams4e-calendar--date
          (pcase teams4e-calendar--view
            ('month (encode-time 0 0 0 1 (+ count (nth 4 parts)) (nth 5 parts)))
            ('day (teams4e-calendar--midnight date count))
            (_ (teams4e-calendar--midnight date (* 7 count))))))
  (setq teams4e-calendar--focus teams4e-calendar--date
        teams4e-calendar--focus-day-heading nil)
  (teams4e-calendar--show-range))

(defun teams4e-calendar-previous-period (&optional count)
  "Move COUNT periods backward."
  (interactive "p")
  (teams4e-calendar-next-period (- (or count 1))))

(defun teams4e-calendar-today ()
  "Center on now or the nearest timed row in today's agenda."
  (interactive)
  (setq teams4e-calendar--date (current-time)
        teams4e-calendar--week-anchor nil
        teams4e-calendar--focus teams4e-calendar--date
        teams4e-calendar--focus-day-heading nil)
  (teams4e-calendar--show-range))

(defun teams4e-calendar-next-slot ()
  "Center on the ongoing or next timed slot, never an ended event.
After today's last slot, visit tomorrow.  Without today's snapshot, after
working hours start on tomorrow instead.  Empty days land on their heading."
  (interactive)
  (let* ((now (current-time))
         (target
          (let ((teams4e-calendar--date now))
            (if (if (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
                    (or (seq-some
                         (lambda (event)
                           (and (not (teams4e--get event 'isAllDay))
                                (time-less-p now (teams4e-calendar--time event 'end))))
                         (teams4e-calendar--day-events (teams4e-calendar--midnight now)))
                        (seq-some (lambda (gap) (> (cadr gap) (float-time now)))
                                  (teams4e-calendar--free-gaps (teams4e-calendar--midnight now))))
                  (< (nth 2 (decode-time now)) (cdr teams4e-calendar-work-hours)))
                now
              (teams4e-calendar--midnight now 1)))))
    (setq teams4e-calendar--date target
          teams4e-calendar--focus target
          teams4e-calendar--focus-day-heading 'upcoming)
    (teams4e-calendar--show-range)))

(defun teams4e-calendar-goto-date ()
  "Choose a date with Org's calendar date reader."
  (interactive)
  (setq teams4e-calendar--date (org-read-date nil t nil "Calendar date: ")
        teams4e-calendar--week-anchor nil
        teams4e-calendar--focus teams4e-calendar--date
        teams4e-calendar--focus-day-heading nil)
  (teams4e-calendar--show-range))

(defun teams4e-calendar-filter (text)
  "Filter the loaded view by literal TEXT; an empty string clears it."
  (interactive (list (read-string "Calendar filter (empty clears): " teams4e-calendar--filter)))
  (setq teams4e-calendar--filter text)
  (teams4e-calendar--render))

(defun teams4e-calendar-toggle-declined ()
  "Toggle cancelled and declined events without making a request."
  (interactive)
  (setq teams4e-calendar--show-declined (not teams4e-calendar--show-declined))
  (teams4e-calendar--render))

(defun teams4e-calendar-next-day (&optional count)
  "Move COUNT local days, reusing the snapshot while inside its range."
  (interactive "p")
  (let ((date (or (get-text-property (point) 'teams4e-calendar-day-time)
                  teams4e-calendar--date)))
    (setq teams4e-calendar--date (teams4e-calendar--midnight date (or count 1))
          teams4e-calendar--focus teams4e-calendar--date
          teams4e-calendar--focus-day-heading t)
    (if (and (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
             (not teams4e-calendar--loading))
        (progn
          (teams4e-calendar--focus-time teams4e-calendar--date t)
          (setq teams4e-calendar--focus nil teams4e-calendar--focus-day-heading nil))
      (teams4e-calendar--show-range))))

(defun teams4e-calendar-previous-day (&optional count)
  "Move COUNT days backward."
  (interactive "p")
  (teams4e-calendar-next-day (- (or count 1))))

(defun teams4e-calendar-next-event (&optional backward)
  "Move to the next agenda item, or previous with BACKWARD.
Within summaries visit headings, free-time summaries and entries.  Within
the timeline move between event titles, skipping gaps and metadata.
Stay put at the boundary."
  (interactive)
  (setq teams4e-calendar--focus nil teams4e-calendar--focus-day-heading nil)
  (let* ((step (if backward -1 1))
         (original (point))
         (item (get-text-property original 'teams4e-calendar-item))
         (summary (or (get-text-property original 'teams4e-calendar-summary)
                      (memq (car-safe item) '(day day-map overview overview-day))))
         found)
    (forward-line step)
    (while (and (not found) (not (if backward (bobp) (eobp))))
      (let ((candidate (get-text-property (point) 'teams4e-calendar-item)))
        (when (and candidate (not (equal item candidate))
                   (not (equal candidate (get-text-property (1- (point)) 'teams4e-calendar-item)))
                   (cond (summary (or teams4e-calendar--compact-p
                                      (not (eq (car-safe candidate) 'slot))))
                         (teams4e-calendar--compact-p
                          (memq (car-safe candidate) '(event slot)))
                         (t (eq (car-safe candidate) 'event))))
          (setq found (point))))
      (unless found (forward-line step)))
    (goto-char (or found original))
    (when-let ((date (and found (get-text-property found 'teams4e-calendar-day-time))))
      (setq teams4e-calendar--date date))))

(defun teams4e-calendar-previous-event ()
  "Move to the previous agenda item, respecting summary context."
  (interactive)
  (teams4e-calendar-next-event t))

(defun teams4e-calendar--action-context ()
  "Resolve an explicit action, disambiguating a multi-meeting cell once."
  (let ((teams4e-calendar--event-id
         (or teams4e-calendar--event-id
             (and (derived-mode-p 'teams4e-calendar-plan-mode)
                  (teams4e-calendar-plan--choose-id)))))
    (teams4e-calendar--context)))

(defun teams4e-calendar--context ()
  "Return (OWNER EVENT) for the current row or detail buffer without prompting."
  (let* ((owner (or teams4e-calendar--owner (current-buffer)))
         (id (or teams4e-calendar--event-id
                 (get-text-property (point) 'teams4e-calendar-event))))
    (unless (and id (buffer-live-p owner)) (user-error "No calendar event here"))
    (with-current-buffer owner
      (unless (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
        (user-error "This calendar range is not loaded yet"))
      (list owner (or (seq-find (lambda (event) (equal id (teams4e--get event 'id)))
                               teams4e-calendar--events)
                      (user-error "This event is no longer in the loaded range"))))))

(defun teams4e-calendar--replace-event (event)
  "Merge updated EVENT into the current canonical snapshot by ID."
  (let ((old (seq-find (lambda (item) (equal (teams4e--get item 'id)
                                           (teams4e--get event 'id)))
                       teams4e-calendar--events)))
    (when old
      (let ((merged (copy-tree old)))
        (dolist (pair event)
          (setf (alist-get (car pair) merged) (cdr pair)))
        (setq teams4e-calendar--events
              (mapcar (lambda (item) (if (eq item old) merged item))
                      teams4e-calendar--events))))))

(defun teams4e-calendar-toggle-guests ()
  "Show or hide responses and addresses in the invitation reader."
  (interactive)
  (setq teams4e-calendar--guests-open (not teams4e-calendar--guests-open))
  (teams4e-calendar--render-detail)
  (when-let ((position (text-property-any (point-min) (point-max) 'teams4e-guest-section t)))
    (goto-char position)))

(defun teams4e-calendar--insert-guests (guests)
  "Keep a long attendee list from pushing the agenda off screen."
  (when guests
    (let* ((names (cl-loop for guest in (append guests nil)
                           collect (or (teams4e--dig guest 'emailAddress 'name)
                                       (teams4e--dig guest 'emailAddress 'address) "?")))
           (n (length names)))
      (insert-text-button (format "%s %d participant%s" (if teams4e-calendar--guests-open "[-]" "[+]")
                                  n (if (= n 1) "" "s"))
                          'teams4e-guest-section t 'follow-link t
                          'action (lambda (_) (teams4e-calendar-toggle-guests)))
      (unless teams4e-calendar--guests-open
        (insert "   " (truncate-string-to-width
                       (string-join (seq-take names 3) ", ") 55 0 nil "...")
                (if (> n 3) (format "  +%d" (- n 3)) "")))
      (insert "\n")
      (when teams4e-calendar--guests-open
        (cl-mapc
         (lambda (guest name)
           (let ((start (point))
                 (mail (teams4e--dig guest 'emailAddress 'address))
                 (response (teams4e--dig guest 'status 'response)))
             (insert (propertize (format "  %-13s"
                                         (pcase response
                                           ("accepted" "Accepted") ("tentativelyAccepted" "Tentative")
                                           ("declined" "Declined") ("organizer" "Organizer")
                                           (_ "No reply")))
                                 'face (if (equal response "accepted") 'teams4e-calendar-opening 'shadow))
                     name (if (equal (teams4e--get guest 'type) "optional") " (optional)" ""))
             (when (and mail (not (equal mail name))) (insert (propertize (format "  <%s>" mail) 'face 'shadow)))
             (when (and mail (not (equal (teams4e--get guest 'type) "resource")))
               (put-text-property start (point) 'teams4e-guest-address mail))
             (insert "\n")))
         (append guests nil) names)))))

(defun teams4e-calendar--render-detail ()
  "Render the selected event from its owning calendar buffer."
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--context))
               (inhibit-read-only t)
               (start (teams4e-calendar--time event 'start))
               (end (teams4e-calendar--time event 'end))
               (organizer (teams4e--dig event 'organizer 'emailAddress 'name))
               (location (teams4e--dig event 'location 'displayName))
               (availability (teams4e-calendar--availability event)))
    (erase-buffer)
    (setq header-line-format " Invitation    a Actions    p People    a V Call    C Capture    q Back")
    (insert (propertize (teams4e-calendar--line (teams4e--get event 'subject))
                        'face '(:inherit bold :height 1.15)) "\n")
    (when (and start end)
      (insert (format-time-string "%a %d %b %Y   %H:%M" start)
              (format-time-string (if (equal (format-time-string "%F" start)
                                             (format-time-string "%F" end))
                                      " - %H:%M %Z" " - %a %d %b %Y %H:%M %Z") end)
              (if (teams4e--get event 'isAllDay) "   All day (end exclusive)" "")
              (if (teams4e--get event 'seriesMasterId) "   Recurring" "") "\n"))
    (insert (propertize (teams4e-calendar--status event) 'face 'bold)
            "   " (propertize (car availability) 'face (cadr availability))
            (if organizer (concat "   " (teams4e-calendar--line organizer)) "")
            (if (and location (not (string-blank-p location)))
                (concat "   " (teams4e-calendar--line location)) "") "\n\n")
    (cl-labels ((action (label command)
                  (insert-text-button label 'follow-link t 'action (lambda (_) (funcall command)))
                  (insert "   ")))
      (unless (teams4e--get event 'isCancelled)
        (when (and (not (teams4e--get event 'isOrganizer)) (teams4e--get event 'attendees))
          (action "Accept" (lambda () (teams4e-calendar-respond "accepted")))
          (action "Tentative" (lambda () (teams4e-calendar-respond "tentativelyAccepted")))
          (action "Decline" (lambda () (teams4e-calendar-respond "declined")))
          (when (teams4e-calendar--can-follow-p event)
            (action "Follow in Outlook" #'teams4e-calendar-follow-in-outlook))
          (insert "\n"))
        (when (or (teams4e--dig event 'onlineMeeting 'joinUrl) (teams4e--get event 'onlineMeetingUrl))
          (action "Join meeting" #'teams4e-calendar-join))
        (when (teams4e-calendar--chat-id event)
          (action "Teams chat" #'teams4e-calendar-open-chat))
        (unless (teams4e--get event 'isAllDay)
          (action (if (teams4e--get event 'isOrganizer) "Reschedule" "Propose time")
                  #'teams4e-calendar-availability))
        (when (teams4e-calendar--editable-p event) (action "Edit" #'teams4e-calendar-edit)))
      (action "Actions" #'teams4e-calendar-event-actions))
    (insert "\n")
    (teams4e-calendar--insert-guests (teams4e--get event 'attendees))
    (insert "\n")
    (teams4e-calendar--insert-event-conflicts owner event)
    (let ((body (teams4e--dig event 'body 'content)))
      (if (and body (equal (downcase (or (teams4e--dig event 'body 'contentType) "")) "html")
               (fboundp 'libxml-parse-html-region))
          (let ((dom (with-temp-buffer
                       (insert body) (libxml-parse-html-region (point-min) (point-max))))
                (shr-inhibit-images t) (shr-use-fonts nil))
            (shr-insert-document dom))
        (insert (or body (teams4e--get event 'bodyPreview) ""))))
    (goto-char (point-min))))

(defun teams4e-calendar--refresh-reader (owner &optional fetch-missing)
  "Redraw the singleton reader when it refers to OWNER's current snapshot."
  (when-let ((reader (get-buffer teams4e-calendar--detail-name)))
    (with-current-buffer reader
      (when (eq teams4e-calendar--owner owner)
        (if-let ((event (ignore-errors (cadr (teams4e-calendar--context)))))
            (let ((position (point)) (windows (get-buffer-window-list reader nil t)))
              (let ((starts (mapcar #'window-start windows)))
                (teams4e-calendar--render-detail)
                (goto-char (min position (point-max)))
                (cl-mapc (lambda (window start)
                           (set-window-start window (min start (point-max)) t))
                         windows starts))
              (when (and fetch-missing (get-buffer-window reader 'visible)
                         (not (or teams4e-offline-mode (assq 'body event)
                                  (buffer-local-value 'teams4e-calendar--error owner))))
                (teams4e-calendar-refresh-invitation)))
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert "This event is no longer in the current calendar range.\n")))))))

(defun teams4e-calendar-open-event ()
  "Open the singleton event reader; fetch its full body only on demand."
  (interactive)
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--context))
               (id (teams4e--get event 'id))
               (buffer (get-buffer-create teams4e-calendar--detail-name)))
    (with-current-buffer buffer
      (teams4e-calendar-event-mode)
      (setq teams4e-calendar--owner owner teams4e-calendar--event-id id)
      (teams4e-calendar--render-detail))
    (pop-to-buffer buffer '((display-buffer-reuse-window display-buffer-below-selected)))
    (unless (or (assq 'body event) teams4e-offline-mode)
      (with-current-buffer buffer (teams4e-calendar-refresh-invitation)))))

(defun teams4e-calendar-refresh-invitation ()
  "Reload the current invitation without loading the rest of the calendar."
  (interactive)
  (teams4e--require-online)
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--context))
               (id (teams4e--get event 'id))
               (generation (buffer-local-value 'teams4e-calendar--generation owner)))
    (when (member id (buffer-local-value 'teams4e-calendar--pending-writes owner))
      (user-error "This invitation is still being updated"))
    (teams4e--run-json
     (list "teams" "calendar" "event" "get" "--eventId" id)
     (lambda (payload)
       (when (and (buffer-live-p owner) (equal id (teams4e--get payload 'id)))
         (with-current-buffer owner
           ;; A late read cannot overwrite an intervening RSVP or edit.
           (when (and (= generation teams4e-calendar--generation)
                      (memq event teams4e-calendar--events)
                      (not (member id teams4e-calendar--pending-writes)))
             (teams4e-calendar--replace-event payload)
             (unless (equal (teams4e--get event 'changeKey) (teams4e--get payload 'changeKey))
               (teams4e-calendar--render))
             (when-let ((reader (get-buffer teams4e-calendar--detail-name)))
               (when (equal id (buffer-local-value 'teams4e-calendar--event-id reader))
                 (teams4e-calendar--refresh-reader owner)))))))
     (lambda (_status detail)
       (message "Calendar details unavailable: %s" (or detail "request failed"))))))

(defcustom teams4e-calendar-outlook-app-function #'teams4e-calendar--mac-outlook
  "Function to open the desktop Outlook app.
Called with the selected Graph event, or nil when no event is selected."
  :type 'function
  :group 'teams4e-calendar)

(defconst teams4e-calendar--outlook-script
  "function run(args) {
  var app = Application('com.microsoft.Outlook');
  app.activate();
  var matches = app.calendarEvents.whose({subject: args[2]})().filter(function (ev) {
    return ev.startTime().getTime() === Number(args[0]) &&
           ev.endTime().getTime() === Number(args[1]) && ev.subject() === args[2];
  });
  if (matches.length !== 1) throw Error('No unique Outlook event');
  app.open(matches[0]);
}"
  "Look up an existing Outlook item.  Event data is argv, never executable code.")

(defun teams4e-calendar--mac-outlook (event)
  "Open Outlook and try to display EVENT without importing a calendar file."
  (unless (eq system-type 'darwin)
    (user-error "Set teams4e-calendar-outlook-app-function for this OS, or use O for web"))
  (let ((start (teams4e-calendar--time event 'start))
        (end (teams4e-calendar--time event 'end))
        (subject (teams4e--get event 'subject)))
    (teams4e--open-with-command "com.microsoft.Outlook" '("/usr/bin/open" "-b") "Outlook app")
    (cond
     ((and start end (stringp subject) (not (string-empty-p subject)))
      (make-process
       :name "teams4e-outlook-event" :buffer nil :noquery t
       :command (list "/usr/bin/osascript" "-l" "JavaScript" "-e"
                      teams4e-calendar--outlook-script
                      (format-time-string "%s%3N" start) (format-time-string "%s%3N" end)
                      subject)
       :sentinel
       (lambda (proc _)
         (when (and (memq (process-status proc) '(exit signal))
                    (not (zerop (process-exit-status proc))))
           (message "Could not select the event in Outlook. Use O for the web invitation")))))
     (event (message "No exact Outlook lookup available. Use O for the web invitation")))))

(defun teams4e-calendar--outlook-target ()
  "Open the whole calendar only if there is no event at point."
  (when (or teams4e-calendar--event-id (get-text-property (point) 'teams4e-calendar-event)
            (get-text-property (point) 'teams4e-calendar-plan-ids))
    (cadr (teams4e-calendar--action-context))))

(defun teams4e-calendar-open-outlook (&optional event)
  "Open EVENT or the selected invitation in the desktop Outlook app."
  (interactive)
  (funcall teams4e-calendar-outlook-app-function (or event (teams4e-calendar--outlook-target))))

(defun teams4e-calendar-open-outlook-web (&optional event)
  "Open EVENT or the selected invitation in Outlook on the web."
  (interactive)
  (let ((event (or event (teams4e-calendar--outlook-target))))
    (teams4e--open-url-in-browser
     (or (teams4e--get event 'webLink) teams4e-calendar-outlook-url))))

(defun teams4e-calendar--follow-url (event)
  "Return EVENT's verified Outlook web link, never an RSVP-action URL.
Convert only Microsoft's documented legacy OWA format to its modern item URL."
  (let* ((link (teams4e--get event 'webLink))
         (url (and (stringp link) (url-generic-parse-url link)))
         (host (and url (downcase (or (url-host url) "")))))
    (unless (and url (equal (url-type url) "https")
                 (member host '("outlook.office.com" "outlook.office365.com" "outlook.live.com"))
                 (not (url-user url)) (not (url-password url)))
      (user-error "This invitation has no supported HTTPS Outlook webLink"))
    (pcase-let ((`(,path . ,query) (url-path-and-query url)))
      (let ((id (and query (cadr (assoc "itemid" (url-parse-query-string query))))))
        (if (and (member host '("outlook.office365.com" "outlook.live.com"))
                 (equal path "/owa/") (stringp id) (not (string-empty-p id)))
            (concat "https://" host "/calendar/item/" (url-hexify-string id))
          link)))))

(defun teams4e-calendar--can-follow-p (event)
  "Whether EVENT can be opened in Outlook to choose Follow."
  (and (not (teams4e--get event 'isOrganizer))
       (not (teams4e--get event 'isCancelled))
       (condition-case nil (teams4e-calendar--follow-url event) (user-error nil))))

(defun teams4e-calendar-follow-in-outlook ()
  "Open this invitation for Follow in Outlook; the user must choose Follow there.
No RSVP is sent or inferred.  Background opening is browser-dependent."
  (interactive)
  (let* ((event (cadr (teams4e-calendar--action-context)))
         (url (teams4e-calendar--follow-url event))
         (command
          (if (eq teams4e-calendar-follow-browser-command 'auto)
              (if (eq system-type 'darwin)
                  (if (and teams4e-browser-command
                           (equal (file-name-nondirectory (car teams4e-browser-command)) "open"))
                      (append teams4e-browser-command '("-g"))
                    '("/usr/bin/open" "-g"))
                teams4e-browser-command)
            teams4e-calendar-follow-browser-command)))
    (when (or (teams4e--get event 'isOrganizer) (teams4e--get event 'isCancelled))
      (user-error "Follow is for received, non-cancelled invitations"))
    (teams4e--open-with-command url command "Outlook invitation")
    (message "Opening invitation in Outlook. Click Follow there; Teams4e sent no RSVP.")))

(defun teams4e-calendar--chat-id (event)
  "Extract the exact, case-sensitive Teams thread ID from EVENT's join URL.
Short meeting links without a thread ID cannot be resolved locally."
  (let* ((url (or (teams4e--dig event 'onlineMeeting 'joinUrl)
                  (teams4e--get event 'onlineMeetingUrl)))
         (path (and url (url-unhex-string (url-filename (url-generic-parse-url url)))))
         (case-fold-search nil))
    (when (and path
               (string-match "/\\(19:meeting_[^/?#]+@thread\\.[[:alnum:]]+\\)\\(?:/\\|\\'\\)"
                             path))
      (match-string 1 path))))

(defun teams4e-calendar-open-chat ()
  "Open this invitation's real Teams chat without enumerating recent chats."
  (interactive)
  (teams4e--require-online)
  (let* ((event (cadr (teams4e-calendar--action-context)))
         (id (teams4e-calendar--chat-id event)))
    (unless id
      (user-error "This invitation has no resolvable Teams thread link; use v to join or o for Outlook"))
    (teams4e--run-json
     (list "teams" "chat" "get" "--chatId" id)
     (lambda (chat) (teams4e-open-chat chat)))))

(defun teams4e-calendar-call-person ()
  "Call a single guest or the organizer instead of joining the meeting."
  (interactive)
  (teams4e-people-call-invite (cadr (teams4e-calendar--action-context))))

(defun teams4e-calendar-join ()
  "Join the selected event, if it has an online meeting URL."
  (interactive)
  (let* ((event (cadr (teams4e-calendar--action-context)))
         (url (or (teams4e--dig event 'onlineMeeting 'joinUrl)
                  (teams4e--get event 'onlineMeetingUrl))))
    (unless url (user-error "This event has no online meeting link"))
    (teams4e--join-url url)))

(defun teams4e-calendar--read-response (event)
  "Choose an RSVP or the Outlook handoff for EVENT."
  (let* ((follow (teams4e-calendar--can-follow-p event))
         (choices (append '(("Accept" . "accepted")
                            ("Tentative" . "tentativelyAccepted")
                            ("Decline" . "declined"))
                          (when follow '(("Follow" . "follow")))))
         (choice (completing-read (if follow "Response (Follow opens Outlook): " "Response: ")
                                  choices nil t)))
    (or (cdr (assoc choice choices)) (user-error "Choose a response"))))

(defun teams4e-calendar--write (owner id args success &optional failure)
  "Run one reviewed write to ID without racing an automatic refresh for OWNER."
  (when (buffer-live-p owner)
    (with-current-buffer owner
      (when (member id teams4e-calendar--pending-writes)
        (user-error "An update is already pending for this event"))
      (when (and teams4e-calendar--loading
                 (equal teams4e-calendar--request-key teams4e-calendar--loaded-key))
        ;; A list read started before this write could restore the old RSVP.
        (teams4e-calendar--cancel t)
        (teams4e-calendar--render))
      (push id teams4e-calendar--pending-writes)))
  (cl-labels ((finish ()
                (when (buffer-live-p owner)
                  (with-current-buffer owner
                    (setq teams4e-calendar--pending-writes
                          (delete id teams4e-calendar--pending-writes))))))
    (condition-case err
        (teams4e--run-json
         args (lambda (result) (finish) (funcall success result))
         (lambda (status detail)
           (finish)
           (if failure (funcall failure status detail)
             (teams4e--report-error args status detail))))
      (error (finish) (signal (car err) (cdr err))))))

(defun teams4e-calendar-respond (&optional response)
  "Respond to the selected event, prompting when RESPONSE is nil.
Accepting without a note sends no notification to the organizer.
Follow opens Outlook for manual completion and never sends an RSVP."
  (interactive)
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--context))
               (generation (buffer-local-value 'teams4e-calendar--generation owner)))
    (when (or (teams4e--get event 'isOrganizer) (teams4e--get event 'isCancelled)
              (null (teams4e--get event 'attendees)))
      (user-error "This event cannot be answered as an invitation"))
    (setq response (or response (teams4e-calendar--read-response event)))
    (unless (and (buffer-live-p owner)
                 (= generation (buffer-local-value 'teams4e-calendar--generation owner))
                 (equal (teams4e--get event 'id)
                        (teams4e--get (cadr (teams4e-calendar--context)) 'id)))
      (user-error "Calendar context changed; reopen the response picker"))
    (pcase response
      ("follow" (teams4e-calendar-follow-in-outlook))
      ((or "accepted" "tentativelyAccepted" "declined")
       (teams4e--require-online)
       (let ((comment (read-string (if (equal response "accepted")
                                       "Note (empty: accept without notifying): "
                                     "Note to organizer: "))))
         (unless (and (buffer-live-p owner)
                      (= generation (buffer-local-value 'teams4e-calendar--generation owner))
                      (equal (list owner event) (teams4e-calendar--context)))
           (user-error "Invitation changed; review it before responding"))
         (teams4e-calendar--write
          owner (teams4e--get event 'id)
          (list "teams" "meeting" "respond" "--eventId" (teams4e--get event 'id)
                "--response" response "--comment" comment)
          (lambda (payload)
            (when (and (buffer-live-p owner)
                       (= generation (buffer-local-value 'teams4e-calendar--generation owner)))
              (with-current-buffer owner
                (teams4e-calendar--replace-event (teams4e--get payload 'event))
                (teams4e-calendar--render))
              (teams4e-calendar--refresh-reader owner))
            (message "Calendar response saved: %s" response)))))
      (_ (user-error "Unknown calendar response")))))

(defun teams4e-calendar--editable-p (event)
  "Only edit versioned, timed events you own, never a whole series."
  (let ((id (teams4e--get event 'id)))
    (and id (teams4e--get event 'changeKey) (eq t (teams4e--get event 'isOrganizer))
         (not (or (teams4e--get event 'isCancelled) (teams4e--get event 'isAllDay)))
         (member (teams4e--get event 'type) '("singleInstance" "occurrence" "exception"))
         (not (equal id (teams4e--get event 'seriesMasterId))))))

(defun teams4e-calendar--personal-p (event)
  (and (teams4e-calendar--editable-p event)
       (assq 'attendees event) (not (teams4e--get event 'attendees))))

(defun teams4e-calendar-delete-appointment ()
  "Delete one appointment after confirmation. Never cancel a meeting here."
  (interactive)
  (teams4e--require-online)
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--context))
               (id (teams4e--get event 'id)))
    (unless (teams4e-calendar--personal-p event)
      (user-error "Select a personal appointment with no guests"))
    (when (yes-or-no-p
           (format "Delete only this appointment: %s (%s)? "
                   (teams4e-calendar--line (teams4e--get event 'subject))
                   (format-time-string "%a %d %b %Y %H:%M" (teams4e-calendar--time event 'start))))
      (unless (equal (list owner event) (teams4e-calendar--context))
        (user-error "Calendar changed; check the appointment again"))
      (teams4e-calendar--write
       owner id
       (list "teams" "calendar" "event" "delete" "--eventId" id
             "--changeKey" (teams4e--get event 'changeKey))
       (lambda (payload)
         (if (and (equal (teams4e--get payload 'eventId) id)
                  (equal (teams4e--get payload 'status) "deleted"))
             (progn
               (when (buffer-live-p owner)
                 (with-current-buffer owner
                   (setq teams4e-calendar--events
                         (seq-remove (lambda (item) (equal (teams4e--get item 'id) id))
                                     teams4e-calendar--events))
                   (teams4e-calendar--render))
                 (teams4e-calendar--refresh-reader owner))
               (message "Appointment removed"))
           (message "Removal not confirmed; refresh the calendar")))))))

(defvar teams4e-calendar--cancelling (make-hash-table :test #'equal)
  "Event IDs awaiting a cancellation response, shared by agenda and reader.")

(defun teams4e-calendar--can-cancel-p (event)
  "Whether EVENT is one active invitation we organized, never a series."
  (let ((id (teams4e--get event 'id)))
    (and (stringp id) (not (string-empty-p id))
         (eq t (teams4e--get event 'isOrganizer))
         (not (teams4e--get event 'isCancelled))
         (teams4e--get event 'attendees)
         (member (teams4e--get event 'type) '("singleInstance" "occurrence" "exception"))
         (not (equal id (teams4e--get event 'seriesMasterId))))))

(defun teams4e-calendar-cancel-meeting ()
  "Confirm cancellation of one organized meeting and notify attendees."
  (interactive)
  (teams4e--require-online)
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--context))
               (id (teams4e--get event 'id))
               (generation (buffer-local-value 'teams4e-calendar--generation owner)))
    (unless (teams4e-calendar--can-cancel-p event)
      (user-error "Select an active meeting you organized, not a whole series"))
    (when (gethash id teams4e-calendar--cancelling)
      (user-error "Cancellation already in progress"))
    (let* ((start (or (teams4e-calendar--time event 'start) (user-error "Missing start time")))
           (label (format "%s (%s)" (teams4e-calendar--line (teams4e--get event 'subject))
                          (format-time-string "%a %d %b %Y %H:%M %Z" start)))
           (comment (read-string "Cancellation note to attendees (optional): ")))
      (when (yes-or-no-p
             (format "Cancel %s%s and notify all attendees? "
                     label (if (equal (teams4e--get event 'type) "singleInstance")
                               "" ", this occurrence only")))
        (unless (and (buffer-live-p owner)
                     (= generation (buffer-local-value 'teams4e-calendar--generation owner))
                     (equal (list owner event) (teams4e-calendar--context))
                     (not (gethash id teams4e-calendar--cancelling)))
          (user-error "Calendar changed; check the meeting again"))
        (puthash id t teams4e-calendar--cancelling)
        (condition-case err
            (teams4e-calendar--write
             owner id
             (list "teams" "calendar" "event" "cancel" "--eventId" id "--comment" comment)
             (lambda (payload)
               (remhash id teams4e-calendar--cancelling)
               (if (not (and (equal (teams4e--get payload 'status) "accepted")
                             (equal (teams4e--get payload 'eventId) id)))
                   (message "Cancellation not confirmed. Check Outlook before retrying")
                 (when (and (buffer-live-p owner)
                            (= generation (buffer-local-value 'teams4e-calendar--generation owner)))
                   (with-current-buffer owner
                     (teams4e-calendar--replace-event `((id . ,id) (isCancelled . t)))
                     (teams4e-calendar--render))
                   (teams4e-calendar--refresh-reader owner))
                 (message "Cancellation request accepted: %s" label)))
             (lambda (_status detail)
               (remhash id teams4e-calendar--cancelling)
               (message "Cancellation not confirmed: %s. Check Outlook before retrying"
                        (or detail "request failed"))))
          (error (remhash id teams4e-calendar--cancelling)
                 (signal (car err) (cdr err))))))))

(defun teams4e-calendar-capture ()
  "Capture an event action and its metadata, not a copy of the calendar."
  (interactive)
  (let* ((event (cadr (teams4e-calendar--action-context)))
         (url (teams4e--get event 'webLink))
         (title (teams4e-calendar--line (teams4e--get event 'subject)))
         (start (teams4e-calendar--time event 'start)))
    (org-capture-string
     (concat "* " (if url (org-link-make-string url title) title) "\n"
             (when start (concat (format-time-string "<%Y-%m-%d %a %H:%M>" start) "\n"))
             ":PROPERTIES:\n:CALENDAR_EVENT_ID: " (teams4e--get event 'id)
             "\n:LOCATION: " (teams4e-calendar--line (teams4e--dig event 'location 'displayName))
             "\n:END:\n")
     teams4e-calendar-capture-key)))

(defun teams4e-calendar--display-availability (buffer)
  "Use the current pane for BUFFER, expanding only when the layout permits."
  (pop-to-buffer-same-window buffer)
  (when (and (< (window-body-height) 32) (window-parent))
    ;; Dedicated panes and fixed sizes can make expansion impossible.
    (ignore-errors (maximize-window))))

(defun teams4e-calendar-availability ()
  "Inspect availability; propose a time or reschedule an event you organize."
  (interactive)
  (teams4e--require-online)
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--action-context))
               (buffer (get-buffer-create teams4e--availability-buffer-name))
               (configuration (current-window-configuration))
               (frame (selected-frame))
               (day (teams4e-calendar--midnight
                     (or (teams4e-calendar--time event 'start) (current-time)))))
    (with-current-buffer buffer
      (teams4e--cancel-process teams4e-availability--request)
      (teams4e-availability-mode)
      (setq teams4e-availability--source-event event
            teams4e-availability--event-id (teams4e--get event 'id)
            teams4e-availability--window
            (list (teams4e-calendar--midnight day -1)
                  (teams4e-calendar--midnight
                   day (max 1 teams4e-meeting-proposal-search-days)))
            teams4e-availability--day day
            teams4e-availability--activity-domain teams4e-meeting-proposal-activity-domain
            teams4e-availability--window-configuration configuration
            teams4e-availability--origin-frame frame
            teams4e-availability--proposal-function #'teams4e-calendar--propose
            teams4e-calendar--owner owner
            teams4e-calendar--event-id (teams4e--get event 'id))
      (use-local-map (copy-keymap teams4e-availability-mode-map))
      (local-set-key (kbd "v") #'teams4e-calendar-respond)
      (local-set-key (kbd "J") #'teams4e-calendar-join)
      (local-set-key (kbd "o") #'teams4e-calendar-open-outlook)
      (local-set-key (kbd "O") #'teams4e-calendar-open-outlook-web)
      (when (fboundp 'evil-local-set-key)
        (dolist (state '(normal motion))
          (evil-local-set-key state (kbd "v") #'teams4e-calendar-respond)
          (evil-local-set-key state (kbd "J") #'teams4e-calendar-join)
          (evil-local-set-key state (kbd "o") #'teams4e-calendar-open-outlook)
          (evil-local-set-key state (kbd "O") #'teams4e-calendar-open-outlook-web))))
    (teams4e-calendar--display-availability buffer)
    (teams4e-availability--request)))

(defun teams4e-calendar--propose (slot)
  "Propose or reschedule to SLOT; read an exact time when SLOT is nil."
  (teams4e--require-online)
  (teams4e-availability--require-proposal)
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--context))
               (workspace (current-buffer))
               (availability-payload teams4e-availability--payload)
               (generation (buffer-local-value 'teams4e-calendar--generation owner)))
    (unless slot
      (let* ((original (teams4e-calendar--time event 'start))
             (end (teams4e-calendar--time event 'end))
             (start (org-read-date t t nil "Proposed start: " original))
             (finish (time-add start (time-subtract end original))))
        (setq slot `((start (dateTime . ,(format-time-string "%Y-%m-%dT%H:%M:%SZ" start t))
                           (timeZone . "UTC"))
                     (end (dateTime . ,(format-time-string "%Y-%m-%dT%H:%M:%SZ" finish t))
                         (timeZone . "UTC"))))))
    (let* ((reschedule (teams4e-availability--reschedule-p))
           ;; Use the version shown at review, not a newer background snapshot.
           (reviewed (teams4e-availability--event))
           (version (teams4e--get reviewed 'changeKey))
           (comment (unless reschedule
                      (read-string "Proposal note to organizer: "
                                   teams4e-meeting-proposal-default-comment))))
      (when (and reschedule
                 (not (and (equal (teams4e--get event 'id) (teams4e--get reviewed 'id))
                           (stringp version) (not (string-empty-p version)))))
        (user-error "Cannot verify this occurrence; update the backend and reload availability"))
      (teams4e-calendar--write
       owner (teams4e--get event 'id)
       (append (if reschedule '("teams" "calendar" "event" "reschedule")
                 '("teams" "meeting" "propose" "send"))
               (list "--eventId" (teams4e--get event 'id)
                     "--start" (teams4e--event-date-time slot 'start)
                     "--end" (teams4e--event-date-time slot 'end))
               (if reschedule (list "--changeKey" version) (list "--comment" comment)))
       (lambda (payload)
         (when (and (buffer-live-p owner)
                    (= generation (buffer-local-value 'teams4e-calendar--generation owner)))
           (with-current-buffer owner
             (teams4e-calendar--replace-event (teams4e--get payload 'event))
             (teams4e-calendar--render))
           (teams4e-calendar--refresh-reader owner))
         (when (and (buffer-live-p workspace)
                    (eq owner (buffer-local-value 'teams4e-calendar--owner workspace))
                    (equal (teams4e--get event 'id)
                           (buffer-local-value 'teams4e-calendar--event-id workspace)))
           (with-current-buffer workspace (teams4e-availability-quit)))
         (message (if reschedule "Calendar event rescheduled" "Calendar time proposal sent")))
       (lambda (status detail)
         (teams4e--report-error '("teams" "calendar" "time-change") status detail)
         (teams4e-availability--submission-failed workspace availability-payload))))))

(defun teams4e-calendar-select ()
  "Choose a calendar visible to the signed-in user."
  (interactive)
  (teams4e--require-online)
  (let ((buffer (current-buffer)))
    (teams4e--run-json
     '("teams" "calendar" "list")
     (lambda (calendars)
       (when (buffer-live-p buffer)
         (let* ((choices
                 (cons '("Primary calendar" . nil)
                       (mapcar
                        (lambda (calendar)
                          (cons (format "%s <%s> [%s]"
                                        (teams4e--get calendar 'name)
                                        (or (teams4e--dig calendar 'owner 'address) "")
                                        (teams4e--get calendar 'id))
                                (teams4e--get calendar 'id)))
                        calendars)))
                (choice (completing-read "Calendar: " choices nil t)))
           (with-current-buffer buffer
             (setq teams4e-calendar--id (cdr (assoc choice choices))
                   teams4e-calendar--name
                   (or (teams4e--get
                        (seq-find (lambda (item)
                                    (equal teams4e-calendar--id (teams4e--get item 'id)))
                                  calendars)
                        'name)
                       "Primary calendar"))
             (teams4e-calendar--show-range))))))))

(defvar teams4e-calendar-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (dolist (binding '(("j" . teams4e-calendar-next-event)
                       ("M-j" . teams4e-calendar-next-event)
                       ("M-k" . teams4e-calendar-previous-event)
                       ("S" . teams4e-calendar-toggle-duration)
                       ("F" . teams4e-calendar-find-free-slot)
                       ("!" . teams4e-calendar-next-response)
                       ("s" . teams4e-calendar-jump-event)
                       ("}" . teams4e-calendar-next-conflict)
                       ("{" . teams4e-calendar-previous-conflict)
                       ("B" . teams4e-calendar-block-time)
                       ("W" . teams4e-calendar-overview)
                       ("?" . teams4e-calendar-actions)
                       ("J" . teams4e-calendar-next-event)
                       ("K" . teams4e-calendar-previous-event)
                       ("h" . teams4e-calendar-previous-day)
                       ("H" . teams4e-calendar-previous-day)
                       ("l" . teams4e-calendar-next-day)
                       ("L" . teams4e-calendar-next-day)
                       ("." . teams4e-calendar-goto-date)
                       ("k" . teams4e-calendar-previous-event)
                       ("n" . teams4e-calendar-next-event)
                       ("p" . teams4e-calendar-previous-event)
                       ("]" . teams4e-calendar-next-period)
                       ("[" . teams4e-calendar-previous-period)
                       ("t" . teams4e-calendar-today)
                       ("N" . teams4e-calendar-next-slot)
                       ("G" . teams4e-calendar-goto-date)
                       ("d" . teams4e-calendar-day)
                       ("w" . teams4e-calendar-week)
                       ("m" . teams4e-calendar-month)
                       ("g" . teams4e-calendar-refresh)
                       ("/" . teams4e-calendar-filter)
                       ("x" . teams4e-calendar-toggle-declined)
                       ("c" . teams4e-calendar-select)
                       ("+" . teams4e-calendar-create)
                       ("RET" . teams4e-calendar-activate)
                       ("TAB" . teams4e-calendar-toggle-section)
                       ("<tab>" . teams4e-calendar-toggle-section)
                       ("o" . teams4e-calendar-open-outlook)
                       ("O" . teams4e-calendar-open-outlook-web)
                       ("f" . teams4e-calendar-follow-in-outlook)
                       ("v" . teams4e-calendar-join)
                       ("T" . teams4e-calendar-open-chat)
                       ("r" . teams4e-calendar-availability)
                       ("a" . teams4e-calendar-event-actions)
                       ("A" . teams4e-calendar-availability)
                       ("C" . teams4e-calendar-capture)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map))

;; Extend already-loaded maps during a Lisp-only update, preserving custom keys.
(dolist (binding '(("+" . teams4e-calendar-create)
                   ("e" . teams4e-calendar-edit)
                   ("D" . teams4e-calendar-toggle-layout)
                   ("P" . teams4e-calendar-planner)
                   ("1" . teams4e-calendar-one-day)
                   ("2" . teams4e-calendar-two-days)
                   ("3" . teams4e-calendar-three-days)
                   ("7" . teams4e-calendar-weekline)
                   ("i" . teams4e-calendar-invitations)
                   ("X" . teams4e-calendar-clashes)
                   ("M-j" . teams4e-calendar-next-event)
                   ("M-k" . teams4e-calendar-previous-event)
                   ("S" . teams4e-calendar-toggle-duration)
                   ("F" . teams4e-calendar-find-free-slot)
                   ("!" . teams4e-calendar-next-response)
                   ("s" . teams4e-calendar-jump-event)
                   ("}" . teams4e-calendar-next-conflict)
                   ("{" . teams4e-calendar-previous-conflict)
                   ("B" . teams4e-calendar-block-time)
                   ("W" . teams4e-calendar-overview)
                   ("?" . teams4e-calendar-actions)
                   ("f" . teams4e-calendar-follow-in-outlook)
                   ("N" . teams4e-calendar-next-slot)
                   ("TAB" . teams4e-calendar-toggle-section)
                   ("<tab>" . teams4e-calendar-toggle-section)
                   ("RET" . teams4e-calendar-activate)))
  (when (memq (lookup-key teams4e-calendar-mode-map (kbd (car binding)))
              '(nil digit-argument teams4e-calendar-open-event))
    (define-key teams4e-calendar-mode-map (kbd (car binding)) (cdr binding))))

(defvar teams4e-calendar-event-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (dolist (binding '(("o" . teams4e-calendar-open-outlook)
                       ("O" . teams4e-calendar-open-outlook-web)
                       ("?" . teams4e-calendar-actions)
                       ("f" . teams4e-calendar-follow-in-outlook)
                       ("v" . teams4e-calendar-join)
                       ("T" . teams4e-calendar-open-chat)
                       ("r" . teams4e-calendar-availability)
                       ("a" . teams4e-calendar-event-actions)
                       ("A" . teams4e-calendar-availability)
                       ("C" . teams4e-calendar-capture)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map))

(defun teams4e-calendar--install-navigation ()
  "Keep agenda navigation ahead of Evil's window motions.
Read the public mode map so user customizations remain authoritative."
  (when (fboundp 'evil-local-set-key)
    (dolist (state '(normal motion))
      (dolist (key '("j" "k" "M-j" "M-k" "J" "K" "S" "h" "l" "H" "L"
                     "t" "N" "f" "F" "!" "s" "}" "{" "B" "W" "?" "+" "TAB" "<tab>" "RET"
                     "a" "r" "A" "C" "T" "v" "o" "O" "P" "1" "2" "3" "7" "i" "X" "D"
                     "[" "]" "d" "w" "m" "g" "/" "c" "x" "." "G" "q" "e"))
        (evil-local-set-key state (kbd key)
                            (lookup-key teams4e-calendar-mode-map (kbd key)))))))

(define-derived-mode teams4e-calendar-mode special-mode "Teams-Calendar"
  "Browse calendar events independently of Teams chat history."
  (teams4e-calendar--install-navigation)
  (hl-line-mode 1)
  (setq-local truncate-lines nil)
  (setq-local word-wrap t)
  (setq-local teams4e-calendar--date (current-time)
              teams4e-calendar--focus teams4e-calendar--date
              teams4e-calendar--view teams4e-calendar-default-view
              teams4e-calendar--id teams4e-calendar-id
              teams4e-calendar--show-declined teams4e-calendar-show-declined)
  (add-hook 'kill-buffer-hook #'teams4e-calendar--stop nil t)
  (add-hook 'change-major-mode-hook #'teams4e-calendar--stop nil t))

(define-derived-mode teams4e-calendar-event-mode special-mode "Teams-Event"
  "Read a calendar event and act on it."
  (setq-local word-wrap t)
  (when (fboundp 'evil-local-set-key)
    (dolist (state '(normal motion))
      (dolist (key '("f" "?" "a" "r" "A" "C" "T" "v" "o" "O" "e" "q" "p" "g"))
        (evil-local-set-key state (kbd key)
                            (lookup-key teams4e-calendar-event-mode-map (kbd key)))))))

;; Extend a reader map already loaded before this command was available.
(when (memq (lookup-key teams4e-calendar-event-mode-map (kbd "p")) '(nil previous-line))
  (define-key teams4e-calendar-event-mode-map (kbd "p") #'teams4e-calendar-toggle-guests))
(when (memq (lookup-key teams4e-calendar-event-mode-map (kbd "g")) '(nil revert-buffer))
  (define-key teams4e-calendar-event-mode-map (kbd "g") #'teams4e-calendar-refresh-invitation))
(dolist (map (list teams4e-calendar-mode-map teams4e-calendar-event-mode-map))
  (unless (lookup-key map (kbd "e"))
    (define-key map (kbd "e") #'teams4e-calendar-edit))
  (unless (lookup-key map (kbd "O"))
    (define-key map (kbd "O") #'teams4e-calendar-open-outlook-web))
  (when (memq (lookup-key map (kbd "a")) '(nil teams4e-calendar-respond))
    (define-key map (kbd "a") #'teams4e-calendar-event-actions)))

(unless (lookup-key teams4e-calendar-event-mode-map (kbd "f"))
  (define-key teams4e-calendar-event-mode-map (kbd "f") #'teams4e-calendar-follow-in-outlook))
(unless (lookup-key teams4e-calendar-event-mode-map (kbd "?"))
  (define-key teams4e-calendar-event-mode-map (kbd "?") #'teams4e-calendar-actions))

(with-eval-after-load 'evil
  (dolist (mode '(teams4e-calendar-mode teams4e-calendar-event-mode))
    (evil-set-initial-state mode 'motion))
  (evil-make-overriding-map teams4e-calendar-mode-map 'motion)
  (evil-make-overriding-map teams4e-calendar-event-mode-map 'motion))

;;;###autoload
(defun teams4e-calendar (&optional refresh)
  "Resume the independent calendar; prefix REFRESH explicitly reloads it.
Load a rolling week and show today and tomorrow by default, without chats."
  (interactive "P")
  (let ((existing (get-buffer teams4e-calendar--buffer-name))
        (buffer (get-buffer-create teams4e-calendar--buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'teams4e-calendar-mode)
        (teams4e-calendar-mode)
        (setq teams4e-calendar--compact-p (not (eq teams4e-calendar-start-layout 'detailed)))
        (when (and (eq teams4e-calendar--view 'day)
                   (memq teams4e-calendar-start-layout '(one-day two-days three-days weekline)))
          (setq teams4e-calendar--view 'week)))
      (teams4e-calendar--install-navigation)
      (hl-line-mode 1)
      (unless (timerp teams4e-calendar--timer)
        (setq teams4e-calendar--timer
              (run-at-time 60 60 #'teams4e-calendar--tick buffer))))
    (let ((plan (buffer-local-value 'teams4e-calendar--active-plan buffer)))
      (pop-to-buffer
       (if (and (buffer-live-p plan)
                (eq buffer (buffer-local-value 'teams4e-calendar--owner plan)))
           plan buffer)))
    (with-current-buffer buffer
      (cond ((or refresh (not existing)) (teams4e-calendar-refresh))
            ((teams4e-calendar--due-p) (teams4e-calendar-refresh t))
            ((not teams4e-calendar--loading) (teams4e-calendar--render))))
    (unless existing
      (pcase teams4e-calendar-start-layout
        ('one-day (teams4e-calendar-one-day))
        ('two-days (teams4e-calendar-two-days))
        ('three-days (teams4e-calendar-three-days))
        ('weekline (teams4e-calendar-weekline))))))

(provide 'teams4e-calendar)
;;; teams4e-calendar.el ends here
