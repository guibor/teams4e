;;; teams4e-calendar-create.el --- Invitation form and free/busy -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; One buffer-local draft drives the form and review.  Only explicit submission posts
;; an event; reading, choosing people/times, and exporting never send invitations.

;;; Code:
(require 'teams4e-calendar)
(require 'teams4e-compose)
(require 'org-id)
(declare-function evil-insert-state "evil-states" (&optional arg))
(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function evil-make-overriding-map "evil-core" (keymap &optional state copy))

(defcustom teams4e-calendar-new-duration 30
  "Initial duration of new calendar events, in minutes."
  :type 'integer :group 'teams4e-calendar)

(defcustom teams4e-calendar-new-online-meeting t
  "Whether new drafts request a Teams meeting link."
  :type 'boolean :group 'teams4e-calendar)

(defcustom teams4e-calendar-focus-duration 60
  "Suggested length in minutes when drafting a personal focus block."
  :type 'integer :group 'teams4e-calendar)

(defvar-local teams4e-calendar-compose--pending nil)
(defvar-local teams4e-calendar-compose--submitted-payload nil)
(defvar-local teams4e-calendar-compose--original nil
  "Original form values for a single-occurrence edit. Nil for a new meeting.")
(defvar-local teams4e-calendar-compose--version nil)

(defvar-local teams4e-calendar-compose--fields nil)
(defvar-local teams4e-calendar-compose--review nil)
(defvar-local teams4e-calendar-compose--availability nil)
(defvar-local teams4e-calendar-compose--editor nil)
(defvar-local teams4e-calendar-compose--parent nil)

(defun teams4e-calendar-compose--get (name)
  "Return draft field NAME, independent of the displayed form."
  (alist-get name teams4e-calendar-compose--fields nil nil #'equal))

(defun teams4e-calendar-compose--put (name value)
  "Set draft field NAME to VALUE and invalidate any previous review."
  (setq teams4e-calendar-compose--review nil)
  (when (member name '("START_AT" "END_AT" "REQUIRED" "OPTIONAL"))
    (setq teams4e-calendar-compose--availability nil))
  (setf (alist-get name teams4e-calendar-compose--fields nil nil #'equal) value))

(defun teams4e-calendar-compose--editable ()
  "Reject edits after an attempt, including one with uncertain delivery."
  (unless (derived-mode-p 'teams4e-calendar-compose-mode)
    (user-error "Not a calendar draft"))
  (when (or teams4e-calendar-compose--pending
            (teams4e-calendar-compose--get "SUBMITTED_HASH"))
    (user-error "Already submitted; check Outlook before starting a replacement")))

(defun teams4e-calendar-compose--addresses (name)
  "Return email addresses in draft field NAME."
  (split-string (or (teams4e-calendar-compose--get name) "") "[,; \t]+" t))

(defun teams4e-calendar-compose--time (name)
  "Read the offset-aware time in draft field NAME."
  (let ((value (teams4e-calendar-compose--get name)))
    (unless (and value (string-match-p "T[0-9:]+\\(?:Z\\|[+-][0-9][0-9]:?[0-9][0-9]\\)\\'" value))
      (user-error "%s must include date, time, and UTC offset" name))
    (condition-case nil (date-to-time value)
      (error (user-error "Invalid %s" name)))))

(defconst teams4e-calendar-compose--statuses
  '(("Busy" . "busy") ("Free" . "free") ("Tentative" . "tentative")
    ("Out of office" . "oof") ("Working elsewhere" . "workingElsewhere")))

(defun teams4e-calendar-compose--payload (&optional source-only)
  "Validate the draft and build the request, retaining Org when SOURCE-ONLY."
  (let* ((title (or (teams4e-calendar-compose--get "TITLE") ""))
         (start (teams4e-calendar-compose--time "START_AT"))
         (end (teams4e-calendar-compose--time "END_AT"))
         (online (downcase (or (teams4e-calendar-compose--get "TEAMS") "")))
         (show-as (or (teams4e-calendar-compose--get "SHOW_AS") "busy"))
         (transaction (teams4e-calendar-compose--get "TRANSACTION_ID"))
         (required (teams4e-calendar-compose--addresses "REQUIRED"))
         (optional (teams4e-calendar-compose--addresses "OPTIONAL"))
         (location (or (teams4e-calendar-compose--get "LOCATION") "")))
    (when (string-blank-p title) (user-error "Add a title (t) before review"))
    (when (> (length title) 255) (user-error "Shorten the title to 255 characters"))
    (unless (time-less-p start end) (user-error "End must be after start"))
    (unless (member online '("yes" "no")) (user-error "TEAMS must be yes or no"))
    (unless (rassoc show-as teams4e-calendar-compose--statuses)
      (user-error "Invalid SHOW_AS value"))
    (unless (and transaction (not (string-empty-p transaction)))
      (user-error "Keep the draft's TRANSACTION_ID for safe retries"))
    (dolist (email (append required optional))
      (unless (string-match-p "\\`[^[:space:]<>,;@]+@[^[:space:]<>,;@]+\\'" email)
        (user-error "Use plain email addresses in REQUIRED and OPTIONAL")))
    `((subject . ,title)
      (start . ,(format-time-string "%Y-%m-%dT%H:%M:%SZ" start t))
      (end . ,(format-time-string "%Y-%m-%dT%H:%M:%SZ" end t))
      (required . ,(vconcat required)) (optional . ,(vconcat optional))
      (location . ,location) (showAs . ,show-as)
      (online . ,(if (equal online "yes") t :json-false))
      (transactionId . ,transaction)
      (body . ,(let ((body (or (teams4e-calendar-compose--get "BODY") "")))
                 (if source-only body (teams4e-compose--org-html body)))))))

(defun teams4e-calendar-compose--duration ()
  "Current duration in minutes."
  (round (/ (float-time (time-subtract (teams4e-calendar-compose--time "END_AT")
                                       (teams4e-calendar-compose--time "START_AT"))) 60)))

(defun teams4e-calendar-compose--set-interval (start end)
  "Update both ends of the draft interval using local UTC offsets."
  (teams4e-calendar-compose--put "START_AT" (format-time-string "%Y-%m-%dT%H:%M:%S%z" start))
  (teams4e-calendar-compose--put "END_AT" (format-time-string "%Y-%m-%dT%H:%M:%S%z" end)))

(defun teams4e-calendar-compose-set-time (&optional duration-only)
  "Choose a local date and time, or change DURATION-ONLY."
  (interactive)
  (teams4e-calendar-compose--editable)
  (let* ((old (teams4e-calendar-compose--time "START_AT"))
         (start (if duration-only old (org-read-date t t nil "Starts: " old)))
         (minutes (read-number "Duration (minutes): " (teams4e-calendar-compose--duration))))
    (unless (and (integerp minutes) (<= 1 minutes 10080))
      (user-error "Choose 1 to 10080 whole minutes"))
    (teams4e-calendar-compose--set-interval start (time-add start (* 60 minutes)))
    (teams4e-calendar-compose--render "When")))

(defun teams4e-calendar-compose--add-people (people optional)
  "Add PEOPLE once each; OPTIONAL moves them from required and vice versa."
  (teams4e-calendar-compose--editable)
  (let* ((field (if optional "OPTIONAL" "REQUIRED"))
         (other (if optional "REQUIRED" "OPTIONAL"))
         (selected (teams4e-calendar-compose--addresses field))
         (remaining (teams4e-calendar-compose--addresses other)))
    (dolist (person people)
      (let ((email (or (teams4e--get person 'mail) (teams4e--get person 'userPrincipalName))))
        (unless (and (stringp email)
                     (string-match-p "\\`[^[:space:]<>,;@]+@[^[:space:]<>,;@]+\\'" email))
          (user-error "No usable email for %s" (teams4e--get person 'displayName)))
        (unless (member-ignore-case email selected)
          (setq selected (append selected (list email))))
        (setq remaining (seq-remove (lambda (old) (string-equal-ignore-case old email)) remaining))))
    (teams4e-calendar-compose--put field (string-join selected ", "))
    (teams4e-calendar-compose--put other (string-join remaining ", "))
    (teams4e-calendar-compose--render (if optional "Optional" "Required"))))

(defun teams4e-calendar-compose-add-attendee (&optional query optional)
  "Add recent people, email addresses or directory names from QUERY.
With a prefix, add OPTIONAL attendees.  No chat or event is created."
  (interactive (list nil current-prefix-arg))
  (teams4e-calendar-compose--editable)
  (let* ((buffer (current-buffer))
         (pairs (unless query
                  (mapcar (lambda (person)
                            (cons (replace-regexp-in-string "[,;]" " " (teams4e--user-choice person))
                                  person))
                          (seq-filter (lambda (p) (or (teams4e--get p 'mail)
                                                      (teams4e--get p 'userPrincipalName)))
                                      (teams4e--known-recipient-users)))))
         (crm-separator "[ \t]*[,;][ \t]*")
         (entries (if query (split-string query crm-separator t)
                    (completing-read-multiple
                     (if optional "Optional (names or emails): " "Required (names or emails): ")
                     pairs))))
    (when entries
      (teams4e--resolve-new-chat-entries
       entries pairs
       (lambda (people)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (teams4e-calendar-compose--add-people people optional))))))))

(defun teams4e-calendar-compose-remove-attendee ()
  "Remove one attendee from either role."
  (interactive)
  (teams4e-calendar-compose--editable)
  (let* ((roles '("REQUIRED" "OPTIONAL"))
         (all (seq-mapcat #'teams4e-calendar-compose--addresses roles)))
    (unless all (user-error "No attendees to remove"))
    (let ((email (completing-read "Remove attendee: " all nil t)))
      (dolist (role roles)
        (teams4e-calendar-compose--put
         role (string-join (remove email (teams4e-calendar-compose--addresses role)) ", ")))
      (teams4e-calendar-compose--render "Required"))))

(defun teams4e-calendar-compose--people ()
  "Return only the attendee addresses needed by the availability backend."
  `((required . ,(vconcat (teams4e-calendar-compose--addresses "REQUIRED")))
    (optional . ,(vconcat (teams4e-calendar-compose--addresses "OPTIONAL")))))

(defun teams4e-calendar-compose--pick-slot (draft fields slot)
  "Apply SLOT from the picker only if DRAFT still has the same FIELDS."
  (unless (and (buffer-live-p draft)
               (equal fields (buffer-local-value 'teams4e-calendar-compose--fields draft)))
    (user-error "Draft changed or closed; reopen availability from the draft"))
  (let* ((start (teams4e-availability--time slot 'start))
         (end (teams4e-availability--time slot 'end))
         (people (teams4e-availability--participants))
         (issues (cl-loop for person in people
                          for status = (teams4e-availability--slot-status person slot)
                          when (teams4e-availability--blocking-status-p status)
                          collect (format "%s: %s" (teams4e-availability--participant-name person)
                                          (teams4e-availability--status-name status)))))
    (with-current-buffer draft
      (teams4e-calendar-compose--editable)
      (teams4e-calendar-compose--set-interval start end)
      (setq teams4e-calendar-compose--availability
            (cond ((null people) (propertize "Unknown" 'face 'warning))
                  (issues (propertize (string-join issues "  /  ") 'face 'warning))
                  (t (propertize (format "All %d free at last check" (length people)) 'face 'success))))
      (teams4e-calendar-compose--render "When"))
    (teams4e-availability-quit)
    (pop-to-buffer draft)))

(defun teams4e-calendar-compose-availability ()
  "Check free/busy for this draft, without creating a temporary meeting."
  (interactive)
  (teams4e-calendar-compose--editable)
  (teams4e--require-online)
  (let* ((draft (current-buffer))
         (fields (copy-tree teams4e-calendar-compose--fields))
         (people (teams4e-calendar-compose--people))
         (start (teams4e-calendar-compose--time "START_AT"))
         (end (teams4e-calendar-compose--time "END_AT"))
         (day (teams4e-availability--midnight
               (if (time-less-p start (current-time)) (current-time) start)))
         (event (cons (cons 'subject (or (teams4e-calendar-compose--get "TITLE") "New invitation"))
                      (teams4e--proposal-slot start end)))
         (config (current-window-configuration))
         (buffer (generate-new-buffer "*Invitation availability*")))
    (teams4e-calendar--display-availability buffer)
    (teams4e-availability-mode)
    (setq teams4e-availability--source-event event
          teams4e-availability--draft-people people
          teams4e-availability--day day
          teams4e-availability--window
          (list day (teams4e-availability--midnight day (max 1 teams4e-meeting-proposal-search-days)))
          teams4e-availability--activity-domain teams4e-meeting-proposal-activity-domain
          teams4e-availability--window-configuration config
          teams4e-availability--origin-frame (selected-frame)
          teams4e-availability--pick-function
          (lambda (slot) (teams4e-calendar-compose--pick-slot draft fields slot)))
    (teams4e-availability--request)))

(defun teams4e-calendar-compose--changes (source)
  "Return reviewed changes only, keeping both ends of time and guest pairs."
  (let (changed)
    (dolist (group '((subject) (start end) (required optional) (location) (showAs)))
      (when (seq-some (lambda (key)
                        (not (equal (alist-get key source)
                                    (alist-get key teams4e-calendar-compose--original))))
                      group)
        (dolist (key group) (push (assq key source) changed))))
    (or (nreverse changed) (user-error "No changes to review"))))

(defun teams4e-calendar-compose--submit ()
  "Create this event and send invitations using the explicit draft contents.
Retries keep the transaction ID and original payload.  Check Outlook before
replacing a submitted draft after an ambiguous failure."
  (unless (derived-mode-p 'teams4e-calendar-compose-mode) (user-error "Not a calendar draft"))
  (when teams4e-calendar-compose--pending (user-error "This draft is already being submitted"))
  (when (teams4e-calendar-compose--get "CREATED_ID") (user-error "This meeting was already created"))
  (teams4e--require-online)
  (let* ((source (teams4e-calendar-compose--payload t))
         (hash (secure-hash 'sha256
                            (json-encode (cons (cons 'calendarId (teams4e-calendar-compose--get "CALENDAR_ID"))
                                               source))))
         (previous (teams4e-calendar-compose--get "SUBMITTED_HASH"))
         (buffer (current-buffer))
         (owner teams4e-calendar--owner)
         (edit-id teams4e-calendar--event-id)
         (version teams4e-calendar-compose--version)
         (calendar (teams4e-calendar-compose--get "CALENDAR_ID"))
         payload)
    (when (equal calendar "") (setq calendar nil))
    (when edit-id
      (when previous (user-error "Already attempted. Refresh and reopen the event before retrying"))
      (unless (and (buffer-live-p owner)
                   (with-current-buffer owner
                     (and (not teams4e-calendar--loading)
                          (equal calendar teams4e-calendar--id)
                          (equal teams4e-calendar--loaded-key (teams4e-calendar--key))
                          (seq-some (lambda (event)
                                      (and (equal edit-id (teams4e--get event 'id))
                                           (teams4e-calendar--editable-p event)
                                           (equal version (teams4e--get event 'changeKey))))
                                    teams4e-calendar--events))))
        (user-error "The calendar or event changed; reopen this occurrence to review")))
    (unless (or (null previous) (equal previous hash))
      (user-error "Submitted draft changed: check Outlook before starting a replacement draft"))
    (setq payload (or teams4e-calendar-compose--submitted-payload
                      (when edit-id (json-encode (teams4e-calendar-compose--changes source)))
                      (progn
                        (setf (alist-get 'body source) (teams4e-compose--org-html (alist-get 'body source)))
                        (json-encode source))))
    (teams4e-calendar-compose--put "SUBMITTED_HASH" hash)
    (setq teams4e-calendar-compose--submitted-payload payload)
    (setq teams4e-calendar-compose--pending t buffer-read-only t header-line-format "Submitting meeting...")
    (let ((failure
           (lambda (_status detail)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq teams4e-calendar-compose--pending nil)
                 (teams4e-calendar-compose--render)))
             (message "Calendar change not confirmed: %s" (or detail "unknown error")))))
      (condition-case error-data
          (teams4e-calendar--write
           owner (or edit-id (alist-get 'transactionId source))
           (if edit-id
               (list "teams" "calendar" "event" "edit" "--eventId" edit-id
                     "--changeKey" version "--draft" payload)
             (append (list "teams" "calendar" "event" "create" "--draft" payload)
                     (when calendar (list "--calendarId" calendar))))
           (lambda (result)
             (let* ((event (teams4e--get result 'event)) (id (teams4e--get event 'id)))
               (if (not (and (stringp id) (not (string-empty-p id))
                             (or (not edit-id) (equal edit-id id))))
                   (funcall failure nil "Unexpected event ID; refresh before retrying")
                 (when (buffer-live-p buffer)
                   (with-current-buffer buffer
                     (let ((inhibit-read-only t)) (teams4e-calendar-compose--put "CREATED_ID" id))
                     (setq teams4e-calendar-compose--pending nil)
                     (teams4e-calendar-compose--render)))
                 (when (buffer-live-p owner)
                   (with-current-buffer owner
                     (when (and (equal calendar teams4e-calendar--id)
                                (equal teams4e-calendar--loaded-key (teams4e-calendar--key)))
                       (let ((range (teams4e-calendar--range))
                             (start (teams4e-calendar--time event 'start))
                             (end (teams4e-calendar--time event 'end)))
                         (cond
                          ((and start end (time-less-p start (cadr range)) (time-less-p (car range) end))
                           (if (seq-some (lambda (old) (equal id (teams4e--get old 'id))) teams4e-calendar--events)
                               (teams4e-calendar--replace-event event)
                             (push event teams4e-calendar--events)))
                          (edit-id
                           (setq teams4e-calendar--events
                                 (seq-remove (lambda (old) (equal id (teams4e--get old 'id)))
                                             teams4e-calendar--events))))
                         (teams4e-calendar--render)
                         (teams4e-calendar--refresh-reader owner)))))
                 (message "Event %s: %s" (if edit-id "updated" "created")
                          (teams4e--get event 'subject)))))
           failure)
        (error (funcall failure nil (error-message-string error-data)))))))

(defun teams4e-calendar-compose--finish-body (&optional cancel)
  "Return to the invitation and keep changes unless CANCEL."
  (interactive)
  (let ((draft teams4e-calendar-compose--parent)
        (body (save-restriction
                (widen)
                (buffer-substring-no-properties (point-min) (point-max)))))
    (unless (buffer-live-p draft) (user-error "Draft closed; copy your notes before leaving"))
    (with-current-buffer draft
      (unless cancel
        (teams4e-calendar-compose--editable)
        (teams4e-calendar-compose--put "BODY" body))
      (teams4e-calendar-compose--render "Agenda"))
    (set-buffer-modified-p nil)
    (kill-buffer (current-buffer))
    (pop-to-buffer-same-window draft)))

(defun teams4e-calendar-compose-body ()
  "Edit only the Org agenda.  Finishing this edit never submits an invitation."
  (interactive)
  (when teams4e-calendar-compose--original
    (user-error "The original invitation body and Teams link are preserved"))
  (teams4e-calendar-compose--editable)
  (if (buffer-live-p teams4e-calendar-compose--editor)
      (pop-to-buffer teams4e-calendar-compose--editor)
    (let ((draft (current-buffer))
          (source (teams4e-calendar-compose--get "BODY")))
      (setq teams4e-calendar-compose--editor (generate-new-buffer "*Invitation agenda*"))
      (pop-to-buffer-same-window teams4e-calendar-compose--editor)
      (org-mode)
      (setq-local teams4e-calendar-compose--parent draft
                  header-line-format " Agenda (Org)    C-c C-c  Keep changes    C-c C-k  Cancel")
      (insert (or source ""))
      (set-buffer-modified-p nil)
      (use-local-map (copy-keymap org-mode-map))
      (local-set-key (kbd "C-c C-c") #'teams4e-calendar-compose--finish-body)
      (local-set-key (kbd "C-c C-k") (lambda () (interactive) (teams4e-calendar-compose--finish-body t)))
      (visual-line-mode 1)
      (when (bound-and-true-p evil-local-mode) (evil-insert-state)))))

(defun teams4e-calendar-compose-send ()
  "Show the invitation first; submit only on a second explicit action."
  (interactive)
  (unless (derived-mode-p 'teams4e-calendar-compose-mode) (user-error "Not a calendar draft"))
  (when (buffer-live-p teams4e-calendar-compose--editor)
    (user-error "Finish editing the agenda first (b)"))
  (when (or teams4e-calendar-compose--pending (teams4e-calendar-compose--get "CREATED_ID"))
    (user-error "Already submitted"))
  (let ((source (teams4e-calendar-compose--payload t)))
    (when teams4e-calendar-compose--original
      (teams4e-calendar-compose--changes source))
    (teams4e-compose--check-org-source (alist-get 'body source))
    (unless (or (and teams4e-calendar-compose--original
                     (equal (alist-get 'start source) (alist-get 'start teams4e-calendar-compose--original)))
                (time-less-p (current-time) (teams4e-calendar-compose--time "START_AT")))
      (user-error "Choose a future start time (w)"))
    (if (equal teams4e-calendar-compose--review source)
        (teams4e-calendar-compose--submit)
      (setq teams4e-calendar-compose--review source)
      (teams4e-calendar-compose--render)
      (goto-char (point-min)))))

(defun teams4e-calendar-compose-back ()
  "Leave review or return to the agenda, keeping this draft."
  (interactive)
  (if teams4e-calendar-compose--review
      (progn (setq teams4e-calendar-compose--review nil)
             (teams4e-calendar-compose--render))
    (quit-window)))

(defun teams4e-calendar-compose--field (name prompt)
  "Edit the single-line field NAME with PROMPT."
  (teams4e-calendar-compose--editable)
  (let ((text (string-trim (read-string prompt (teams4e-calendar-compose--get name)))))
    (when (string-match-p "[\n\r]" text) (user-error "Enter a single line"))
    (teams4e-calendar-compose--put name text)))

(defconst teams4e-calendar-compose--actions
  '(("t" "Title") ("a" "Required") ("o" "Optional") ("x" "Remove")
    ("w" "When") ("d" "Duration") ("f" "Find time")
    ("l" "Location") ("m" "Teams link") ("s" "Show as") ("b" "Agenda")))

(defun teams4e-calendar-compose--edit (field)
  "Run the action corresponding to FIELD."
  (teams4e-calendar-compose--editable)
  (when (and teams4e-calendar-compose--original (member field '("Teams link" "Agenda")))
    (user-error "The original invitation body and Teams link are preserved"))
  (pcase field
    ("Title" (teams4e-calendar-compose--field "TITLE" "Title: "))
    ("Required" (call-interactively #'teams4e-calendar-compose-add-attendee))
    ("Optional" (teams4e-calendar-compose-add-attendee nil t))
    ("Remove" (teams4e-calendar-compose-remove-attendee))
    ("When" (teams4e-calendar-compose-set-time))
    ("Duration" (teams4e-calendar-compose-set-time t))
    ("Find time" (teams4e-calendar-compose-availability))
    ("Location" (teams4e-calendar-compose--field "LOCATION" "Location: "))
    ("Teams link" (teams4e-calendar-compose--put
                   "TEAMS" (if (equal (teams4e-calendar-compose--get "TEAMS") "yes") "no" "yes")))
    ("Show as"
     (teams4e-calendar-compose--put
      "SHOW_AS" (cdr (assoc (completing-read "Show as: " teams4e-calendar-compose--statuses nil t
                                            nil nil "Busy")
                            teams4e-calendar-compose--statuses))))
    ("Agenda" (teams4e-calendar-compose-body)))
  (when (member field '("Title" "Location" "Teams link" "Show as"))
    (teams4e-calendar-compose--render (if (equal field "Title") "Required" field))))

(defun teams4e-calendar-compose--local-check (start end)
  "Describe conflicts in the loaded calendar for START to END without fetching.
Ignore the occurrence being edited, not other occurrences in its series."
  (let ((id teams4e-calendar--event-id)
        (calendar (teams4e-calendar-compose--get "CALENDAR_ID")))
    (when (buffer-live-p teams4e-calendar--owner)
      (with-current-buffer teams4e-calendar--owner
        (let ((range (teams4e-calendar--range)))
          (if (or teams4e-calendar--loading teams4e-calendar--error
                  (not (equal (or calendar "") (or teams4e-calendar--id "")))
                  (not (equal (teams4e-calendar--key) teams4e-calendar--loaded-key))
                  (time-less-p start (car range)) (time-less-p (cadr range) end))
              (propertize "Not checked in the loaded calendar" 'face 'shadow)
            (let ((conflicts
                   (cl-loop for (a b event) in (teams4e-calendar--busy-intervals start end)
                            unless (and id (equal id (teams4e--get event 'id)))
                            collect (format "%s-%s %s"
                                            (format-time-string "%H:%M" a)
                                            (format-time-string "%H:%M" b)
                                            (if (member (teams4e--get event 'sensitivity)
                                                        '("private" "confidential"))
                                                "Private event"
                                              (teams4e-calendar--line
                                               (or (teams4e--get event 'subject) "Busy")))))))
              (if conflicts
                  (propertize (concat "Overlap: " (string-join (seq-take conflicts 2) "  /  ")
                                      (when (> (length conflicts) 2)
                                        (format "  +%d more" (- (length conflicts) 2))))
                              'face 'teams4e-calendar-conflict)
                (propertize "No overlap at last refresh" 'face 'success)))))))))

(defun teams4e-calendar-compose--review-value (field value)
  "Display VALUE of FIELD in the same timezone as the form."
  (cond ((memq field '(start end))
         (format-time-string "%a %d %b %Y %H:%M %Z" (date-to-time value)))
        ((seq-empty-p value) "None")
        ((vectorp value) (string-join (append value nil) ", "))
        (t (teams4e-calendar--line value))))

(defun teams4e-calendar-compose--render (&optional focus)
  "Project the draft into a form or final review.  Keep point on FOCUS."
  (let* ((inhibit-read-only t)
         (start (teams4e-calendar-compose--time "START_AT"))
         (end (teams4e-calendar-compose--time "END_AT"))
         (count (+ (length (teams4e-calendar-compose--addresses "REQUIRED"))
                   (length (teams4e-calendar-compose--addresses "OPTIONAL"))))
         (done (teams4e-calendar-compose--get "CREATED_ID"))
         (review teams4e-calendar-compose--review)
         (retry (teams4e-calendar-compose--get "SUBMITTED_HASH"))
         (locked (or review retry done))
         (editing teams4e-calendar-compose--original)
         (verb (cond (editing (if review "Save changes" "Review changes"))
                     ((not review) (if (> count 0) "Review invitation" "Review appointment"))
                     ((> count 0) (format "Send to %d attendee%s" count (if (= 1 count) "" "s")))
                     (t "Save appointment")))
         position)
    (setq header-line-format
          (cond (done (if editing " Calendar   Updated" " Calendar   Created"))
                (review (concat " Review     C-c C-c  " verb "     q  Back"))
                (editing " Edit occurrence    TAB  Next    RET  Edit    C-c C-c  Review    q  Leave")
                (t " New event     TAB  Next     RET  Edit     C-c C-c  Review     q  Leave")))
    (erase-buffer)
    (insert "\n  " (propertize (or (teams4e-calendar-compose--get "CALENDAR_NAME") "Primary calendar")
                             'face 'shadow) "\n\n")
    (when (and editing review)
      (insert (propertize "  This occurrence only. Teams may notify affected guests.\n" 'face 'warning))
      (dolist (pair (teams4e-calendar-compose--changes review))
        (let ((old (alist-get (car pair) editing)) (new (cdr pair)))
          (unless (equal old new)
            (insert (format "  %s: %s -> %s\n" (car pair)
                            (teams4e-calendar-compose--review-value (car pair) old)
                            (teams4e-calendar-compose--review-value (car pair) new))))))
      (insert "\n"))
    (cl-labels
        ((row (label value &optional placeholder face)
           (let* ((empty (or (null value) (string-empty-p value)))
                  (key (car (rassoc (list label) teams4e-calendar-compose--actions)))
                  (prefix (if locked "  " (format "  %s   " key)))
                  (text (concat (propertize prefix 'face 'font-lock-keyword-face)
                                (propertize (format "%-13s" label) 'face 'bold)
                                (if empty (propertize (or placeholder "None") 'face 'shadow)
                                  (if face (propertize value 'face face) value)))))
             (when (equal label (or focus "Title")) (setq position (point)))
             (if locked (insert text)
               (insert-text-button text 'follow-link t 'mouse-face 'highlight
                                   'action (lambda (_) (teams4e-calendar-compose--edit label))))
             (insert "\n"))))
      (row "Title" (teams4e-calendar-compose--get "TITLE") "Add a meeting title"
           '(:inherit font-lock-function-name-face :weight bold))
      (row "Required" (teams4e-calendar-compose--get "REQUIRED") (if locked "None" "Add people or emails"))
      (row "Optional" (teams4e-calendar-compose--get "OPTIONAL") (if locked "None" "Add optional guests"))
      (when (and (> count 0) (not locked)) (row "Remove" "Choose a guest to remove" nil 'shadow))
      (insert "\n")
      (row "When" (concat (format-time-string "%a %d %b %Y   %H:%M" start)
                          (format-time-string
                           (if (equal (format-time-string "%F" start) (format-time-string "%F" end))
                               " - %H:%M %Z" " - %a %d %b %H:%M %Z") end))
           nil (if (time-less-p (current-time) start) 'bold 'warning))
      (row "Duration" (format "%d min" (teams4e-calendar-compose--duration)))
      (unless done
        (when-let ((local (teams4e-calendar-compose--local-check start end)))
          (insert (if locked "  " "      ") (propertize "Calendar     " 'face 'bold) local "\n"))
        (row (if locked "Availability" "Find time") (or teams4e-calendar-compose--availability
                             (if locked "Availability not checked"
                               (propertize "Compare calendars" 'face 'link)))))
      (insert "\n")
      (row "Location" (teams4e-calendar-compose--get "LOCATION") (if locked "None" "Add a room or address"))
      (unless editing
        (row "Teams link" (if (equal "yes" (teams4e-calendar-compose--get "TEAMS")) "On" "Off")))
      (row "Show as" (car (rassoc (teams4e-calendar-compose--get "SHOW_AS")
                                  teams4e-calendar-compose--statuses)))
      (insert "\n")
      (if editing
          (insert "  Original invitation text and online meeting link unchanged.\n")
        (row "Agenda" (unless locked "Edit in Org")
             (if (teams4e-calendar-compose--get "BODY") "" "None")))
      (when-let ((body (teams4e-calendar-compose--get "BODY")))
        (insert "  " (replace-regexp-in-string "\n" "\n  " body) "\n")))
    (insert "\n  ")
    (cond (done (insert (propertize (if editing "Event updated" "Event created") 'face 'success)))
          ((and editing retry)
           (insert (propertize "Refresh the calendar and reopen the event before retrying." 'face 'warning)))
          (t
           (when retry
             (insert (propertize "Check Outlook before retrying this invitation.\n  " 'face 'warning)))
           (insert-text-button verb
                               'action (lambda (_) (teams4e-calendar-compose-send))
                               'follow-link t)
           (when review
             (insert "      ")
             (insert-text-button "Back" 'follow-link t
                                 'action (lambda (_) (teams4e-calendar-compose-back))))))
    (insert "\n")
    (goto-char (or position (point-min)))))

(defvar teams4e-calendar-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (dolist (binding teams4e-calendar-compose--actions)
      (let ((field (cadr binding)))
        (define-key map (kbd (car binding))
                    (lambda () (interactive) (teams4e-calendar-compose--edit field)))))
    (dolist (key '("TAB" "<tab>" "j")) (define-key map (kbd key) #'forward-button))
    (dolist (key '("<backtab>" "k")) (define-key map (kbd key) #'backward-button))
    (define-key map (kbd "RET") #'push-button)
    (define-key map (kbd "C-c C-c") #'teams4e-calendar-compose-send)
    (define-key map (kbd "C-c C-a") #'teams4e-calendar-compose-add-attendee)
    (define-key map (kbd "C-c C-t") #'teams4e-calendar-compose-set-time)
    (define-key map (kbd "C-c C-k") #'teams4e-calendar-compose-back)
    (define-key map (kbd "q") #'teams4e-calendar-compose-back)
    map))

(define-derived-mode teams4e-calendar-compose-mode special-mode "Invitation"
  "Compose an appointment or meeting.  C-c C-c reviews, then confirms."
  (setq-local truncate-lines nil word-wrap t)
  (buffer-disable-undo)
  (hl-line-mode 1))

(with-eval-after-load 'evil
  (evil-set-initial-state 'teams4e-calendar-compose-mode 'motion)
  (evil-make-overriding-map teams4e-calendar-compose-mode-map 'motion))

;;;###autoload
(defun teams4e-calendar-create (&optional selected-slot)
  "Open a meeting form for SELECTED-SLOT or point, without sending or fetching."
  (interactive)
  (let* ((owner (and (derived-mode-p 'teams4e-calendar-mode) (current-buffer)))
         (calendar (if owner teams4e-calendar--id teams4e-calendar-id))
         (name (if owner teams4e-calendar--name (if calendar "Configured calendar" "Primary calendar")))
         (day (and owner (get-text-property (point) 'teams4e-calendar-day-time)))
         (item (or selected-slot (and owner (get-text-property (point) 'teams4e-calendar-item))))
         (slot (and (eq (car-safe item) 'slot) item))
         (start (or (and owner (get-text-property (point) 'teams4e-calendar-row-start))
                    (and day (let ((parts (decode-time day)))
                               (encode-time 0 0 (car teams4e-calendar-work-hours)
                                            (nth 3 parts) (nth 4 parts) (nth 5 parts))))
                    (* 1800 (ceiling (/ (float-time) 1800)))))
         end)
    (when (and day (not slot)
               (equal (format-time-string "%F" day) (format-time-string "%F"))
               (not (time-less-p (current-time) start)))
      (setq start (* 1800 (1+ (floor (/ (float-time) 1800))))))
    (when slot
      (unless (and (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
                   (not teams4e-calendar--loading) (not teams4e-calendar--error))
        (user-error "Wait for a complete calendar range before using a free slot"))
      (setq start (teams4e-calendar--usable-slot-start (nth 2 slot)))
      (when (>= start (nth 3 slot)) (user-error "This free slot has already ended")))
    (setq end (time-add start (* 60 teams4e-calendar-new-duration)))
    (when slot (setq end (seconds-to-time (min (float-time end) (nth 3 slot)))))
    (teams4e-calendar-compose--open owner calendar name start end)))

;;;###autoload
(defun teams4e-calendar-edit ()
  "Review changes to one appointment or meeting occurrence you organize."
  (interactive)
  (pcase-let* ((`(,owner ,event) (teams4e-calendar--action-context)))
    (unless (teams4e-calendar--editable-p event)
      (user-error "Choose a timed event you organize; refresh with the latest backend for version data"))
    (teams4e-calendar-compose--open
     owner (buffer-local-value 'teams4e-calendar--id owner)
     (buffer-local-value 'teams4e-calendar--name owner)
     (teams4e-calendar--time event 'start) (teams4e-calendar--time event 'end) event)))

(defun teams4e-calendar-compose--open (owner calendar name start end &optional event)
  "Open a form backed by OWNER.  EVENT edits a versioned occurrence."
  (unless (and start end) (user-error "Missing start or end time"))
  (let ((buffer (generate-new-buffer (if event "*Calendar Edit*" "*Calendar Draft*"))))
    (with-current-buffer buffer
      (teams4e-calendar-compose-mode)
      (setq-local teams4e-calendar--owner owner)
      (teams4e-calendar-compose--set-interval start end)
      (dolist (entry `(("CALENDAR_NAME" . ,name)
                       ("REQUIRED" . "") ("OPTIONAL" . "") ("LOCATION" . "")
                       ("TEAMS" . ,(if teams4e-calendar-new-online-meeting "yes" "no"))
                       ("SHOW_AS" . "busy") ("CALENDAR_ID" . ,(or calendar "")) ("TRANSACTION_ID" . ,(org-id-uuid))))
        (teams4e-calendar-compose--put (car entry) (cdr entry)))
      (when event
        (setq teams4e-calendar--event-id (teams4e--get event 'id)
              teams4e-calendar-compose--version (teams4e--get event 'changeKey))
        (teams4e-calendar-compose--put "TITLE" (teams4e--get event 'subject))
        (teams4e-calendar-compose--put "LOCATION" (teams4e--dig event 'location 'displayName))
        (teams4e-calendar-compose--put "SHOW_AS" (teams4e--get event 'showAs))
        (dolist (role '("required" "optional"))
          (teams4e-calendar-compose--put
           (upcase role)
           (string-join
            (cl-loop for guest in (teams4e--get event 'attendees)
                     for address = (teams4e--dig guest 'emailAddress 'address)
                     when (and address (equal role (teams4e--get guest 'type))) collect address)
            ", ")))
        (setq teams4e-calendar-compose--original (teams4e-calendar-compose--payload t)))
      (teams4e-calendar-compose--render))
    (pop-to-buffer buffer '((display-buffer-reuse-window display-buffer-below-selected)
                            (window-height . 0.60)))
    buffer))

;;;###autoload
(defun teams4e-calendar-block-time (minutes)
  "Draft MINUTES of personal focus time in this calendar without submitting.
Use the free slot at point if it fits, otherwise offer the free-slot chooser.
The draft has no attendees or Teams link.
Only explicit submission saves it."
  (interactive (list (read-number "Focus block (minutes): " teams4e-calendar-focus-duration)))
  (unless (derived-mode-p 'teams4e-calendar-mode) (user-error "Open a calendar agenda first"))
  (unless (and (numberp minutes) (> minutes 0)) (user-error "Duration must be positive"))
  (unless (and (equal (teams4e-calendar--key) teams4e-calendar--loaded-key)
               (not teams4e-calendar--loading) (not teams4e-calendar--error))
    (user-error "Wait for a complete calendar range before blocking time"))
  (let ((fits (lambda ()
                (let ((slot (get-text-property (point) 'teams4e-calendar-item)))
                  (and (eq (car-safe slot) 'slot)
                       (>= (- (nth 3 slot) (teams4e-calendar--usable-slot-start (nth 2 slot)))
                           (* 60 minutes)))))))
    (unless (funcall fits) (teams4e-calendar-find-free-slot minutes))
    (unless (funcall fits) (user-error "Slot no longer fits; choose free time again")))
  (teams4e-calendar-compose--focus-draft minutes))

(defun teams4e-calendar-compose--focus-draft (minutes &optional slot)
  "Draft MINUTES of personal time in the validated SLOT or at point."
  (let* ((teams4e-calendar-new-duration minutes)
         (teams4e-calendar-new-online-meeting nil)
         (buffer (if slot (teams4e-calendar-create slot) (teams4e-calendar-create))))
    (with-current-buffer buffer
      (teams4e-calendar-compose--put "TITLE" "Focus time")
      (teams4e-calendar-compose--render))
    buffer))

(provide 'teams4e-calendar-create)
;;; teams4e-calendar-create.el ends here
