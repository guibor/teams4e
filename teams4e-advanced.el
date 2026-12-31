;;; teams4e-advanced.el --- Full native Teams workflows. -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Higher-level views and mutations layered on the small process/JSON core in
;; teams4e-ui.el.  Every server operation remains an argv-only invocation.

;;; Code:

(require 'teams4e-ui)
(require 'cl-lib)
(require 'crm)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)
(require 'xml)

(declare-function teams4e-transient "advanced")
(declare-function teams4e-compose-paste-inline-image "teams4e-compose" ())
(declare-function teams4e-meeting-availability "teams4e-meetings")
(declare-function teams4e-availability--submission-failed "teams4e-meetings" (buffer payload))
(declare-function agent-shell--resolve-config-designator "agent-shell"
                  (designator))
(declare-function agent-shell-insert "agent-shell" (&rest arguments))
(declare-function agent-shell-start "agent-shell" (&rest arguments))
(declare-function agent-shell--start "agent-shell" (&rest arguments))
(autoload 'teams4e-analyze-view "teams4e-companion"
  "Export the current filtered chat view and discuss it in Agent Shell." t)
(declare-function org-read-date "org" (&optional inactive to-time from-string prompt
                                                 default-time default-input))

(defvar teams4e-background-sync-interval)
(defvar teams4e-availability--payload)
(defvar teams4e-background-sync-max-backoff)
(defvar teams4e-bookmarks)
(defvar teams4e-confirm-apply)
(defvar teams4e-default-view)
(defvar teams4e-download-directory)
(defvar teams4e-draft-directory)
(defvar teams4e-mock-mode)
(defvar teams4e-meeting-proposal-activity-domain)
(defvar teams4e-meeting-availability-interval)
(defvar teams4e-meeting-proposal-default-comment)
(defvar teams4e-meeting-proposal-max-candidates)
(defvar teams4e-meeting-proposal-minimum-confidence)
(defvar teams4e-meeting-proposal-search-days)
(defvar teams4e-notifications)
(defvar teams4e-offline-mode)
(defvar teams4e-preview-delay)
(defvar teams4e-preview-on-move)
(defvar teams4e-sync-chat-limit)
(defvar teams4e-sync-days)
(defvar teams4e-sync-scope)
(defvar teams4e-status-style)
(defvar teams4e-thread-analysis-agent)
(defvar teams4e-thread-analysis-prompt)
(defvar agent-shell-agent-configs)

(defvar teams4e--active-query nil)
(defvar teams4e--active-filter-name nil)
(defvar teams4e--unread-filter-enabled nil)
(defvar teams4e--chat-directory nil
  "Session-only index of every chat returned by Microsoft Graph.")
(defvar teams4e--chat-directory-account nil
  "Account identity that owns `teams4e--chat-directory'.")
(defvar teams4e--chat-directory-refreshing nil
  "Non-nil while the complete Graph chat directory is refreshing.")
(defvar teams4e--marks (make-hash-table :test #'equal))
(defvar teams4e--selections (make-hash-table :test #'equal))
(defvar teams4e--action-history nil)
(defvar teams4e--undo-inflight nil)
(defvar teams4e--mark-execution nil
  "Frozen actions still awaiting completion in the active batch.")
(defvar teams4e--background-timer nil)
(defvar teams4e--background-failures 0)
(defvar teams4e--background-process nil)
(defvar teams4e--last-sync nil)
(defvar teams4e--mode-line " Teams: idle")
(defvar teams4e--jump-to-bottom-on-render)
(defconst teams4e--search-buffer-name "*Teams Search*")
(defconst teams4e--transcript-buffer-name "*Teams Meeting Transcript*")

(defvar-local teams4e--search-query nil)
(defvar-local teams4e--search-server nil)

(defvar-local teams4e-channel--team nil)
(defvar-local teams4e-channel--channel nil)
(defvar-local teams4e-channel--roots nil)
(defvar-local teams4e-channel--root nil)
(defvar-local teams4e-channel--messages nil)
(defvar-local teams4e-channel--request-id 0)
(defvar-local teams4e-channel--pending-message-id nil)

(defface teams4e-mark
  '((t :inherit font-lock-constant-face :weight bold))
  "Face for deferred mu4e-style action marks."
  :group 'teams4e)

(defface teams4e-channel-subject
  '((t :inherit font-lock-function-name-face :weight semi-bold))
  "Face for channel thread subjects."
  :group 'teams4e)

(defun teams4e--set-mode-line (text)
  "Set the global Teams mode-line TEXT and refresh displays."
  (setq teams4e--mode-line (concat " Teams: " text))
  (force-mode-line-update t))

;; An empty global-mode-string needs a string head, not a conditional form.
(unless global-mode-string (setq global-mode-string '("")))
(unless (member 'teams4e--mode-line global-mode-string)
  (setq global-mode-string
        (append global-mode-string '(teams4e--mode-line))))

(defun teams4e-mock-enable (&optional reset)
  "Enable the local persistent Teams mock; with RESET, restore seed state."
  (interactive "P")
  (teams4e--stop-server)
  (setq teams4e-mock-mode t
        teams4e-offline-mode nil
        teams4e--connected-as nil)
  (if reset
      (teams4e-mock-reset)
    (teams4e-status))
  (message "Teams local mock enabled%s" (if reset " and reset" "")))

(defun teams4e-mock-disable ()
  "Return the backend to shared-OAuth Microsoft Graph mode."
  (interactive)
  (teams4e--stop-server)
  (setq teams4e-mock-mode nil
        teams4e--connected-as nil)
  (message "Teams local mock disabled; live Graph mode selected"))

(defun teams4e-mock-reset ()
  "Reset the persistent local mock tenant to deterministic seed data."
  (interactive)
  (unless teams4e-mock-mode
    (user-error "Enable `teams4e-mock-mode' before resetting mock state"))
  (teams4e--run-json
   '("mock" "reset")
   (lambda (payload)
     (message "Reset Teams mock: %s chats, %s teams"
              (or (teams4e--get payload 'chats) 0)
              (or (teams4e--get payload 'teams) 0)))))

(defun teams4e-toggle-offline ()
  "Toggle credential-free cache-only reading."
  (interactive)
  (setq teams4e-offline-mode (not teams4e-offline-mode))
  (teams4e--set-mode-line
   (if teams4e-offline-mode "offline" "online"))
  (message "Teams cache-only mode %s"
           (if teams4e-offline-mode "enabled" "disabled"))
  (when (derived-mode-p 'teams4e-recent-mode)
    (teams4e-recent-refresh)))

(defun teams4e-cache-status ()
  "Display SQLite cache counts and last synchronization time."
  (interactive)
  (teams4e--run-json
   '("teams" "cache" "status")
   (lambda (payload)
     (let ((buffer (get-buffer-create "*Teams Cache*")))
       (with-current-buffer buffer
         (let ((inhibit-read-only t))
           (erase-buffer)
           (insert (format "Path: %s\n" (teams4e--get payload 'path)))
           (insert (format "Last sync: %s\n\n"
                           (or (teams4e--get payload 'lastSync) "never")))
           (insert "Resources\n---------\n")
           (dolist (item (teams4e--get payload 'resources))
             (insert (format "%s: %s\n" (car item) (cdr item))))
           (insert "\nMessages\n--------\n")
           (dolist (item (teams4e--get payload 'messages))
             (insert (format "%s: %s\n" (car item) (cdr item))))
           (special-mode)))
       (pop-to-buffer buffer)))))

(defun teams4e--sync-args (&optional all)
  "Return backend sync arguments; ALL requests channels as well as chats."
  (list "teams" "sync"
        "--scope" (if all "all" teams4e-sync-scope)
        "--chatLimit" (number-to-string teams4e-sync-chat-limit)
        "--days" (number-to-string teams4e-sync-days)))

(defun teams4e--notify-sync (payload)
  "Notify about incremental changes represented by sync PAYLOAD."
  (let ((new (or (teams4e--get payload 'newMessages) 0))
        (changed (or (teams4e--get payload 'changedMessages) 0)))
    (when (and teams4e-notifications (> new 0))
      (if (fboundp 'notifications-notify)
          (notifications-notify
           :title "Microsoft Teams"
           :body (format "%d new message%s" new (if (= new 1) "" "s"))
           :app-name "Emacs")
        (message "Teams: %d new message%s" new (if (= new 1) "" "s"))))
    (teams4e--set-mode-line
     (format "%d new, %d changed" new changed))))

(defun teams4e-sync (&optional all callback error-callback)
  "Synchronize Teams into SQLite.

With prefix ALL, include joined teams and channels.  CALLBACK receives the
summary.  ERROR-CALLBACK follows `teams4e--run-json'."
  (interactive "P")
  (teams4e--require-online)
  (teams4e--set-mode-line "syncing")
  (setq teams4e--background-process
        (teams4e--run-json
         (teams4e--sync-args all)
         (lambda (payload)
           (let ((errors (teams4e--get payload 'errors)))
             (setq teams4e--background-process nil)
             (if errors
                 (let ((detail
                        (concat
                         "Partial Teams synchronization:\n"
                         (mapconcat
                          (lambda (item)
                            (format "%s: %s"
                                    (or (teams4e--get item 'resource)
                                        "resource")
                                    (or (teams4e--get item 'error)
                                        "unknown error")))
                          errors "\n"))))
                   (teams4e--set-mode-line "sync partial")
                   (if error-callback
                       (funcall error-callback "partial" detail)
                     (teams4e--report-error
                      (teams4e--sync-args all) "partial" detail)))
               (setq teams4e--last-sync (current-time))
               (teams4e--notify-sync payload)
               (when-let ((buffer (teams4e--recent-buffer)))
                 (teams4e--load-chats
                  (lambda (chats)
                    (when (buffer-live-p buffer)
                      (with-current-buffer buffer
                        (teams4e--render-recent)))
                    (teams4e--enrich-members chats))))
               (when callback (funcall callback payload)))))
         (lambda (status detail)
           (setq teams4e--background-process nil)
           (teams4e--set-mode-line "sync failed")
           (if error-callback
               (funcall error-callback status detail)
             (teams4e--report-error
              (teams4e--sync-args all) status detail))))))

(defun teams4e--cancel-background-timer ()
  "Cancel the pending one-shot background synchronization timer."
  (when (timerp teams4e--background-timer)
    (cancel-timer teams4e--background-timer))
  (setq teams4e--background-timer nil))

(defun teams4e--schedule-background-sync (delay)
  "Schedule one background sync after DELAY seconds."
  (teams4e--cancel-background-timer)
  (setq teams4e--background-timer
        (run-at-time delay nil #'teams4e--background-sync-run)))

(defun teams4e--background-sync-run ()
  "Run one sync and schedule the next success or backed-off retry."
  (setq teams4e--background-timer nil)
  (if teams4e-offline-mode
      (teams4e--schedule-background-sync
       teams4e-background-sync-interval)
    (teams4e-sync
     nil
     (lambda (_payload)
       (setq teams4e--background-failures 0)
       (teams4e--schedule-background-sync
        teams4e-background-sync-interval))
     (lambda (status detail)
       (cl-incf teams4e--background-failures)
       (let ((delay
              (min teams4e-background-sync-max-backoff
                   (* teams4e-background-sync-interval
                      (expt 2 (1- teams4e--background-failures))))))
         (teams4e--report-error
          (teams4e--sync-args) status detail)
         (teams4e--set-mode-line (format "retry in %ds" delay))
         (teams4e--schedule-background-sync delay))))))

(define-minor-mode teams4e-background-sync-mode
  "Periodically synchronize Teams with retry/backoff and notifications."
  :global t
  :group 'teams4e
  (teams4e--cancel-background-timer)
  (if teams4e-background-sync-mode
      (progn
        (setq teams4e--background-failures 0)
        (teams4e--schedule-background-sync 1)
        (teams4e--set-mode-line "sync scheduled"))
    (teams4e--cancel-process teams4e--background-process)
    (setq teams4e--background-process nil)
    (teams4e--set-mode-line "idle")))

(defun teams4e--built-in-view-chat-p (chat view)
  "Return whether CHAT belongs to built-in inbox VIEW.

Active snoozes are absent from every ordinary view and appear only in the
`snoozed' view, matching the terminal client."
  (let ((snoozed (teams4e--snoozed-p chat)))
    (if (eq view 'snoozed)
        snoozed
      (and
       (not snoozed)
       (pcase view
         ('inbox (and (not (teams4e--muted-p chat))
                      (not (teams4e--handled-p chat))))
         ('all t)
         ('attention (and (not (teams4e--muted-p chat))
                          (not (teams4e--handled-p chat))
                          (teams4e--attention-p chat)))
         ('muted (teams4e--muted-p chat))
         ('unread (teams4e--unread-p chat))
         ('favorites (teams4e--favorite-p chat))
         ('handled (teams4e--handled-p chat))
         ('direct (equal (teams4e--get chat 'chatType) "oneOnOne"))
         ('group (equal (teams4e--get chat 'chatType) "group"))
         ('meeting (equal (teams4e--get chat 'chatType) "meeting"))
         ('upcoming (teams4e--meeting-upcoming-p chat))
         (_ t))))))

(defconst teams4e--built-in-view-symbols
  '(inbox all attention muted unread favorites handled snoozed
          direct group meeting upcoming)
  "Symbols interpreted as built-in views before function lookup.")

(defun teams4e--query-text-match-p (needle text)
  "Return non-nil when case-insensitive NEEDLE occurs in TEXT."
  (and (stringp text)
       (string-match-p (regexp-quote needle) text)))

(defun teams4e--query-term-chat-p (chat term)
  "Return whether CHAT matches one inbox query TERM."
  (let* ((case-fold-search t)
         (negated (string-prefix-p "-" term))
         (term (if negated (substring term 1) term))
         (label (teams4e--chat-label chat))
         (preview (teams4e--chat-preview chat))
         (type (teams4e--get chat 'chatType))
         (matched
          (cond
           ((member (downcase term) '("" "*" "all")) t)
           ((string-equal (downcase term) "inbox")
            (and (not (teams4e--muted-p chat))
                 (not (teams4e--triaged-p chat))))
           ((member (downcase term) '("muted" "hidden"))
            (teams4e--muted-p chat))
           ((string-equal (downcase term) "unread")
            (teams4e--unread-p chat))
           ((string-equal (downcase term) "read")
            (not (teams4e--unread-p chat)))
           ((member (downcase term) '("favorite" "favorites"))
            (teams4e--favorite-p chat))
           ((string-equal (downcase term) "handled")
            (teams4e--handled-p chat))
           ((string-equal (downcase term) "snoozed")
            (teams4e--snoozed-p chat))
           ((member (downcase term) '("attention" "important-to-me"))
            (teams4e--attention-p chat))
           ((member (downcase term) '("upcoming" "meeting:upcoming"))
            (teams4e--meeting-upcoming-p chat))
           ((member (downcase term) '("mentioned" "mention"))
            (teams4e--mentioned-user-p
             (teams4e--last-message chat)))
           ((member (downcase term) '("important" "priority"))
            (teams4e--important-p
             (teams4e--last-message chat)))
           ((member (downcase term) '("reply-to-me" "reply"))
            (teams4e--reply-to-own-p
             (teams4e--last-message chat)))
           ((member (downcase term) '("attachment" "attachments"))
            (seq-some
             (lambda (attachment)
               (not (member (teams4e--get attachment 'contentType)
                            '("messageReference"
                              "forwardedMessageReference"))))
             (teams4e--get (teams4e--last-message chat)
                            'attachments)))
           ((string-match "\\`type:\\(.+\\)\\'" term)
            (let ((wanted (downcase (match-string 1 term))))
              (equal type
                     (pcase wanted
                       ((or "direct" "oneonone") "oneOnOne")
                       (other other)))))
           ((string-equal (downcase term) "today")
            (when-let ((updated (teams4e--last-message-date-time chat)))
              (equal (teams4e--local-day-key updated)
                     (format-time-string "%Y-%m-%d"))))
           ((string-match "\\`after:\\([0-9]+\\)d\\'" term)
            (let ((updated (teams4e--last-message-date-time chat)))
              (and (stringp updated)
                   (condition-case nil
                       (time-less-p
                        (time-subtract
                         (current-time)
                         (days-to-time
                          (string-to-number (match-string 1 term))))
                        (date-to-time updated))
                     (error nil)))))
           ((string-match "\\`name:\\(.*\\)\\'" term)
            (teams4e--query-text-match-p
             (match-string 1 term) label))
           ((string-match "\\`message:\\(.*\\)\\'" term)
            (teams4e--query-text-match-p
             (match-string 1 term) preview))
           (t
            (or (teams4e--query-text-match-p term label)
                (teams4e--query-text-match-p term preview))))))
    (if negated (not matched) matched)))

(defun teams4e--positive-snoozed-term-p (term)
  "Return non-nil when TERM explicitly requests snoozed conversations."
  (and (stringp term)
       (not (string-prefix-p "-" term))
       (string-equal (downcase term) "snoozed")))

(defun teams4e--query-chat-p (chat query)
  "Return whether CHAT matches bookmark/filter QUERY.

Each textual clause excludes active snoozes unless it explicitly contains the
`snoozed' term.  Thus `snoozed unread' works while ordinary custom views keep
sleeping conversations out of the way."
  (cond
   ((and (symbolp query)
         (memq query teams4e--built-in-view-symbols))
    (teams4e--built-in-view-chat-p chat query))
   ((functionp query) (funcall query chat))
   ((symbolp query) (teams4e--built-in-view-chat-p chat query))
   ((stringp query)
    (seq-some
     (lambda (clause)
       (let ((terms (split-string-and-unquote (string-trim clause))))
         (and
          (or (seq-some #'teams4e--positive-snoozed-term-p terms)
              (not (teams4e--snoozed-p chat)))
          (seq-every-p
           (lambda (term) (teams4e--query-term-chat-p chat term))
           terms))))
     (split-string query "|" t)))
   (t t)))

(defun teams4e--view-chat-p (chat)
  "Return whether CHAT belongs to the active inbox view or query."
  (teams4e--ensure-active-view)
  (and
   (or (teams4e--meeting-view-p)
       (not (teams4e--message-less-meeting-p chat)))
   (or (teams4e--snoozed-view-p)
       (not (teams4e--snoozed-p chat)))
   (if teams4e--active-query
       (teams4e--query-chat-p chat teams4e--active-query)
     (teams4e--built-in-view-chat-p
      chat teams4e--active-view))
   (or (not teams4e--unread-filter-enabled)
       (teams4e--unread-p chat))))

(defun teams4e--meeting-only-query-p (query)
  "Return non-nil when QUERY restricts every clause to meeting rows."
  (cond
   ((memq query '(meeting upcoming)) t)
   ((stringp query)
    (let ((clauses (split-string query "|" t)))
      (and clauses
           (seq-every-p
            (lambda (clause)
              (seq-some
               (lambda (term)
                 (member (downcase term)
                         '("type:meeting" "upcoming" "meeting:upcoming")))
               (split-string-and-unquote (string-trim clause))))
            clauses))))
   (t nil)))

(defun teams4e--meeting-view-p ()
  "Return non-nil when the active headers view contains only meetings."
  (teams4e--ensure-active-view)
  (if teams4e--active-query
      (teams4e--meeting-only-query-p teams4e--active-query)
    (memq teams4e--active-view '(meeting upcoming))))

(defun teams4e--upcoming-view-p ()
  "Return non-nil when the active view requests only upcoming meetings."
  (let ((query (or teams4e--active-query teams4e--active-view)))
    (or (eq query 'upcoming)
        (and (stringp query)
             (let ((clauses (split-string query "|" t)))
               (and clauses
                    (seq-every-p
                     (lambda (clause)
                       (seq-some
                        (lambda (term)
                          (member (downcase term) '("upcoming" "meeting:upcoming")))
                        (split-string-and-unquote (string-trim clause))))
                     clauses)))))))

(defun teams4e--snoozed-only-query-p (query)
  "Return non-nil when every QUERY clause explicitly requests snoozed chats."
  (cond
   ((eq query 'snoozed) t)
   ((stringp query)
    (let ((clauses (split-string query "|" t)))
      (and clauses
           (seq-every-p
            (lambda (clause)
              (seq-some #'teams4e--positive-snoozed-term-p
                        (split-string-and-unquote (string-trim clause))))
            clauses))))
   (t nil)))

(defun teams4e--snoozed-view-p ()
  "Return non-nil when the active headers view contains only snoozed chats."
  (teams4e--ensure-active-view)
  (if teams4e--active-query
      (teams4e--snoozed-only-query-p teams4e--active-query)
    (eq teams4e--active-view 'snoozed)))

(defun teams4e--meeting-view-header-summary (visible)
  "Return compact next-meeting, conflict, and response context for VISIBLE."
  (when (teams4e--meeting-view-p)
    (let* ((now (current-time))
           (next (seq-find
                  (lambda (chat)
                    (and (teams4e--meeting-active-event-p chat)
                         (when-let ((boundary
                                     (or (teams4e--meeting-end-time chat)
                                         (teams4e--meeting-start-time chat))))
                           (time-less-p now boundary))))
                  visible))
           (conflicts
            (seq-count (lambda (chat) (teams4e--meeting-conflicts chat))
                       visible))
           (responses
            (seq-count
             (lambda (chat)
               (equal (teams4e--meeting-status-label chat) "Needs response"))
             visible))
           (calendar-errors
            (seq-count
             (lambda (chat)
               (teams4e--dig chat 'meetingContext 'eventError))
             teams4e--chats)))
      (format " - next %s - %d conflict%s - %d to respond%s%s"
              (if-let ((start (and next
                                   (teams4e--meeting-start-time next))))
                  (if (and (not (time-less-p now start))
                           (when-let ((end (teams4e--meeting-end-time next)))
                             (time-less-p now end)))
                      "now"
                    (format-time-string "%a %H:%M" start))
                "none")
              conflicts (if (= conflicts 1) "" "s") responses
              (if (teams4e--upcoming-view-p)
                  (format " - %dd lookup" (max 1 (min 60 teams4e-meeting-upcoming-days)))
                "")
              (if (> calendar-errors 0)
                  (format " - %d calendar unavailable" calendar-errors)
                "")))))

(defun teams4e--snoozed-wakes-before-p (left right)
  "Return non-nil when LEFT wakes before RIGHT."
  (let ((left-time (date-to-time (teams4e--snoozed-until left)))
        (right-time (date-to-time (teams4e--snoozed-until right))))
    (or (time-less-p left-time right-time)
        (and (time-equal-p left-time right-time)
             (string< (teams4e--chat-id left)
                      (teams4e--chat-id right))))))

(defun teams4e--order-visible-chats (chats)
  "Return a newly sorted copy of visible CHATS for the active view."
  (sort (copy-sequence chats)
        (cond
         ((teams4e--snoozed-view-p) #'teams4e--snoozed-wakes-before-p)
         ((teams4e--meeting-view-p) #'teams4e--meeting-starts-before-p)
         (t #'teams4e--chat-updated-p))))

(defun teams4e--active-filter-label ()
  "Return the display label for the active inbox filter."
  (teams4e--ensure-active-view)
  (concat
   (or teams4e--active-filter-name
       (symbol-name teams4e--active-view))
   (if teams4e--unread-filter-enabled " + unread only" "")))

(defun teams4e--status-spec (kind)
  "Return display text and help text for inbox status KIND."
  (if (eq teams4e-status-style 'letters)
      (pcase kind
        ('selected '("+" "Selected for a bulk action"))
        ('read '("i" "Queued: mark read"))
        ('unread '("u" "Queued: mark unread"))
        ('refile '("r" "Queued: refile until a new message"))
        ('favorite '("*" "Queued: toggle favorite"))
        ('favorite-on '("+*" "Queued: add favorite"))
        ('favorite-off '("-*" "Queued: remove favorite"))
        ('handled '("h" "Refiled until a new message"))
        ('snoozed '("z" "Snoozed"))
        ('captured '("c" "Captured in Org"))
        (_ '("?" "Unknown status")))
    (pcase kind
      ('selected '("+" "Selected for a bulk action"))
      ('read '("✓" "Queued: mark read"))
      ('unread '("○" "Queued: mark unread"))
      ('refile '("↦" "Queued: refile until a new message"))
      ('favorite '("★" "Queued: toggle favorite"))
      ('favorite-on '("+★" "Queued: add favorite"))
      ('favorite-off '("−★" "Queued: remove favorite"))
      ('handled '("↦" "Refiled until a new message"))
      ('snoozed '("◷" "Snoozed"))
      ('captured '("≡" "Captured in Org"))
      (_ '("?" "Unknown status")))))

(defun teams4e--status-token (kind)
  "Return a styled inbox status token for KIND."
  (pcase-let ((`(,text ,help) (teams4e--status-spec kind)))
    (propertize text 'face 'teams4e-mark 'help-echo help)))

(defun teams4e--action-mark-character (action)
  "Return the compact inbox marker for deferred ACTION."
  (teams4e--status-token action))

(defun teams4e--mark-character (chat)
  "Return selection and deferred-action marks for CHAT."
  (let* ((chat-id (teams4e--chat-id chat))
         (selected (gethash chat-id teams4e--selections))
         (action (gethash chat-id teams4e--marks))
         (triage (cond ((teams4e--handled-p chat) 'handled)
                       ((teams4e--snoozed-p chat) 'snoozed)))
         (captured (teams4e--captured-p chat)))
    (mapconcat
     #'identity
     (delq nil
           (list (and selected (teams4e--status-token 'selected))
                 (and action (teams4e--action-mark-character action))
                 (and triage (teams4e--status-token triage))
                 (and captured (teams4e--status-token 'captured))))
     "")))

(defun teams4e--set-handled-local (chat enabled)
  "Set CHAT's handled-until-new state to ENABLED without persisting."
  (let ((chat-id (teams4e--chat-id chat)))
    (if enabled
        (progn
          (puthash chat-id (teams4e--chat-marker chat)
                   teams4e--handled)
          (remhash chat-id teams4e--snoozed))
      (remhash chat-id teams4e--handled))))

(defun teams4e--set-snoozed-local (chat until)
  "Snooze CHAT until ISO timestamp UNTIL without persisting."
  (let ((chat-id (teams4e--chat-id chat)))
    (if until
        (progn
          (remhash chat-id teams4e--handled)
          (puthash chat-id until teams4e--snoozed))
      (remhash chat-id teams4e--snoozed))))

(defun teams4e--clear-triage-local (chat)
  "Clear handled and snoozed state for CHAT without persisting."
  (let ((chat-id (teams4e--chat-id chat)))
    (remhash chat-id teams4e--handled)
    (remhash chat-id teams4e--snoozed)))

(defun teams4e-toggle-handled ()
  "Toggle handled-until-new state for the current Teams conversation."
  (interactive)
  (teams4e--load-state)
  (let* ((chat (or (teams4e--chat-at-point)
                   (user-error "No Teams chat here")))
         (enabled (not (teams4e--handled-p chat))))
    (teams4e--set-handled-local chat enabled)
    (teams4e--save-state)
    (teams4e--refresh-visible-recent)
    (message "%s %s"
             (if enabled "Handled until a new message:" "Returned to inbox:")
             (teams4e--chat-label chat))))

(defun teams4e--parse-local-clock (value fallback-hour)
  "Parse local HH:MM VALUE, falling back to FALLBACK-HOUR:00."
  (if (and (stringp value)
           (string-match
            "\\`\\([01]?[0-9]\\|2[0-3]\\):\\([0-5][0-9]\\)\\'"
            (string-trim value)))
      (cons (string-to-number (match-string 1 (string-trim value)))
            (string-to-number (match-string 2 (string-trim value))))
    (cons fallback-hour 0)))

(defun teams4e--time-at-local-clock (base clock fallback-hour)
  "Return BASE's local date at CLOCK, using FALLBACK-HOUR when invalid."
  (pcase-let* ((`(,_second ,_minute ,_hour ,day ,month ,year . ,_)
                (decode-time base))
               (`(,hour . ,minute)
                (teams4e--parse-local-clock clock fallback-hour)))
    (encode-time 0 minute hour day month year)))

(defun teams4e--snooze-choice-time (key &optional now)
  "Return the wake time selected by KEY at NOW, or nil for unsnooze."
  (setq now (or now (current-time)))
  (pcase key
    (?m (time-add now (seconds-to-time (* 10 60))))
    (?1 (time-add now (seconds-to-time (* 60 60))))
    (?3 (time-add now (seconds-to-time (* 3 60 60))))
    (?e (let ((end (teams4e--time-at-local-clock
                    now teams4e-workday-end 18)))
          (if (time-less-p now end)
              end
            (teams4e--time-at-local-clock
             (time-add now (days-to-time 1))
             teams4e-workday-start 7))))
    (?t (teams4e--time-at-local-clock
         (time-add now (days-to-time 1)) teams4e-workday-start 7))
    (?w (teams4e--time-at-local-clock
         (time-add now (days-to-time 7)) teams4e-workday-start 7))
    (?d (require 'org)
        (org-read-date nil t nil "Snooze Teams chat until: "))
    (?u nil)
    (_ (user-error "Unknown Teams snooze choice"))))

(defun teams4e--read-snooze-time ()
  "Prompt for a TUI-style snooze expiry, returning nil to unsnooze."
  (teams4e--snooze-choice-time
   (read-char-choice
    (concat "Snooze: [m] 10m  [1] 1h  [3] 3h  [e] workday  "
            "[t] tomorrow  [w] week  [d] date  [u] unsnooze: ")
    '(?m ?1 ?3 ?e ?t ?w ?d ?u))))

(defun teams4e--neighbor-visible-chat-id (chat-id)
  "Return the next stable visible chat ID adjacent to CHAT-ID."
  (let* ((ids (mapcar #'teams4e--chat-id
                      (teams4e--order-visible-chats
                       (seq-filter #'teams4e--view-chat-p teams4e--chats))))
         (index (seq-position ids chat-id #'equal)))
    (when index
      (or (nth (1+ index) ids)
          (and (> index 0) (nth (1- index) ids))))))

(defun teams4e--apply-snooze-time (time)
  "Apply snooze wake TIME to the current chat and keep selection useful."
  (teams4e--load-state)
  (let* ((chat (or (teams4e--chat-at-point)
                   (user-error "No Teams chat here")))
         (chat-id (teams4e--chat-id chat))
         (next-id (teams4e--neighbor-visible-chat-id chat-id))
         (until (and time (format-time-string "%Y-%m-%dT%H:%M:%S%z" time))))
    (teams4e--set-snoozed-local chat until)
    (teams4e--save-state)
    (let ((teams4e--inhibit-reader-follow t))
      (teams4e--refresh-visible-recent)
      (when-let ((buffer (teams4e--recent-buffer)))
        (with-current-buffer buffer
          (unless (teams4e--view-chat-p chat)
            (teams4e--recent-restore-selection next-id)))))
    (when-let ((buffer (teams4e--recent-buffer)))
      (with-current-buffer buffer
        (teams4e--follow-selected-chat)))
    (if until
        (message "Snoozed %s until %s"
                 (teams4e--chat-label chat)
                 (format-time-string "%a %H:%M" time))
      (message "Unsnoozed %s" (teams4e--chat-label chat)))))

(defun teams4e-snooze-quick ()
  "Snooze the current conversation for `teams4e-default-snooze-minutes'."
  (interactive)
  (teams4e--apply-snooze-time
   (time-add
    (current-time)
    (seconds-to-time
     (* 60 (max 1 teams4e-default-snooze-minutes))))))

(defun teams4e-snooze ()
  "Choose a wake time and snooze or unsnooze the current conversation."
  (interactive)
  (teams4e--apply-snooze-time (teams4e--read-snooze-time)))

(defun teams4e-clear-triage ()
  "Clear handled and snoozed state for the current Teams conversation."
  (interactive)
  (teams4e--load-state)
  (let ((chat (or (teams4e--chat-at-point)
                  (user-error "No Teams chat here"))))
    (teams4e--clear-triage-local chat)
    (teams4e--save-state)
    (teams4e--refresh-visible-recent)
    (message "Cleared local triage for %s"
             (teams4e--chat-label chat))))

(defun teams4e--recent-entry-advanced (chat)
  "Build an inbox row for CHAT including deferred marks."
  (list (teams4e--chat-id chat)
        (teams4e--recent-columns chat (teams4e--mark-character chat))))

(defun teams4e--render-recent ()
  "Render the active saved/built-in inbox view and preserve selection."
  (teams4e--cancel-recent-redraw)
  (teams4e--captured-chat-table)
  (let* ((started (float-time))
         (selected (teams4e--recent-selected-id))
         (visible (seq-filter #'teams4e--view-chat-p
                              teams4e--chats))
         (visible (teams4e--order-visible-chats visible))
         (unread-count (seq-count #'teams4e--unread-p
                                  teams4e--chats)))
    (teams4e--configure-recent-format)
    (setq tabulated-list-entries
          (mapcar #'teams4e--recent-entry-advanced visible)
          header-line-format
          (format (concat "Teams %s - %d shown - %d unread - "
                          "%d selected - %d queued%s%s%s%s")
                  (teams4e--active-filter-label)
                  (length visible) unread-count
                  (hash-table-count teams4e--selections)
                  (hash-table-count teams4e--marks)
                  (if teams4e-offline-mode " - OFFLINE" "")
                  (if teams4e-mock-mode " - MOCK" "")
                  (teams4e--inbox-source-suffix)
                  (or (teams4e--meeting-view-header-summary visible) "")))
    (teams4e--set-mode-line
     (format "%d unread%s" unread-count
             (if teams4e-mock-mode " mock" "")))
    (tabulated-list-print t)
    (teams4e--recent-restore-selection selected)
    (teams4e--follow-selected-chat)
    (teams4e--record-performance
     "Inbox render" (* 1000.0 (- (float-time) started))
     :transport "emacs" :items (length visible))))

(defun teams4e--apply-inbox-query (query name)
  "Apply inbox QUERY under display NAME and redraw the headers buffer."
  (when (or (eq query 'all)
            (and (stringp query)
                 (string-equal (string-trim query) "all")))
    (setq teams4e--unread-filter-enabled nil))
  (setq teams4e--active-query query
        teams4e--active-filter-name name
        tabulated-list-sort-key nil)
  (when (teams4e--meeting-view-p)
    (teams4e--enrich-meetings teams4e--chats t))
  (if (derived-mode-p 'teams4e-recent-mode)
      (teams4e--render-recent)
    (teams4e-inbox)))

(defun teams4e--ask-bookmark ()
  "Read and return one entry from `teams4e-bookmarks'."
  (unless teams4e-bookmarks
    (user-error "No Teams bookmarks are configured"))
  (let* ((prompt
          (concat
           "Teams bookmark: "
           (mapconcat
            (lambda (bookmark)
              (format "[%c]%s"
                      (plist-get bookmark :key)
                      (plist-get bookmark :name)))
            teams4e-bookmarks ", ")
           " "))
         (key (read-char prompt)))
    (or (seq-find
         (lambda (bookmark) (eq key (plist-get bookmark :key)))
         teams4e-bookmarks)
        (user-error "Unknown Teams bookmark key %c" key))))

(defun teams4e-bookmark-jump (&optional edit)
  "Filter the inbox using a shortcut bookmark.

With EDIT non-nil, edit a string bookmark query before applying it, matching
the distinction between mu4e's `b' and `B' commands."
  (interactive)
  (let* ((bookmark (teams4e--ask-bookmark))
         (name (plist-get bookmark :name))
         (query (plist-get bookmark :query)))
    (when edit
      (unless (stringp query)
        (user-error "This Teams bookmark uses a function and cannot be edited"))
      (setq query (read-string (format "Edit %s query: " name) query)
            name (format "%s (edited)" name)))
    (if (and (not edit)
             (or (eq query 'unread)
                 (and (stringp query)
                      (string-equal (string-trim query) "unread"))))
        (teams4e-filter-unread)
      (teams4e--apply-inbox-query query name))))

(defun teams4e-bookmark-edit ()
  "Edit and apply a configured Teams inbox bookmark."
  (interactive)
  (teams4e-bookmark-jump t))

(defun teams4e-filter (query)
  "Apply an ad hoc mu4e-style inbox QUERY to the Teams headers buffer."
  (interactive
   (list
    (read-string
     "Teams inbox query: "
     (and (stringp teams4e--active-query)
          teams4e--active-query))))
  (teams4e--apply-inbox-query
   query (if (string-empty-p query) "all" query)))

(defun teams4e--set-unread-filter (enabled)
  "Set the independent unread-only overlay to ENABLED and redraw headers."
  (setq teams4e--unread-filter-enabled (and enabled t))
  (when-let ((buffer (if (derived-mode-p 'teams4e-recent-mode)
                          (current-buffer)
                        (teams4e--recent-buffer))))
    (with-current-buffer buffer
      (when (derived-mode-p 'teams4e-recent-mode)
        (teams4e--render-recent)))))

(defun teams4e-filter-unread ()
  "Enable unread-only filtering without replacing the active inbox filter."
  (interactive)
  (when (teams4e--plain-unread-query-p teams4e--active-query)
    (setq teams4e--active-query nil
          teams4e--active-filter-name nil))
  (teams4e--set-unread-filter t)
  (message "Teams unread-only filter enabled for %s"
           (or teams4e--active-filter-name
               (symbol-name teams4e--active-view))))

(defun teams4e--plain-unread-query-p (query)
  "Return non-nil when QUERY is the legacy standalone unread query."
  (or (eq query 'unread)
      (and (stringp query)
           (string-equal (string-trim query) "unread"))))

;;;###autoload
(defun teams4e-toggle-unread-filter ()
  "Toggle unread-only filtering on top of the active inbox view.

Also repairs sessions left in the old destructive unread-query state by
clearing that legacy query with the overlay disabled."
  (interactive)
  (if (teams4e--plain-unread-query-p teams4e--active-query)
      (progn
        (setq teams4e--active-query nil
              teams4e--active-filter-name nil)
        (teams4e--set-unread-filter nil))
    (teams4e--set-unread-filter (not teams4e--unread-filter-enabled)))
  (message "Teams unread-only filter %s for %s"
           (if teams4e--unread-filter-enabled "enabled" "disabled")
           (or teams4e--active-filter-name
               (symbol-name teams4e--active-view))))

(defun teams4e-bookmark-define (query name key)
  "Define session bookmark QUERY with NAME and shortcut KEY.

This mirrors `mu4e-bookmark-define'.  Persist personal definitions by setting
`teams4e-bookmarks' in the dotfile."
  (setq teams4e-bookmarks
        (seq-remove
         (lambda (bookmark) (eq key (plist-get bookmark :key)))
         teams4e-bookmarks))
  (setq teams4e-bookmarks
        (append teams4e-bookmarks
                (list (list :name name :query query :key key)))))

(defun teams4e-select-view ()
  "Select a built-in inbox filter or run a saved search view."
  (interactive)
  (teams4e--load-state)
  (let ((built-ins '("inbox" "attention" "all" "handled" "snoozed"
                     "muted" "unread" "favorites" "direct" "group"
                     "meeting"))
        saved)
    (maphash (lambda (name _query) (push (concat "search: " name) saved))
             teams4e--saved-views)
    (let ((choice (completing-read "Teams view: "
                                   (append built-ins (sort saved #'string<))
                                   nil t)))
      (if (string-prefix-p "search: " choice)
          (teams4e-search
           (gethash (substring choice 8) teams4e--saved-views))
        (setq teams4e--active-view (intern choice)
              teams4e--active-query nil
              teams4e--active-filter-name nil
              tabulated-list-sort-key nil)
        (when (derived-mode-p 'teams4e-recent-mode)
          (teams4e--render-recent))))))

(defun teams4e-save-view (name query)
  "Persist cached search QUERY under NAME."
  (interactive
   (list (read-string "Saved Teams view name: ")
         (read-string "Cached message query: ")))
  (teams4e--load-state)
  (when (or (string-empty-p (string-trim name))
            (string-empty-p (string-trim query)))
    (user-error "Saved view name and query are required"))
  (puthash (string-trim name) (string-trim query)
           teams4e--saved-views)
  (teams4e--save-state)
  (message "Saved Teams search view %s" name))

(defun teams4e-delete-view ()
  "Delete one persisted cached search view."
  (interactive)
  (teams4e--load-state)
  (let (names)
    (maphash (lambda (name _query) (push name names))
             teams4e--saved-views)
    (let ((name (completing-read "Delete Teams view: " names nil t)))
      (remhash name teams4e--saved-views)
      (teams4e--save-state)
      (message "Deleted Teams view %s" name))))

(defun teams4e-sort ()
  "Choose the current tabulated inbox sort column."
  (interactive)
  (unless (derived-mode-p 'teams4e-recent-mode)
    (user-error "Open the Teams inbox first"))
  (let ((choice (completing-read
                 "Sort Teams inbox by: "
                 '("Message time" "Type" "Conversation" "Last message") nil t)))
    (setq tabulated-list-sort-key
          (cons choice (equal choice "Message time")))
    (tabulated-list-print t)))

(defvar teams4e-search-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'teams4e-search-open)
    (define-key map (kbd "j") #'next-line)
    (define-key map (kbd "k") #'previous-line)
    (define-key map (kbd "g") #'teams4e-search-refresh)
    (define-key map (kbd "q") #'teams4e-quit)
    map)
  "Keymap for cached or server Teams search results.")

(define-derived-mode teams4e-search-mode tabulated-list-mode "Teams-Search"
  "Major mode for Teams cache and ephemeral server search results."
  (setq tabulated-list-format
        [("Date" 16 t) ("Sender" 20 t) ("Scope" 10 t) ("Message" 70 nil)]
        tabulated-list-padding 1)
  (tabulated-list-init-header))

(defun teams4e--search-entry (message)
  "Build one tabulated cache/server search row from MESSAGE."
  (let* ((context (or (teams4e--get message 'searchContext)
                      (teams4e--get message 'cacheContext)))
         (scope (or (teams4e--get context 'scopeKind) ""))
         (body-text (teams4e--message-body message))
         (body (replace-regexp-in-string
                "[\n\r\t ]+" " "
                (if (string-empty-p body-text)
                    (teams4e--html-to-text
                     (or (teams4e--get context 'summary) ""))
                  body-text))))
    (list message
          (vector
           (teams4e--format-date (teams4e--get message 'createdDateTime))
           (teams4e--message-sender message)
           scope
           (truncate-string-to-width body 70 nil nil "...")))))

(defun teams4e--show-search-results (payload query source)
  "Display search PAYLOAD for QUERY, labelled with SOURCE."
  (let ((buffer (get-buffer-create teams4e--search-buffer-name))
        (results (teams4e--payload-list payload)))
    (with-current-buffer buffer
      (teams4e-search-mode)
      (setq teams4e--search-query query
            teams4e--search-server (string-equal source "server"))
      (setq tabulated-list-entries
            (mapcar #'teams4e--search-entry
                    results)
            header-line-format
            (format "Teams %s search: %s - %d result%s"
                    source query (length results)
                    (if (= (length results) 1)
                        "" "s")))
      (tabulated-list-print t))
    (pop-to-buffer buffer)))

(defun teams4e-search (&optional query server)
  "Search Teams messages.

The default searches the existing private SQLite cache.  With a prefix argument
SERVER, use Microsoft Search ephemerally and hydrate a selected hit through the
normal reader without adding a second search cache."
  (interactive (list nil current-prefix-arg))
  (when (and server teams4e-offline-mode)
    (user-error "Server search is unavailable in Teams offline mode"))
  (setq query (or query (read-string
                         (if server
                             "Search Teams on Microsoft Graph: "
                           "Search cached Teams messages: "))))
  (when (string-empty-p (string-trim query))
    (user-error "Search query is empty"))
  (let ((args (if server
                  (list "teams" "search" "messages" "--query" query
                        "--limit" "100")
                (list "teams" "cache" "search" "--query" query
                      "--limit" "250")))
        (source (if server "server" "cache")))
    (teams4e--run-json
   args
   (lambda (payload)
     (teams4e--show-search-results payload query source))
   (lambda (status detail)
     (let ((buffer (get-buffer-create teams4e--search-buffer-name)))
       (with-current-buffer buffer
         (teams4e-search-mode)
         (setq teams4e--search-query query
               teams4e--search-server server)
         (setq tabulated-list-entries nil
               header-line-format
               (format "Teams %s search failed - see *M365 Errors*" source))
         (tabulated-list-print t))
       (pop-to-buffer buffer))
     (teams4e--report-error args status detail)))))

(defun teams4e-search-refresh ()
  "Repeat the current Teams search against its original source."
  (interactive)
  (unless (and (stringp teams4e--search-query)
               (not (string-empty-p teams4e--search-query)))
    (user-error "This search buffer has no query to refresh"))
  (teams4e-search teams4e--search-query
                         teams4e--search-server))

(defun teams4e-server-search (&optional query)
  "Search Teams messages ephemerally through Microsoft Search."
  (interactive)
  (teams4e-search query t))

(defun teams4e--chat-directory-account-key ()
  "Return the stable identity used to scope the session chat directory."
  (or teams4e--connected-user-id teams4e--connected-as))

(defun teams4e--merge-chat-directory (payload)
  "Merge chat directory PAYLOAD into canonical chat objects and return them."
  (let ((known (make-hash-table :test #'equal))
        merged)
    (dolist (chat teams4e--chat-directory)
      (when-let ((id (teams4e--chat-id chat)))
        (puthash id chat known)))
    ;; Inbox objects win when an older directory object has the same ID.
    (dolist (chat teams4e--chats)
      (when-let ((id (teams4e--chat-id chat)))
        (puthash id chat known)))
    (dolist (chat (teams4e--get payload 'chats))
      (let* ((id (teams4e--chat-id chat))
             (old (and id (gethash id known)))
             (canonical
              (if old
                  (car (teams4e--reuse-chat-object old chat))
                chat))
             (members (teams4e--get canonical 'members)))
        (when (and id (listp members))
          ;; Partial expanded rosters are still useful completion hints.
          (puthash id (or members teams4e--no-members)
                   teams4e--member-cache))
        (push canonical merged)))
    (setq teams4e--chat-directory
          (sort (nreverse merged) #'teams4e--chat-updated-p)
          teams4e--chat-directory-account
          (teams4e--chat-directory-account-key))
    teams4e--chat-directory))

(defun teams4e--chat-directory-choice (chat)
  "Return one rich, unique completion label for directory CHAT."
  (let* ((label (teams4e--chat-label chat))
         (members (teams4e--member-names chat))
         (member-text (and members (string-join members ", "))))
    (string-trim-right
     (format "%-8s %s%s  [%s]  %s"
             (teams4e--chat-type-label chat)
             label
             (if (and member-text (not (string-equal label member-text)))
                 (concat " | " member-text)
               "")
             (teams4e--short-id chat)
             (teams4e--format-date
              (teams4e--get chat 'lastUpdatedDateTime))))))

(defun teams4e--choose-directory-chat (chats)
  "Fuzzy-select and open one existing chat from CHATS."
  (let ((pairs (mapcar (lambda (chat)
                         (cons (teams4e--chat-directory-choice chat) chat))
                       chats)))
    (unless pairs (user-error "No Teams chats are available"))
    (let* ((choice (string-trim (completing-read
                    (format "Existing Teams chat (%d): " (length pairs))
                    pairs nil nil)))
           (chat (cdr (assoc choice pairs))))
      (cond
       (chat (teams4e-open-chat chat))
       ((not (string-empty-p choice))
        ;; A cache-first chooser may not yet contain a cold/old chat.
        (teams4e--find-chat-by-query choice))))))

(defun teams4e--refresh-chat-directory (&optional callback quiet)
  "Refresh the complete Graph directory, then invoke CALLBACK.
When QUIET is non-nil, report failure without opening diagnostics."
  (when teams4e-offline-mode
    (user-error "The complete chat directory requires online mode"))
  (setq teams4e--chat-directory-refreshing t)
  (teams4e--run-json
   '("teams" "chat" "directory")
   (lambda (payload)
     (setq teams4e--chat-directory-refreshing nil)
     (let ((chats (teams4e--merge-chat-directory payload)))
       (if callback
           (funcall callback chats)
         (unless quiet
           (message "Teams chat directory refreshed: %d chats" (length chats))))))
   (lambda (status detail)
     (setq teams4e--chat-directory-refreshing nil)
     (if quiet
         (message "Teams chat directory refresh failed; cached chats remain available")
       (teams4e--report-error '("teams" "chat" "directory") status detail)))))

(defun teams4e--ensure-chat-directory (callback &optional refresh)
  "Pass the fastest available account-scoped chat directory to CALLBACK.
With REFRESH non-nil, wait for a complete Graph reload.  Otherwise use the
session index or SQLite immediately and refresh Graph quietly in background."
  (let ((account (teams4e--chat-directory-account-key))
        (origin (current-buffer)))
    (cond
     (refresh
      (message "Refreshing every existing Teams chat...")
      (teams4e--refresh-chat-directory
       (lambda (chats)
         (when (buffer-live-p origin)
           (with-current-buffer origin (funcall callback chats))))))
     ((and teams4e--chat-directory
           (equal account teams4e--chat-directory-account))
      (unless (or teams4e-offline-mode teams4e--chat-directory-refreshing)
        (teams4e--refresh-chat-directory nil t))
      (funcall callback teams4e--chat-directory))
     (t
      (teams4e--run-json
       '("teams" "cache" "chat" "list")
       (lambda (payload)
         (let ((cached (teams4e--payload-list payload)))
           (if cached
               (let ((chats
                      (teams4e--merge-chat-directory
                       `((chats . ,cached)))))
                 (unless (or teams4e-offline-mode
                             teams4e--chat-directory-refreshing)
                   (teams4e--refresh-chat-directory nil t))
                 (when (buffer-live-p origin)
                   (with-current-buffer origin (funcall callback chats))))
             (if teams4e-offline-mode
                 (user-error "No cached Teams chats are available")
               (teams4e--refresh-chat-directory
                (lambda (chats)
                  (when (buffer-live-p origin)
                    (with-current-buffer origin
                      (funcall callback chats)))))))))
       (lambda (_status _detail)
         ;; Older/custom adapters may not expose the optional SQLite command.
         (if teams4e--chats
             (let ((chats
                    (teams4e--merge-chat-directory
                     `((chats . ,teams4e--chats)))))
               (unless (or teams4e-offline-mode
                           teams4e--chat-directory-refreshing)
                 (teams4e--refresh-chat-directory nil t))
               (when (buffer-live-p origin)
                 (with-current-buffer origin (funcall callback chats))))
           (if teams4e-offline-mode
               (user-error "No cached Teams chats are available")
             (teams4e--refresh-chat-directory
              (lambda (chats)
                (when (buffer-live-p origin)
                  (with-current-buffer origin
                    (funcall callback chats)))))))))))))

(defun teams4e--find-chat-by-query (query)
  "Find and open an existing chat through legacy literal server QUERY."
  (when teams4e-offline-mode
    (user-error "Finding chats beyond recents requires online mode"))
  (setq query (string-trim query))
  (when (string-empty-p query) (user-error "Chat search query is empty"))
  (message "Finding Teams chats beyond recents...")
  (teams4e--run-json
   (list "teams" "chat" "find" "--query" query)
   (lambda (payload)
     (let* ((chats (teams4e--get payload 'chats))
            (incomplete (> (or (teams4e--get payload 'memberErrors) 0) 0))
            (index 0)
            (choices
             (mapcar
              (lambda (chat)
                (let* ((members (teams4e--get chat 'members))
                       (names (mapconcat
                               (lambda (member)
                                 (let ((name (teams4e--get member 'displayName))
                                       (email (teams4e--get member 'email)))
                                   (if (and name email) (format "%s <%s>" name email)
                                     (or name email "Unknown"))))
                               members ", "))
                       (topic (teams4e--get chat 'topic))
                       (title (if (and topic (not (string-empty-p topic))) topic
                                (if (string-empty-p names) "Untitled chat" names))))
                  (cons (format "%s  %s%s  [%d]"
                                (or (teams4e--get chat 'chatType) "chat")
                                (replace-regexp-in-string "[\n\r\t]+" " " title)
                                (if (and topic (not (string-empty-p topic))
                                         (not (string-empty-p names)))
                                    (concat " | " (replace-regexp-in-string "[\n\r\t]+" " " names)) "")
                                (cl-incf index)) chat))) chats)))
       (unless choices
         (user-error "%s" (if incomplete
                                "No matches; some participant lists were unavailable, so search is incomplete"
                              (format "No chats match %s" query))))
       (let* ((choice (completing-read
                       (format "Chat (%d matches%s): " (length choices)
                               (if incomplete "; participant search incomplete" ""))
                       choices nil t))
              (chat (cdr (assoc choice choices))))
         (when chat
           (when (teams4e--get chat 'membersLoaded)
             (puthash (teams4e--chat-id chat) (or (teams4e--get chat 'members) teams4e--no-members)
                      teams4e--member-cache))
           (teams4e-open-chat (or (teams4e--find-chat (teams4e--chat-id chat)) chat))))))))

;;;###autoload
(defun teams4e-find-chat (&optional query refresh)
  "Fuzzy-select any existing chat without requiring an initial query.

The interactive command loads every chat once per account/session, then lets
the active Emacs completion system filter names, topics, participants, types,
and IDs locally.  With prefix REFRESH, reload the directory.  A non-nil QUERY
retains the older literal server-search entry point for callers and scripts.
This command never creates a conversation."
  (interactive (list nil current-prefix-arg))
  (if query
      (teams4e--find-chat-by-query query)
    (teams4e--ensure-chat-directory #'teams4e--choose-directory-chat refresh)))

(defun teams4e-search-open ()
  "Open the source transcript for the cached search result at point."
  (interactive)
  (let* ((message (or (tabulated-list-get-id)
                      (user-error "No search result on this row")))
         (context (or (teams4e--get message 'searchContext)
                      (teams4e--get message 'cacheContext)))
         (scope (teams4e--get context 'scopeKind))
         (message-id (teams4e--get message 'id)))
    (pcase scope
      ("chat"
       (let* ((chat-id (teams4e--get context 'scopeId))
              (chat (or (teams4e--find-chat chat-id)
                        `((id . ,chat-id) (topic . "Cached chat")))))
         (teams4e-open-chat chat nil t message-id)))
      ("channel"
       (let* ((server-result (teams4e--get message 'searchContext))
              (team-id (teams4e--get context 'teamId))
              (channel-id (teams4e--get context 'channelId))
              (root-id (teams4e--get context 'rootMessageId))
              (root-id (if (and (stringp root-id)
                                (not (string-empty-p root-id)))
                           root-id
                         message-id))
              (team `((id . ,team-id)
                      (displayName . ,(if server-result
                                          "Search result team"
                                        "Cached team"))))
              (channel `((id . ,channel-id)
                         (displayName . ,(if server-result
                                            "Search result channel"
                                          "Cached channel")))))
         (teams4e--run-json
          (if server-result
              (list "teams" "channel" "message" "list"
                    "--teamId" team-id "--channelId" channel-id)
            (list "teams" "cache" "channel" "message" "list"
                  "--teamId" team-id "--channelId" channel-id
                  "--limit" "1000000"))
          (lambda (payload)
            (let* ((roots (teams4e--payload-list payload))
                   (root
                    (or (seq-find
                         (lambda (candidate)
                           (equal root-id (teams4e--get candidate 'id)))
                         roots)
                        (and (equal root-id message-id) message)
                        `((id . ,root-id)
                          (body . ((contentType . "text")
                                   (content . "Cached thread")))))))
              (teams4e-open-channel-thread team channel root)
              (with-current-buffer teams4e--read-buffer-name
                (setq teams4e-channel--pending-message-id
                      message-id)))))))
      (_ (user-error "Search result has no supported source context")))))

(defun teams4e--visible-chats ()
  "Return chats shown by the current inbox view and overlays."
  (seq-filter #'teams4e--view-chat-p teams4e--chats))

(defun teams4e--selected-chats ()
  "Return selected chats in current inbox order."
  (seq-filter
   (lambda (chat)
     (gethash (teams4e--chat-id chat) teams4e--selections))
   teams4e--chats))

(defun teams4e-toggle-selection ()
  "Toggle bulk selection for the inbox chat at point and move forward."
  (interactive)
  (unless (derived-mode-p 'teams4e-recent-mode)
    (user-error "Chat selection works in the Teams inbox"))
  (let* ((chat (teams4e--chat-at-point))
         (chat-id (teams4e--chat-id chat)))
    (if (gethash chat-id teams4e--selections)
        (remhash chat-id teams4e--selections)
      (puthash chat-id t teams4e--selections))
    (teams4e--render-recent)
    (teams4e-recent-next)))

(defun teams4e-toggle-visible-selections ()
  "Select all visible inbox chats, or clear them when all are selected."
  (interactive)
  (unless (derived-mode-p 'teams4e-recent-mode)
    (user-error "Chat selection works in the Teams inbox"))
  (let* ((visible (teams4e--visible-chats))
         (all-selected
          (and visible
               (seq-every-p
                (lambda (chat)
                  (gethash (teams4e--chat-id chat)
                           teams4e--selections))
                visible))))
    (unless visible (user-error "No visible Teams chats to select"))
    (dolist (chat visible)
      (let ((chat-id (teams4e--chat-id chat)))
        (if all-selected
            (remhash chat-id teams4e--selections)
          (puthash chat-id t teams4e--selections))))
    (teams4e--render-recent)
    (message "%s %d visible Teams chat%s"
             (if all-selected "Cleared" "Selected")
             (length visible) (if (= (length visible) 1) "" "s"))))

(defun teams4e-mark-action (action)
  "Defer ACTION for the inbox chat at point."
  (interactive)
  (unless (derived-mode-p 'teams4e-recent-mode)
    (user-error "Deferred actions work in the Teams inbox"))
  (let ((chat (teams4e--chat-at-point)))
    (when (assoc (teams4e--chat-id chat) teams4e--mark-execution)
      (user-error "This Teams action is already being applied"))
    (puthash (teams4e--chat-id chat) action teams4e--marks)
    (teams4e--render-recent)
    (teams4e-recent-next)))

(defun teams4e-mark-read-later ()
  "Defer marking the current inbox chat read."
  (interactive)
  (teams4e-mark-action 'read))

(defun teams4e-mark-refile-later ()
  "Defer refiling the current chat until a newer message arrives."
  (interactive)
  (teams4e-mark-action 'refile))

(defun teams4e-mark-unread-later ()
  "Defer marking the current inbox chat unread."
  (interactive)
  (teams4e-mark-action 'unread))

(defun teams4e-mark-favorite-later ()
  "Defer toggling favorite state for the current inbox chat."
  (interactive)
  (teams4e-mark-action 'favorite))

(defun teams4e-unmark ()
  "Remove the deferred action and bulk selection on the current chat."
  (interactive)
  (let ((chat (teams4e--chat-at-point)))
    (when (assoc (teams4e--chat-id chat) teams4e--mark-execution)
      (user-error "This Teams action is already being applied"))
    (remhash (teams4e--chat-id chat) teams4e--marks)
    (remhash (teams4e--chat-id chat) teams4e--selections)
    (teams4e--render-recent)))

(defun teams4e-unmark-all ()
  "Discard every deferred action and bulk selection in the Teams inbox."
  (interactive)
  (when teams4e--mark-execution
    (user-error "Wait for the active Teams actions before clearing marks"))
  (clrhash teams4e--marks)
  (clrhash teams4e--selections)
  (teams4e--refresh-visible-recent)
  (message "Cleared Teams selections and deferred actions"))

(defun teams4e--set-favorite (chat enabled)
  "Set CHAT favorite state to ENABLED and return its inverse history item."
  (let* ((chat-id (teams4e--chat-id chat))
         (was-favorite (teams4e--favorite-p chat)))
    (if enabled
        (puthash chat-id t teams4e--favorites)
      (remhash chat-id teams4e--favorites))
    (teams4e--save-state)
    (list :kind 'favorite :chat-id chat-id :enabled was-favorite)))

(defun teams4e--apply-favorite (chat)
  "Toggle local favorite state for CHAT and return its inverse history item."
  (teams4e--set-favorite
   chat (not (teams4e--favorite-p chat))))

(defun teams4e--record-completed-actions (completed)
  "Prepend inverse COMPLETED actions to the undo history."
  (when completed
    (setq teams4e--action-history
          (append completed teams4e--action-history))))

(defun teams4e--execute-mark-list (items completed)
  "Show all read-state changes in ITEMS immediately, then confirm serially.
COMPLETED holds inverse actions already confirmed by the server."
  (when (or teams4e--mark-execution teams4e--undo-inflight)
    (user-error "A Teams action batch or undo is already running"))
  (dolist (item items)
    (when (and (memq (cdr item) '(read unread))
               (or teams4e-offline-mode
                   (gethash (car item) teams4e--read-state-inflight)))
      (user-error "Read state is offline or still syncing; try again when ready")))
  (let (snapshots)
    (setq teams4e--mark-execution items)
    (condition-case error-data
        (progn
          (dolist (item items)
            (when (memq (cdr item) '(read unread))
              (let* ((id (car item))
                     (chat (or (teams4e--find-chat id) `((id . ,id))))
                     (snapshot (teams4e--optimistic-read-state chat (cdr item) t)))
                (push (cons id snapshot) snapshots)
                (puthash id snapshot teams4e--read-state-inflight))))
          (teams4e--refresh-visible-recent)
          (teams4e--execute-mark-step items completed snapshots))
      ((error quit)
       (teams4e--fail-mark-list items completed snapshots nil
                                "apply" (error-message-string error-data))))))

(defun teams4e--fail-mark-list (items completed snapshots args status detail)
  "Restore unconfirmed ITEMS and SNAPSHOTS after a batch failure."
  (setq teams4e--mark-execution nil)
  (dolist (entry snapshots)
    (remhash (car entry) teams4e--read-state-inflight)
    (teams4e--rollback-read-state (cdr entry) t))
  (dolist (item items)
    (unless (gethash (car item) teams4e--marks)
      (puthash (car item) (cdr item) teams4e--marks)))
  (teams4e--record-completed-actions completed)
  (teams4e--refresh-visible-recent)
  (teams4e--report-error args status detail)
  (message "Teams: %d confirmed; %d unconfirmed actions restored for review/retry"
           (length completed) (length items)))

(defun teams4e--execute-mark-step (items completed snapshots)
  "Confirm ITEMS serially, retaining only unconfirmed rollback SNAPSHOTS."
  (setq teams4e--mark-execution items)
  (if (null items)
      (progn
        (teams4e--record-completed-actions completed)
        (setq teams4e--chats
              (sort teams4e--chats #'teams4e--chat-updated-p))
        ;; A display error must not turn a confirmed mutation into a retry.
        (condition-case render-error
            (teams4e--refresh-visible-recent)
          ((error quit) (teams4e--report-error nil "render"
                                              (error-message-string render-error))))
        (message "Executed %d Teams action%s"
                 (length completed) (if (= (length completed) 1) "" "s")))
    (condition-case error-data
	(pcase-let* ((`(,chat-id . ,action) (car items))
                     (chat (or (teams4e--find-chat chat-id)
                               `((id . ,chat-id))))
                     (rest (cdr items)))
	  (pcase action
            ((or 'favorite 'favorite-on 'favorite-off)
             (remhash chat-id teams4e--marks)
             (teams4e--execute-mark-step
              rest
              (cons
               (if (eq action 'favorite)
		   (teams4e--apply-favorite chat)
		 (teams4e--set-favorite
		  chat (eq action 'favorite-on)))
               completed)
              snapshots))
            ('refile
             (teams4e--load-state)
             (let ((undo (list :kind 'triage
                               :chat-id chat-id
                               :handled (gethash chat-id teams4e--handled)
                               :snoozed (gethash chat-id teams4e--snoozed))))
               (teams4e--set-handled-local chat t)
               (teams4e--save-state)
               (remhash chat-id teams4e--marks)
               (teams4e--execute-mark-step rest (cons undo completed) snapshots)))
            ((or 'read 'unread)
             (let* ((args
                     (list "teams" "chat" "mark" (symbol-name action)
			   "--chatId" chat-id))
                    (snapshot (cdr (assoc chat-id snapshots))))
               (remhash chat-id teams4e--marks)
               (teams4e--run-json
		args
		(lambda (_payload)
                  (when (eq snapshot (gethash chat-id teams4e--read-state-inflight))
                    (remhash chat-id teams4e--read-state-inflight)
                    (teams4e--execute-mark-step
                     rest
                     (cons (list :kind (plist-get snapshot :undo-state)
                                 :chat-id chat-id)
                           completed)
                     (assoc-delete-all chat-id snapshots))))
		(lambda (status detail)
                  (when (eq snapshot (gethash chat-id teams4e--read-state-inflight))
                    (teams4e--fail-mark-list
                     items completed snapshots args status detail))))))
            (_
             (remhash chat-id teams4e--marks)
             (teams4e--execute-mark-step rest completed snapshots))))
      ((error quit)
       (teams4e--fail-mark-list items completed snapshots nil
                                "apply" (error-message-string error-data))))))

(defun teams4e-execute-marks ()
  "Execute all deferred inbox actions serially and make them undoable."
  (interactive)
  (when (or teams4e--mark-execution teams4e--undo-inflight)
    (user-error "A Teams action batch or undo is already running"))
  (let (items)
    (maphash (lambda (chat-id action) (push (cons chat-id action) items))
             teams4e--marks)
    (unless items (user-error "No deferred Teams actions"))
    (when (and teams4e-offline-mode
               (seq-some (lambda (item) (memq (cdr item) '(read unread)))
                         items))
      (user-error "Read-state marks cannot execute in offline cache mode"))
    (when (or (not teams4e-confirm-apply)
              (yes-or-no-p
               (format "Execute %d Teams action%s? "
                       (length items)
                       (if (= (length items) 1) "" "s"))))
      (teams4e--execute-mark-list (nreverse items) nil))))

(defun teams4e-bulk-action ()
  "Choose and execute one action for every bulk-selected inbox chat."
  (interactive)
  (when (or teams4e--mark-execution teams4e--undo-inflight)
    (user-error "A Teams action batch or undo is already running"))
  (unless (derived-mode-p 'teams4e-recent-mode)
    (user-error "Bulk actions work in the Teams inbox"))
  (let* ((chats (teams4e--selected-chats))
         (choices '(("Mark read" . read)
                    ("Mark unread" . unread)
                    ("Add favorite" . favorite-on)
                    ("Remove favorite" . favorite-off)
                    ("Handle until new" . handled)
                    ("Snooze" . snooze)
                    ("Clear local triage" . clear-triage)))
         (choice (and chats
                      (completing-read "Bulk Teams action: "
                                       (mapcar #'car choices) nil t)))
         (action (cdr (assoc choice choices)))
         (items
          (mapcar (lambda (chat)
                    (cons (teams4e--chat-id chat) action))
                  chats)))
    (unless chats (user-error "No Teams chats selected"))
    (when (and teams4e-offline-mode (memq action '(read unread)))
      (user-error "Read-state actions cannot execute in offline cache mode"))
    (when (or (not teams4e-confirm-apply)
              (yes-or-no-p
               (format "%s %d selected Teams chat%s? "
                       choice (length chats)
                       (if (= (length chats) 1) "" "s"))))
      (if (memq action '(handled snooze clear-triage))
          (let* ((snooze-time (and (eq action 'snooze)
                                   (teams4e--read-snooze-time)))
                 (until (and snooze-time
                             (format-time-string
                              "%Y-%m-%dT%H:%M:%S%z" snooze-time))))
            (dolist (chat chats)
              (remhash (teams4e--chat-id chat)
                       teams4e--selections)
              (pcase action
                ('handled (teams4e--set-handled-local chat t))
                ('snooze (teams4e--set-snoozed-local chat until))
                ('clear-triage (teams4e--clear-triage-local chat))))
            (teams4e--save-state)
            (teams4e--render-recent)
            (message "%s %d Teams chat%s" choice (length chats)
                     (if (= (length chats) 1) "" "s")))
        (dolist (item items)
          (remhash (car item) teams4e--selections)
          (puthash (car item) action teams4e--marks))
        (teams4e--execute-mark-list items nil)))))

(defun teams4e-undo-action ()
  "Undo the most recently completed read/favorite/triage/message action."
  (interactive)
  (when (or teams4e--undo-inflight teams4e--mark-execution
            (> (hash-table-count teams4e--read-state-inflight) 0))
    (user-error "A Teams undo operation is already running"))
  (let ((item (car teams4e--action-history)))
    (unless item (user-error "No Teams action to undo"))
    (pcase (plist-get item :kind)
      ('favorite
       (setq teams4e--action-history
             (cdr teams4e--action-history))
       (let* ((chat-id (plist-get item :chat-id))
              (enabled (plist-get item :enabled)))
         (if enabled
             (puthash chat-id t teams4e--favorites)
           (remhash chat-id teams4e--favorites))
         (teams4e--save-state)
         (teams4e--refresh-visible-recent)
         (message "Undid Teams favorite action")))
      ('triage
       (setq teams4e--action-history
             (cdr teams4e--action-history))
       (let ((chat-id (plist-get item :chat-id))
             (handled (plist-get item :handled))
             (snoozed (plist-get item :snoozed)))
         (if handled
             (puthash chat-id handled teams4e--handled)
           (remhash chat-id teams4e--handled))
         (if snoozed
             (puthash chat-id snoozed teams4e--snoozed)
           (remhash chat-id teams4e--snoozed))
         (teams4e--save-state)
         (teams4e--refresh-visible-recent)
         (message "Undid Teams refile action")))
      ((or 'read 'unread)
       (teams4e--require-online)
       (let ((kind (plist-get item :kind))
             (chat-id (plist-get item :chat-id))
             args)
         (setq args
               (list "teams" "chat" "mark" (symbol-name kind)
                     "--chatId" chat-id)
               teams4e--undo-inflight t)
         (teams4e--run-json
          args
          (lambda (_payload)
            (setq teams4e--undo-inflight nil
                  teams4e--action-history
                  (delq item teams4e--action-history))
            (remhash chat-id teams4e--read-overrides)
            (teams4e--refresh-visible-recent)
            (message "Undid Teams read-state action"))
          (lambda (status detail)
            (setq teams4e--undo-inflight nil)
            (teams4e--report-error args status detail)))))
      ('backend
       (teams4e--require-online)
       (let ((args (plist-get item :args)))
         (setq teams4e--undo-inflight t)
         (teams4e--run-json
          args
          (lambda (_payload)
            (setq teams4e--undo-inflight nil
                  teams4e--action-history
                  (delq item teams4e--action-history))
            (teams4e--refresh-current-view)
            (message "Undid %s" (plist-get item :label)))
          (lambda (status detail)
            (setq teams4e--undo-inflight nil)
            (teams4e--report-error args status detail)))))
      (_ (user-error "This Teams action is not undoable")))))

;;; advanced.el continues with channels, message actions, and compose support.

(defun teams4e--team-label (team)
  "Return display label for TEAM."
  (or (teams4e--get team 'displayName)
      (teams4e--get team 'id)
      "Team"))

(defun teams4e--channel-label (channel)
  "Return display label for CHANNEL."
  (or (teams4e--get channel 'displayName)
      (teams4e--get channel 'id)
      "Channel"))

(defun teams4e--load-teams (callback)
  "Load joined teams and pass them to CALLBACK."
  (teams4e--run-json
   (if teams4e-offline-mode
       '("teams" "cache" "team" "list")
     '("teams" "team" "list"))
   (lambda (payload) (funcall callback (teams4e--payload-list payload)))))

(defun teams4e--load-channels (team callback)
  "Load channels for TEAM and pass them to CALLBACK."
  (let ((team-id (teams4e--get team 'id)))
    (teams4e--run-json
     (if teams4e-offline-mode
         (list "teams" "cache" "channel" "list" "--teamId" team-id)
       (list "teams" "channel" "list" "--teamId" team-id))
     (lambda (payload) (funcall callback (teams4e--payload-list payload))))))

(defun teams4e--choose-object (prompt objects label-function callback)
  "Complete among OBJECTS using LABEL-FUNCTION and call CALLBACK."
  (unless objects (user-error "No Teams objects are available"))
  (let* ((pairs
          (mapcar
           (lambda (object)
             (let ((id (or (teams4e--get object 'id) "unknown")))
               (cons (format "%s [%s]" (funcall label-function object)
                             (substring (md5 id) 0 8))
                     object)))
           objects))
         (choice (completing-read prompt (mapcar #'car pairs) nil t)))
    (funcall callback (cdr (assoc choice pairs)))))

(defun teams4e-channels ()
  "Select a joined team and channel, then open its native thread index."
  (interactive)
  (teams4e--with-status
   (lambda ()
     (teams4e--load-teams
      (lambda (teams)
        (teams4e--choose-object
         "Team: " teams #'teams4e--team-label
         (lambda (team)
           (teams4e--load-channels
            team
            (lambda (channels)
              (teams4e--choose-object
               "Channel: " channels #'teams4e--channel-label
               (lambda (channel)
                 (teams4e-open-channel team channel))))))))))))

(defun teams4e--channel-index-buffer-name (team channel)
  "Return stable index buffer name for TEAM and CHANNEL."
  (format "*Teams Channel %s/%s*"
          (substring (md5 (or (teams4e--get team 'id) "team")) 0 6)
          (substring (md5 (or (teams4e--get channel 'id) "channel")) 0 6)))

(defun teams4e--channel-thread-buffer-name (team channel root)
  "Return stable thread buffer name for TEAM CHANNEL ROOT."
  (format "*Teams Channel Thread %s*"
          (substring
           (md5 (concat (or (teams4e--get team 'id) "") "/"
                        (or (teams4e--get channel 'id) "") "/"
                        (or (teams4e--get root 'id) "")))
           0 8)))

(defun teams4e--channel-root-subject (root)
  "Return readable subject for channel ROOT."
  (or (let ((subject (teams4e--get root 'subject)))
        (and (stringp subject) (not (string-empty-p subject)) subject))
      (truncate-string-to-width
       (replace-regexp-in-string
        "[\n\r\t ]+" " " (teams4e--message-body root))
       54 nil nil "...")
      "Channel post"))

(defun teams4e--channel-root-entry (root)
  "Build one channel index row for ROOT."
  (list
   (teams4e--get root 'id)
   (vector
    (propertize (teams4e--channel-root-subject root)
                'face 'teams4e-channel-subject)
    (teams4e--message-sender root)
    (truncate-string-to-width
     (replace-regexp-in-string
      "[\n\r\t ]+" " " (teams4e--message-body root))
     55 nil nil "...")
    (teams4e--format-date (teams4e--get root 'createdDateTime)))))

(defun teams4e--render-channel-index ()
  "Render current channel root-message index, preserving selection."
  (let ((selected (tabulated-list-get-id)))
    (setq tabulated-list-entries
          (mapcar #'teams4e--channel-root-entry
                  teams4e-channel--roots)
          header-line-format
          (format "%s / %s - %d threads%s%s"
                  (teams4e--team-label teams4e-channel--team)
                  (teams4e--channel-label teams4e-channel--channel)
                  (length teams4e-channel--roots)
                  (if teams4e-offline-mode " - OFFLINE" "")
                  (if teams4e-mock-mode " - MOCK" "")))
    (tabulated-list-print t)
    (when selected
      (goto-char (point-min))
      (while (and (not (equal selected (tabulated-list-get-id)))
                  (not (eobp)))
        (forward-line 1)))
    (unless (tabulated-list-get-id)
      (goto-char (point-min))
      (forward-line 1))
    (teams4e--schedule-channel-preview)))

(defun teams4e-channel-root-at-point ()
  "Return channel root represented at point."
  (let ((id (tabulated-list-get-id)))
    (or (seq-find (lambda (root) (equal id (teams4e--get root 'id)))
                  teams4e-channel--roots)
        (user-error "No channel thread on this row"))))

(defvar teams4e-channel-index-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'teams4e-channel-open-thread)
    (define-key map (kbd "l") #'teams4e-channel-open-thread)
    (define-key map (kbd "j") #'teams4e-channel-next)
    (define-key map (kbd "k") #'teams4e-channel-previous)
    (define-key map (kbd "g") #'teams4e-channel-refresh)
    (define-key map (kbd "c") #'teams4e-channel-compose)
    (define-key map (kbd "E") #'teams4e-channel-export-thread)
    (define-key map (kbd "Y")
                #'teams4e-channel-copy-thread-markdown)
    (define-key map (kbd "o") #'teams4e-open-current-in-app)
    (define-key map (kbd "O") #'teams4e-open-current-in-browser)
    (define-key map (kbd "/") #'teams4e-search)
    (define-key map (kbd "?") #'teams4e-dispatch)
    (define-key map (kbd "q") #'teams4e-quit)
    map)
  "Keymap for native Teams channel thread indexes.")

(define-derived-mode teams4e-channel-index-mode
  tabulated-list-mode "Teams-Channel"
  "Major mode for browsing root threads in one Teams channel."
  (setq tabulated-list-format
        [("Subject" 32 t) ("From" 20 t) ("Preview" 55 nil) ("Date" 16 t)]
        tabulated-list-padding 1)
  (add-hook 'kill-buffer-hook #'teams4e--cancel-buffer-process nil t)
  (tabulated-list-init-header))

(defun teams4e-open-channel (team channel)
  "Open native thread index for TEAM and CHANNEL."
  (let ((buffer
         (get-buffer-create
          (teams4e--channel-index-buffer-name team channel))))
    (pop-to-buffer buffer)
    (unless (derived-mode-p 'teams4e-channel-index-mode)
      (teams4e-channel-index-mode))
    (setq teams4e-channel--team team
          teams4e-channel--channel channel
          header-line-format "Loading channel threads...")
    (teams4e-channel-refresh)))

(defun teams4e-channel-refresh ()
  "Refresh root posts in the current Teams channel."
  (interactive)
  (unless (derived-mode-p 'teams4e-channel-index-mode)
    (user-error "Not in a Teams channel index"))
  (teams4e--cancel-process teams4e--process)
  (cl-incf teams4e-channel--request-id)
  (let ((buffer (current-buffer))
        (request-id teams4e-channel--request-id)
        (team-id (teams4e--get teams4e-channel--team 'id))
        (channel-id (teams4e--get teams4e-channel--channel 'id))
        args)
    (setq args
          (if teams4e-offline-mode
              (list "teams" "cache" "channel" "message" "list"
                    "--teamId" team-id "--channelId" channel-id
                    "--limit" "1000000")
            (list "teams" "channel" "message" "list"
                  "--teamId" team-id "--channelId" channel-id)))
    (setq header-line-format "Loading channel threads...")
    (setq
     teams4e--process
     (teams4e--run-json
      args
      (lambda (payload)
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when (= request-id teams4e-channel--request-id)
              (setq teams4e--process nil
                    teams4e-channel--roots
                    (teams4e--normalize-messages
                     (teams4e--payload-list payload)))
              (teams4e--render-channel-index)))))
      (lambda (status detail)
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when (= request-id teams4e-channel--request-id)
              (setq teams4e--process nil
                    header-line-format
                    "Teams channel load failed - see *M365 Errors*"))))
        (teams4e--report-error args status detail))))))

(defun teams4e--channel-move (delta)
  "Move DELTA channel root rows and optionally preview the selected thread."
  (let ((origin (point)))
    (forward-line delta)
    (beginning-of-line)
    (unless (tabulated-list-get-id) (goto-char origin))
    (teams4e--schedule-channel-preview)))

(defun teams4e--schedule-channel-preview ()
  "Preview the selected channel thread after the configured idle delay."
  (when (timerp teams4e--preview-timer)
    (cancel-timer teams4e--preview-timer))
  (setq teams4e--preview-timer nil)
  (when (and teams4e-preview-on-move (tabulated-list-get-id))
    (let ((buffer (current-buffer))
          (root-id (tabulated-list-get-id)))
      (setq teams4e--preview-timer
            (run-with-idle-timer
             teams4e-preview-delay nil
             (lambda ()
               (when (buffer-live-p buffer)
                 (with-current-buffer buffer
                   (setq teams4e--preview-timer nil)
                   (when (equal root-id (tabulated-list-get-id))
                     (teams4e-open-channel-thread
                      teams4e-channel--team
                      teams4e-channel--channel
                      (teams4e-channel-root-at-point) t))))))))))

(defun teams4e-channel-next ()
  "Move to and preview the next channel thread."
  (interactive)
  (teams4e--channel-move 1))

(defun teams4e-channel-previous ()
  "Move to and preview the previous channel thread."
  (interactive)
  (teams4e--channel-move -1))

(defun teams4e-channel-open-thread ()
  "Open and focus the selected channel thread."
  (interactive)
  (teams4e-open-channel-thread
   teams4e-channel--team teams4e-channel--channel
   (teams4e-channel-root-at-point)))

(defvar teams4e-channel-thread-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "g") #'teams4e-channel-thread-refresh)
    (define-key map (kbd "S") #'teams4e-toggle-message-order)
    (define-key map (kbd "j") #'teams4e-channel-thread-next)
    (define-key map (kbd "k") #'teams4e-channel-thread-previous)
    (define-key map (kbd "M-j") #'teams4e-chat-next-message)
    (define-key map (kbd "M-k") #'teams4e-chat-previous-message)
    (define-key map (kbd "R") #'teams4e-channel-reply)
    (define-key map (kbd "c") #'teams4e-channel-compose)
    (define-key map (kbd "C") #'teams4e-channel-compose)
    (define-key map (kbd "+") #'teams4e-message-react)
    (define-key map (kbd "-") #'teams4e-message-unreact)
    (define-key map (kbd "e") #'teams4e-message-edit)
    (define-key map (kbd "d") #'teams4e-message-delete)
    (define-key map (kbd "a") #'teams4e-attachment-download)
    (define-key map (kbd "A") #'teams4e-attachment-preview)
    (define-key map (kbd "E") #'teams4e-channel-export-thread)
    (define-key map (kbd "Y")
                #'teams4e-channel-copy-thread-markdown)
    (define-key map (kbd "o") #'teams4e-open-current-in-app)
    (define-key map (kbd "O") #'teams4e-open-current-in-browser)
    (define-key map (kbd "/") #'teams4e-search)
    (define-key map (kbd "?") #'teams4e-dispatch)
    (define-key map (kbd "u") #'teams4e-undo-action)
    (define-key map (kbd "h") #'teams4e-channel-back-to-index)
    (define-key map (kbd "b") #'teams4e-channel-back-to-index)
    (define-key map (kbd "q") #'teams4e-channel-view-quit)
    map)
  "Keymap for native Teams channel thread buffers.")

(define-derived-mode teams4e-channel-thread-mode
  teams4e-read-mode "Teams-Read"
  "Major mode for reading one root post and its channel replies."
  nil)

(defun teams4e--display-channel-thread (buffer preview)
  "Display channel thread BUFFER beside its index, preserving PREVIEW focus."
  (let* ((index-buffer
          (get-buffer
           (teams4e--channel-index-buffer-name
            teams4e-channel--team teams4e-channel--channel)))
         (index-window (and index-buffer (get-buffer-window index-buffer t))))
    (if (not (window-live-p index-window))
        (if preview (display-buffer buffer) (pop-to-buffer buffer))
      (let ((right (or (get-buffer-window buffer t)
                       (window-in-direction 'right index-window)
                       (split-window index-window nil 'right))))
        (set-window-buffer right buffer)
        (unless preview (select-window right))))))

(defun teams4e-open-channel-thread (team channel root &optional preview)
  "Open ROOT and all replies from TEAM CHANNEL; keep index focus for PREVIEW."
  (let ((buffer (get-buffer-create teams4e--read-buffer-name))
        opening)
    (with-current-buffer buffer
      (unless (derived-mode-p 'teams4e-channel-thread-mode)
        (when (derived-mode-p 'teams4e-read-mode)
          (teams4e--cancel-buffer-process))
        (teams4e-channel-thread-mode))
      (let ((same-thread
             (and teams4e-channel--team
                  teams4e-channel--channel
                  teams4e-channel--root
                  (equal (teams4e--get teams4e-channel--team 'id)
                         (teams4e--get team 'id))
                  (equal (teams4e--get teams4e-channel--channel 'id)
                         (teams4e--get channel 'id))
                  (equal (teams4e--get teams4e-channel--root 'id)
                         (teams4e--get root 'id)))))
        (setq teams4e-channel--team team
              teams4e-channel--channel channel
              teams4e-channel--root root
              teams4e--automatic-preview-p (not (null preview))
              teams4e--jump-to-bottom-on-render (or (not preview) (not same-thread)))
        (setq opening teams4e--jump-to-bottom-on-render)
        (unless same-thread
          (teams4e--cancel-image-loads)
          (setq teams4e-channel--messages nil)
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert (format "Loading %s / %s...\n"
                            (teams4e--channel-label channel)
                            (teams4e--channel-root-subject root))))))
      (teams4e-channel-thread-refresh))
    (let ((teams4e-channel--team team)
          (teams4e-channel--channel channel))
      (teams4e--display-channel-thread buffer preview))
    (with-current-buffer buffer
      (when (and opening teams4e-channel--messages)
        (teams4e--recenter-reader)))
    (teams4e--close-other-readers buffer)))

(defun teams4e--render-channel-thread (&optional preserve-position)
  "Render current channel root and replies with stable message properties.
PRESERVE-POSITION suppresses following the latest boundary when reordering."
  (let* ((inhibit-read-only t)
         (view (teams4e--reader-view-state))
         (pending-message-id teams4e-channel--pending-message-id)
         (jump-to-bottom
          (and (not preserve-position) (not pending-message-id)
               (or teams4e--jump-to-bottom-on-render
                   (zerop (buffer-size))
                   (teams4e--reader-at-latest-p))))
         (message-id pending-message-id)
         (reactor-names (teams4e--reactor-index teams4e-channel--messages))
         last-day)
    (teams4e--cancel-image-loads)
    (erase-buffer)
    (insert (propertize
             (format "%s / %s\n%s"
                     (teams4e--team-label
                      teams4e-channel--team)
                     (teams4e--channel-label
                      teams4e-channel--channel)
                     (teams4e--channel-root-subject
                      teams4e-channel--root))
             'face '(:height 1.15 :weight bold)))
    (insert "\n\n")
    (dolist (message
             (teams4e--messages-for-display
              teams4e-channel--messages))
      (let* ((created (or (teams4e--get message 'createdDateTime) ""))
             (day (car (split-string created "T"))))
        (unless (equal day last-day)
          (setq last-day day)
          (teams4e--insert-day-separator created))
        (teams4e--insert-message message reactor-names)))
    (cond
     (message-id
      (goto-char (point-min))
      (teams4e--goto-message-id message-id))
     (jump-to-bottom
      (teams4e--goto-reader-latest))
     (t
      (teams4e--restore-reader-view view)))
    (setq teams4e-channel--pending-message-id nil
          teams4e--jump-to-bottom-on-render nil
          header-line-format
          (format "%s / %s - %d messages - %s%s%s"
                  (teams4e--team-label teams4e-channel--team)
                  (teams4e--channel-label teams4e-channel--channel)
                  (length teams4e-channel--messages)
                  (teams4e--message-order-label)
                  (if teams4e-offline-mode " - OFFLINE" "")
                  (if teams4e-mock-mode " - MOCK" "")))))

(defun teams4e-channel-thread-refresh ()
  "Load all replies and rerender the current channel thread."
  (interactive)
  (unless (derived-mode-p 'teams4e-channel-thread-mode)
    (user-error "Not in a Teams channel thread"))
  (teams4e--cancel-process teams4e--process)
  (cl-incf teams4e-channel--request-id)
  (let ((buffer (current-buffer))
        (request-id teams4e-channel--request-id)
        (team-id (teams4e--get teams4e-channel--team 'id))
        (channel-id (teams4e--get teams4e-channel--channel 'id))
        (root-id (teams4e--get teams4e-channel--root 'id))
        args)
    (setq args
          (if teams4e-offline-mode
              (list "teams" "cache" "channel" "reply" "list"
                    "--teamId" team-id "--channelId" channel-id
                    "--messageId" root-id "--limit" "1000000")
            (list "teams" "channel" "reply" "list"
                  "--teamId" team-id "--channelId" channel-id
                  "--messageId" root-id)))
    (setq header-line-format "Loading channel replies...")
    (setq
     teams4e--process
     (teams4e--run-json
      args
      (lambda (payload)
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when (and (= request-id teams4e-channel--request-id)
                       (derived-mode-p
                        'teams4e-channel-thread-mode)
                       (equal team-id
                              (teams4e--get
                               teams4e-channel--team 'id))
                       (equal channel-id
                              (teams4e--get
                               teams4e-channel--channel 'id))
                       (equal root-id
                              (teams4e--get
                               teams4e-channel--root 'id)))
              (setq teams4e--process nil
                    teams4e-channel--messages
                    (teams4e--normalize-messages
                     (cons teams4e-channel--root
                           (teams4e--payload-list payload))))
              (teams4e--render-channel-thread)))))
      (lambda (status detail)
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when (and (= request-id teams4e-channel--request-id)
                       (derived-mode-p
                        'teams4e-channel-thread-mode)
                       (equal team-id
                              (teams4e--get
                               teams4e-channel--team 'id))
                       (equal channel-id
                              (teams4e--get
                               teams4e-channel--channel 'id))
                       (equal root-id
                              (teams4e--get
                               teams4e-channel--root 'id)))
              (setq teams4e--process nil
                    header-line-format
                    "Teams channel replies failed - see *M365 Errors*"))))
        (teams4e--report-error args status detail))))))

(defun teams4e-channel-target ()
  "Return compose target for the current channel context."
  (list :team-id (teams4e--get teams4e-channel--team 'id)
        :channel-id (teams4e--get teams4e-channel--channel 'id)
        :label (format "%s / %s"
                       (teams4e--team-label
                        teams4e-channel--team)
                       (teams4e--channel-label
                        teams4e-channel--channel))))

(defun teams4e-channel-compose ()
  "Compose a new root post in the current channel."
  (interactive)
  (teams4e--require-online)
  (teams4e--open-compose (teams4e-channel-target)))

(defun teams4e-channel-reply ()
  "Compose a reply under the current channel root."
  (interactive)
  (teams4e--require-online)
  (teams4e--open-compose
   (teams4e-channel-target) teams4e-channel--root))

(defun teams4e-channel-back-to-index ()
  "Return focus to the current channel root index."
  (interactive)
  (let ((buffer
         (get-buffer
          (teams4e--channel-index-buffer-name
           teams4e-channel--team teams4e-channel--channel))))
    (if-let ((window (and buffer (get-buffer-window buffer t))))
        (select-window window)
      (teams4e-open-channel
       teams4e-channel--team teams4e-channel--channel))))

(defun teams4e-channel-view-quit ()
  "Close the Teams channel reader pane and return to its root index."
  (interactive)
  (teams4e--close-reader-to-index
   (get-buffer
    (teams4e--channel-index-buffer-name
     teams4e-channel--team teams4e-channel--channel))))

(defun teams4e-channel-thread-relative (delta)
  "Open the channel root DELTA rows from the current thread."
  (interactive "p")
  (unless (derived-mode-p 'teams4e-channel-thread-mode)
    (user-error "Open a Teams channel thread first"))
  (let* ((team teams4e-channel--team)
         (channel teams4e-channel--channel)
         (root-id (teams4e--get teams4e-channel--root 'id))
         (index-buffer
          (get-buffer (teams4e--channel-index-buffer-name team channel)))
         target)
    (unless (buffer-live-p index-buffer)
      (user-error "Open the Teams channel index before moving between threads"))
    (with-current-buffer index-buffer
      (when-let ((target-id
                  (teams4e--tabulated-neighbor-id root-id delta)))
        (setq target
              (seq-find
               (lambda (root) (equal target-id (teams4e--get root 'id)))
               teams4e-channel--roots))))
    (unless target
      (user-error "No Teams channel thread in that direction"))
    (teams4e-open-channel-thread team channel target)))

(defun teams4e-channel-thread-next ()
  "Open the next root from the current Teams channel thread."
  (interactive)
  (teams4e-channel-thread-relative 1))

(defun teams4e-channel-thread-previous ()
  "Open the previous root from the current Teams channel thread."
  (interactive)
  (teams4e-channel-thread-relative -1))

(defun teams4e--channel-thread-context ()
  "Return complete-fetch context for the channel thread at point."
  (unless (or (derived-mode-p 'teams4e-channel-thread-mode)
              (derived-mode-p 'teams4e-channel-index-mode))
    (user-error "Open a Teams channel or channel thread first"))
  (let* ((team teams4e-channel--team)
         (channel teams4e-channel--channel)
         (root (if (derived-mode-p 'teams4e-channel-thread-mode)
                   teams4e-channel--root
                 (teams4e-channel-root-at-point)))
         (team-id (teams4e--get team 'id))
         (channel-id (teams4e--get channel 'id))
         (root-id (teams4e--get root 'id))
         (pseudo-chat
          `((id . ,(format "%s/%s/%s" team-id channel-id root-id))
            (channelIdentity . ((teamId . ,team-id) (channelId . ,channel-id)))
            (rootId . ,root-id)
            (topic . ,(format "%s - %s"
                              (teams4e--channel-label channel)
                              (teams4e--channel-root-subject root)))
            (webUrl . ,(teams4e--get root 'webUrl))))
         (args
          (if teams4e-offline-mode
              (list "teams" "cache" "channel" "reply" "list"
                    "--teamId" team-id "--channelId" channel-id
                    "--messageId" root-id "--limit" "1000000")
            (list "teams" "channel" "reply" "list"
                  "--teamId" team-id "--channelId" channel-id
                  "--messageId" root-id))))
    (list :chat pseudo-chat :root root :args args)))

(defun teams4e--fetch-channel-thread (callback)
  "Fetch the complete current channel thread and invoke CALLBACK.

CALLBACK receives a chat-like metadata object followed by chronological root
and reply messages."
  (let* ((context (teams4e--channel-thread-context))
         (chat (plist-get context :chat))
         (root (plist-get context :root))
         (args (plist-get context :args)))
    (teams4e--run-json
     args
     (lambda (payload)
       (funcall callback chat
                (teams4e--normalize-messages
                 (cons root (teams4e--payload-list payload))))))))

(defun teams4e-channel-export-thread (&optional open after-export)
  "Export complete channel thread at point; with OPEN, visit it.

Call AFTER-EXPORT with the saved path when it is non-nil."
  (interactive "P")
  (message "Exporting complete Teams channel thread...")
  (teams4e--fetch-channel-thread
   (lambda (chat messages)
     (teams4e--finish-thread-export
      chat messages open after-export))))

(defun teams4e-channel-copy-thread-markdown ()
  "Fetch and copy the complete channel thread at point as Markdown."
  (interactive)
  (message "Copying complete Teams channel thread...")
  (teams4e--fetch-channel-thread
   #'teams4e--copy-thread-markdown))

(defun teams4e-export-current-thread (&optional open after-export)
  "Export the current channel thread, or select/export a chat.

With prefix argument OPEN, visit the generated Markdown file.  Call
AFTER-EXPORT with its saved path when that callback is non-nil."
  (interactive "P")
  (if (or (derived-mode-p 'teams4e-channel-thread-mode)
          (derived-mode-p 'teams4e-channel-index-mode))
      (teams4e-channel-export-thread open after-export)
    (if-let ((chat (teams4e--chat-at-point)))
        (teams4e--export-thread chat open after-export)
      (teams4e--select-chat
       (lambda (selected)
         (teams4e--export-thread selected open after-export))))))

(defun teams4e-copy-current-thread-markdown ()
  "Copy the current channel thread, or select and copy a chat, as Markdown."
  (interactive)
  (if (or (derived-mode-p 'teams4e-channel-thread-mode)
          (derived-mode-p 'teams4e-channel-index-mode))
      (teams4e-channel-copy-thread-markdown)
    (teams4e-copy-thread-markdown)))

(defun teams4e--thread-analysis-agent-config ()
  "Resolve `teams4e-thread-analysis-agent' to an agent config."
  (unless (require 'agent-shell nil t)
    (user-error "agent-shell is unavailable; install and configure agent-shell"))
  (let* ((identifier teams4e-thread-analysis-agent)
         (config
          (cond
           ((fboundp 'agent-shell--resolve-config-designator)
            (agent-shell--resolve-config-designator identifier))
           ((boundp 'agent-shell-agent-configs)
            (seq-find
             (lambda (candidate)
               (eq (map-elt candidate :identifier) identifier))
             (mapcar (lambda (entry)
                       (if (functionp entry) (funcall entry) entry))
                     agent-shell-agent-configs))))))
    (unless config
      (user-error
       "No agent-shell config `%s'; customize teams4e-thread-analysis-agent"
       identifier))
    config))

(defun teams4e--start-thread-analysis (path config &optional prompt-template background)
  "Start Agent Shell with CONFIG and a prompt for PATH.
Use PROMPT-TEMPLATE when supplied, otherwise `teams4e-thread-analysis-prompt'.
BACKGROUND starts a fresh session without focusing it, even on deferred insert."
  (let* ((absolute-path (expand-file-name path))
         (default-directory
          (file-name-as-directory (file-name-directory absolute-path)))
         (prompt
          (format (or prompt-template teams4e-thread-analysis-prompt) absolute-path))
         (shell-buffer
          (if background
              (if (fboundp 'agent-shell--start)
                  ;; The public starter always focuses; this is the package's
                  ;; own no-focus path, including deferred session startup.
                  (agent-shell--start :config config :no-focus t
                                      :new-session t :session-strategy 'new)
                (user-error "Update Agent Shell to support background startup"))
            (agent-shell-start :config config))))
    ;; agent-shell queues this submission until its first ACP prompt is ready.
    (if background
        (with-current-buffer shell-buffer
          (agent-shell-insert :text prompt :submit t :no-focus t
                              :shell-buffer shell-buffer))
      (agent-shell-insert :text prompt :submit t :shell-buffer shell-buffer))
    (message "Started Teams analysis with %s"
             (map-elt config :identifier))
    shell-buffer))

(defun teams4e--analysis-prefix-days (prefix)
  "Return a positive explicit numeric PREFIX, ignoring universal prefixes."
  (cond ((or (eq prefix '-) (and (integerp prefix) (<= prefix 0)))
         (user-error "Days back must be a positive integer"))
        ((integerp prefix) prefix)))

(declare-function teams4e-companion--analyze-recent-chat "teams4e-companion" (days config))

(defun teams4e-analyze-current-thread (&optional days)
  "Analyze the complete current thread, or with numeric prefix, its last DAYS."
  (interactive (list (teams4e--analysis-prefix-days current-prefix-arg)))
  (let ((config (teams4e--thread-analysis-agent-config)))
    (if days
        (progn
          (require 'teams4e-companion)
          (teams4e-companion--analyze-recent-chat days config))
      (teams4e-export-current-thread
       nil
       (lambda (path)
         (teams4e--start-thread-analysis path config))))))

(defun teams4e--channel-capture-context
    (team channel root &optional message)
  "Build complete Org metadata for TEAM CHANNEL ROOT and selected MESSAGE."
  (let* ((team-name (teams4e--team-label team))
         (channel-name (teams4e--channel-label channel))
         (subject (teams4e--channel-root-subject root))
         (root-url (teams4e--get root 'webUrl))
         (message-url (teams4e--get message 'webUrl)))
    `((kind . "channel")
      (title . ,(format "%s / %s: %s" team-name channel-name subject))
      (conversationType . "Channel")
      (teamId . ,(teams4e--get team 'id))
      (teamName . ,team-name)
      (channelId . ,(teams4e--get channel 'id))
      (channelName . ,channel-name)
      (threadId . ,(teams4e--get root 'id))
      (conversationUrl . ,(or root-url (teams4e--get channel 'webUrl)))
      (selectedMessageId . ,(teams4e--get message 'id))
      (selectedMessageUrl . ,message-url)
      (sourceUrl . ,(or message-url root-url
                        (teams4e--get channel 'webUrl)))
      (updated . ,(or (teams4e--get root 'lastModifiedDateTime)
                      (teams4e--get root 'createdDateTime))))))

(defun teams4e-capture-channel-thread ()
  "Fetch and start Org capture for the complete channel thread at point."
  (interactive)
  (unless (or (derived-mode-p 'teams4e-channel-index-mode)
              (derived-mode-p 'teams4e-channel-thread-mode))
    (user-error "Open a Teams channel thread first"))
  (let* ((team teams4e-channel--team)
         (channel teams4e-channel--channel)
         (root (if (derived-mode-p 'teams4e-channel-index-mode)
                   (teams4e-channel-root-at-point)
                 teams4e-channel--root))
         (message (if (derived-mode-p 'teams4e-channel-thread-mode)
                      (or (teams4e-message-at-point) root)
                    root))
         (team-id (teams4e--get team 'id))
         (channel-id (teams4e--get channel 'id))
         (root-id (teams4e--get root 'id))
         (context
          (teams4e--channel-capture-context
           team channel root message))
         (args
          (if teams4e-offline-mode
              (list "teams" "cache" "channel" "reply" "list"
                    "--teamId" team-id "--channelId" channel-id
                    "--messageId" root-id "--limit" "1000000")
            (list "teams" "channel" "reply" "list"
                  "--teamId" team-id "--channelId" channel-id
                  "--messageId" root-id))))
    (message "Preparing complete Teams channel thread for Org capture...")
    (teams4e--run-json
     args
     (lambda (payload)
       (teams4e--start-thread-org-capture
        context
        (teams4e--normalize-messages
         (cons root (teams4e--payload-list payload))))))))

(defun teams4e-capture-current-thread ()
  "Capture the complete selected chat or channel thread through Org capture."
  (interactive)
  (cond
   ((or (derived-mode-p 'teams4e-channel-index-mode)
        (derived-mode-p 'teams4e-channel-thread-mode))
    (teams4e-capture-channel-thread))
   ((teams4e--chat-at-point)
    (let* ((chat (teams4e--chat-at-point))
           (message
            (if (derived-mode-p 'teams4e-chat-mode)
                (teams4e-message-at-point)
              (teams4e--get chat 'lastMessagePreview))))
      (teams4e-capture-chat-thread chat message)))
   (t
    (teams4e--select-chat
     (lambda (chat)
       (teams4e-capture-chat-thread
       chat (teams4e--get chat 'lastMessagePreview)))))))

(defun teams4e--chat-summary-message (chat)
  "Return the latest known message used for compact CHAT capture."
  (or (and (derived-mode-p 'teams4e-chat-mode)
           (car (last teams4e--messages)))
      (teams4e--get chat 'lastMessagePreview)))

(defun teams4e--capture-chat-summary-or-jump (chat message)
  "Jump to CHAT's existing Org capture, or create a summary for MESSAGE."
  (let ((context (teams4e--chat-capture-context chat message)))
    (if (teams4e--jump-to-capture-context context)
        (message "Opened the existing Teams Org capture")
      (teams4e-capture-chat-summary chat message))))

(defun teams4e--current-capture-context ()
  "Return capture context for the selected Teams conversation and message."
  (cond
   ((or (derived-mode-p 'teams4e-channel-index-mode)
        (derived-mode-p 'teams4e-channel-thread-mode))
    (let* ((root (if (derived-mode-p 'teams4e-channel-index-mode)
                     (teams4e-channel-root-at-point)
                   teams4e-channel--root))
           (message (if (derived-mode-p 'teams4e-channel-thread-mode)
                        (or (teams4e-message-at-point) root)
                      root)))
      (teams4e--channel-capture-context
       teams4e-channel--team teams4e-channel--channel
       root message)))
   ((teams4e--chat-at-point)
    (let ((chat (teams4e--chat-at-point)))
      (teams4e--chat-capture-context
       chat (teams4e--chat-summary-message chat))))))

(defun teams4e-jump-to-capture ()
  "Open the Org entry linked to the current Teams conversation or message."
  (interactive)
  (let ((context (teams4e--current-capture-context)))
    (unless context (user-error "No Teams conversation here"))
    (unless (teams4e--jump-to-capture-context context)
      (user-error "This Teams conversation has not been captured to Org"))))

(defun teams4e--vtt-to-text (content)
  "Convert WebVTT transcript CONTENT into readable speaker paragraphs."
  (let (lines)
    (dolist (line (string-lines (or content "")))
      (setq line (string-trim line))
      (cond
       ((or (string-empty-p line)
            (string-equal line "WEBVTT")
            (string-prefix-p "NOTE" line)
            (string-match-p
             "\\`[0-9:.]+[ \t]+-->[ \t]+[0-9:.]+" line)
            (string-match-p "\\`[0-9]+\\'" line)))
       ((string-match "\\`<v \\([^>]+\\)>\\(.*\\)</v>\\'" line)
        (push (format "%s: %s"
                      (match-string 1 line)
                      (teams4e--html-to-text (match-string 2 line)))
              lines))
       (t (push (teams4e--html-to-text line) lines))))
    (string-join (nreverse lines) "\n\n")))

(defun teams4e-meeting-transcript ()
  "Fetch and display the latest transcript for the current meeting chat."
  (interactive)
  (teams4e--require-online)
  (let* ((chat (or (teams4e--chat-at-point)
                   (user-error "No Teams chat here")))
         (chat-id (teams4e--chat-id chat))
         (args (list "teams" "meeting" "transcript" "--chatId" chat-id)))
    (unless (teams4e--meeting-chat-p chat)
      (user-error "The current Teams conversation is not a meeting chat"))
    (message "Loading Teams meeting transcript...")
    (teams4e--run-json
     args
     (lambda (payload)
       (let* ((buffer (get-buffer-create
                       teams4e--transcript-buffer-name))
              (event (teams4e--get payload 'event))
              (meeting (teams4e--get payload 'meeting))
              (transcript (teams4e--get payload 'transcript))
              (title (or (teams4e--get event 'subject)
                         (teams4e--get meeting 'subject)
                         (teams4e--chat-label chat)))
              (created (teams4e--get transcript 'createdDateTime))
              (body (teams4e--vtt-to-text
                     (teams4e--get payload 'content))))
         (with-current-buffer buffer
           (let ((inhibit-read-only t))
             (erase-buffer)
             (insert (propertize title 'face '(:height 1.2 :weight bold)) "\n")
             (when created
               (insert (propertize
                        (format "Transcript created %s\n"
                                (teams4e--format-date created t))
                        'face 'shadow)))
             (insert "\n" (if (string-empty-p body)
                                "[Transcript has no text]" body) "\n")
             (goto-char (point-min))
             (special-mode)
             (visual-line-mode 1)))
         (pop-to-buffer buffer)))
     (lambda (status detail)
       (teams4e--report-error args status detail)
       (message "Teams transcript unavailable; see *M365 Errors*")))))

(defconst teams4e--proposal-manual-choice "Enter a time manually")
(defconst teams4e--proposal-range-choice "Search a different date range")
(defconst teams4e--proposal-unrestricted-choice
  "Include evenings and weekends")

(defun teams4e--proposal-event-id (chat)
  "Return the linked calendar event ID available for meeting CHAT."
  (or (teams4e--meeting-event-id chat)
      (teams4e--dig (teams4e--get chat 'meetingContext)
                     'onlineMeetingInfo 'calendarEventId)
      (teams4e--get (teams4e--meeting-event chat) 'id)))

(defun teams4e--proposal-day-start (time)
  "Return local midnight on the calendar day containing TIME."
  (pcase-let ((`(,_second ,_minute ,_hour ,day ,month ,year . ,_)
               (decode-time time)))
    (encode-time 0 0 0 day month year)))

(defun teams4e--proposal-default-window (chat)
  "Return the default availability search window for meeting CHAT."
  (let* ((now (current-time))
         (meeting-start (or (teams4e--meeting-start-time chat) now))
         (day-start (teams4e--proposal-day-start meeting-start))
         (earliest (teams4e--proposal-day-start
                    (time-subtract day-start (days-to-time 1))))
         (start (if (time-less-p now earliest) earliest now))
         (end (time-add day-start
                        (days-to-time
                         (max 1 teams4e-meeting-proposal-search-days)))))
    (when (not (time-less-p start end))
      (setq end (time-add start
                          (days-to-time
                           (max 1 teams4e-meeting-proposal-search-days)))))
    (list start end)))

(defun teams4e--proposal-read-window ()
  "Read and return a custom availability search window."
  (require 'org)
  (let* ((start (org-read-date nil t nil "Search alternatives from: "))
         (end (org-read-date
               nil t nil "Search alternatives until (date/time): "
               (time-add start
                         (days-to-time
                          (max 1 teams4e-meeting-proposal-search-days))))))
    (unless (time-less-p start end)
      (user-error "The search end must be after its start"))
    (list start end)))

(defun teams4e--proposal-utc-string (time)
  "Format Emacs TIME as an ISO UTC string for the Teams backend."
  (format-time-string "%Y-%m-%dT%H:%M:%SZ" time t))

(defun teams4e--proposal-slot (start end)
  "Build one Graph-style time slot from Emacs START and END times."
  `((start . ((dateTime . ,(format-time-string
                             "%Y-%m-%dT%H:%M:%S" start t))
              (timeZone . "UTC")))
    (end . ((dateTime . ,(format-time-string
                           "%Y-%m-%dT%H:%M:%S" end t))
            (timeZone . "UTC")))))

(defun teams4e--proposal-duration-seconds (chat)
  "Return meeting CHAT's duration, falling back to thirty minutes."
  (let ((start (teams4e--meeting-start-time chat))
        (end (teams4e--meeting-end-time chat)))
    (if (and start end (time-less-p start end))
        (float-time (time-subtract end start))
      (* 30 60))))

(defun teams4e--proposal-manual-slot (chat)
  "Read a manual start and preserve the duration of meeting CHAT."
  (require 'org)
  (let* ((duration (round (teams4e--proposal-duration-seconds chat)))
         (minutes (/ duration 60.0))
         (duration-label
          (if (zerop (% duration 60))
              (format "%d min" (/ duration 60))
            (format "%.1f min" minutes)))
         (start (org-read-date
                 nil t nil
                 (format "New meeting start (duration stays %s): "
                         duration-label)))
         (end (time-add start (seconds-to-time duration))))
    (unless (time-less-p (current-time) start)
      (user-error "The proposed meeting time must be in the future"))
    (teams4e--proposal-slot start end)))

(defun teams4e--proposal-contact-name (event email)
  "Return EVENT contact name matching EMAIL, or EMAIL itself."
  (let ((wanted (and (stringp email) (downcase email)))
        (contacts
         (append (and (teams4e--get event 'organizer)
                      (list (teams4e--get event 'organizer)))
                 (teams4e--get event 'attendees))))
    (or
     (seq-some
      (lambda (contact)
        (let ((address (teams4e--dig contact 'emailAddress 'address)))
          (when (and wanted (stringp address)
                     (string-equal wanted (downcase address)))
            (or (teams4e--dig contact 'emailAddress 'name) address))))
      contacts)
     email
     "attendee")))

(defun teams4e--proposal-unavailable-label (suggestion event)
  "Return a concise unavailable-attendee label for SUGGESTION and EVENT."
  (let (unavailable)
    (let ((availability (teams4e--get suggestion 'organizerAvailability)))
      (unless (or (null availability) (equal availability "free"))
        (push (format "you %s" availability) unavailable)))
    (dolist (entry (teams4e--get suggestion 'attendeeAvailability))
      (let ((availability (teams4e--get entry 'availability)))
        (unless (or (null availability) (equal availability "free"))
          (let* ((email (teams4e--dig entry 'attendee 'emailAddress 'address))
                 (name (teams4e--proposal-contact-name event email)))
            (push (format "%s %s" name availability) unavailable)))))
    (setq unavailable (nreverse unavailable))
    (if unavailable
        (let* ((shown (seq-take unavailable 3))
               (remaining (- (length unavailable) (length shown))))
          (concat (string-join shown ", ")
                  (if (> remaining 0) (format " +%d" remaining) "")))
      "all shown free")))

(defun teams4e--proposal-suggestion-label (suggestion event index)
  "Return completion label for SUGGESTION on EVENT at INDEX."
  (let* ((slot (teams4e--get suggestion 'meetingTimeSlot))
         (time-label (or (teams4e--meeting-slot-time-label slot)
                         "Unknown time"))
         (confidence (or (teams4e--get suggestion 'confidence) 0)))
    (format "%d. %s | %s%% confidence | %s"
            index time-label confidence
            (teams4e--proposal-unavailable-label suggestion event))))

(defun teams4e--meeting-refresh-displays (chat)
  "Refresh headers and the singleton reader after changing meeting CHAT."
  (teams4e--refresh-visible-recent)
  (when-let ((reader (get-buffer teams4e--read-buffer-name)))
    (with-current-buffer reader
      (when (and (derived-mode-p 'teams4e-chat-mode)
                 teams4e--chat
                 (equal (teams4e--chat-id chat)
                        (teams4e--chat-id teams4e--chat)))
        (setq teams4e--meeting-context
              (teams4e--get chat 'meetingContext))
        (teams4e--render-chat)))))

(defalias 'teams4e--proposal-refresh-displays
  #'teams4e--meeting-refresh-displays)

(defun teams4e--proposal-send (chat event-id slot &optional after-send)
  "Send SLOT as a proposed new time for CHAT's linked EVENT-ID.

Invoke AFTER-SEND with the backend payload after a successful mutation."
  (let* ((workspace (current-buffer))
         (availability-payload (and (boundp 'teams4e-availability--payload)
                                    teams4e-availability--payload))
         (old-label (or (teams4e--meeting-time-label chat) "current time"))
         (new-label (or (teams4e--meeting-slot-time-label slot) "new time"))
         (organizer
          (or (teams4e--dig (teams4e--meeting-event chat)
                             'organizer 'emailAddress 'name)
              "organizer"))
         (comment
          (read-string
           (format "Note to %s for %s (%s -> %s): "
                   organizer (teams4e--chat-label chat)
                   old-label new-label)
           teams4e-meeting-proposal-default-comment))
         (start (teams4e--event-date-time slot 'start))
         (end (teams4e--event-date-time slot 'end))
         (args (list "teams" "meeting" "propose" "send"
                     "--eventId" event-id
                     "--start" start
                     "--end" end
                     "--comment" comment)))
    (message "Sending new-time proposal for %s..." (teams4e--chat-label chat))
    (teams4e--run-json
     args
     (lambda (payload)
       (let ((event (teams4e--get payload 'event))
             (proposal (teams4e--get payload 'proposal)))
         (teams4e--apply-meeting-context
          chat `((event . ,event) (proposal . ,proposal)))
         (teams4e--meeting-refresh-displays chat)
         (message "Proposed %s for %s"
                  (or (teams4e--meeting-slot-time-label proposal) new-label)
                  (teams4e--chat-label chat))
         (when after-send (funcall after-send payload))))
     (lambda (status detail)
       (teams4e--report-error args status detail)
       (when (fboundp 'teams4e-availability--submission-failed)
         (teams4e-availability--submission-failed workspace availability-payload))
       (message "New-time proposal was not confirmed: %s"
                (truncate-string-to-width
                 (string-trim
                  (or (teams4e--redacted-detail args detail)
                      "unknown backend error"))
                 140 nil nil t))))))

(defun teams4e--proposal-request-suggestions
    (chat event-id window activity-domain)
  "Find alternate times for CHAT and EVENT-ID inside WINDOW and ACTIVITY-DOMAIN."
  (let* ((origin (current-buffer))
         (start (car window))
         (end (cadr window))
         (args
          (list "teams" "meeting" "propose" "suggest"
                "--eventId" event-id
                "--searchStart" (teams4e--proposal-utc-string start)
                "--searchEnd" (teams4e--proposal-utc-string end)
                "--activityDomain" (symbol-name activity-domain)
                "--maxCandidates"
                (number-to-string
                 (max 1 teams4e-meeting-proposal-max-candidates))
                "--minimumConfidence"
                (number-to-string
                 (max 0 teams4e-meeting-proposal-minimum-confidence)))))
    (message "Finding available times for %s..." (teams4e--chat-label chat))
    (teams4e--run-json
     args
     (lambda (payload)
       (when (buffer-live-p origin)
         (with-current-buffer origin
           (teams4e--proposal-choose
            chat event-id payload window activity-domain))))
     (lambda (status detail)
       (teams4e--report-error args status detail)
       (message "Cannot propose a new time for %s: %s"
                (teams4e--chat-label chat)
                (truncate-string-to-width
                 (string-trim (or detail "unknown backend error"))
                 120 nil nil t))))))

(defun teams4e--proposal-choose
    (chat event-id payload window activity-domain)
  "Choose one proposal from PAYLOAD for CHAT and EVENT-ID.

WINDOW and ACTIVITY-DOMAIN describe the request and support broadening it."
  (let* ((event (teams4e--get payload 'event))
         (suggestions (teams4e--get payload 'suggestions))
         (pairs
          (cl-loop for suggestion in suggestions
                   for index from 1
                   collect
                   (cons (teams4e--proposal-suggestion-label
                          suggestion event index)
                         suggestion)))
         (suggestion-error (teams4e--get payload 'suggestionError))
         (special
          (if suggestion-error
              (list teams4e--proposal-manual-choice
                    teams4e--proposal-range-choice)
            (append
             (unless (eq activity-domain 'unrestricted)
               (list teams4e--proposal-unrestricted-choice))
             (list teams4e--proposal-range-choice
                   teams4e--proposal-manual-choice))))
         (reason
          (or suggestion-error
              (teams4e--get payload 'emptySuggestionsReason)))
         (prompt
          (if pairs
              (format "Propose new time for %s: "
                      (teams4e--chat-label chat))
            (format "No ranked alternatives for %s%s: "
                    (teams4e--chat-label chat)
                    (if (and (stringp reason) (not (string-empty-p reason)))
                        (format " (%s)"
                                (truncate-string-to-width reason 70 nil nil t))
                      ""))))
         (choice (completing-read
                  prompt (append (mapcar #'car pairs) special) nil t)))
    (when event
      (teams4e--apply-meeting-context chat `((event . ,event))))
    (cond
     ((equal choice teams4e--proposal-manual-choice)
      (teams4e--proposal-send
       chat event-id (teams4e--proposal-manual-slot chat)))
     ((equal choice teams4e--proposal-range-choice)
      (teams4e--proposal-request-suggestions
       chat event-id (teams4e--proposal-read-window) activity-domain))
     ((equal choice teams4e--proposal-unrestricted-choice)
      (teams4e--proposal-request-suggestions
       chat event-id window 'unrestricted))
     (t
      (let ((suggestion (cdr (assoc choice pairs))))
        (unless suggestion (user-error "No meeting time selected"))
        (teams4e--proposal-send
         chat event-id (teams4e--get suggestion 'meetingTimeSlot)))))))

(defun teams4e--proposal-start (chat)
  "Start the new-time proposal flow for meeting CHAT."
  (if-let ((event-id (teams4e--proposal-event-id chat)))
      (teams4e--proposal-request-suggestions
       chat event-id (teams4e--proposal-default-window chat)
       teams4e-meeting-proposal-activity-domain)
    (message "Resolving linked calendar event for %s..."
             (teams4e--chat-label chat))
    (teams4e--fetch-meeting-context
     chat
     (lambda (_context)
       (if-let ((event-id (teams4e--proposal-event-id chat)))
           (teams4e--proposal-request-suggestions
            chat event-id (teams4e--proposal-default-window chat)
            teams4e-meeting-proposal-activity-domain)
         (message "This meeting chat has no linked calendar event")))
     (lambda (status detail)
       (teams4e--report-error
        (teams4e--meeting-context-args chat) status detail)))))

(defun teams4e-meeting-propose-new-time ()
  "Propose an availability-ranked alternate time for the meeting at point.

The selected slot preserves the current meeting duration.  Choosing a slot and
submitting the editable organizer note sends the proposal without another
confirmation prompt."
  (interactive)
  (if (fboundp 'teams4e-meeting-availability)
      (call-interactively #'teams4e-meeting-availability)
    (teams4e--require-online)
    (let ((chat (or (teams4e--chat-at-point)
                    (user-error "No Teams chat here"))))
      (unless (teams4e--meeting-chat-p chat)
        (user-error "The current Teams conversation is not a meeting chat"))
      (teams4e--proposal-start chat))))

(defun teams4e-capture-current-summary ()
  "Capture title, source, date, and last-message context without a transcript.

For meeting chats, calendar time and participants are included when Graph can
resolve the linked event.  This is the primary mu4e-style `a a' action."
  (interactive)
  (cond
   ((or (derived-mode-p 'teams4e-channel-index-mode)
        (derived-mode-p 'teams4e-channel-thread-mode))
    (let* ((root (if (derived-mode-p 'teams4e-channel-index-mode)
                     (teams4e-channel-root-at-point)
                   teams4e-channel--root))
           (message
            (if (derived-mode-p 'teams4e-channel-thread-mode)
                (or (teams4e-message-at-point) root)
              root))
           (context
            (teams4e--channel-capture-context
             teams4e-channel--team
             teams4e-channel--channel root message)))
      (if (teams4e--jump-to-capture-context context)
          (message "Opened the existing Teams Org capture")
        (teams4e--start-summary-org-capture context message))))
   ((teams4e--chat-at-point)
    (let* ((chat (teams4e--chat-at-point))
           (message (teams4e--chat-summary-message chat)))
      (teams4e--capture-chat-summary-or-jump chat message)))
   (t
    (teams4e--select-chat
     (lambda (chat)
       (teams4e--capture-chat-summary-or-jump
        chat (teams4e--get chat 'lastMessagePreview)))))))

(defun teams4e-current-message ()
  "Return the message at point in a chat or channel transcript."
  (unless (or (derived-mode-p 'teams4e-chat-mode)
              (derived-mode-p 'teams4e-channel-thread-mode))
    (user-error "Move to a Teams chat or channel transcript first"))
  (or (teams4e-message-at-point)
      (user-error "Move point onto a Teams message first")))

(defun teams4e--message-context-args (message)
  "Return backend context arguments for MESSAGE at point."
  (let ((message-id (teams4e--get message 'id)))
    (unless (stringp message-id) (user-error "Message has no Graph ID"))
    (cond
     ((derived-mode-p 'teams4e-chat-mode)
      (list "--scope" "chat"
            "--chatId" (teams4e--chat-id teams4e--chat)
            "--messageId" message-id))
     ((derived-mode-p 'teams4e-channel-thread-mode)
      (let ((root-id (teams4e--get teams4e-channel--root 'id)))
        (append
         (list "--scope" "channel"
               "--teamId" (teams4e--get teams4e-channel--team 'id)
               "--channelId"
               (teams4e--get teams4e-channel--channel 'id)
               "--messageId" message-id)
         (unless (equal message-id root-id)
           (list "--rootMessageId" root-id)))))
     (t (user-error "No Teams message context")))))

(defun teams4e--refresh-current-view ()
  "Refresh the active native Teams transcript or index."
  (cond
   ((derived-mode-p 'teams4e-chat-mode)
    (teams4e-chat-refresh))
   ((derived-mode-p 'teams4e-channel-thread-mode)
    (teams4e-channel-thread-refresh))
   ((derived-mode-p 'teams4e-channel-index-mode)
    (teams4e-channel-refresh))
   ((derived-mode-p 'teams4e-recent-mode)
    (teams4e-recent-refresh))))

(defun teams4e--run-message-action
    (action message extra inverse-action inverse-extra label)
  "Run message ACTION on MESSAGE with EXTRA arguments and record its inverse."
  (teams4e--require-online)
  (let* ((buffer (current-buffer))
         (context (teams4e--message-context-args message))
         (args (append (list "teams" "message" (symbol-name action))
                       context extra))
         (inverse
          (and inverse-action
               (append (list "teams" "message"
                             (symbol-name inverse-action))
                       context inverse-extra))))
    (teams4e--run-json
     args
     (lambda (_payload)
       (when inverse
         (push (list :kind 'backend :args inverse :label label)
               teams4e--action-history))
       (when (buffer-live-p buffer)
         (with-current-buffer buffer (teams4e--refresh-current-view)))
       (message "%s" label)))))

(defvar emoji--names)
(defvar emoji-alternate-names)

(defun teams4e--reaction-emojis ()
  "Index Emacs's emoji names on demand, including multi-codepoint variants."
  (let ((table (make-hash-table :test #'equal)))
    ;; The built-in emoji-search command inserts into a buffer and can
    ;; start a second transient.  We only need its Unicode labels here.
    (when (and (require 'emoji-labels nil t)
               (boundp 'emoji--names) (hash-table-p emoji--names))
      (maphash (lambda (glyph label)
                 (let ((name (downcase label)))
                   ;; Prefer fully qualified emoji over text variants.
                   (when (> (length glyph) (length (gethash name table)))
                     (puthash name glyph table))))
               emoji--names))
    (when (boundp 'emoji-alternate-names)
      (dolist (entry emoji-alternate-names)
        (dolist (name (cdr entry))
          (puthash (downcase name) (car entry) table))))
    table))

(defun teams4e--pasted-emoji-p (text)
  "Accept a known emoji sequence or a single newer pictograph in TEXT."
  (or (and (boundp 'emoji--names) (hash-table-p emoji--names)
           (gethash text emoji--names))
      (and (not (string-empty-p text))
           (<= #x1f000 (aref text 0) #x1faff)
           (not (cdr (string-glyph-split text))))))

(defun teams4e--other-reaction (&optional input)
  "Look up INPUT or prompt for another emoji, without editing the message."
  (let* ((table (teams4e--reaction-emojis))
         (completion-extra-properties
          (list :annotation-function
                (lambda (name) (concat "  " (gethash name table)))))
         (choice (or input
                     (string-trim
                      (completing-read "Emoji name or paste: " table nil nil)))))
    (or (gethash (downcase choice) table)
        (and (teams4e--pasted-emoji-p choice) choice)
        (user-error "Choose an emoji by name or paste one"))))

(defun teams4e--read-reaction (&optional remove)
  "Choose a favorite, press ? for Other, or paste an emoji for adding or removal."
  (let* ((completion-ignore-case t)
         (other (if (assoc-string "Other" teams4e-reactions t) "Other..." "Other"))
         ;; Keep Other on the first page even in a short minibuffer.
         (favorites (mapcar #'car teams4e-reactions))
         (names (append (seq-take favorites 4) (list other) (nthcdr 4 favorites)))
         (collection
          (lambda (input pred action)
            (if (eq action 'metadata)
                '(metadata (display-sort-function . identity)
                           (cycle-sort-function . identity))
              (complete-with-action action names input pred))))
         (completion-extra-properties
          (list :annotation-function
                (lambda (name)
                  (if (equal name other) "  ?  Search all emoji"
                    (concat "  " (cdr (assoc-string name teams4e-reactions t)))))))
         (default (unless remove (caar teams4e-reactions)))
         (prompt (cond (remove (format "Remove reaction (? %s): " other))
                       (default (format "Reaction (RET %s, ? %s): " default other))
                       (t (format "Reaction (? %s): " other))))
         (choice
          (catch 'teams4e-reaction-other
            (minibuffer-with-setup-hook
                (lambda ()
                  (let ((map (make-sparse-keymap)))
                    (define-key map (kbd "?")
                                (lambda () (interactive) (throw 'teams4e-reaction-other other)))
                    (use-local-map (make-composed-keymap map (current-local-map)))))
              (string-trim (completing-read prompt collection nil nil nil nil default))))))
    (when (string-empty-p choice) (user-error "Choose a reaction or paste an emoji"))
    (or (cdr (assoc-string choice teams4e-reactions t))
        (teams4e--other-reaction (unless (string-equal-ignore-case choice other) choice)))))

(defun teams4e-message-react (reaction)
  "Set REACTION on the Teams message at point."
  (interactive (list (teams4e--read-reaction)))
  (let ((message (teams4e-current-message)))
    (teams4e--run-message-action
     'react message (list "--reaction" reaction)
     'unreact (list "--reaction" reaction)
     (format "Added Teams reaction %s" reaction))))

(defun teams4e-message-unreact (reaction)
  "Remove REACTION from the Teams message at point."
  (interactive (list (teams4e--read-reaction t)))
  (let ((message (teams4e-current-message)))
    (teams4e--run-message-action
     'unreact message (list "--reaction" reaction)
     'react (list "--reaction" reaction)
     (format "Removed Teams reaction %s" reaction))))

(defun teams4e-message-edit ()
  "Edit the signed-in user's Teams message at point."
  (interactive)
  (let* ((message (teams4e-current-message))
         (old (teams4e--message-body message)))
    (unless (teams4e--message-own-p message)
      (user-error "Teams only permits editing your own message"))
    (let ((new (read-string "Edit Teams message: " old)))
      (when (string-empty-p (string-trim new))
        (user-error "Edited message is empty"))
      (teams4e--run-message-action
       'edit message (list "--message" new)
       'edit (list "--message" old)
       "Edited Teams message"))))

(defun teams4e-message-delete ()
  "Soft-delete the signed-in user's Teams message at point."
  (interactive)
  (let ((message (teams4e-current-message)))
    (unless (teams4e--message-own-p message)
      (user-error "Teams only permits deleting your own message"))
    (when (yes-or-no-p "Soft-delete this Teams message? ")
      (teams4e--run-message-action
       'delete message nil 'restore nil "Deleted Teams message"))))

(defun teams4e--non-reference-attachments (message)
  "Return downloadable non-quote attachments from MESSAGE."
  (append
   (seq-filter
    (lambda (attachment)
      (not (teams4e--reference-attachment-p attachment)))
    (teams4e--get message 'attachments))
   (teams4e--inline-images message)))

(defun teams4e--choose-attachment (message)
  "Prompt for one attachment in MESSAGE and return it."
  (let* ((attachments (teams4e--non-reference-attachments message))
         (pairs
          (mapcar
           (lambda (attachment)
             (cons (or (teams4e--get attachment 'name)
                       (teams4e--get attachment 'contentType)
                       "attachment")
                   attachment))
           attachments)))
    (unless pairs (user-error "This Teams message has no downloadable attachment"))
    (cdr (assoc (completing-read "Attachment: " (mapcar #'car pairs) nil t)
                pairs))))

(defun teams4e-attachment-download (&optional preview)
  "Download one attachment from the current message.

With prefix PREVIEW, visit the downloaded file, including images, in Emacs."
  (interactive "P")
  (let* ((message (teams4e-current-message))
         (attachment (teams4e--choose-attachment message))
         (url (or (teams4e--get attachment 'contentUrl)
                  (teams4e--get attachment 'webUrl)))
         (name (or (teams4e--get attachment 'name) "teams-attachment")))
    (unless (stringp url) (user-error "Attachment has no content URL"))
    (make-directory teams4e-download-directory t)
    (let ((destination
           (read-file-name "Save attachment as: "
                           teams4e-download-directory
                           (expand-file-name name
                                             teams4e-download-directory))))
      (when (and (file-exists-p destination)
                 (not (yes-or-no-p
                       (format "Overwrite %s? "
                               (abbreviate-file-name destination)))))
        (user-error "Attachment download cancelled"))
      (teams4e--run-json
       (list "teams" "attachment" "download"
             "--url" url "--destination" destination)
       (lambda (payload)
         (let ((path (or (teams4e--get payload 'path) destination)))
           (if preview
               (find-file-other-window path)
             (message "Downloaded Teams attachment to %s"
                      (abbreviate-file-name path)))))))))

(defun teams4e--text-with-link-targets (text)
  "Return TEXT with SHR link destinations made explicit for copying."
  (let ((pos 0) parts)
    (while (< pos (length text))
      (let* ((next (next-single-property-change pos 'shr-url text (length text)))
             (label (substring-no-properties text pos next))
             (url (get-text-property pos 'shr-url text)))
        (push label parts)
        (when (and (stringp url) (not (equal label url)))
          (push (format " <%s>" url) parts))
        (setq pos next)))
    (apply #'concat (nreverse parts))))

(defun teams4e--forward-text (message source-url)
  "Return an editable text forward of MESSAGE with SOURCE-URL.
Attachment links are included; this does not copy protected attachment bytes."
  (concat
   "Forwarded message\n"
   "From: " (teams4e--message-sender message) "\n"
   "Date: " (or (teams4e--export-time-label
                 (teams4e--get message 'createdDateTime)) "Unknown") "\n"
   (when (stringp source-url) (concat "Source: " source-url "\n"))
   "\n"
   (teams4e--text-with-link-targets
    (concat (teams4e--message-reference-text message t) "\n"
            (teams4e--message-body message)))
   (mapconcat
    (lambda (attachment)
      (let ((url (or (teams4e--get attachment 'contentUrl)
                     (teams4e--get attachment 'webUrl)))
            (name (or (teams4e--get attachment 'name) "Attachment")))
        (format "\nAttachment: %s%s" name
                (if (stringp url) (concat " <" url ">")
                  " [open the source message]"))))
    (seq-remove #'teams4e--reference-attachment-p
                (teams4e--get message 'attachments))
    "")
   "\n"))

;;;###autoload
(defun teams4e-forward-message (&optional multiple)
  "Choose a person or chat and compose an editable forward at point.
With MULTIPLE, choose people only.  Several people default to one
shared chat without a name.
Sending remains explicit with C-c C-c.  Any existing draft for the
destination is preserved, with the forward appended."
  (interactive "P")
  (let* ((source (teams4e-current-message))
         (text (teams4e--forward-text source (teams4e--current-web-url))))
    (when (teams4e--get source 'deletedDateTime)
      (user-error "Cannot forward a deleted message"))
    (funcall (if multiple #'teams4e--select-forward-people #'teams4e--select-forward-target)
     (lambda (target)
       (teams4e--open-compose target)
       (goto-char (point-max))
       (unless (bobp) (insert "\n\n"))
       (pcase teams4e-compose--editor
         ('org
          ;; Fixed-width Org lines quote arbitrary forwarded text safely.
          (insert (mapconcat (lambda (line) (concat ": " line))
                             (split-string text "\n") "\n")))
         ('markdown
          (insert (mapconcat (lambda (line) (concat "    " line))
                             (split-string text "\n") "\n")))
         (_
          (if (equal teams4e-compose--content-type "html")
              (insert "<pre>" (xml-escape-string text) "</pre>")
            (insert text))))
       (teams4e-compose--save-draft)
       (message "Forward added to draft; review and send with C-c C-c")))))

(defun teams4e-forward-to-people ()
  "Pick participants for a private or shared forward draft, without sending."
  (interactive)
  (teams4e-forward-message t))

(defun teams4e--select-forward-people (callback)
  "Choose participants, then pass their delivery target to CALLBACK."
  (teams4e--select-forward-target callback t))

(defun teams4e--forward-person-target (person callback)
  "Resolve PERSON's identity and pass a draft target to CALLBACK, without sending."
  (let ((chat-id (teams4e--get person 'chatId))
        (email (or (teams4e--get person 'mail)
                   (teams4e--get person 'userPrincipalName)))
        (user-id (teams4e--get person 'id)))
    (cond
     (chat-id
      (funcall callback `((id . ,chat-id) (topic . ,(teams4e--user-choice person)))))
     ((and (stringp email) (not (string-empty-p email)))
      (funcall callback (list :user-emails email :label (teams4e--user-choice person))))
     (user-id
      (teams4e--require-online)
      (teams4e--run-json
       (list "teams" "user" "profile" "--userId" user-id)
       (lambda (profile)
         (unless (or (teams4e--get profile 'mail) (teams4e--get profile 'userPrincipalName))
           (user-error "No email/UPN for this person; search by their email instead"))
         (teams4e--forward-person-target profile callback))))
     (t (user-error "No usable identity for this person; use directory search")))))

(defun teams4e--select-forward-target (callback &optional people-only)
  "Select people or one existing chat for CALLBACK.
With PEOPLE-ONLY, omit existing chats from the picker."
  (let* ((origin (current-buffer))
         (deliver (lambda (target)
                    (when (buffer-live-p origin)
                      (with-current-buffer origin (funcall callback target)))))
         (picked (lambda (people)
                   (when (buffer-live-p origin)
                     (if (cdr people)
                         (teams4e--create-chat-for-people people deliver)
                       (teams4e--forward-person-target (car people) deliver))))))
    (if people-only
        (teams4e--pick-chat-people picked)
      (teams4e--pick-chat-people picked deliver))))

(dolist (map (list teams4e-chat-mode-map teams4e-channel-thread-mode-map))
  (define-key map (kbd "f") #'teams4e-forward-message))

(defun teams4e-attachment-preview ()
  "Download and visit an attachment, displaying images in `image-mode'."
  (interactive)
  (teams4e-attachment-download t))

(defun teams4e--current-web-url ()
  "Return the most specific Teams web URL available at point."
  (let ((message (ignore-errors (teams4e-current-message)))
        (root
         (cond
          ((derived-mode-p 'teams4e-channel-thread-mode)
           teams4e-channel--root)
          ((derived-mode-p 'teams4e-channel-index-mode)
           (ignore-errors (teams4e-channel-root-at-point))))))
    (or (teams4e--get message 'webUrl)
        (teams4e--get root 'webUrl)
        (and (or (derived-mode-p 'teams4e-channel-thread-mode)
                 (derived-mode-p 'teams4e-channel-index-mode))
             (teams4e--get teams4e-channel--channel 'webUrl))
        (teams4e--get (teams4e--chat-at-point) 'webUrl))))

(defun teams4e-open-current-in-browser ()
  "Open the current Teams item in the web browser."
  (interactive)
  (let ((url (teams4e--current-web-url)))
    (unless (stringp url) (user-error "No Teams web URL is available here"))
    (teams4e--open-url-in-browser url)))

(defun teams4e-open-current-in-app ()
  "Open the current Teams item directly in the desktop application."
  (interactive)
  (let ((url (teams4e--current-web-url)))
    (unless (stringp url) (user-error "No Teams URL is available here"))
    (teams4e--open-url-in-app url)))

(defun teams4e--capture-context-chat ()
  "Return a chat-like source object for current chat or channel context."
  (if (derived-mode-p 'teams4e-chat-mode)
      teams4e--chat
    `((id . ,(format "%s/%s"
                    (teams4e--get teams4e-channel--team 'id)
                    (teams4e--get teams4e-channel--channel 'id)))
      (chatType . "channel")
      (topic . ,(format "%s / %s"
                        (teams4e--team-label
                         teams4e-channel--team)
                        (teams4e--channel-label
                         teams4e-channel--channel)))
      (teamId . ,(teams4e--get teams4e-channel--team 'id))
      (teamName . ,(teams4e--team-label
                    teams4e-channel--team))
      (channelId . ,(teams4e--get teams4e-channel--channel 'id))
      (channelName . ,(teams4e--channel-label
                       teams4e-channel--channel))
      (threadId . ,(teams4e--get teams4e-channel--root 'id))
      (webUrl . ,(teams4e--get teams4e-channel--channel 'webUrl)))))

(defun teams4e-capture-current-message ()
  "Capture the current chat or channel message into the configured Org inbox."
  (interactive)
  (let* ((message (teams4e-current-message))
         (chat (teams4e--capture-context-chat))
         (file (teams4e--capture-file))
         (marker (teams4e--capture-entry chat message file)))
    (pop-to-buffer (marker-buffer marker))
    (goto-char marker)
    (message "Captured Teams message in %s" (abbreviate-file-name file))))

(defun teams4e--user-choice (user)
  "Return a completion label for directory USER."
  (format "%s <%s>%s"
          (or (teams4e--get user 'displayName) "Unknown")
          (or (teams4e--get user 'mail)
              (teams4e--get user 'userPrincipalName) "unknown")
          (if-let ((title (teams4e--get user 'jobTitle)))
              (format " - %s" title)
            "")))

(defun teams4e--search-user (query callback)
  "Search directory for QUERY and pass selected user to CALLBACK."
  (teams4e--require-online)
  (teams4e--run-json
   (list "teams" "user" "search" "--query" query)
   (lambda (payload)
     (let* ((users (teams4e--payload-list payload))
            (pairs (mapcar (lambda (user)
                             (cons (teams4e--user-choice user) user))
                           users)))
       (unless pairs (user-error "No Teams users match %s" query))
       (funcall callback
                (cdr (assoc (completing-read "Teams user: "
                                             (mapcar #'car pairs) nil t)
                            pairs)))))))

(autoload 'teams4e-people-mode "teams4e-people")
(autoload 'teams4e-people--profile "teams4e-people")
(autoload 'teams4e-call-person "teams4e-people" nil t)
(autoload 'teams4e-presence-mode "teams4e-people" nil t)

(defun teams4e-user (query)
  "Search for QUERY and display the selected user's profile and presence."
  (interactive (list (read-string "Teams user search: ")))
  (teams4e--search-user query #'teams4e-people--profile))

(defun teams4e--new-chat-person-identifier (person)
  "Return a stable Graph identifier for new-chat PERSON."
  (or (teams4e--get person 'id)
      (teams4e--get person 'mail)
      (teams4e--get person 'userPrincipalName)))

(defun teams4e--recipient-person (value &optional member chat-id)
  "Normalize recipient VALUE from a USER, MEMBER, or message sender.
When MEMBER is non-nil, prefer `userId' over the membership object's `id'.
CHAT-ID records a reusable one-to-one conversation when known."
  (when (listp value)
    (let ((id (if member
                  (or (teams4e--get value 'userId)
                      (teams4e--get value 'id))
                (or (teams4e--get value 'id)
                    (teams4e--get value 'userId))))
          (mail (or (teams4e--get value 'mail)
                    (teams4e--get value 'email)
                    (teams4e--get value 'userPrincipalName))))
      (when (or id mail)
        `((id . ,id)
          (displayName . ,(teams4e--get value 'displayName))
          (mail . ,mail)
          (userPrincipalName . ,(teams4e--get value 'userPrincipalName))
          (jobTitle . ,(teams4e--get value 'jobTitle))
          (chatId . ,(or chat-id (teams4e--get value 'chatId))))))))

(defun teams4e--recipient-identifiers (person)
  "Return the usable IDs, emails and login names for PERSON."
  (delq nil (list (teams4e--get person 'id)
                  (teams4e--get person 'mail)
                  (teams4e--get person 'userPrincipalName))))

(defun teams4e--recipient-matches-p (person identifiers)
  "Match PERSON against IDENTIFIERS without comparing display names."
  (and identifiers
       (or (when-let ((id (teams4e--get person 'id))) (assoc-string id identifiers t))
           (when-let ((mail (teams4e--get person 'mail))) (assoc-string mail identifiers t))
           (when-let ((upn (teams4e--get person 'userPrincipalName)))
             (assoc-string upn identifiers t)))))

(defun teams4e--merge-recipient-users (&rest groups)
  "Merge recipient GROUPS without creating another persistent directory."
  (let ((by-id (make-hash-table :test #'equal))
        (by-mail (make-hash-table :test #'equal))
        result)
    (dolist (group groups)
      (dolist (person group)
        (let* ((id (when-let ((id (teams4e--get person 'id))) (downcase id)))
               (mail (when-let ((mail (or (teams4e--get person 'mail)
                                          (teams4e--get person 'userPrincipalName))))
                       (downcase mail)))
               (match (or (and id (gethash id by-id))
                          (and mail (gethash mail by-mail)))))
          (when (or id mail)
            (if match
                (dolist (field person)
                  (when (and (cdr field) (not (teams4e--get match (car field))))
                    (if-let ((cell (assoc (car field) match)))
                        (setcdr cell (copy-tree (cdr field)))
                      (nconc match (list (copy-tree field))))))
              (push (setq match (copy-tree person)) result))
            (when id (puthash id match by-id))
            (when mail (puthash mail match by-mail))))))
    (nreverse result)))

(defun teams4e--known-recipient-users ()
  "Return people already represented in this Emacs session.

Loaded chat members and message senders make `teams4e-new-chat' useful before
the on-disk recipient cache replies.  The SQLite cache remains authoritative
across sessions; this function creates no second address book."
  (let ((chats (teams4e--recipient-chats))
        (direct-ids (make-hash-table :test #'equal))
        people)
    (dolist (chat chats)
      (let* ((chat-id (teams4e--chat-id chat))
             (direct (and (equal (teams4e--get chat 'chatType) "oneOnOne")
                          chat-id)))
        (when direct (puthash chat-id t direct-ids))
        (dolist (member (teams4e--get chat 'members))
          (when-let ((person (teams4e--recipient-person member t direct)))
            (push person people)))
        (when-let ((person
                    (teams4e--recipient-person
                     (teams4e--dig chat 'lastMessagePreview 'from 'user)
                     nil direct)))
          (push person people))))
    (maphash
     (lambda (chat-id members)
       (when (listp members)
         (dolist (member members)
           (when-let ((person
                       (teams4e--recipient-person
                        member t (and (gethash chat-id direct-ids) chat-id))))
             (push person people)))))
     teams4e--member-cache)
    (dolist (reader (delq nil (delete-dups
                               (list (current-buffer)
                                     (get-buffer teams4e--read-buffer-name)))))
      (with-current-buffer reader
        (let ((direct (and (equal (teams4e--get teams4e--chat 'chatType) "oneOnOne")
                           (teams4e--chat-id teams4e--chat))))
          (dolist (message (append teams4e--messages
                                   teams4e-channel--messages))
            (when-let ((person
                        (teams4e--recipient-person
                         (teams4e--dig message 'from 'user) nil direct)))
              (push person people))))))
    (teams4e--merge-recipient-users people)))

(defun teams4e--recipient-self-p (person)
  "Return non-nil if PERSON identifies the signed-in user."
  (teams4e--recipient-matches-p person
                                (delq nil (list teams4e--connected-user-id
                                                teams4e--connected-as))))

(defun teams4e--recipient-label (person)
  "Return an identifiable label for PERSON without repeating addresses."
  (let ((mail (or (teams4e--get person 'mail)
                  (teams4e--get person 'userPrincipalName)))
        (name (teams4e--get person 'displayName))
        (id (teams4e--get person 'id)))
    (cond
     (mail (if (and name (not (equal name mail))) (teams4e--user-choice person) mail))
     ((and name (not (equal name id))) (format "%s  [%s]" name id))
     (t id))))

(defun teams4e--new-chat-person-pairs (users)
  "Return unique completion pairs for cached directory USERS."
  (let ((seen (make-hash-table :test #'equal)) pairs)
    (dolist (person users (nreverse pairs))
      (when-let ((id (teams4e--new-chat-person-identifier person)))
        (let ((key (downcase id)))
          (unless (or (teams4e--recipient-self-p person) (gethash key seen))
            (puthash key t seen)
            (push (cons (teams4e--recipient-label person) person) pairs)))))))

(defun teams4e--new-chat-email-p (value)
  "Return non-nil when VALUE is one exact email or UPN."
  (and (stringp value)
       (string-match-p "\\`[^[:space:],;@]+@[^[:space:],;@]+\\'" value)))

(defun teams4e--resolve-new-chat-entries
    (entries pairs callback &optional resolved)
  "Resolve multi-select ENTRIES against PAIRS, then call CALLBACK.

Unmatched email/UPN values are accepted directly.  Other unmatched values
search the tenant directory and ask the user to disambiguate only when needed."
  (if-let ((entry (car entries)))
      (let ((person (cdr (assoc entry pairs))))
        (cond
         (person
          (teams4e--resolve-new-chat-entries
           (cdr entries) pairs callback (cons person resolved)))
         ((teams4e--new-chat-email-p entry)
          (teams4e--resolve-new-chat-entries
           (cdr entries) pairs callback
           (cons `((displayName . ,entry) (mail . ,entry)) resolved)))
         (t
          (teams4e--search-user
           entry
           (lambda (found)
             (teams4e--resolve-new-chat-entries
              (cdr entries) pairs callback (cons found resolved)))))))
    (let ((seen (make-hash-table :test #'equal)) unique)
      (dolist (person (nreverse resolved))
        (when-let ((identifier (teams4e--new-chat-person-identifier person)))
          (let ((key (downcase identifier)))
            (unless (gethash key seen)
              (puthash key t seen)
              (push person unique)))))
      (funcall callback (nreverse unique)))))

(defun teams4e--remember-created-chat (chat people)
  "Return canonical CHAT and index it with selected PEOPLE."
  (let* ((chat-id (teams4e--chat-id chat))
         (canonical
          (or (and chat-id
                   (seq-find (lambda (candidate)
                               (equal chat-id (teams4e--chat-id candidate)))
                             teams4e--chats))
              (and chat-id
                   (seq-find (lambda (candidate)
                               (equal chat-id (teams4e--chat-id candidate)))
                             teams4e--chat-directory))
              chat))
         (members
          (mapcar
           (lambda (person)
             `((userId . ,(teams4e--get person 'id))
               (displayName . ,(teams4e--get person 'displayName))
               (email . ,(or (teams4e--get person 'mail)
                             (teams4e--get person 'userPrincipalName)))))
           people)))
    (when chat-id
      (puthash chat-id (or members teams4e--no-members)
               teams4e--member-cache)
      (unless (memq canonical teams4e--chats)
        (push canonical teams4e--chats))
      (unless (memq canonical teams4e--chat-directory)
        (push canonical teams4e--chat-directory)))
    canonical))

(defun teams4e--recipient-chats ()
  "Return chats known locally for the current account, newest inbox first."
  (append teams4e--chats
          (when (or (not teams4e--chat-directory-account)
                    (equal teams4e--chat-directory-account
                           (teams4e--chat-directory-account-key)))
            teams4e--chat-directory)))

(defun teams4e--resolve-direct-chats (people callback &optional resolved)
  "Resolve each of PEOPLE to a verified one-to-one chat before composing.
RESOLVED holds distinct chats in reverse selection order."
  (if-let ((person (car people)))
      (teams4e--run-json
       (list "teams" "chat" "create" "--userId"
             (teams4e--new-chat-person-identifier person))
       (lambda (chat)
         (let ((id (teams4e--chat-id chat)))
           (unless (and (stringp id) (not (string-empty-p id))
                        (equal "oneOnOne" (teams4e--get chat 'chatType)))
             (user-error "Could not verify a private chat; nothing sent"))
           (unless (seq-find (lambda (item) (equal id (teams4e--chat-id item))) resolved)
             (teams4e--remember-created-chat chat (list person))
             (push `((id . ,id) (chatType . "oneOnOne")
                     (topic . ,(or (teams4e--get person 'displayName)
                                   (teams4e--new-chat-person-identifier person))))
                   resolved))
           (teams4e--resolve-direct-chats (cdr people) callback resolved))))
    (funcall callback (teams4e--direct-target (nreverse resolved)))))

(defun teams4e--create-chat-for-people (people callback)
  "Pass a single chat for PEOPLE to CALLBACK unless separate DMs are chosen.
Return :edit instead if the user wants to revise PEOPLE first."
  (unless people (user-error "Choose at least one Teams participant"))
  (pcase (and (cdr people)
              (read-char-choice
               (format "%d people: %s\n[RET] one shared chat (no name)  [g] named group  [d] separate DMs  [e] edit: "
                       (length people)
                       (mapconcat #'teams4e--recipient-label people ", "))
               '(?\r ?g ?d ?e)))
    (?e :edit)
    (?d
     (message "Opening separate private chats...")
     (teams4e--resolve-direct-chats people callback))
    (?g (teams4e--create-single-chat
         people callback (string-trim (read-string "Group name (blank for unnamed): "))))
    (_ (teams4e--create-single-chat people callback))))

(defun teams4e--create-single-chat (people callback &optional topic)
  "Create one chat for PEOPLE, unnamed unless TOPIC is given, for CALLBACK."
  (let ((args '("teams" "chat" "create")))
    (dolist (person people)
      (setq args (append args (list "--userId" (teams4e--new-chat-person-identifier person)))))
    (when (and topic (not (string-empty-p topic)))
      (setq args (append args (list "--topic" topic))))
    (message "Creating Teams chat...")
    (teams4e--run-json
     args
     (lambda (chat)
       (let ((canonical (teams4e--remember-created-chat chat people)))
         (funcall callback canonical))))))

(defun teams4e--new-chat-draft (people)
  "Open an unsent composer for PEOPLE or return :edit to revise them."
  (teams4e--create-chat-for-people
   people
   (lambda (chat)
     (teams4e--open-compose chat)
     (message "New Teams draft opened; nothing has been sent"))))

(defun teams4e--create-new-chat-for-people (people)
  "Review PEOPLE from an explicit list, opening the picker only to edit."
  (when (eq (teams4e--new-chat-draft people) :edit)
    (teams4e--pick-chat-people nil nil people)))

(defun teams4e--recipient-names (people)
  "Return a compact summary of PEOPLE in selection order."
  (truncate-string-to-width
   (mapconcat (lambda (person)
                (or (teams4e--get person 'displayName)
                    (teams4e--new-chat-person-identifier person)))
              people ", ")
   (max 20 (min 64 (- (window-width) 32))) nil nil "..."))

(defun teams4e--recipient-chat-pairs (chats)
  "Return distinct existing CHATS for forwarding."
  (let ((seen (make-hash-table :test #'equal)) pairs)
    (dolist (chat chats (nreverse pairs))
      (when-let ((id (teams4e--chat-id chat)))
        (unless (gethash id seen)
          (puthash id t seen)
          (push (cons (concat "Chat: " (teams4e--chat-directory-choice chat)) chat)
                pairs))))))

(defun teams4e--refresh-recipient-completion (table)
  "Refresh only the active recipient TABLE after a late cache result."
  (when-let ((window (active-minibuffer-window)))
    (with-selected-window window
      (when (eq minibuffer-completion-table table)
        (when (fboundp 'completion--flush-all-sorted-completions)
          (completion--flush-all-sorted-completions))
        ;; Vertico otherwise caches candidates until the next keystroke.
        (when (and (local-variable-p 'vertico--input)
                   (fboundp 'vertico--exhibit))
          (set 'vertico--input nil)
          (vertico--exhibit))))))

(defun teams4e--read-recipient (prompt table done)
  "Read a recipient from TABLE.  Empty input defaults to DONE.
With a selection, Backspace on empty input undoes the last addition."
  (catch 'teams4e-recipient-undo
    (minibuffer-with-setup-hook
        (lambda ()
          (when done
            (let ((map (make-sparse-keymap)))
              (dolist (key '("DEL" "<backspace>"))
                (let ((delete (key-binding (kbd key))))
                  (define-key map (kbd key)
                              (lambda ()
                                (interactive)
                                (if (string-empty-p (minibuffer-contents-no-properties))
                                    (throw 'teams4e-recipient-undo :undo)
                                  (call-interactively
                                   (or delete #'delete-backward-char)))))))
              (use-local-map (make-composed-keymap map (current-local-map))))))
      (string-trim (completing-read prompt table nil nil nil t done)))))

(defun teams4e--recipient-lookup (query chat-p callback)
  "Look up QUERY on the server, then pass a choice or nil to CALLBACK.
CHAT-P searches older chats instead of people.  Cancelling this subprompt
or finding no matches returns to the current selection."
  (teams4e--require-online)
  (let* ((origin (current-buffer))
         (account (teams4e--chat-directory-account-key))
         (resume
          (lambda (pairs)
            (when (and (buffer-live-p origin)
                       (equal account (teams4e--chat-directory-account-key)))
              (with-current-buffer origin
                (funcall callback
                         (when pairs
                           (condition-case nil
                               (cdr (assoc (completing-read
                                            (if chat-p "Teams chat: " "Teams user: ")
                                            pairs nil t)
                                           pairs))
                             (quit nil)))))))))
    (message "Searching Teams for %s..." query)
    (teams4e--run-json
     (list "teams" (if chat-p "chat" "user") (if chat-p "find" "search")
           "--query" query)
     (lambda (payload)
       (let ((pairs (if chat-p
                        (teams4e--recipient-chat-pairs (teams4e--get payload 'chats))
                      (teams4e--new-chat-person-pairs (teams4e--payload-list payload)))))
         (cond
          ((not pairs) (message "No Teams matches for %s" query))
          ((and chat-p (> (or (teams4e--get payload 'memberErrors) 0) 0))
           (message "Some chat memberships were unavailable; results may be incomplete")))
         (funcall resume pairs)))
     (lambda (_status detail)
       (message "Teams search failed: %s" detail)
       (funcall resume nil)))))

(defun teams4e--recipient-query (action)
  "Read a directory query, returning nil to resume recipient selection."
  (condition-case nil
      (let ((query (string-trim
                    (read-string (pcase action
                                   (:older "Chat or participant: ")
                                   (:email "Recipient email: ")
                                   (_ "Search people by name or email: "))))))
        (unless (string-empty-p query) query))
    (quit nil)))

(defun teams4e--recipient-table (rows done removals)
  "Complete ROWS, pinning DONE and REMOVALS above directory candidates.
Keep DONE out of name searches, including Orderless queries which call
the table with an empty prefix even while the user is typing."
  (lambda (input pred action)
    (if (eq action 'metadata)
        '(metadata (category . teams4e-recipient)
                   (display-sort-function . identity)
                   (cycle-sort-function . identity))
      (let* ((query (if (minibufferp) (minibuffer-contents-no-properties) input))
             (labels (funcall rows))
             (items (cond
                     ((not done) labels)
                     ((or (string-empty-p query) (eq action 'lambda))
                      (append (cons done removals) labels))
                     ((string-prefix-p "rem" query t) (append removals labels))
                     (t labels))))
        (complete-with-action action items input pred)))))

(defun teams4e--choose-new-chat-people (users &optional callback refresh initial on-chat)
  "Edit a list of USERS, starting with INITIAL, and deliver it to CALLBACK.
REFRESH is passed a function to merge cached users and chats.  When ON-CHAT
is supplied, an existing chat can be chosen instead of a list of people."
  (let ((available (teams4e--merge-recipient-users initial users))
        (chats (and on-chat (teams4e--recipient-chats)))
        (selected (copy-sequence initial))
        (actions '(("Search company directory..." . :search)
                   ("Enter recipient email..." . :email)))
        indexed people-pairs chat-pairs labels active-table)
    (cl-labels
        ((add (person)
           (unless (or (teams4e--recipient-self-p person)
                       (teams4e--recipient-matches-p
                        person (cl-mapcan #'teams4e--recipient-identifiers selected)))
             (setq selected (append selected (list person)))))
         (refresh-cache (incoming &optional cached-chats)
           (setq available (teams4e--merge-recipient-users available incoming)
                 chats (and on-chat (append chats cached-chats))
                 indexed nil labels nil)
           (when active-table (teams4e--refresh-recipient-completion active-table)))
         (read-choice ()
           (let* ((done (and selected (format "Done (%d selected)" (length selected))))
                  (removals (mapcar (lambda (person)
                                      (cons (concat "Remove: " (teams4e--recipient-label person))
                                            person))
                                    selected))
                  (with-chats (and on-chat (not selected)))
                  (commands (if with-chats
                                (cons '("Find older chat on server..." . :older) actions)
                              actions))
                  (prompt (cond (selected (format "To [%s] (RET done, DEL undo): "
                                                  (teams4e--recipient-names selected)))
                                (on-chat "Forward to person or chat: ")
                                (t "Add participant: ")))
                  (selected-ids (cl-mapcan #'teams4e--recipient-identifiers selected))
                  (rows
                   (lambda ()
                     ;; Reindex only when the cache changes, not on every key.
                     (unless indexed
                       (setq people-pairs (teams4e--new-chat-person-pairs available)
                             chat-pairs (teams4e--recipient-chat-pairs chats)
                             indexed t))
                     (or labels
                         (setq labels
                               (append (cl-loop for (name . person) in people-pairs
                                                unless (teams4e--recipient-matches-p person selected-ids)
                                                collect name)
                                       (when with-chats (mapcar #'car chat-pairs))
                                       (mapcar #'car commands))))))
                  (choice (unwind-protect
                              (progn
                                (setq labels nil
                                      active-table (teams4e--recipient-table
                                                    rows done (mapcar #'car removals)))
                                (teams4e--read-recipient prompt active-table done))
                            (setq active-table nil))))
             (cond
              ((eq choice :undo) (setq selected (butlast selected)) nil)
              ((and done (or (equal choice done) (string-empty-p choice))) :done)
              ((assoc choice removals)
               (setq selected (delq (cdr (assoc choice removals)) selected)) nil)
              ((assoc choice people-pairs) (add (cdr (assoc choice people-pairs))) nil)
              ((and with-chats (assoc choice chat-pairs))
               (cons :chat (cdr (assoc choice chat-pairs))))
              ((string-empty-p choice) (user-error "Choose at least one Teams participant"))
              (t
               (let* ((action (cdr (assoc choice commands)))
                      (query (if action (teams4e--recipient-query action) choice)))
                 (cond
                  ((not query) nil)
                  ((eq action :older) (cons :older query))
                  ((teams4e--new-chat-email-p query)
                   (let ((addresses (list query)))
                     (add (or (seq-find (lambda (p) (teams4e--recipient-matches-p p addresses))
                                        available)
                              `((displayName . ,query) (mail . ,query)))))
                   nil)
                  ((eq action :email) (message "Enter one email or UPN") nil)
                  (t (cons :search query))))))))
         (prompt ()
           (let (result)
             ;; Review before leaving this picker: editing keeps the same
             ;; directory, search results, and single-person forwarding path.
             (while (not result)
               (setq result (read-choice))
               (when (and (eq result :done)
                          (eq :edit (funcall (or callback #'teams4e--new-chat-draft)
                                             selected)))
                 (setq result nil)))
             (pcase result
               (:done nil)
               (`(:chat . ,chat) (funcall on-chat chat))
               (_ (let ((chat-p (eq (car result) :older)))
                    (teams4e--recipient-lookup
                     (cdr result) chat-p
                     (lambda (item)
                       (if (and item chat-p)
                           (funcall on-chat item)
                         (when item
                           (refresh-cache (list item))
                           (add item))
                         (prompt))))))))))
      (when refresh (funcall refresh #'refresh-cache))
      (prompt))))

;;;###autoload
(defun teams4e-new-chat ()
  "Compose a message to one person or one shared chat.

Select a person, then press RET on Done or type another name.  Choose a
Remove row to drop a person, or press DEL on empty input to undo the last
addition.  For multiple people RET opens one unnamed chat, g asks for a
group name, d opens separate DMs, and e edits the selection.  The draft
is not sent automatically."
  (interactive)
  (teams4e--pick-chat-people nil))

(defun teams4e--pick-chat-people (callback &optional on-chat initial)
  "Pick people for CALLBACK or an existing chat for ON-CHAT.
INITIAL contains people to review before committing a delivery choice."
  (unless on-chat (teams4e--require-online))
  (let ((origin (current-buffer))
        (account (teams4e--chat-directory-account-key)))
    (teams4e--choose-new-chat-people
     (teams4e--known-recipient-users) callback
     (lambda (accept)
       (teams4e--run-json
        '("teams" "cache" "recipient" "list")
        (lambda (payload)
          (when (and (buffer-live-p origin)
                     (equal account (teams4e--chat-directory-account-key)))
            (with-current-buffer origin
              (funcall accept (teams4e--get payload 'users)
                       (teams4e--get payload 'chats)))))
        (lambda (_status _detail) nil)))
     initial on-chat)))

(defun teams4e-create-chat (participants topic)
  "Create a chat with comma-separated PARTICIPANTS and optional TOPIC.
Interactively, ask before putting several people into one shared group."
  (interactive
   (list (read-string "Participant emails or user IDs (comma-separated): ") :choose))
  (teams4e--require-online)
  (let ((ids (split-string participants "[,;]" t "[ \t]+")))
    (if (and (eq topic :choose) (cdr ids))
        (teams4e--create-new-chat-for-people
         (mapcar (lambda (id) `((id . ,id) (displayName . ,id))) ids))
      (let ((args (list "teams" "chat" "create" "--userEmails" participants)))
        (when (and (stringp topic) (not (string-blank-p topic)))
          (setq args (append args (list "--topic" topic))))
        (teams4e--run-json args #'teams4e-open-chat)))))

(defun teams4e-set-topic (topic)
  "Set TOPIC for the current group chat."
  (interactive
   (list (read-string "Group chat topic: "
                      (or (teams4e--get
                           (teams4e--chat-at-point) 'topic) ""))))
  (teams4e--require-online)
  (let ((chat (or (teams4e--chat-at-point)
                  (user-error "No Teams chat here"))))
    (unless (equal (teams4e--get chat 'chatType) "group")
      (user-error "Only group chats can have a topic"))
    (teams4e--run-json
     (list "teams" "chat" "topic" "set"
           "--chatId" (teams4e--chat-id chat) "--topic" topic)
     (lambda (_payload)
       (setf (alist-get 'topic chat) topic)
       (teams4e--refresh-current-view)
       (message "Updated Teams group topic")))))

(defun teams4e-add-member (query)
  "Search QUERY and add the selected user to the current group chat."
  (interactive (list (read-string "Add Teams member search: ")))
  (teams4e--require-online)
  (let ((chat (or (teams4e--chat-at-point)
                  (user-error "No Teams chat here"))))
    (unless (equal (teams4e--get chat 'chatType) "group")
      (user-error "Members can only be added to group chats"))
    (teams4e--search-user
     query
     (lambda (user)
       (teams4e--run-json
        (list "teams" "chat" "member" "add"
              "--chatId" (teams4e--chat-id chat)
              "--userId" (teams4e--get user 'id))
        (lambda (_payload)
          (remhash (teams4e--chat-id chat)
                   teams4e--member-cache)
          (message "Added %s to Teams chat"
                   (teams4e--get user 'displayName))))))))

(defvar-local teams4e--roster-request nil)

(defun teams4e--participant-user (member)
  "Return a contact for MEMBER without using its membership ID as a user ID."
  (when-let ((user (teams4e--recipient-person member t)))
    (setf (alist-get 'id user) (teams4e--get member 'userId))
    (and (teams4e--new-chat-person-identifier user) user)))

(defun teams4e--render-roster (title members status &optional preserve)
  "Display TITLE, MEMBERS and STATUS.  PRESERVE the selected person on refresh."
  (let ((inhibit-read-only t)
        (selected (and preserve (get-text-property (line-beginning-position) 'teams4e-person)))
        first restored
        (rows
         (mapcar
          (lambda (member)
            (let* ((email (or (teams4e--get member 'email)
                              (teams4e--get member 'mail)
                              (teams4e--get member 'userPrincipalName)))
                   (name (or (teams4e--get member 'displayName) email
                             (teams4e--get member 'userId) "Unknown member")))
              (propertize
               (concat name (when (teams4e-compose--current-user-member-p member)
                              " (you)")
                       (when (and email (not (equal name email)))
                         (propertize (format "  <%s>" email) 'face 'shadow)))
               'teams4e-person (teams4e--participant-user member)
               'teams4e-presence-user (teams4e--get member 'userId))))
          members)))
    (erase-buffer)
    (insert (propertize title 'face 'bold) "\n" status "\n\n")
    (dolist (row (sort rows #'string-collate-lessp))
      (when-let ((person (get-text-property 0 'teams4e-person row)))
        (unless (or first (teams4e--recipient-self-p person)) (setq first (point)))
        (when (and selected (teams4e--recipient-matches-p
                             person (teams4e--recipient-identifiers selected)))
          (setq restored (point))))
      (insert row "\n"))
    ;; If the selected member left, never silently target the next person.
    (goto-char (or restored (and (not selected) first) (point-min)))))

(defun teams4e-show-participants ()
  "Show membership of the chat at point, including people who have not posted."
  (interactive)
  (let* ((chat (or (teams4e--chat-at-point) (user-error "Select a Teams chat first")))
         (id (teams4e--chat-id chat))
         (title (teams4e--chat-label chat))
         (cached (or (teams4e--chat-members chat) (teams4e--get chat 'members)))
         (summary (if (seq-empty-p cached) "No cached participants"
                    (format "%d cached (possibly incomplete)" (length cached))))
         (buffer (get-buffer-create "*Teams Participants*"))
         (request (make-symbol "roster"))
         (args (list "teams" "chat" "member" "list" "--chatId" id)))
    (with-current-buffer buffer
      (teams4e-people-mode)
      (setq teams4e--roster-request request)
      (teams4e--render-roster title cached
                              (concat summary (if teams4e-offline-mode " | Offline"
                                                " | Loading membership..."))))
    (pop-to-buffer buffer)
    (unless teams4e-offline-mode
      (teams4e--run-json
       args
       (lambda (payload)
         (when (and (buffer-live-p buffer)
                    (eq request (buffer-local-value 'teams4e--roster-request buffer)))
           (let ((members (teams4e--payload-list payload)))
             (puthash id (or members teams4e--no-members) teams4e--member-cache)
             (with-current-buffer buffer
               (teams4e--render-roster title members
                                       (format "Participants: %d" (length members)) t)))))
       (lambda (status detail)
         (when (and (buffer-live-p buffer)
                    (eq request (buffer-local-value 'teams4e--roster-request buffer)))
           (with-current-buffer buffer
             (teams4e--render-roster title cached (concat summary " | Lookup failed") t))
           (teams4e--report-error args status detail)))))))

(defun teams4e-remove-member ()
  "Select and remove a member from the current group chat."
  (interactive)
  (teams4e--require-online)
  (let* ((chat (or (teams4e--chat-at-point)
                   (user-error "No Teams chat here")))
         (chat-id (teams4e--chat-id chat)))
    (unless (equal (teams4e--get chat 'chatType) "group")
      (user-error "Members can only be removed from group chats"))
    (teams4e--run-json
     (list "teams" "chat" "member" "list" "--chatId" chat-id)
     (lambda (payload)
       (let* ((members
               (seq-remove
                (lambda (member)
                  (equal (teams4e--get member 'userId)
                         teams4e--connected-user-id))
                (teams4e--payload-list payload)))
              (pairs
               (mapcar
                (lambda (member)
                  (cons (or (teams4e--get member 'displayName)
                            (teams4e--get member 'email)
                            (teams4e--get member 'id))
                        member))
                members))
              (choice (completing-read "Remove member: "
                                       (mapcar #'car pairs) nil t))
              (member (cdr (assoc choice pairs))))
         (when (yes-or-no-p (format "Remove %s from this chat? " choice))
           (teams4e--run-json
            (list "teams" "chat" "member" "remove"
                  "--chatId" chat-id
                  "--membershipId" (teams4e--get member 'id))
            (lambda (_result)
              (remhash chat-id teams4e--member-cache)
              (message "Removed %s from Teams chat" choice)))))))))

(defun teams4e--tabulated-neighbor-id (id delta)
  "Move from tabulated ID by DELTA rows and return the destination ID."
  (let ((origin (point)) target-id)
    (goto-char (point-min))
    (while (and (not (equal id (tabulated-list-get-id))) (not (eobp)))
      (forward-line 1))
    (when (and (equal id (tabulated-list-get-id))
               (= 0 (forward-line delta)))
      (beginning-of-line)
      (let ((candidate (tabulated-list-get-id)))
        (unless (equal candidate id) (setq target-id candidate))))
    (unless target-id (goto-char origin))
    target-id))

(defun teams4e-thread-relative (delta)
  "Open the inbox chat DELTA displayed rows from the current chat."
  (interactive "p")
  (unless (derived-mode-p 'teams4e-chat-mode)
    (user-error "Open a Teams chat thread first"))
  (let* ((chat-id (teams4e--chat-id teams4e--chat))
         (index-buffer (teams4e--recent-buffer))
         (index-window
          (and (buffer-live-p index-buffer)
               (get-buffer-window index-buffer t)))
         (target
          (if (buffer-live-p index-buffer)
              (when-let ((target-id
                          (if (window-live-p index-window)
                              (with-selected-window index-window
                                (teams4e--tabulated-neighbor-id
                                 chat-id delta))
                            (with-current-buffer index-buffer
                              (teams4e--tabulated-neighbor-id
                               chat-id delta)))))
                (teams4e--find-chat target-id))
            (let* ((visible (seq-filter #'teams4e--view-chat-p
                                        teams4e--chats))
                   (index (cl-position chat-id visible
                                       :key #'teams4e--chat-id
                                       :test #'equal))
                   (target-index (and index (+ index delta))))
              (when (and target-index (>= target-index 0)
                         (< target-index (length visible)))
                (nth target-index visible))))))
    (unless target
      (user-error "No Teams thread in that direction"))
    (teams4e-open-chat target)))

(defun teams4e-thread-next ()
  "Open the next visible Teams inbox thread."
  (interactive)
  (teams4e-thread-relative 1))

(defun teams4e-thread-previous ()
  "Open the previous visible Teams inbox thread."
  (interactive)
  (teams4e-thread-relative -1))

(defvar-local teams4e-compose--discarded nil)

(defun teams4e-compose--target-key ()
  "Return stable non-secret key for the current compose target."
  (teams4e--compose-target-key
   teams4e-compose--target teams4e-compose--reply-to))

(defun teams4e-compose--path ()
  "Return private draft path for the current compose target."
  (expand-file-name
   (format "%s.json" (md5 (teams4e-compose--target-key)))
   teams4e-draft-directory))

(declare-function teams4e-outbox--edit-id "teams4e-outbox" (id))
(declare-function teams4e-outbox "teams4e-outbox" ())
(declare-function teams4e-send-next-workday "teams4e-outbox" (&optional explicit))
(declare-function teams4e-reply-next-workday "teams4e-outbox" (&optional explicit))

(defun teams4e-compose--update-header ()
  "Refresh compose metadata in the header line."
  (let* ((reply teams4e-compose--reply-to)
         (reply-label
          (and reply
               (format "Reply to %s: %s - "
                       (teams4e--message-sender reply)
                       (truncate-string-to-width
                        (replace-regexp-in-string
                         "[\n\r\t ]+" " "
                         (teams4e--message-body reply))
                        70 nil nil "...")))))
    (setq header-line-format
          (format "%sTo: %s%s [%s] - %d attachment%s, %d mention%s - C-c C-c send"
                (or reply-label "")
                (cond
                 ((not (equal "group" (teams4e--get teams4e-compose--target 'chatType))) "")
                 ((string-blank-p (or (teams4e--get teams4e-compose--target 'topic) ""))
                  "Shared chat: ")
                 (t "Shared group: "))
                (teams4e--target-label
                 teams4e-compose--target)
                (if (eq teams4e-compose--editor 'text)
                    teams4e-compose--content-type
                  (symbol-name teams4e-compose--editor))
                (length teams4e-compose--attachments)
                (if (= (length teams4e-compose--attachments) 1)
                    "" "s")
                (length teams4e-compose--mentions)
                (if (= (length teams4e-compose--mentions) 1)
                    "" "s")))
    (when teams4e-compose--schedule
      (setq header-line-format
            (format "SCHEDULE %s | To: %s | C-c C-c queue (local Emacs delivery)"
                    (teams4e--get teams4e-compose--schedule 'displayTime)
                    (teams4e--target-label teams4e-compose--target))))))

(defun teams4e-compose--draft-target-record ()
  "Return minimal reopen metadata for the current compose target."
  (let ((target teams4e-compose--target))
    (cond
     ((plist-get target :direct-chats)
      `((kind . "separateDMs")
        (key . ,(plist-get target :direct-key))
        (chats . ,(vconcat (plist-get target :direct-chats)))
        (uncertain . ,(plist-get target :uncertain))
        (label . ,(teams4e--target-label target))))
     ((teams4e--chat-id target)
      `((kind . "chat")
        (chatId . ,(teams4e--chat-id target))
        (label . ,(teams4e--target-label target))))
     ((and (keywordp (car-safe target)) (plist-get target :team-id))
      `((kind . "channel")
        (teamId . ,(plist-get target :team-id))
        (channelId . ,(plist-get target :channel-id))
        (label . ,(teams4e--target-label target))))
     ((and (keywordp (car-safe target)) (plist-get target :user-emails))
      `((kind . "recipients")
        (userEmails . ,(plist-get target :user-emails))
        (label . ,(teams4e--target-label target)))))))

(defun teams4e-compose--draft-reply-record ()
  "Return minimal reopen metadata for the current quoted reply."
  (when-let ((reply teams4e-compose--reply-to))
    `((id . ,(teams4e--get reply 'id))
      (from . ((user . ((id . ,(teams4e--dig reply 'from 'user 'id))
                        (displayName
                         . ,(teams4e--message-sender reply))))))
      (body . ((contentType . "text")
               (content . ,(teams4e--message-body reply)))))))

(defun teams4e-compose--save-draft ()
  "Persist the current compose buffer as a private recoverable JSON draft."
  (when (timerp teams4e-compose--draft-timer)
    (cancel-timer teams4e-compose--draft-timer))
  (setq teams4e-compose--draft-timer nil)
  (when (and (teams4e-compose-p)
             teams4e-compose--target
             (not teams4e-compose--discarded))
    (let ((body (teams4e--utf8-safe-string
                 (buffer-substring-no-properties (point-min) (point-max))))
          (file (or teams4e-compose--draft-file
                    (teams4e-compose--path)))
          (content-type teams4e-compose--content-type)
          (editor (symbol-name teams4e-compose--editor))
          (schedule teams4e-compose--schedule)
          (outbox-id teams4e-compose--outbox-id)
          (outbox-revision teams4e-compose--outbox-revision)
          (attachments teams4e-compose--attachments)
          (mentions teams4e-compose--mentions)
          ;; Capture buffer-local metadata before `with-temp-file' changes the
          ;; current buffer.
          (target-record (teams4e-compose--draft-target-record))
          (reply-record (teams4e-compose--draft-reply-record))
          (updated-at (format-time-string "%Y-%m-%dT%H:%M:%S%z")))
      (if (and (string-empty-p body)
               (null teams4e-compose--attachments))
          (when (file-exists-p file) (delete-file file))
        (make-directory (file-name-directory file) t)
        (let ((temporary
               (make-temp-file
                (expand-file-name ".teams-draft-" (file-name-directory file)))))
          (unwind-protect
              (progn
                (let ((coding-system-for-write 'utf-8-unix))
                  (with-temp-file temporary
                    (insert
                     (json-serialize
                      `((body . ,body)
                        (contentType . ,content-type)
                        (editor . ,editor)
                        (schedule . ,schedule)
                        (outboxId . ,outbox-id)
                        (outboxRevision . ,outbox-revision)
                        (attachments . ,(vconcat attachments))
                        (mentions . ,(vconcat mentions))
                        (target . ,target-record)
                        (replyTo . ,reply-record)
                        (updatedAt . ,updated-at))))
                    (insert "\n")))
                (set-file-modes temporary #o600)
                (rename-file temporary file t))
            (when (file-exists-p temporary) (delete-file temporary))))))))

(defun teams4e-compose--schedule-draft (&rest _ignored)
  "Debounce automatic draft persistence after a compose edit."
  (when (timerp teams4e-compose--draft-timer)
    (cancel-timer teams4e-compose--draft-timer))
  (let ((buffer (current-buffer)))
    (setq teams4e-compose--draft-timer
          (run-with-idle-timer
           1 nil
           (lambda ()
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (teams4e-compose--save-draft))))))))

(defun teams4e-compose--initialize-draft ()
  "Attach automatic draft recovery to the current compose buffer."
  (setq teams4e-compose--discarded nil
        teams4e-compose--draft-file
        (teams4e-compose--path))
  (when (and (= (buffer-size) 0)
             (file-readable-p teams4e-compose--draft-file))
    (let ((draft-file teams4e-compose--draft-file))
      (condition-case error-data
          (let* ((payload
                (json-parse-string
                 (with-temp-buffer
                   (insert-file-contents draft-file)
                   (buffer-string))
                 :object-type 'alist :array-type 'list
                 :null-object nil :false-object nil))
               (body (teams4e--get payload 'body)))
          (setq teams4e-compose--content-type
                (or (teams4e--get payload 'contentType) "text")
                teams4e-compose--schedule (teams4e--get payload 'schedule)
                teams4e-compose--outbox-id (teams4e--get payload 'outboxId)
                teams4e-compose--outbox-revision (teams4e--get payload 'outboxRevision)
                teams4e-compose--attachments
                (teams4e--get payload 'attachments)
                teams4e-compose--mentions
                (teams4e--get payload 'mentions))
          (when (stringp body)
            (let ((inhibit-modification-hooks t)) (insert body)))
            (message "Restored Teams draft"))
        (error
         (message "Ignoring invalid Teams draft: %s"
                  (error-message-string error-data))))))
  (teams4e-compose--update-header))

(defun teams4e-compose--delete-draft ()
  "Delete and stop recreating the current compose draft."
  (setq teams4e-compose--discarded t)
  (when (timerp teams4e-compose--draft-timer)
    (cancel-timer teams4e-compose--draft-timer))
  (setq teams4e-compose--draft-timer nil)
  (when (and teams4e-compose--draft-file
             (file-exists-p teams4e-compose--draft-file))
    (delete-file teams4e-compose--draft-file))
  (teams4e-compose--delete-clipboard-attachments)
  (when (and teams4e-compose--target (fboundp 'teams4e-compose--image-directory))
    (let ((dir (teams4e-compose--image-directory)))
      (when (file-directory-p dir) (delete-directory dir t)))))

(defun teams4e-compose--clipboard-directory ()
  "Return the private directory used for pasted compose images."
  (expand-file-name "clipboard-images" teams4e-draft-directory))

(defun teams4e-compose--delete-clipboard-attachments ()
  "Delete pasted image files owned by the current compose draft."
  (let ((directory (teams4e-compose--clipboard-directory)))
    (dolist (path teams4e-compose--attachments)
      (when (and (stringp path) (file-exists-p path)
                 (file-in-directory-p path directory))
        (delete-file path)))))

(defun teams4e-compose-add-attachment (path)
  "Add local file PATH to the current outgoing Teams message."
  (interactive "fAttach file: ")
  (unless (teams4e-compose-p)
    (user-error "Open a Teams compose buffer first"))
  (setq path (expand-file-name path))
  (unless (file-regular-p path) (user-error "Attachment is not a file"))
  (cl-pushnew path teams4e-compose--attachments :test #'equal)
  (teams4e-compose--update-header)
  (teams4e-compose--schedule-draft)
  (message "Attached %s" (file-name-nondirectory path)))

(defun teams4e-compose-remove-attachment ()
  "Remove one local file from the current outgoing Teams message."
  (interactive)
  (unless teams4e-compose--attachments
    (user-error "No files are attached"))
  (let ((path (completing-read "Remove attachment: "
                               teams4e-compose--attachments nil t)))
    (setq teams4e-compose--attachments
          (delete path teams4e-compose--attachments))
    (when (and (file-exists-p path)
               (file-in-directory-p
                path (teams4e-compose--clipboard-directory)))
      (delete-file path))
    (teams4e-compose--update-header)
    (teams4e-compose--schedule-draft)))

(defun teams4e-compose-paste-image ()
  "Paste an inline image in Org, or attach the macOS clipboard in other editors."
  (interactive)
  (if (derived-mode-p 'org-mode)
      (teams4e-compose-paste-inline-image)
    (teams4e-compose--attach-clipboard-image)))

(defun teams4e-compose--attach-clipboard-image ()
  "Save the macOS clipboard image as a file attachment."
  (unless (teams4e-compose-p)
    (user-error "Open a Teams compose buffer first"))
  (let ((program (executable-find "pngpaste")))
    (unless program
      (user-error "Install pngpaste to attach an image from the clipboard"))
    (let* ((directory (teams4e-compose--clipboard-directory))
           path)
      (make-directory directory t)
      (set-file-modes directory #o700)
      (setq path (make-temp-file
                  (expand-file-name "teams-clipboard-" directory) nil ".png"))
      (if (zerop (call-process program nil nil nil path))
          (progn
            (set-file-modes path #o600)
            (cl-pushnew path teams4e-compose--attachments :test #'equal)
            (teams4e-compose--update-header)
            (teams4e-compose--schedule-draft)
            (message "Attached clipboard image"))
        (when (file-exists-p path) (delete-file path))
        (user-error "The clipboard does not contain a PNG-compatible image")))))

(defun teams4e-compose--read-draft (file)
  "Read one Teams draft FILE, returning nil when it is invalid."
  (condition-case nil
      (json-parse-string
       (with-temp-buffer
         (insert-file-contents file)
         (buffer-string))
       :object-type 'alist :array-type 'list
       :null-object nil :false-object nil)
    (error nil)))

(defun teams4e-compose--record-target (record)
  "Reconstruct a compose target from draft RECORD."
  (pcase (teams4e--get record 'kind)
    ("separateDMs"
     (teams4e--direct-target (teams4e--get record 'chats)
                             (teams4e--get record 'key)
                             (teams4e--get record 'uncertain)))
    ("chat"
     (let ((chat-id (teams4e--get record 'chatId))
           (label (teams4e--get record 'label)))
       (or (teams4e--find-chat chat-id)
           `((id . ,chat-id) (topic . ,label)))))
    ("channel"
     (list :team-id (teams4e--get record 'teamId)
           :channel-id (teams4e--get record 'channelId)
           :label (teams4e--get record 'label)))
    ("recipients"
     (list :user-emails (teams4e--get record 'userEmails)
           :label (teams4e--get record 'label)))))

(defun teams4e-compose-drafts ()
  "Choose and reopen one recoverable Teams compose draft."
  (interactive)
  (let (choices)
    (when (file-directory-p teams4e-draft-directory)
      (dolist (file (directory-files teams4e-draft-directory t
                                     "\\.json\\'"))
        (when-let* ((payload (teams4e-compose--read-draft file))
                    (target-record (teams4e--get payload 'target))
                    (target (teams4e-compose--record-target
                             target-record)))
          (push (cons (format "%s - %s"
                              (or (teams4e--get target-record 'label)
                                  "Teams draft")
                              (or (teams4e--get payload 'updatedAt)
                                  (format-time-string
                                   "%Y-%m-%d %H:%M"
                                   (file-attribute-modification-time
                                    (file-attributes file)))))
                      (list target (teams4e--get payload 'replyTo)
                            (and (numberp (teams4e--get payload 'outboxRevision))
                                 (teams4e--get payload 'outboxId))))
                choices))))
    (unless choices (user-error "No reopenable Teams drafts"))
    (let* ((choice (completing-read "Teams draft: " (mapcar #'car choices)
                                    nil t))
           (metadata (cdr (assoc choice choices))))
      (if (nth 2 metadata)
          (progn (require 'teams4e-outbox)
                 (teams4e-outbox--edit-id (nth 2 metadata)))
        (teams4e--open-compose (car metadata) (cadr metadata))))))

(defvar-local teams4e-compose--mention-members-loading nil
  "Non-nil while the current compose buffer loads chat participants.")

(defun teams4e-compose--mention-member-id (member)
  "Return MEMBER's directory user ID."
  (or (teams4e--get member 'userId)
      (teams4e--dig member 'user 'id)
      (and (or (teams4e--get member 'mail)
               (teams4e--get member 'userPrincipalName))
           (teams4e--get member 'id))))

(defun teams4e-compose--mention-member-name (member)
  "Return MEMBER's visible mention name."
  (or (teams4e--get member 'displayName)
      (teams4e--get member 'email)
      (teams4e--get member 'mail)
      (teams4e--get member 'userPrincipalName)))

(defun teams4e-compose--current-user-member-p (member)
  "Return non-nil when MEMBER is the connected account."
  (let ((user-id (teams4e-compose--mention-member-id member))
        (email (or (teams4e--get member 'email)
                   (teams4e--get member 'mail)
                   (teams4e--get member 'userPrincipalName))))
    (or (and (stringp teams4e--connected-user-id)
             (stringp user-id)
             (string-equal teams4e--connected-user-id user-id))
        (and (stringp teams4e--connected-as)
             (stringp email)
             (string-equal (downcase teams4e--connected-as)
                           (downcase email))))))

(defun teams4e-compose--mentionable-members (members)
  "Return distinct mentionable MEMBERS other than the connected account."
  (seq-uniq
   (seq-filter
    (lambda (member)
      (let ((user-id (teams4e-compose--mention-member-id member))
            (name (teams4e-compose--mention-member-name member)))
        (and (stringp user-id) (not (string-empty-p user-id))
             (stringp name) (not (string-empty-p name))
             (not (teams4e-compose--current-user-member-p member)))))
    members)
   (lambda (left right)
     (string-equal (teams4e-compose--mention-member-id left)
                   (teams4e-compose--mention-member-id right)))))

(defun teams4e-compose--member-choice (member)
  "Return a distinct completion label for MEMBER."
  (let ((name (teams4e-compose--mention-member-name member))
        (email (or (teams4e--get member 'email)
                   (teams4e--get member 'mail)
                   (teams4e--get member 'userPrincipalName))))
    (if (and (stringp email)
             (not (string-empty-p email))
             (not (string-equal (downcase name) (downcase email))))
        (format "%s <%s>" name email)
      name)))

(defun teams4e-compose--insert-mentioned-user (user)
  "Insert USER as a structured Teams mention at point."
  (let ((name (teams4e-compose--mention-member-name user))
        (user-id (teams4e-compose--mention-member-id user)))
    (unless (and (stringp name) (not (string-empty-p name))
                 (stringp user-id) (not (string-empty-p user-id)))
      (user-error "The selected Teams user cannot be mentioned"))
    (insert (propertize (concat "@" name)
                        'face 'font-lock-constant-face
                        'teams4e-mention (format "%s|%s" user-id name)
                        'rear-nonsticky t))
    (when (or (eobp) (looking-at-p "[[:alnum:]_]"))
      (insert " "))
    (cl-pushnew (format "%s|%s" user-id name)
                teams4e-compose--mentions :test #'equal)
    (teams4e-compose--update-header)
    (teams4e-compose--schedule-draft)))

(defun teams4e-compose--choose-mention-member (members &optional initial)
  "Choose one of chat MEMBERS and insert it, starting with INITIAL."
  (let* ((mentionable (teams4e-compose--mentionable-members members))
         (pairs (mapcar (lambda (member)
                          (cons (teams4e-compose--member-choice member) member))
                        mentionable)))
    (unless pairs (user-error "This chat has no mentionable participants"))
    (let* ((completion-ignore-case t)
           (choice (completing-read "Mention participant: "
                                    (mapcar #'car pairs) nil t initial)))
      (teams4e-compose--insert-mentioned-user (cdr (assoc choice pairs))))))

(defun teams4e-compose--directory-mention (&optional query)
  "Search the Teams directory with QUERY and insert a selected mention."
  (let ((query (or query (read-string "Mention Teams user search: ")))
        (buffer (current-buffer)))
    (when (string-empty-p (string-trim query))
      (user-error "A Teams user search is required"))
    (teams4e--search-user
     query
     (lambda (user)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (teams4e-compose--insert-mentioned-user user)))))))

(defun teams4e-compose-mention (&optional query)
  "Insert a real Teams @mention, preferring participants in this chat.

Optional QUERY is initial completion input.  Channel and new-chat targets fall
back to tenant directory search because they do not have a chat member list."
  (interactive)
  (unless (teams4e-compose-p)
    (user-error "Open a Teams compose buffer first"))
  (let ((chat-id (teams4e--chat-id teams4e-compose--target)))
    (if (not chat-id)
        (teams4e-compose--directory-mention query)
      (let* ((missing (make-symbol "missing"))
             (cached (gethash chat-id teams4e--member-cache missing))
             (buffer (current-buffer)))
        (cond
         ((not (eq cached missing))
          (teams4e-compose--choose-mention-member
           (unless (eq cached teams4e--no-members) cached) query))
         (teams4e-offline-mode
          (user-error "Chat participants are unavailable in offline mode"))
         (teams4e-compose--mention-members-loading
          (message "Teams participants are still loading"))
         (t
          (setq teams4e-compose--mention-members-loading t)
          (teams4e--run-json
           (list "teams" "chat" "member" "list" "--chatId" chat-id)
           (lambda (payload)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (let ((members (teams4e--payload-list payload)))
                   (setq teams4e-compose--mention-members-loading nil)
                   (puthash chat-id (or members teams4e--no-members)
                            teams4e--member-cache)
                   (teams4e-compose--choose-mention-member members query)))))
           (lambda (status detail)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq teams4e-compose--mention-members-loading nil)))
             (teams4e--report-error
              (list "teams" "chat" "member" "list" "--chatId" chat-id)
              status detail)))))))))

(defun teams4e-compose-at ()
  "Choose and insert a participant mention when `@' is typed."
  (interactive)
  (teams4e-compose-mention))

(defun teams4e-compose--mention-spec-name (spec)
  "Return the display-name portion of mention SPEC."
  (when (stringp spec)
    (when-let ((separator (string-search "|" spec)))
      (substring spec (1+ separator)))))

(defun teams4e-compose--effective-mentions (message)
  "Return picker-created mention specifications still present in MESSAGE.

Longer names consume their placeholders first, preventing overlapping names
from producing an invalid Graph payload after a mention is edited or deleted."
  (let ((candidates
         (sort (delete-dups (append teams4e-compose--mentions nil))
               (lambda (left right)
                 (> (length (or (teams4e-compose--mention-spec-name left) ""))
                    (length (or (teams4e-compose--mention-spec-name right) ""))))))
        (remaining message)
        result)
    (dolist (spec candidates (nreverse result))
      (when-let* ((name (teams4e-compose--mention-spec-name spec))
                  (literal (concat "@" name))
                  (match (string-search literal remaining)))
        (push spec result)
        (setq remaining
              (replace-regexp-in-string
               (regexp-quote literal) "" remaining t t))))))

(defun teams4e-compose-toggle-rich ()
  "Toggle the legacy editor between plain text and direct Teams HTML."
  (interactive)
  (unless (eq teams4e-compose--editor 'text)
    (user-error "Org and Markdown are converted to HTML automatically"))
  (setq teams4e-compose--content-type
        (if (equal teams4e-compose--content-type "text")
            "html" "text"))
  (teams4e-compose--update-header)
  (teams4e-compose--schedule-draft)
  (message "Teams compose format: %s"
           teams4e-compose--content-type))

(defun teams4e-compose--wrap (open close)
  "Wrap active region in OPEN and CLOSE HTML tags."
  (unless (use-region-p) (user-error "Select text to format"))
  (pcase teams4e-compose--editor
    ((or 'org 'markdown)
     (let ((delimiter
            (pcase open
              ("<strong>" (if (eq teams4e-compose--editor 'org) "*" "**"))
              ("<em>" (if (eq teams4e-compose--editor 'org) "/" "*"))
              ("<code>" (if (eq teams4e-compose--editor 'org) "~" "`")))))
       (when delimiter (setq open delimiter close delimiter))))
    (_ (setq teams4e-compose--content-type "html")))
  (let ((end (copy-marker (region-end))))
    (goto-char (region-beginning))
    (insert open)
    (goto-char end)
    (insert close)
    (set-marker end nil))
  (deactivate-mark)
  (teams4e-compose--update-header))

(defun teams4e-compose-bold ()
  "Wrap active region in Teams HTML strong markup."
  (interactive)
  (teams4e-compose--wrap "<strong>" "</strong>"))

(defun teams4e-compose-italic ()
  "Wrap active region in Teams HTML emphasis markup."
  (interactive)
  (teams4e-compose--wrap "<em>" "</em>"))

(defun teams4e-compose-code ()
  "Wrap active region in Teams HTML code markup."
  (interactive)
  (teams4e-compose--wrap "<code>" "</code>"))

(defun teams4e-compose-link (url)
  "Wrap active region in a Teams HTML link to URL."
  (interactive "sLink URL: ")
  (pcase teams4e-compose--editor
    ('org (teams4e-compose--wrap (concat "[[" url "][") "]]"))
    ('markdown (teams4e-compose--wrap "[" (concat "](" url ")")))
    (_ (teams4e-compose--wrap
        (format "<a href=\"%s\">" (xml-escape-string url))
        "</a>"))))

(defun teams4e-compose-new-frame ()
  "Show the current full Emacs compose buffer in a dedicated frame."
  (interactive)
  (let ((buffer (current-buffer))
        (frame (make-frame '((name . "Teams Compose")))))
    (set-window-buffer (frame-selected-window frame) buffer)
    (select-frame-set-input-focus frame)))

(add-hook 'teams4e-compose-mode-hook
          (lambda ()
            (add-hook 'after-change-functions
                      #'teams4e-compose--schedule-draft nil t)
            (add-hook 'kill-buffer-hook
                      #'teams4e-compose--save-draft nil t)))

(define-key teams4e-compose-mode-map
            (kbd "C-c C-a") #'teams4e-compose-add-attachment)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-r") #'teams4e-compose-remove-attachment)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-p") #'teams4e-compose-paste-image)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-m") #'teams4e-compose-mention)
(define-key teams4e-compose-mode-map
            (kbd "@") #'teams4e-compose-at)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-h") #'teams4e-compose-toggle-rich)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-b") #'teams4e-compose-bold)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-i") #'teams4e-compose-italic)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-`") #'teams4e-compose-code)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-l") #'teams4e-compose-link)
(define-key teams4e-compose-mode-map
            (kbd "C-c C-f") #'teams4e-compose-new-frame)

(defvar teams4e-mark-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "i") #'teams4e-mark-read-later)
    (define-key map (kbd "r") #'teams4e-mark-read-later)
    (define-key map (kbd "u") #'teams4e-mark-unread-later)
    (define-key map (kbd "*") #'teams4e-mark-favorite-later)
    (define-key map (kbd "m") #'teams4e-toggle-selection)
    (define-key map (kbd "SPC") #'teams4e-unmark)
    (define-key map (kbd "U") #'teams4e-unmark-all)
    map)
  "Prefix map for deferred mu4e-style Teams actions.")

(defvar teams4e-chat-mark-map
  (let ((map (make-sparse-keymap)))
    (dolist (key '("i" "r" "u" "*" "m" "SPC" "U"))
      (define-key map (kbd key)
                  #'teams4e-chat-run-headers-command))
    map)
  "Reader prefix map that delegates deferred marks to Teams headers.")

;; `defvar' retains existing maps during a live layer reload.
(define-key teams4e-mark-map (kbd "i")
            #'teams4e-mark-read-later)
(define-key teams4e-mark-map (kbd "r")
            #'teams4e-mark-read-later)
(define-key teams4e-mark-map (kbd "m")
            #'teams4e-toggle-selection)
(define-key teams4e-mark-map (kbd "U")
            #'teams4e-unmark-all)
(dolist (key '("i" "r" "u" "*" "m" "SPC" "U"))
  (define-key teams4e-chat-mark-map (kbd key)
              #'teams4e-chat-run-headers-command))

(defun teams4e-chat-toggle-unread-filter ()
  "Toggle the linked headers' unread filter from the Teams reader."
  (interactive)
  (teams4e-chat-run-headers-command
   #'teams4e-toggle-unread-filter))

(defun teams4e-chat-refresh-headers ()
  "Refresh the linked chat headers from the Teams reader."
  (interactive)
  (teams4e-chat-run-headers-command
   #'teams4e-recent-refresh))

(defun teams4e-action-compose ()
  "Compose in the current chat or channel context."
  (interactive)
  (call-interactively
   (if (or (derived-mode-p 'teams4e-channel-index-mode)
           (derived-mode-p 'teams4e-channel-thread-mode))
       #'teams4e-channel-compose
     #'teams4e-send)))

(defun teams4e-action-reply ()
  "Reply in the current chat or channel context."
  (interactive)
  (call-interactively
   (if (or (derived-mode-p 'teams4e-channel-index-mode)
           (derived-mode-p 'teams4e-channel-thread-mode))
       #'teams4e-channel-reply
     #'teams4e-reply)))

(defun teams4e-copy-chat-name ()
  "Copy the current conversation's display name to the kill ring."
  (interactive)
  (let ((name (cond
               ((derived-mode-p 'teams4e-channel-index-mode 'teams4e-channel-thread-mode)
                (teams4e--get teams4e-channel--channel 'displayName))
               ((when-let ((chat (teams4e--chat-at-point)))
                  (teams4e--chat-label chat))))))
    (unless (and (stringp name) (not (string-blank-p name)))
      (user-error "No conversation name here"))
    (kill-new (substring-no-properties name))
    (message "Copied: %s" name)))

(defun teams4e-copy-view-chat-names ()
  "Copy all conversation names in the current headers view, separated by commas.
Use the full labels in display order, regardless of marks or scroll position."
  (interactive)
  (let ((headers (cond ((derived-mode-p 'teams4e-recent-mode) (current-buffer))
                       ((derived-mode-p 'teams4e-chat-mode) (teams4e--recent-buffer)))))
    (unless (buffer-live-p headers)
      (user-error "Open the Teams chat headers or their reader first"))
    (with-current-buffer headers
      (unless tabulated-list-entries (user-error "No chats in the current Teams view"))
      (let ((column (cl-position "Conversation" tabulated-list-format
                                 :key #'car :test #'equal)))
        (unless column (user-error "No conversation column in this view"))
        (kill-new (mapconcat (lambda (row)
                               (substring-no-properties (aref (cadr row) column)))
                             tabulated-list-entries ", "))
        (message "Copied %d chat names" (length tabulated-list-entries))))))

(defvar teams4e-action-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "a") #'teams4e-capture-current-summary)
    (define-key map (kbd "A") #'teams4e-capture-current-thread)
    (define-key map (kbd "j") #'teams4e-jump-to-capture)
    (define-key map (kbd "t") #'teams4e-meeting-transcript)
    (define-key map (kbd "p") #'teams4e-meeting-propose-new-time)
    (define-key map (kbd "c") #'teams4e-action-compose)
    (define-key map (kbd "R") #'teams4e-action-reply)
    (define-key map (kbd "f") #'teams4e-forward-message)
    (define-key map (kbd "i") #'teams4e-mark-read)
    (define-key map (kbd "u") #'teams4e-mark-unread)
    (define-key map (kbd "*") #'teams4e-toggle-favorite)
    (define-key map (kbd "m") #'teams4e-toggle-muted)
    (define-key map (kbd "s") #'teams4e-snooze)
    (define-key map (kbd "k") #'teams4e-clear-triage)
    (define-key map (kbd "e") #'teams4e-export-current-thread)
    (define-key map (kbd "y") #'teams4e-copy-current-thread-markdown)
    (define-key map (kbd "g") #'teams4e-analyze-current-thread)
    (define-key map (kbd "o") #'teams4e-open-current-in-app)
    (define-key map (kbd "O") #'teams4e-open-current-in-browser)
    (define-key map (kbd "?") #'teams4e-headers-action)
    (define-key map (kbd "x") #'teams4e-headers-action)
    map)
  "Conversation actions, with G for analysis of the whole filtered chat view.")

;; Keep source reloads useful when this prefix map already exists.
(define-key teams4e-action-map (kbd "n") #'teams4e-copy-chat-name)
(define-key teams4e-action-map (kbd "P") #'teams4e-show-participants)
(define-key teams4e-action-map (kbd "S") #'teams4e-presence-mode)
(define-key teams4e-action-map (kbd "V") #'teams4e-call-person)
(define-key teams4e-action-map (kbd "N") #'teams4e-copy-view-chat-names)
(define-key teams4e-action-map (kbd "f") #'teams4e-forward-message)
(define-key teams4e-action-map (kbd "F") #'teams4e-forward-to-people)
(define-key teams4e-action-map (kbd "g")
            #'teams4e-analyze-current-thread)
(define-key teams4e-action-map (kbd "G") #'teams4e-analyze-view)
(define-key teams4e-action-map (kbd "r") nil)
(define-key teams4e-action-map (kbd "h") nil)
(define-key teams4e-action-map (kbd "R")
            #'teams4e-action-reply)
(define-key teams4e-action-map (kbd "p")
            #'teams4e-meeting-propose-new-time)

(defun teams4e-headers-action ()
  "Run a row action from the Teams headers buffer.

The menu combines mu4e's headers-action convention with the core row operations
shared by the terminal Teams client."
  (interactive)
  (let* ((actions
          '(("Compose in conversation" . teams4e-action-compose)
            ("Reply to latest message" . teams4e-action-reply)
            ("Mark read now" . teams4e-mark-read)
            ("Mark unread now" . teams4e-mark-unread)
            ("Toggle favorite" . teams4e-toggle-favorite)
            ("Toggle local inbox mute" . teams4e-toggle-muted)
            ("Toggle handled until new" . teams4e-toggle-handled)
            ("Snooze conversation" . teams4e-snooze)
            ("Clear handled/snoozed state" . teams4e-clear-triage)
            ("Toggle chat selection" . teams4e-toggle-selection)
            ("Select or clear visible chats" .
             teams4e-toggle-visible-selections)
            ("Bulk action selected chats" . teams4e-bulk-action)
            ("Toggle unread-only filter" .
             teams4e-toggle-unread-filter)
            ("Export complete Markdown" . teams4e-export-current-thread)
            ("Copy conversation name" . teams4e-copy-chat-name)
            ("Show chat participants" . teams4e-show-participants)
            ("Toggle Teams presence" . teams4e-presence-mode)
            ("Call one person in Teams" . teams4e-call-person)
            ("Copy all chat names in this view" . teams4e-copy-view-chat-names)
            ("Copy complete Markdown" .
             teams4e-copy-current-thread-markdown)
            ("Analyze complete thread with agent" .
             teams4e-analyze-current-thread)
            ("Discuss all chats in this view with agent" . teams4e-analyze-view)
            ("Capture compact action to Org" .
             teams4e-capture-current-summary)
            ("Jump to existing Org capture" .
             teams4e-jump-to-capture)
            ("Open latest meeting transcript" .
             teams4e-meeting-transcript)
            ("Meeting availability / propose time" .
             teams4e-meeting-availability)
            ("Respond to meeting invitation" . teams4e-meeting-respond)
            ("Join meeting" . teams4e-meeting-join)
            ("Open linked calendar event" . teams4e-meeting-open-calendar)
            ("Capture complete thread to Org" .
             teams4e-capture-current-thread)
            ("Open in Teams web" . teams4e-open-current-in-browser)
            ("Open in Teams desktop app" . teams4e-open-current-in-app)
            ("Choose bookmark" . teams4e-bookmark-jump)
            ("Filter inbox" . teams4e-filter)
            ("Search cached messages" . teams4e-search)
            ("Search Microsoft Teams server" .
             teams4e-server-search)
            ("Find existing chat" . teams4e-find-chat)
            ("Create new chat" . teams4e-new-chat)
            ("Reopen saved compose draft" . teams4e-compose-drafts)
            ("Close inactive transcript buffers" .
             teams4e-close-inactive-transcripts)
            ("All Teams commands" . teams4e-dispatch)))
         (choice
          (completing-read "Teams headers action: "
                           (mapcar #'car actions) nil t)))
    (call-interactively (cdr (assoc choice actions)))))

(defun teams4e-install-headers-bindings ()
  "Install the complete Teams headers map, including in reloaded sessions."
  (dolist
      (binding
       '(("RET" . teams4e-recent-open)
         ("l" . teams4e-recent-open)
         ("y" . teams4e-select-preview)
         ("j" . teams4e-recent-next)
         ("n" . teams4e-recent-next)
         ("k" . teams4e-recent-previous)
         ("p" . teams4e-recent-previous)
         ("]" . teams4e-recent-next-unread)
         ("[" . teams4e-recent-previous-unread)
         ("g" . teams4e-recent-refresh)
         ("G" . teams4e-analyze-view)
         ("c" . teams4e-send)
         ("i" . teams4e-mark-read-later)
         ("C" . teams4e-send)
         ("r" . teams4e-mark-read-later)
         ("R" . teams4e-reply)
         ("o" . teams4e-open-in-app)
         ("O" . teams4e-open-in-browser)
         ("*" . teams4e-toggle-favorite)
         ("M-u" . teams4e-mark-unread)
         ("I" . teams4e-mark-read-later)
         ("M" . teams4e-find-chat)
         ("N" . teams4e-new-chat)
         ("T" . teams4e-toggle-visible-selections)
         ("X" . teams4e-bulk-action)
         ("E" . teams4e-export-thread)
         ("Y" . teams4e-copy-thread-markdown)
         ("J" . teams4e-preview-scroll-down)
         ("K" . teams4e-preview-scroll-up)
         ("C-+" . teams4e-index-grow)
         ("C-=" . teams4e-index-grow)
         ("C--" . teams4e-index-shrink)
         ("q" . teams4e-quit)
         ("!" . teams4e-mark-read-later)
         ("?" . teams4e-mark-unread-later)
         ("u" . teams4e-unmark)
         ("x" . teams4e-execute-marks)
         ("U" . teams-unread-filter)
         ("F" . teams-unread-filter)
         ("z" . teams4e-snooze-quick)
         ("Z" . teams4e-snooze)
         ("M-U" . teams4e-undo-action)
         ("/" . teams4e-search)
         ("M-f" . teams4e-find-chat)
         ("s" . teams4e-filter)
         ("b" . teams4e-bookmark-jump)
         ("B" . teams4e-bookmark-edit)
         ("v" . teams4e-select-view)
         ("V" . teams4e-save-view)
         ("S" . teams4e-sort)
         ("H" . teams4e-dispatch)))
    (define-key teams4e-recent-mode-map
                (kbd (car binding)) (cdr binding)))
  (define-key teams4e-recent-mode-map
              (kbd "m") teams4e-mark-map)
  (define-key teams4e-recent-mode-map
              (kbd "a") teams4e-action-map)
  (define-key teams4e-recent-mode-map (kbd "w") nil))

(teams4e-install-headers-bindings)

(define-key teams4e-search-mode-map
            (kbd "q") #'teams4e-quit)

(defconst teams4e--chat-header-mirror-keys
  '("g" "n" "p" "[" "]" "i" "I" "!" "?" "r" "M-u" "*"
    "M" "N" "T" "X" "u" "U" "F" "x" "z" "Z" "M-U" "/" "s" "b" "B"
    "v" "V" "S" "H" "J" "K" "C-+" "C-=" "C--")
  "Headers keys delegated from the singleton Teams chat reader.")

(defun teams4e-install-chat-reader-bindings ()
  "Install mu4e-style headers delegation and reader-local Teams commands."
  (define-key teams4e-chat-mode-map (kbd "M-f") #'teams4e-find-chat)
  (dolist (key teams4e--chat-header-mirror-keys)
    (define-key teams4e-chat-mode-map (kbd key)
                #'teams4e-chat-run-headers-command))
  (define-key teams4e-chat-mode-map
              (kbd "m") teams4e-chat-mark-map)
  (define-key teams4e-chat-mode-map
              (kbd "a") teams4e-action-map)
  (dolist
      (binding
       '(("j" . teams4e-thread-next)
         ("k" . teams4e-thread-previous)
         ("P" . teams4e-thread-previous)
         ("M-j" . teams4e-chat-next-message)
         ("M-k" . teams4e-chat-previous-message)
         ("q" . teams4e-chat-view-quit)
         ("R" . teams4e-reply)
         ("c" . teams4e-send)
         ("C" . teams4e-send)
         ("+" . teams4e-message-react)
         ("-" . teams4e-message-unreact)
         ("e" . teams4e-message-edit)
         ("d" . teams4e-message-delete)
         ("A" . teams4e-attachment-preview)
         ("M-a" . teams4e-attachment-download)
         ("M-g" . teams4e-chat-refresh)
         ("G" . teams4e-analyze-view)
         ("L" . teams4e-chat-load-more)
         ("M-S" . teams4e-toggle-message-order)
         ("E" . teams4e-export-thread)
         ("Y" . teams4e-copy-current-thread-markdown)
         ("y" . teams4e-chat-back-to-inbox)
         ("M-y" . teams4e-copy-message)
         ("M-w" . kill-ring-save)
         ("M-h" . teams4e-mark-message)
         ("o" . teams4e-open-in-app)
         ("O" . teams4e-open-in-browser)
         ("M-F" . teams4e-chat-toggle-unread-filter)
         ("h" . teams4e-chat-back-to-inbox)))
    (define-key teams4e-chat-mode-map
                (kbd (car binding)) (cdr binding)))
  (define-key teams4e-chat-mode-map (kbd "w") nil)
  (define-key teams4e-chat-mode-map (kbd "W") nil))

(teams4e-install-chat-reader-bindings)

(dolist (binding
         '(("q" . teams4e-quit)
           ("E" . teams4e-channel-export-thread)
           ("Y" . teams4e-copy-current-thread-markdown)
           ("o" . teams4e-open-current-in-app)
           ("O" . teams4e-open-current-in-browser)))
  (define-key teams4e-channel-index-mode-map
              (kbd (car binding)) (cdr binding)))
(define-key teams4e-channel-index-mode-map
            (kbd "a") teams4e-action-map)
(define-key teams4e-channel-index-mode-map (kbd "w") nil)

(dolist (binding
         '(("j" . teams4e-channel-thread-next)
           ("k" . teams4e-channel-thread-previous)
           ("M-j" . teams4e-chat-next-message)
           ("M-k" . teams4e-chat-previous-message)
           ("q" . teams4e-channel-view-quit)
           ("R" . teams4e-channel-reply)
           ("M-a" . teams4e-attachment-download)
           ("c" . teams4e-channel-compose)
           ("C" . teams4e-channel-compose)
           ("S" . teams4e-toggle-message-order)
           ("Y" . teams4e-copy-current-thread-markdown)
           ("o" . teams4e-open-current-in-app)
           ("O" . teams4e-open-current-in-browser)))
  (define-key teams4e-channel-thread-mode-map
              (kbd (car binding)) (cdr binding)))
(define-key teams4e-channel-thread-mode-map
            (kbd "a") teams4e-action-map)
(define-key teams4e-channel-thread-mode-map (kbd "w") nil)
(define-key teams4e-channel-thread-mode-map (kbd "M-w") #'kill-ring-save)
(define-key teams4e-channel-thread-mode-map (kbd "M-h") #'teams4e-mark-message)
(define-key teams4e-channel-thread-mode-map (kbd "W") nil)
(define-key teams4e-channel-thread-mode-map (kbd "r") nil)

(defun teams4e-dispatch ()
  "Open a completion-driven command palette for native Teams workflows."
  (interactive)
  (let* ((commands
          '(("Inbox" . teams4e-inbox)
            ("Channels" . teams4e-channels)
            ("Search cache" . teams4e-search)
            ("Search Microsoft Teams server" .
             teams4e-server-search)
            ("Find existing chat" . teams4e-find-chat)
            ("Synchronize chats" . teams4e-sync)
            ("Synchronize chats and channels" .
             teams4e-sync-all)
            ("Compose message" . teams4e-send)
            ("Compose for next workday" . teams4e-send-next-workday)
            ("Reply for next workday" . teams4e-reply-next-workday)
            ("Scheduled outbox" . teams4e-outbox)
            ("Forward message at point" . teams4e-forward-message)
            ("Reopen compose draft" . teams4e-compose-drafts)
            ("Create new chat" . teams4e-new-chat)
            ("Find person" . teams4e-user)
            ("Choose inbox bookmark" . teams4e-bookmark-jump)
            ("Filter inbox" . teams4e-filter)
            ("Toggle unread-only inbox filter" .
             teams4e-toggle-unread-filter)
            ("Toggle current chat selection" .
             teams4e-toggle-selection)
            ("Toggle all visible chat selections" .
             teams4e-toggle-visible-selections)
            ("Bulk action selected chats" . teams4e-bulk-action)
            ("Select inbox view" . teams4e-select-view)
            ("Capture compact action to Org" .
             teams4e-capture-current-summary)
            ("Capture complete thread to Org" .
             teams4e-capture-current-thread)
            ("Jump to existing Org capture" .
             teams4e-jump-to-capture)
            ("Open latest meeting transcript" .
             teams4e-meeting-transcript)
            ("Open upcoming meetings" . teams4e-meetings)
            ("Inspect meeting availability" .
             teams4e-meeting-availability)
            ("Respond to meeting invitation" . teams4e-meeting-respond)
            ("Join meeting" . teams4e-meeting-join)
            ("Open linked calendar event" . teams4e-meeting-open-calendar)
            ("Copy complete thread as Markdown" .
             teams4e-copy-current-thread-markdown)
            ("Analyze complete thread with agent" .
             teams4e-analyze-current-thread)
            ("Discuss all chats in this view with agent" . teams4e-analyze-view)
            ("Undo last action" . teams4e-undo-action)
            ("Cache status" . teams4e-cache-status)
            ("Close inactive transcript buffers" .
             teams4e-close-inactive-transcripts)
            ("Toggle cache-only mode" . teams4e-toggle-offline)
            ("OAuth/mock status" . teams4e-status)
            ("Enable local mock" . teams4e-mock-enable)
            ("Disable local mock" . teams4e-mock-disable)))
         (choice (completing-read "Teams command: " (mapcar #'car commands)
                                  nil t)))
    (call-interactively (cdr (assoc choice commands)))))

(defun teams4e-sync-all ()
  "Synchronize chats, joined teams, channels, and channel messages."
  (interactive)
  (teams4e-sync t))

;; Prefer Elpa transient after startup; loading it here would pin Emacs 30's
;; built-in 0.7.x stub before package.el is ready and break chatgpt-shell.
(defun teams4e--setup-teams-transient ()
  "Define the Teams transient menu when a modern transient is available."
  (when (and (featurep 'transient) (not (fboundp 'transient--set-layout)))
    (unload-feature 'transient t))
  (when (and (require 'transient nil t)
             (fboundp 'transient--set-layout)
             (not (fboundp 'teams4e-transient)))
    (eval
     '(transient-define-prefix teams4e-transient ()
        "Native Microsoft Teams commands."
        [["Read"
          ("i" "inbox" teams4e-inbox)
          ("m" "meetings" teams4e-meetings)
          ("c" "channels" teams4e-channels)
         ("/" "search" teams4e-search)
          ("?" "server search" teams4e-server-search)
          ("M" "existing chat" teams4e-find-chat)
          ("b" "bookmark" teams4e-bookmark-jump)
          ("f" "filter" teams4e-filter)
          ("F" "unread only" teams4e-toggle-unread-filter)
          ("v" "view" teams4e-select-view)]
         ["Write"
          ("s" "send" teams4e-send)
          ("w" "forward message" teams4e-forward-message)
          ("d" "drafts" teams4e-compose-drafts)
          ("n" "new chat" teams4e-new-chat)
          ("p" "person" teams4e-user)
          ("P" "meeting availability" teams4e-meeting-availability)
          ("V" "meeting response" teams4e-meeting-respond)
          ("J" "join meeting" teams4e-meeting-join)
          ("a" "capture action" teams4e-capture-current-summary)
          ("A" "capture full thread" teams4e-capture-current-thread)
          ("y" "copy Markdown" teams4e-copy-current-thread-markdown)
          ("l" "analyze thread" teams4e-analyze-current-thread)]
         ["State"
          ("g" "sync" teams4e-sync)
          ("G" "sync all" teams4e-sync-all)
          ("o" "offline" teams4e-toggle-offline)
          ("S" "status" teams4e-status)
          ("z" "snooze default" teams4e-snooze-quick)
          ("Z" "choose snooze" teams4e-snooze)]
         ["Bulk"
          ("t" "toggle chat" teams4e-toggle-selection)
          ("T" "toggle visible" teams4e-toggle-visible-selections)
          ("X" "act on selected" teams4e-bulk-action)
          ("k" "close inactive" teams4e-close-inactive-transcripts)]
         ["Test"
          ("m" "mock on" teams4e-mock-enable)
          ("M" "mock off" teams4e-mock-disable)
          ("r" "mock reset" teams4e-mock-reset)]]))
    (defalias 'teams4e-dispatch #'teams4e-transient)))

(add-hook 'emacs-startup-hook #'teams4e--setup-teams-transient)

(when (fboundp 'which-key-add-keymap-based-replacements)
  (which-key-add-keymap-based-replacements
    teams4e-recent-mode-map
    "m" "mark"
    "a" "action"
    "b" "bookmark"
    "v" "view"
    "G" "discuss view with agent"
    "F" "unread only"
    "M" "find existing chat"
    "N" "new chat"
    "i" "mark read"
    "I" "mark read"
    "r" "mark read"
    "T" "select visible"
    "X" "bulk action"
    "Y" "copy Markdown"
    "o" "Teams app"
    "O" "Teams web"
    "/" "cache/server search"
    "x" "execute marks"
    "U" "unread only"
    "z" "snooze default"
    "Z" "choose snooze"
    "M-U" "undo"
    "H" "help")
  (which-key-add-keymap-based-replacements
    teams4e-action-map
    "a" "capture action"
    "A" "capture full thread"
    "c" "compose"
    "R" "reply"
    "f" "forward message"
    "i" "mark read now"
    "u" "mark unread now"
    "*" "favorite"
    "m" "mute locally"
    "s" "snooze"
    "k" "clear triage"
    "j" "jump to capture"
    "t" "meeting transcript"
    "p" "propose meeting time"
    "e" "export Markdown"
    "y" "copy Markdown"
    "g" "analyze with agent"
    "G" "discuss view with agent"
    "M" "find existing chat"
    "o" "Teams app"
    "O" "Teams web"
    "?" "choose action")
  (which-key-add-keymap-based-replacements
    teams4e-chat-mode-map
    "+" "react"
    "-" "unreact"
    "a" "action"
    "L" "load older"
    "G" "discuss view with agent"
    "S" "toggle order"
    "Y" "copy Markdown"
    "N" "new chat"
    "P" "previous thread"))

(defalias 'teams-channels #'teams4e-channels)
(defalias 'teams-search #'teams4e-search)
(defalias 'teams-server-search #'teams4e-server-search)
(defalias 'teams-find-chat #'teams4e-find-chat)
(defalias 'teams-drafts #'teams4e-compose-drafts)
(defalias 'teams-meeting-transcript #'teams4e-meeting-transcript)
(defalias 'teams-propose-new-time #'teams4e-meeting-propose-new-time)
(defalias 'teams-handle #'teams4e-toggle-handled)
(defalias 'teams-snooze #'teams4e-snooze)
(defalias 'teams-clear-triage #'teams4e-clear-triage)
(defalias 'teams-jump-capture #'teams4e-jump-to-capture)
(defalias 'teams-bookmark #'teams4e-bookmark-jump)
(defalias 'teams-filter #'teams4e-filter)
;;;###autoload
(defalias 'teams-unread-filter #'teams4e-toggle-unread-filter)
(defalias 'teams-bulk-action #'teams4e-bulk-action)
(defalias 'teams-close-inactive #'teams4e-close-inactive-transcripts)
(defalias 'teams-sync #'teams4e-sync)
(defalias 'teams-user #'teams4e-user)
(defalias 'teams-create-chat #'teams4e-create-chat)
(defalias 'teams-new-chat #'teams4e-new-chat)
(defalias 'teams-dispatch #'teams4e-dispatch)
(defalias 'teams-export-thread #'teams4e-export-current-thread)
(defalias 'teams-copy-thread-markdown
  #'teams4e-copy-current-thread-markdown)
(defalias 'teams-analyze-thread #'teams4e-analyze-current-thread)
(defalias 'teams-capture-message #'teams4e-capture-current-message)
(defalias 'teams-capture-action #'teams4e-capture-current-summary)
(defalias 'teams-capture-thread #'teams4e-capture-current-thread)

(provide 'teams4e-advanced)

;;; teams4e-advanced.el ends here
